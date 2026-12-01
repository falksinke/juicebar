import Foundation

/// CLI-only search checks. Fixture mode never opens metadata, the mount, or Quick Look.
@MainActor
enum SearchCheck {
    typealias Row = (path: String, folder: Bool)

    static func run(_ arguments: [String]) -> Never {
        if arguments.first == "--fixture" { fixture(); exit(0) }
        let meta = MountSettings.load().metaURL
        guard meta.hasPrefix("sqlite3://") else { print("Search requires SQLite metadata."); exit(1) }
        let db = String(meta.dropFirst("sqlite3://".count).split(separator: "?").first ?? "")
        let started = Date()
        let rows = FileSearch.readPaths(db)
        print(String(format: "read %d paths in %.0f ms", rows.count, Date().timeIntervalSince(started) * 1000))
        let index = makeIndex(rows)
        defer { js_index_free(index) }
        let queries = arguments.isEmpty ? ["begrippen", "dag18beg", "readme", "acad/lead/json", "zzqx"] : [arguments[0]]
        for query in queries {
            let start = Date(), result = search(index, query, limit: 5)
            print(String(format: "\n%@: %d matches in %.1f ms", query, result.total, Date().timeIntervalSince(start) * 1000))
            for id in result.ids { print("  \(rows[Int(id)].path)") }
        }
        exit(0)
    }

    static func makeIndex(_ rows: [Row]) -> OpaquePointer? {
        var buffer = Data()
        for row in rows { buffer.append(contentsOf: row.path.utf8); buffer.append(0) }
        let flags: [UInt8] = rows.map { $0.folder ? 1 : 0 }
        return buffer.withUnsafeBytes { js_index_new($0.bindMemory(to: UInt8.self).baseAddress, $0.count, flags, flags.count) }
    }

    static func search(_ index: OpaquePointer?, _ raw: String, limit: Int = 60) -> (ids: [UInt32], total: Int) {
        let query = SearchQuery(raw)
        var ids = [UInt32](repeating: 0, count: limit), scores = ids, total: UInt32 = 0
        let count = Int(js_search(index, query.text, query.folders, query.extensions,
                                  UInt32(limit), &ids, &scores, &total))
        return (Array(ids.prefix(count)), Int(total))
    }

    private static func check(_ condition: Bool, _ message: String) {
        guard condition else { print("FAIL: \(message)"); exit(1) }
        print("PASS: \(message)")
    }

