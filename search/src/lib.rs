//! Fuzzy file-name search for JuiceBar, built on nucleo (the matcher from the Helix editor).
//! Swift hands over every path once; each query scores all of them across the CPU cores.

use nucleo_matcher::pattern::{CaseMatching, Normalization, Pattern};
use nucleo_matcher::{Config, Matcher, Utf32String};
use std::ffi::{c_char, CStr};
use std::thread;

struct Item {
    path: Utf32String,
    /// Character offset where the file name starts.
    name_at: usize,
    chars: u32,
    folder: String,
    extension: Option<String>,
}

pub struct JSIndex {
    items: Vec<Item>,
}

fn build(text: &str, folder_flags: &[u8]) -> JSIndex {
    let items = text
        .split('\0')
        .filter(|l| !l.is_empty())
        .enumerate()
        .map(|(i, line)| {
            let name = line.rsplit('/').next().unwrap_or(line);
            let chars = line.chars().count();
            let parent = line.rsplit_once('/').map_or("", |(parent, _)| parent);
            let extension = if folder_flags.get(i) == Some(&1) { None } else {
                name.rsplit_once('.').filter(|(stem, ext)| !stem.is_empty() && !ext.is_empty())
                    .map(|(_, ext)| ext.to_lowercase())
            };
            Item {
                folder: parent.to_lowercase(),
                extension,
                path: Utf32String::from(line),
                name_at: chars - name.chars().count(),
                chars: chars as u32,
            }
        })
        .collect();
    JSIndex { items }
}

/// (score, item) pairs, best first: higher score, then shorter path.
fn search(index: &JSIndex, query: &str, folders: &str, extensions: &str, limit: usize) -> (Vec<(u32, u32)>, usize) {
    let pattern = Pattern::parse(query, CaseMatching::Smart, Normalization::Smart);
    let folders: Vec<String> = folders.lines().filter(|v| !v.is_empty())
        .map(|v| v.to_lowercase()).collect();
    let extensions: Vec<String> = extensions.lines().filter(|v| !v.is_empty())
        .map(|v| v.trim_start_matches('.').to_lowercase()).collect();
    let filter_only = query.trim().is_empty() && (!folders.is_empty() || !extensions.is_empty());
    if (pattern.atoms.is_empty() && !filter_only) || index.items.is_empty() {
        return (Vec::new(), 0);
    }
    let threads = thread::available_parallelism().map(|n| n.get()).unwrap_or(4).min(8);
    let chunk = index.items.len().div_ceil(threads).max(2048);

    let parts: Vec<(Vec<(u32, u32)>, usize)> = thread::scope(|s| {
        let handles: Vec<_> = index
            .items
            .chunks(chunk)
            .enumerate()
            .map(|(c, items)| {
                let pattern = &pattern;
                let folders = &folders;
                let extensions = &extensions;
                s.spawn(move || {
                    let mut paths = Matcher::new(Config::DEFAULT.match_paths());
                    let mut names = Matcher::new(Config::DEFAULT);
                    let mut hits = Vec::new();
                    for (i, it) in items.iter().enumerate() {
                        // Apply both filters to every candidate before scoring and before
                        // per-thread/global truncation. No eligible hit can be hidden by
                        // the unfiltered top 60.
                        if !folders.iter().all(|folder| it.folder.contains(folder)) { continue; }
                        if !extensions.is_empty() && !it.extension.as_ref().is_some_and(|ext| extensions.contains(ext)) { continue; }
                        let score = if filter_only { 0 } else {
                            let Some(p) = pattern.score(it.path.slice(..), &mut paths) else { continue };
                            // A match inside the file name itself counts double.
                            p + pattern.score(it.path.slice(it.name_at..), &mut names).unwrap_or(0)
                        };
                        hits.push((score, (c * chunk + i) as u32));
                    }
                    let total = hits.len();
                    rank(index, &mut hits, limit);
                    (hits, total)
                })
            })
            .collect();
        handles.into_iter().map(|h| h.join().unwrap()).collect()
    });

    let total = parts.iter().map(|p| p.1).sum();
    let mut all: Vec<(u32, u32)> = parts.into_iter().flat_map(|p| p.0).collect();
    rank(index, &mut all, limit);
    (all, total)
}

fn rank(index: &JSIndex, hits: &mut Vec<(u32, u32)>, limit: usize) {
    let key = |h: &(u32, u32)| (std::cmp::Reverse(h.0), index.items[h.1 as usize].chars, h.1);
    if hits.len() > limit {
        hits.select_nth_unstable_by_key(limit, key);
        hits.truncate(limit);
    }
    hits.sort_unstable_by_key(key);
}

#[no_mangle]
pub unsafe extern "C" fn js_index_new(buf: *const u8, len: usize, folder_flags: *const u8, row_count: usize) -> *mut JSIndex {
    let bytes = if buf.is_null() { &[][..] } else { std::slice::from_raw_parts(buf, len) };
    let text = String::from_utf8_lossy(bytes);
    // NUL cannot occur in a POSIX filename; newline is valid and stays in its record.
    // Reject a malformed batch before touching flags or returning item IDs to Swift.
    if text.split('\0').filter(|line| !line.is_empty()).count() != row_count ||
       (folder_flags.is_null() && row_count != 0) {
        return std::ptr::null_mut();
    }
    let flags = if row_count == 0 { &[][..] } else { std::slice::from_raw_parts(folder_flags, row_count) };
    Box::into_raw(Box::new(build(&text, flags)))
}

#[no_mangle]
pub unsafe extern "C" fn js_index_free(index: *mut JSIndex) {
    if !index.is_null() {
        drop(Box::from_raw(index));
    }
}

#[no_mangle]
pub unsafe extern "C" fn js_index_len(index: *const JSIndex) -> u32 {
    index.as_ref().map_or(0, |i| i.items.len() as u32)
}

#[no_mangle]
pub unsafe extern "C" fn js_search(
    index: *const JSIndex,
    query: *const c_char,
    folders: *const c_char,
    extensions: *const c_char,
    limit: u32,
    out_items: *mut u32,
    out_scores: *mut u32,
    total: *mut u32,
) -> u32 {
    let (Some(index), false) = (index.as_ref(), query.is_null()) else { return 0 };
    let query = CStr::from_ptr(query).to_string_lossy();
    let folders = if folders.is_null() { "".into() } else { CStr::from_ptr(folders).to_string_lossy() };
    let extensions = if extensions.is_null() { "".into() } else { CStr::from_ptr(extensions).to_string_lossy() };
    let (hits, count) = search(index, &query, &folders, &extensions, limit as usize);
    for (k, (score, item)) in hits.iter().enumerate() {
        *out_items.add(k) = *item;
        *out_scores.add(k) = *score;
    }
    if !total.is_null() {
        *total = count as u32;
    }
    hits.len() as u32
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ranks_name_matches_first() {
        let idx = build("a/begrippen/notes.md\0leadership/dag-018-begrippen.json\0x/dag18.txt\0", &[]);
        let (hits, total) = search(&idx, "dag18beg", "", "", 10);
        assert_eq!(total, 1);
        assert_eq!(hits[0].1, 1);
        let (hits, _) = search(&idx, "begrippen", "", "", 10);
        assert_eq!(hits[0].1, 1, "name match beats folder match");
    }
}
