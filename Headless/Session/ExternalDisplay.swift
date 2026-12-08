import SwiftUI
import UIKit

/// Shows the PC's screen full size on a connected monitor or TV (USB-C or AirPlay) while the
/// iPhone becomes the keyboard and trackpad.
final class ExternalDisplay {
    static let shared = ExternalDisplay()

    private var window: UIWindow?
    private var controller: ExternalDisplayViewController? { window?.rootViewController as? ExternalDisplayViewController }

    /// The session being shown (the one that's open on the iPhone).
    weak var session: SessionModel? {
        didSet {
            guard session !== oldValue else { return }
            oldValue?.externalDisplayChanged(connected: false)
            controller?.show(session)
            if isConnected { session?.externalDisplayChanged(connected: true) }
        }
    }

    var isConnected: Bool { window != nil }

    func sceneConnected(_ scene: UIWindowScene) {
        let w = UIWindow(windowScene: scene)
        w.rootViewController = ExternalDisplayViewController()
        w.backgroundColor = .black
        w.isHidden = false
        window = w
        controller?.show(session)
        session?.externalDisplayChanged(connected: true)
    }

    func sceneDisconnected() {
        controller?.show(nil)
        window?.isHidden = true
        window = nil
        session?.externalDisplayChanged(connected: false)
    }
}

/// Scene delegate for the external display's (non-interactive) window.
final class ExternalDisplaySceneDelegate: UIResponder, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene,
              session.role == .windowExternalDisplayNonInteractive else { return }
        ExternalDisplay.shared.sceneConnected(windowScene)
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        guard scene.session.role == .windowExternalDisplayNonInteractive else { return }
        ExternalDisplay.shared.sceneDisconnected()
    }
}

/// iOS 26 and earlier: the system offers the app a scene for each connected display.
/// (SwiftUI still runs the app's own window; the delegate only acts on external display scenes.)
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        config.delegateClass = ExternalDisplaySceneDelegate.self
        return config
    }
}

/// iOS 27 and later: the app asks for an external display scene while a session is open.
struct ExternalDisplayRegistration: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> RegistrationController { RegistrationController() }
    func updateUIViewController(_ controller: RegistrationController, context: Context) {}

    final class RegistrationController: UIViewController {
        private var registration: Any?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            if #available(iOS 27.0, *) {
                let config = UISceneConfiguration(name: "External Display", sessionRole: .windowExternalDisplayNonInteractive)
                config.delegateClass = ExternalDisplaySceneDelegate.self
                registration = registerSceneAccessory(UISceneAccessory.externalNonInteractive(sceneConfiguration: config))
            }
        }
    }
}

/// The external display's content: the PC's screen, or the app's name when no PC is open.
final class ExternalDisplayViewController: UIViewController {
    private var screenView: RemoteScreenView?
    private let idle = UIHostingController(rootView: ExternalIdleView())
    private var settingsObserver: NSObjectProtocol?

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        // TV settings apply right away, even mid-session.
        settingsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                                  object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.view.setNeedsLayout()
            if let screen = self.screenView, screen.pointerAssist != AppSettings.tvPointer {
                screen.pointerAssist = AppSettings.tvPointer
            }
        }
        addChild(idle)
        idle.view.frame = view.bounds
        idle.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        idle.view.backgroundColor = .black
        view.addSubview(idle.view)
        idle.didMove(toParent: self)
    }

    func show(_ session: SessionModel?) {
        loadViewIfNeeded()
        guard let session else {
            screenView?.removeFromSuperview()
            screenView = nil
            idle.view.isHidden = false
            return
        }
        let screen = screenView ?? RemoteScreenView()
        if screenView == nil {
            screen.frame = screenFrame
            screen.isUserInteractionEnabled = false
            view.addSubview(screen)
            screenView = screen
        }
        idle.view.isHidden = true
        session.attachExternalScreen(screen)
    }

    /// Shrunk a little if the TV crops the edges of the picture.
    private var screenFrame: CGRect {
        let shrink = AppSettings.tvShrink
        return view.bounds.insetBy(dx: view.bounds.width * shrink / 2, dy: view.bounds.height * shrink / 2)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let screenView else { return }
        let frame = screenFrame
        if screenView.frame != frame {
            screenView.frame = frame
        }
    }
}

private struct ExternalIdleView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "display")
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(Palette.ember)
            Text("Headless")
                .font(.system(size: 40, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
            Text("Open a computer on your iPhone to show it here.")
                .font(.title3)
                .foregroundStyle(.white.opacity(0.6))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }
}
