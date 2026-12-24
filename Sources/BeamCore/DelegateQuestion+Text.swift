import BeamProtocol

// What the user reads as they decide.
extension DelegateQuestion {
    private static let excerptLength = 500

    /// "Let Claude ask Codex?", or "Let Claude hand the work to Codex?".
    public var title: String {
        let asker = asker?.name ?? "an agent"
        return switch delegation.kind {
        case .ask: "Let \(asker) ask \(agent.name)?"
        case .handoff: "Let \(asker) hand the work to \(agent.name)?"
        }
    }

    /// How the prompt starts, without the blank space around it or any
    /// character that would hide or turn the text the user decides by.
    public var excerpt: String {
        var kept = String.UnicodeScalarView()
        kept.append(
            contentsOf: prompt.unicodeScalars.filter { scalar in
                scalar == "\n" || scalar == "\t"
                    || !(scalar.properties.generalCategory == .control || scalar.properties.isBidiControl)
            })
        let text = String(kept).drop(while: \.isWhitespace)
        let end = text.lastIndex { !$0.isWhitespace }.map { text.index(after: $0) } ?? text.startIndex
        let trimmed = text[..<end]
        return trimmed.count > Self.excerptLength ? trimmed.prefix(Self.excerptLength) + "…" : String(trimmed)
    }
}
