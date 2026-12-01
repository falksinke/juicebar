import Foundation
import SwiftUI

/// Space-separated folder/type filters can be combined with the existing fuzzy syntax.
/// Folder filters match parent-path substrings; repeated extensions match any listed type.
struct SearchQuery {
    enum Kind { case text, folder, ext }
    struct Token: Identifiable {
        let id: Int
        let raw: String
        let kind: Kind
        let value: String
    }
    let tokens: [Token]
    init(_ raw: String) {
        tokens = raw.split(whereSeparator: \.isWhitespace).enumerated().map { index, part in
            let text = String(part)
            if text.lowercased().hasPrefix("in:"), text.count > 3 {
                return Token(id: index, raw: text, kind: .folder, value: String(text.dropFirst(3)))
            }
            if text.lowercased().hasPrefix("ext:"), text.count > 4 {
                return Token(id: index, raw: text, kind: .ext, value: String(text.dropFirst(4)))
            }
            return Token(id: index, raw: text, kind: .text, value: text)
        }
    }
    var text: String { tokens.filter { $0.kind == .text }.map(\.value).joined(separator: " ") }
    var folders: String { tokens.filter { $0.kind == .folder }.map(\.value).joined(separator: "\n") }
    var extensions: String { tokens.filter { $0.kind == .ext }.map(\.value).joined(separator: "\n") }
    var filters: [Token] { tokens.filter { $0.kind != .text } }
    func removing(_ token: Token) -> String { tokens.filter { $0.id != token.id }.map(\.raw).joined(separator: " ") }
}

/// Shared by the real panel and its headless search render.
struct SearchFilterChips: View {
    let query: SearchQuery
    var remove: (SearchQuery.Token) -> Void = { _ in }
    var body: some View {
        HStack(spacing: 3.5) {
            ForEach(query.filters) { token in
                Button { remove(token) } label: {
                    HStack(spacing: 3.5) {
                        Text(token.raw)
                        Image(systemName: "xmark").font(.app(size: 7, weight: .semibold))
                    }
                    .font(.app(size: 8.5)).padding(.horizontal, 5.5).padding(.vertical, 2.5)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
                }
                .buttonStyle(.plain).help("Remove \(token.raw) filter")
            }
        }
    }
}
