import AppKit
import BeamCore
import BeamProtocol

/// Beam > Remote Access…: turns Remote Access on and off, pairs a device,
/// and lists the paired devices with Revoke. It holds a connection to
/// beam-serve only while it is open.
final class RemoteAccessWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource,
    NSTableViewDelegate
{
    private enum Column: String, CaseIterable {
        case name, added, lastSeen, revoke
    }

    private let remoteAccess: RemoteAccess
    private var client: ServeClient?
    private var pairing: PairingSheetController?
    private var devices: [PairedDevice] = []
    private let toggle = NSSwitch()
    private let approval = NSStackView()
    private let table = NSTableView()
    private let status = NSTextField(labelWithString: "")
    private let pair = NSButton(title: "Pair a Device…", target: nil, action: nil)

    init(remoteAccess: RemoteAccess) {
        self.remoteAccess = remoteAccess
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 420), styleMask: [.titled, .closable],
            backing: .buffered, defer: true)
        window.title = "Remote Access"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        super.init(window: window)
        window.delegate = self
        window.contentView = makeContent()
        window.fitToContent()
        window.center()
        remoteAccess.onChange = { [weak self] in self?.update() }
        update()
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func showWindow(_ sender: Any?) {
        if client == nil {
            let client = ServeClient(socket: remoteAccess.socket)
            client.onDevices = { [weak self] in self?.devicesChanged() }
            client.onOffer = { [weak self] text in self?.pairing?.offerArrived(text) }
            self.client = client
        }
        super.showWindow(sender)
    }

    // MARK: NSWindowDelegate

    /// As the user comes back from Login Items, say.
    func windowDidBecomeKey(_ notification: Notification) {
        remoteAccess.refresh()
    }

    func windowWillClose(_ notification: Notification) {
        client?.stop()
        client = nil
        devicesChanged()
    }

    // MARK: Actions

    @objc private func toggled(_ sender: NSSwitch) {
        remoteAccess.set(on: sender.state == .on)
    }

    @objc private func openLoginItems(_ sender: Any?) {
        remoteAccess.openLoginItems()
    }

    @objc private func pairDevice(_ sender: Any?) {
        guard let client, let window, pairing == nil else { return }
        let sheet = PairingSheetController(client: client)
        sheet.onEnd = { [weak self] in self?.pairing = nil }
        pairing = sheet
        sheet.begin(on: window)
    }

    @objc private func revoke(_ sender: NSButton) {
        guard devices.indices.contains(sender.tag), let window else { return }
        let device = devices[sender.tag]
        let alert = NSAlert()
        alert.messageText = "Revoke “\(device.name.shown)”?"
        alert.informativeText = "It is disconnected now, and can connect to this Mac again only by pairing again."
        alert.addButton(withTitle: "Revoke").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.client?.revoke(device)
        }
    }

    // MARK: State

    private func devicesChanged() {
        devices = client?.devices?.all ?? []
        table.reloadData()
        update()
        pairing?.devicesChanged()
    }

    private func update() {
        let state = remoteAccess.state
        let listed = client?.devices != nil
        toggle.state = state == .off ? .off : .on
        let waitsForApproval = state == .awaitingApproval
        if approval.isHidden == waitsForApproval {
            approval.isHidden = !waitsForApproval
            window?.fitToContent()
        }
        pair.isEnabled = state == .on && listed
        switch state {
        case .off:
            status.stringValue = "Turn on Remote Access to see and pair devices."
        case .awaitingApproval:
            status.stringValue = ""
        case .on where !listed:
            status.stringValue = "Connecting to beam-serve…"
        case .on:
            status.stringValue = devices.isEmpty ? "No devices are paired." : ""
        }
    }

    // MARK: NSTableViewDataSource, NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        devices.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard devices.indices.contains(row),
            let column = tableColumn.flatMap({ Column(rawValue: $0.identifier.rawValue) })
        else { return nil }
        let device = devices[row]
        let content: NSView
        switch column {
        case .name:
            content = Self.label(device.name.shown)
        case .added:
            content = Self.label(device.added.formatted(date: .abbreviated, time: .omitted))
        case .lastSeen:
            content = Self.label(device.lastSeen.formatted(date: .abbreviated, time: .shortened))
        case .revoke:
            let button = NSButton(title: "Revoke", target: self, action: #selector(revoke(_:)))
            button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            button.tag = row
            button.setAccessibilityLabel("Revoke \(device.name.shown)")
            content = button
        }
        let cell = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            content.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -2),
            content.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        false
    }

    // MARK: Layout

    private static func label(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.lineBreakMode = .byTruncatingTail
        // The whole of it, when the column cuts it short.
        label.toolTip = text
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    private func makeContent() -> NSView {
        let title = NSTextField(labelWithString: "Remote Access")
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        toggle.target = self
        toggle.action = #selector(toggled(_:))
        toggle.setAccessibilityLabel("Remote Access")
        let header = NSStackView()
        header.addView(title, in: .leading)
        header.addView(toggle, in: .trailing)
        let detail = NSTextField(
            wrappingLabelWithString:
                "A device you pair can open shells and agents on this Mac, over your network or Tailscale. "
                + "While this is on, Beam keeps a helper running that listens for paired devices.")
        detail.textColor = .secondaryLabelColor

        let waiting = NSTextField(
            wrappingLabelWithString: "macOS is waiting for you to allow Beam in Login Items before this can start.")
        let open = NSButton(title: "Open Login Items…", target: self, action: #selector(openLoginItems(_:)))
        approval.setViews([waiting, open], in: .leading)
        approval.alignment = .centerY

        let line = NSBox()
        line.boxType = .separator

        let heading = NSTextField(labelWithString: "Paired Devices")
        heading.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let titles: [Column: (String, CGFloat)] = [
            .name: ("Name", 200), .added: ("Paired", 96), .lastSeen: ("Last Seen", 156), .revoke: ("", 72),
        ]
        for column in Column.allCases {
            let (title, width) = titles[column] ?? ("", 100)
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            tableColumn.title = title
            tableColumn.width = width
            table.addTableColumn(tableColumn)
        }
        table.style = .fullWidth
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 28
        table.setAccessibilityLabel("Paired devices")
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(equalToConstant: 150).isActive = true

        status.textColor = .secondaryLabelColor
        pair.target = self
        pair.action = #selector(pairDevice(_:))
        let footer = NSStackView()
        footer.addView(status, in: .leading)
        footer.addView(pair, in: .trailing)

        let stack = NSStackView(views: [header, detail, approval, line, heading, scroll, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(16, after: approval)
        stack.setCustomSpacing(16, after: line)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        for view in [header, detail, approval, line, scroll, footer] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }
        stack.widthAnchor.constraint(equalToConstant: 560).isActive = true
        return stack
    }
}
