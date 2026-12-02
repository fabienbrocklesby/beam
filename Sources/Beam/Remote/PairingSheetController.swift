import AppKit
import BeamCore
import BeamProtocol

/// Pair a Device: a sheet that asks beam-serve for a code, shows it as a QR
/// until a device pairs with it or it runs out, and ends with the name of
/// the device that paired. Ending it early takes the code off show.
final class PairingSheetController: NSWindowController {
    private enum Phase {
        case asking
        case showing(ShownOffer)
        case ranOut(ShownOffer)
        /// beam-serve could not read its list of devices, so it pairs nobody.
        case unavailable
        case paired(DeviceName)
    }

    /// The QR's room: wide enough for a phone to read from arm's length.
    private static let side: CGFloat = 240

    private let client: ServeClient
    private var phase = Phase.asking
    private var invited = Date()
    /// Fires once, when the code on show runs out: beam-serve does not say.
    private var timer: Timer?
    private let codeBox = NSBox()
    private let code = NSImageView()
    private let spinner = NSProgressIndicator()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let warning = NSTextField(
        wrappingLabelWithString:
            "A paired device is a full shell as you: it can run anything you can on this Mac until you revoke it. "
            + "Pair only your own devices.")
    private let time = NSTextField(labelWithString: "")
    private let newCode = NSButton(title: "New Code", target: nil, action: nil)
    private let close = NSButton(title: "Cancel", target: nil, action: nil)
    /// Once, when the sheet has ended.
    var onEnd: (() -> Void)?

    init(client: ServeClient) {
        self.client = client
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 420), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.contentView = makeContent()
    }

    required init?(coder: NSCoder) {
        return nil
    }

    func begin(on parent: NSWindow) {
        guard let window else { return }
        parent.beginSheet(window)
        ask()
    }

    func offerArrived(_ text: String?) {
        guard case .asking = phase else { return }
        guard let text else { return show(.unavailable) }
        let offer = ShownOffer(text: text, invited: invited, devices: client.devices ?? PairedDevices())
        let timer = Timer(fire: offer.expires, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.ranOut() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        show(.showing(offer))
    }

    /// The devices changed, or beam-serve went away.
    func devicesChanged() {
        guard let devices = client.devices else {
            // Gone, and its code with it.
            return end()
        }
        switch phase {
        case .showing(let offer), .ranOut(let offer):
            guard let device = offer.pairedDevice(in: devices) else { return }
            timer?.invalidate()
            show(.paired(device.name))
        case .asking, .unavailable, .paired:
            break
        }
    }

    private func ask() {
        invited = Date()
        client.invite()
        show(.asking)
    }

    private func ranOut() {
        guard case .showing(let offer) = phase else { return }
        client.withdraw()
        show(.ranOut(offer))
    }

    @objc private func askAgain(_ sender: Any?) {
        ask()
    }

    @objc private func closeEarly(_ sender: Any?) {
        switch phase {
        case .asking, .showing, .ranOut: client.withdraw()
        case .unavailable, .paired: break
        }
        end()
    }

    private func end() {
        timer?.invalidate()
        timer = nil
        if let window { window.sheetParent?.endSheet(window) }
        let onEnd = self.onEnd
        self.onEnd = nil
        onEnd?()
    }

    private func show(_ phase: Phase) {
        self.phase = phase
        code.image = nil
        spinner.stopAnimation(nil)
        newCode.isHidden = true
        time.isHidden = true
        warning.isHidden = false
        codeBox.isHidden = false
        close.title = "Cancel"
        close.keyEquivalent = "\u{1b}"
        switch phase {
        case .asking:
            spinner.startAnimation(nil)
            message.stringValue = "Asking beam-serve for a code…"
        case .showing(let offer):
            code.image = .qrCode(offer.text, side: Self.side, scale: window?.sheetParent?.backingScaleFactor ?? 2)
            message.stringValue = "Scan this code with Beam on your phone."
            time.stringValue = "This code works until \(offer.expires.formatted(date: .omitted, time: .shortened))."
            time.isHidden = false
        case .ranOut:
            codeBox.isHidden = true
            message.stringValue = "This code has run out."
            newCode.isHidden = false
        case .unavailable:
            codeBox.isHidden = true
            warning.isHidden = true
            message.stringValue =
                "Pairing is unavailable: beam-serve could not read its list of paired devices, "
                + "so it would have nowhere to write a new one down."
            close.title = "Close"
            close.keyEquivalent = "\r"
        case .paired(let name):
            codeBox.isHidden = true
            warning.isHidden = true
            message.stringValue = "“\(name.shown)” is paired."
            close.title = "Done"
            close.keyEquivalent = "\r"
        }
        window?.fitToContent()
    }

    private func makeContent() -> NSView {
        let title = NSTextField(labelWithString: "Pair a Device")
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)

        code.imageScaling = .scaleNone
        code.setAccessibilityLabel("Pairing code, to scan with Beam on your phone")
        spinner.style = .spinning
        spinner.isDisplayedWhenStopped = false
        codeBox.boxType = .custom
        codeBox.borderWidth = 0
        codeBox.cornerRadius = 8
        // White in Dark Mode too: a camera reads dark modules on light.
        codeBox.fillColor = .white
        codeBox.titlePosition = .noTitle
        codeBox.contentViewMargins = .zero
        let room = NSView()
        for view in [code, spinner] {
            view.translatesAutoresizingMaskIntoConstraints = false
            room.addSubview(view)
            NSLayoutConstraint.activate([
                view.centerXAnchor.constraint(equalTo: room.centerXAnchor),
                view.centerYAnchor.constraint(equalTo: room.centerYAnchor),
            ])
        }
        codeBox.contentView = room
        codeBox.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            codeBox.widthAnchor.constraint(equalToConstant: Self.side + 24),
            codeBox.heightAnchor.constraint(equalToConstant: Self.side + 24),
        ])

        message.alignment = .center
        warning.alignment = .center
        warning.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        time.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        time.textColor = .secondaryLabelColor

        newCode.target = self
        newCode.action = #selector(askAgain(_:))
        newCode.keyEquivalent = "\r"
        close.target = self
        close.action = #selector(closeEarly(_:))
        let buttons = NSStackView(views: [newCode, close])

        let stack = NSStackView(views: [title, codeBox, message, time, warning, buttons])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.setCustomSpacing(16, after: warning)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        // Fixed: a stack that centres its views keeps no margin at its sides
        // when the sheet is fitted to it.
        stack.widthAnchor.constraint(equalToConstant: 360).isActive = true
        for label in [message, warning] {
            label.widthAnchor.constraint(equalToConstant: 312).isActive = true
        }
        return stack
    }
}
