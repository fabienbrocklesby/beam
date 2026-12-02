import UIKit

// The soft keyboard at its plainest: what is typed goes out as it is, return
// as a carriage return, delete as DEL. The keyboard says nothing of its own
// to the text: no corrections, capitals or smart punctuation.
extension TerminalView: UIKeyInput {
    var hasText: Bool { true }

    func insertText(_ text: String) {
        onInput?(Array(text.replacing("\n", with: "\r").utf8))
    }

    func deleteBackward() {
        onInput?([0x7f])
    }

    var autocorrectionType: UITextAutocorrectionType {
        get { .no }
        set {}
    }

    var autocapitalizationType: UITextAutocapitalizationType {
        get { .none }
        set {}
    }

    var spellCheckingType: UITextSpellCheckingType {
        get { .no }
        set {}
    }

    var smartQuotesType: UITextSmartQuotesType {
        get { .no }
        set {}
    }

    var smartDashesType: UITextSmartDashesType {
        get { .no }
        set {}
    }

    var smartInsertDeleteType: UITextSmartInsertDeleteType {
        get { .no }
        set {}
    }
}
