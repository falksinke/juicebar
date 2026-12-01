// C interface of the juicesearch Rust library (fuzzy file-name search with nucleo).
#include <stdint.h>
#include <stddef.h>

typedef struct JSIndex JSIndex;

/// Builds an index from NUL-delimited relative paths (newline is valid in a name).
/// folder_flags has row_count bytes, one per nonempty path (1 = folder, 0 = file).
/// Returns NULL if the record count differs from row_count. Free with js_index_free.
JSIndex *js_index_new(const uint8_t *buf, size_t len, const uint8_t *folder_flags, size_t row_count);
void js_index_free(JSIndex *index);
uint32_t js_index_len(const JSIndex *index);

/// Fuzzy-matches `query` (UTF-8, NUL-terminated, fzf syntax: 'exact ^prefix suffix$ !not).
/// Writes up to `limit` best item positions and scores, best first. Returns how many
/// were written; `total` receives the number of matching items. Folder filters are
/// newline-separated parent-folder-path substrings (AND, basename excluded); extensions are newline-
/// separated suffixes without dots (OR). Both are case-insensitive, applied before
/// scoring/limiting; an empty fuzzy query returns every eligible filtered candidate.
uint32_t js_search(const JSIndex *index, const char *query, const char *folders,
                   const char *extensions, uint32_t limit,
                   uint32_t *out_items, uint32_t *out_scores, uint32_t *total);
