import BeamProtocol
import UIKit
import os

/// Shows the Mac's sessions in the scene's window, and takes the `beam://pair`
/// addresses the Camera opens the app with when it reads a Mac's QR.
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var sessions: SessionsViewController?

    func scene(
        _ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let scene = scene as? UIWindowScene else { return }
        let sessions = SessionsViewController()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UINavigationController(rootViewController: sessions)
        window.makeKeyAndVisible()
        self.window = window
        self.sessions = sessions
        open(connectionOptions.urlContexts)
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        open(contexts)
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        sessions?.connectIfAway()
    }

    private func open(_ contexts: Set<UIOpenURLContext>) {
        for context in contexts {
            do {
                sessions?.pair(with: try PairingOffer(parsing: context.url.absoluteString))
            } catch {
                // The address holds the code: it is not logged.
                Logger.app.error("Opened with an address that is no offer: \(error)")
            }
        }
    }
}
