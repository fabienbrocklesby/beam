/// Text for an agent's prompt, written as a terminal writes a paste
/// (bracketed paste, mode 2004) and then Return, all at once. An agent's
/// terminal UI takes a bracketed paste whole, however long, and sends it as
/// one prompt: exact 50 times in 50 in each agent Beam asks.
public enum BracketedPaste {
    private static let start = "\u{1B}[200~"
    private static let end = "\u{1B}[201~\r"

    /// `text` wrapped as a paste, then Return. Every control character but
    /// newline and tab is dropped first, C1 included: an escape would let the
    /// text end the paste and press keys after it, and a carriage return
    /// would send what came before it.
    public static func bytes(of text: String) -> [UInt8] {
        var kept = String.UnicodeScalarView()
        kept.append(
            contentsOf: text.unicodeScalars.filter { scalar in
                scalar == "\n" || scalar == "\t" || !(scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value))
            })
        return Array((start + String(kept) + end).utf8)
    }
}