    private static func fixture() {
        var rows: [Row] = (0..<180).map { ("x/feedback-\($0).pdf", false) }
        let targetStart = rows.count
        rows += (0..<75).map { ("academy/leadership-academy/course-\($0)/feedback-long-document.PDF", false) }
        let targetIDs = Set((targetStart..<rows.count).map(UInt32.init))
        rows += (0..<12).map { ("leadership-academy/feedback-\($0).txt", false) }
        rows += [("leadership-old/feedback.pdf", false), ("leadership-academy/feedback.pdf", true),
                 ("other/leader-feedback.pdf", false), ("other/line\nbreak.pdf", false)]
        let index = makeIndex(rows)
        defer { js_index_free(index) }
        check(js_index_len(index) == rows.count, "deterministic index contains every fixture path")
        let newline = search(index, "in:other ext:pdf break")
        check(newline.total == 1 && newline.ids == [UInt32(rows.count - 1)] &&
              rows[Int(newline.ids[0])].path == "other/line\nbreak.pdf",
              "embedded-newline filenames preserve one index row and its original Swift path mapping")
        let unfiltered = search(index, "feedback")
        check(unfiltered.ids.count == 60 && Set(unfiltered.ids).isDisjoint(with: targetIDs),
              "eligible PDFs sit beyond the unfiltered 60-result limit")
        let filtered = search(index, "in:leadership-acad ext:pdf feedback")
        check(filtered.total == 75 && filtered.ids.count == 60 && Set(filtered.ids).isSubset(of: targetIDs),
              "combined folder/type/text filters run before the 60-result limit (75 eligible, 60 shown)")
        check(search(index, "in:LEADERSHIP-ACAD ext:.PDF").total == 75,
              "filter-only searches, case folding, dotted extensions and folder exclusion")
        check(search(index, "in:leadership-acad ext:pdf fdbk").total == 75,
              "free text keeps fuzzy filename matching")
        check(search(index, "in:leadership-acad ext:pdf ext:txt feedback").total == 87,
              "repeated extensions match either file type")
        check(search(index, "in:academy/leader in:course- ext:pdf feedback").total == 75,
              "repeated folder filters both apply")
        check(search(index, "in:leadership-old ext:pdf feedback").total == 1,
              "folder fragments can select the neighboring parent path")
        check(search(index, "in:LeAdEr ext:pdf feedback").total == 76,
              "case-insensitive partial folder components match leadership-academy and leadership-old")
        check(search(index, "in:other ext:pdf leader").total == 1 &&
              search(index, "in:leader-feedback ext:pdf").total == 0,
              "folder fragments exclude the basename even when the file name contains leader")
        check(search(index, "in:absent ext:pdf feedback").total == 0, "missing folder returns no results")
        let query = SearchQuery("in:leadership ext:pdf feedback")
        check(query.removing(query.filters[0]) == "ext:pdf feedback", "removing a chip preserves other filters and free text")
        func key(_ code: UInt16, _ characters: String = "", command: Bool = false,
                 searching: Bool = true, composing: Bool = false, editing: Bool = true,
                 results: Bool = false, shift: Bool = false) -> PanelSearchKey {
            PanelSearchKey.route(code: code, characters: characters, command: command, control: false,
                option: false, shift: shift, searching: searching, composing: composing,
                editing: editing, resultsFocused: results)
        }
        check(key(3, "f", command: true, searching: false) == .focus, "Cmd-F enters search from uploads")
        check(key(0, "a", searching: false, editing: false) == .type("a"), "typing in the idle panel starts search")
        check(key(53) == .close && key(53, composing: true) == .none,
              "Escape returns to uploads while marked-text Escape stays with the input method")
        check(key(125) == .move(1) && key(126) == .move(-1) && key(125, composing: true) == .none,
              "arrows navigate results but preserve active text composition")
        check(key(36) == .open(reveal: false) && key(36, command: true) == .open(reveal: true),
              "Return opens and Cmd-Return reveals")
        check(key(48) == .results && key(48, results: true, shift: true) == .editor,
              "Tab focuses results and Shift-Tab returns to query")
        check(key(16, "y", command: true) == .preview && key(49, " ", editing: false, results: true) == .preview,
              "Cmd-Y previews while editing; Space previews only with results focused")
        check(key(49, " ") == .none && key(16, "y", command: true, composing: true) == .none,
              "Space remains text in the editor and Quick Look respects composition")
        var focus = SearchFocusQueue<String>()
        focus.request("first native key")
        focus.append("immediate second key")
        check(focus.awaiting && focus.ready() == ["first native key", "immediate second key"] && !focus.awaiting,
              "field insertion replays buffered native typing in original order once focus is ready")
        focus.request()
        focus.append("typing immediately after Cmd-F")
        check(focus.ready() == ["typing immediately after Cmd-F"],
              "Cmd-F retains typing that arrives before the field is inserted")
        focus.request("cancelled")
        focus.cancel()
        check(!focus.awaiting && focus.ready().isEmpty, "Escape cancels pending field focus and buffered typing")
        let hit = SearchHit(id: 1, path: "leadership/feedback.pdf", isFolder: false)
        check(hit.url.path == URL(fileURLWithPath: mountPath).appendingPathComponent(hit.path).path,
              "preview target resolves to the selected relative path without opening a file")
        print("Search fixtures passed; no metadata reads or preview windows.")
    }
}
