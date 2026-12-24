import BeamProtocol
import UIKit
import os

/// The Mac's sessions, as a plain list to pick one from, and the connection
/// they come over: to the Mac this iPhone paired with, or to the one whose
/// offer it was just shown.
///
/// A plain view controller holding a table, not a table view controller: the
/// view that says why the list is empty is then the table's sibling, where
/// VoiceOver reaches it, rather than inside the table, where it does not.
final class SessionsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private enum Status {
        /// Reading this iPhone's key.
        case starting
        /// No key could be read or made.
        case keyless
        case unpaired
        case connecting
        case connected
        /// The connection ended: a lock, the network, or a Mac that went.
        case away
        /// The Mac called `by` would not have this iPhone.
        case refused(HostReply.Refusal, by: String)
    }

    private static let cell = "session"

    private var status = Status.starting {
        didSet { setNeedsUpdateContentUnavailableConfiguration() }
    }
    private var key: NoiseHandshake.PrivateKey?
    private var host = PairedHost.saved
    /// The offer being paired with, until the Mac has listed its sessions,
    /// which shows the pairing held.
    private var offer: PairingOffer?
    private var connection: HostConnection?
    private var sessions: [ControlEvent.Session] = []
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)

    init() {
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = host?.name ?? "Beam"
        navigationController?.navigationBar.prefersLargeTitles = true
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: Self.cell)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.frame = view.bounds
        tableView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(tableView)
        loadKey()
    }

    /// Pairs with the Mac whose QR the Camera read, in place of any other.
    func pair(with offer: PairingOffer) {
        self.offer = offer
        guard key != nil else { return }
        connect()
    }

    /// Connects again to a Mac the last connection ended with.
    func connectIfAway() {
        guard case .away = status else { return }
        connect()
    }

    private func loadKey() {
        Task {
            do {
                key = try await Task.detached { try DeviceKey.load() }.value
            } catch {
                Logger.app.error("No device key: \(error)")
                status = .keyless
                return
            }
            connect()
        }
    }

    private func connect() {
        connection?.cancel()
        connection = nil
        sessions = []
        tableView.reloadData()
        navigationController?.popToRootViewController(animated: true)
        guard let key else { return }
        let connection: HostConnection
        if let offer {
            title = offer.name.rawValue.isEmpty ? "Beam" : offer.name.rawValue
            connection = HostConnection(
                key: key, host: offer.key, addresses: offer.addresses,
                hello: ClientHello(code: offer.code, name: DeviceName(UIDevice.current.name)))
        } else if let host, let hostKey = host.publicKey {
            title = host.name.isEmpty ? "Beam" : host.name
            connection = HostConnection(key: key, host: hostKey, addresses: host.endpoints, hello: ClientHello())
        } else {
            status = .unpaired
            return
        }
        connection.onSessions = { [weak self] sessions in self?.listed(sessions) }
        connection.onRefused = { [weak self] refusal in self?.refused(refusal) }
        connection.onClose = { [weak self] in self?.closed() }
        self.connection = connection
        status = .connecting
        connection.start()
    }

    private func listed(_ sessions: [ControlEvent.Session]) {
        if let offer {
            // The Mac has taken the code: from now on this is its Mac.
            let paired = PairedHost(offer: offer)
            paired.save()
            host = paired
            self.offer = nil
        }
        self.sessions = sessions
        status = .connected
        tableView.reloadData()
    }

    private func refused(_ refusal: HostReply.Refusal) {
        let mac = offer.map { PairedHost(offer: $0).displayName } ?? host?.displayName ?? "your Mac"
        offer = nil
        if refusal == .unpaired {
            PairedHost.forget()
            host = nil
        }
        status = .refused(refusal, by: mac)
    }

    private func closed() {
        connection = nil
        sessions = []
        tableView.reloadData()
        navigationController?.popToRootViewController(animated: true)
        if case .refused = status { return }
        status = .away
    }

    // MARK: The list

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sessions.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.cell, for: indexPath)
        let session = sessions[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        content.text = Self.name(of: session)
        content.secondaryText = [session.agentLabel(among: sessions), session.folder].compactMap { $0 }
            .joined(separator: " · ")
        content.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let connection else { return }
        let session = sessions[indexPath.row]
        let terminal = TerminalViewController(pane: session.pane, title: Self.name(of: session), connection: connection)
        navigationController?.pushViewController(terminal, animated: true)
    }

    /// What a program titled it, else its folder's name.
    private static func name(of session: ControlEvent.Session) -> String {
        if let title = session.title, !title.isEmpty { return title }
        if let folder = session.folder { return URL(filePath: folder).lastPathComponent }
        return "Session"
    }

    // MARK: When there is nothing to list

    override func updateContentUnavailableConfiguration(using state: UIContentUnavailableConfigurationState) {
        let mac = host?.displayName ?? "your Mac"
        var configuration = UIContentUnavailableConfiguration.empty()
        switch status {
        case .starting:
            contentUnavailableConfiguration = nil
            return
        case .connecting:
            configuration = .loading()
            configuration.text = "Connecting to \(offer.map { PairedHost(offer: $0).displayName } ?? mac)"
        case .connected:
            guard sessions.isEmpty else {
                contentUnavailableConfiguration = nil
                return
            }
            configuration.text = "No Sessions"
            configuration.secondaryText = "Sessions running in Beam on \(mac) show here."
        case .keyless:
            configuration.text = "No Key"
            configuration.secondaryText = "This iPhone's key could not be read from the Keychain."
        case .unpaired:
            configuration.image = UIImage(systemName: "qrcode.viewfinder")
            configuration.text = "Pair with Your Mac"
            configuration.secondaryText = Self.pairing
        case .away:
            configuration.text = "Not Connected"
            configuration.secondaryText = "Beam could not reach \(mac)."
            configuration.button = .filled()
            configuration.button.title = "Connect"
            configuration.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.connect() }
        case .refused(.code, _):
            configuration.text = "That Code Has Run Out"
            configuration.secondaryText = "Each code pairs once, for a few minutes. " + Self.pairing
            if host != nil {
                configuration.button = .filled()
                configuration.button.title = "Connect to \(mac)"
                configuration.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.connect() }
            }
        case .refused(_, let refuser):
            configuration.text = "Not Paired"
            configuration.secondaryText = "This iPhone is no longer paired with \(refuser). " + Self.pairing
        }
        contentUnavailableConfiguration = configuration
    }

    private static let pairing =
        "In Beam on your Mac, choose Beam > Remote Access, turn it on and click Pair a Device, then scan the code with the Camera."
}
