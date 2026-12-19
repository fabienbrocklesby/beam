import Foundation

// What every agent's history does alike to list its conversations.
extension Conversation {
    /// Longest title a conversation carries: more than a row shows.
    static let titleLimit = 100

    /// The first line of `text` with any text, cut to `titleLimit`, or nil
    /// when there is none.
    static func title(from text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline)
            .lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        guard let line else { return nil }
        return line.count <= titleLimit ? line : line.prefix(titleLimit - 1) + "…"
    }

    /// Where `path` really is, which is what an agent records: `/private/tmp`
    /// for `/tmp`, and a link's target for a link. Foundation's own resolving
    /// takes `/private` off again.
    static func realPath(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }

    /// Whether it ran in `folder`, a real path, or in a folder inside it,
    /// judged by whole components: `/w/app-notes` is not inside `/w/app`.
    func ran(inside folder: String) -> Bool {
        (self.folder as NSString).pathComponents.starts(with: (folder as NSString).pathComponents)
    }
}
