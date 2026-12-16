import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = GameViewController()
        window.makeKeyAndVisible()
        self.window = window
        return true
    }
}

/// The game fills the whole screen, in landscape.
final class GameViewController: UIViewController {
    private let gameView = GameView()
    private var host: NativeHost!

    override func loadView() { view = gameView }

    override func viewDidLoad() {
        super.viewDidLoad()
        host = NativeHost(view: gameView, controller: self)
        gameView.start()
    }

    private var begun = false
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // (the login page is shown over this view: it has to be on the screen already)
        if !begun {
            begun = true
            host.begin()
            #if DEBUG
            gameView.scheduleTestTaps()
            #endif
        }
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
}
