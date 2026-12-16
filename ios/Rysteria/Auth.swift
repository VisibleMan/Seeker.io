import AuthenticationServices
import UIKit
import WebKit

/// Logging in. The game code asks for it (auth_start); the app finds the stored login, asks the master
/// whether it still holds, and otherwise shows the login page of the site in a web view (email, Apple,
/// Google, Discord: the same page as the website). The login the page makes (localStorage: uuid, PL-T,
/// PL-P) is taken from it and kept; the game code gets the answer of the master.
final class AuthFlow {
    private unowned let controller: UIViewController
    private var presented: WebSheet?
    private let defaults = UserDefaults.standard

    init(controller: UIViewController) { self.controller = controller }

    private struct Login { let uuid: String; let plT: String; let plP: String }

    private var stored: Login? {
        guard let uuid = defaults.string(forKey: "login.uuid"), let plP = defaults.string(forKey: "login.plp"), !uuid.isEmpty, !plP.isEmpty
        else { return nil }
        return Login(uuid: uuid, plT: defaults.string(forKey: "login.plt") ?? "", plP: plP)
    }

    func start() {
        if let login = stored { check(login) } else { showLogin() }
    }

    /// asks the master whether the login holds (POST auth/session); a login that does not goes to the login page
    private func check(_ login: Login) {
        var request = URLRequest(url: URL(string: "https://\(NativeHost.apiHost)/auth/session")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["uuid": login.uuid, "pl_t": login.plT, "pl_p": login.plP])
        request.timeoutInterval = 15
        URLSession.shared.dataTask(with: request) { [weak self] data, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            DispatchQueue.main.async {
                guard let self = self else { return }
                if status == 401 || status == 403 {
                    self.forget()
                    self.showLogin()
                    return
                }
                rr_native_auth_response(Int32(status), (json["uuid"] as? String) ?? login.uuid, login.plP,
                                        (json["username"] as? String) ?? "")
            }
        }.resume()
    }

    private func forget() {
        for key in ["login.uuid", "login.plt", "login.plp"] { defaults.removeObject(forKey: key) }
    }

    /// the login page; it closes by itself when the page has made a login
    func showLogin() {
        present(WebSheet(url: URL(string: "login?next=%2F", relativeTo: NativeHost.site)!, mode: .login) { [weak self] login in
            guard let self = self else { return }
            self.defaults.set(login.uuid, forKey: "login.uuid")
            self.defaults.set(login.plT, forKey: "login.plt")
            self.defaults.set(login.plP, forKey: "login.plp")
            self.check(Login(uuid: login.uuid, plT: login.plT, plP: login.plP))
        } onLogout: { [weak self] in
            self?.logout()
        })
    }

    /// the account page (link Apple / Google / an email, delete the account)
    func showAccount() { showPage(URL(string: "account", relativeTo: NativeHost.site)!.absoluteURL) }

    /// a page of the site (leaderboards, stats, the account) over the game
    func showPage(_ url: URL) {
        present(WebSheet(url: url, mode: .page, onLogin: nil) { [weak self] in self?.logout() })
    }

    func logout() {
        forget()
        // the web view keeps the login of the page (localStorage) too
        let types: Set<String> = [WKWebsiteDataTypeLocalStorage, WKWebsiteDataTypeCookies, WKWebsiteDataTypeSessionStorage]
        WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) { [weak self] in
            DispatchQueue.main.async {
                self?.presented?.dismiss(animated: false) { self?.showLogin() }
                if self?.presented == nil { self?.showLogin() }
            }
        }
    }

    private func present(_ sheet: WebSheet) {
        if let current = presented, current.presentingViewController != nil { current.dismiss(animated: false) }
        sheet.modalPresentationStyle = .fullScreen
        presented = sheet
        var top: UIViewController = controller
        while let next = top.presentedViewController { top = next }
        top.present(sheet, animated: true)
    }
}

/// A page of the site in a web view over the game. `.login` closes when the page has a login;
/// `.page` has a Done button, and a page that sends the person to /login means they logged out.
final class WebSheet: UIViewController, WKNavigationDelegate, WKUIDelegate, ASWebAuthenticationPresentationContextProviding {
    enum Mode { case login, page }
    struct Captured { let uuid: String; let plT: String; let plP: String }

    private let url: URL
    private let mode: Mode
    private let onLogin: ((Captured) -> Void)?
    private let onLogout: () -> Void
    private var web: WKWebView!
    private var poll: Timer?
    private var session: ASWebAuthenticationSession?
    private var apple: AppleSignIn?
    private var done = false

    init(url: URL, mode: Mode, onLogin: ((Captured) -> Void)?, onLogout: @escaping () -> Void) {
        self.url = url
        self.mode = mode
        self.onLogin = onLogin
        self.onLogout = onLogout
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.applicationNameForUserAgent = "RysteriaApp RysteriaIOS"
        web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.backgroundColor = .black
        web.isOpaque = false
        web.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(web)
        NSLayoutConstraint.activate([
            web.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            web.topAnchor.constraint(equalTo: view.topAnchor),
            web.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        if mode == .page {
            let button = UIButton(type: .system)
            button.setTitle("Done", for: .normal)
            button.titleLabel?.font = .boldSystemFont(ofSize: 18)
            button.tintColor = .white
            button.backgroundColor = UIColor(white: 0.2, alpha: 0.9)
            button.layer.cornerRadius = 14
            button.contentEdgeInsets = UIEdgeInsets(top: 8, left: 20, bottom: 8, right: 20)
            button.addTarget(self, action: #selector(close), for: .touchUpInside)
            button.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(button)
            NSLayoutConstraint.activate([
                button.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
                button.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            ])
        }
        web.load(URLRequest(url: url))
        if mode == .login {
            // the page stores the login a moment before it moves on
            poll = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in self?.look() }
        }
    }

    @objc private func close() { dismiss(animated: true) }

    deinit { poll?.invalidate() }

    /// the login the page made, if it made one
    private func look() {
        guard !done else { return }
        web.evaluateJavaScript("JSON.stringify([localStorage['uuid']||'', localStorage['PL-T']||'', localStorage['PL-P']||''])") { [weak self] result, _ in
            guard let self = self, !self.done, let text = result as? String,
                  let parts = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String], parts.count == 3,
                  !parts[0].isEmpty, !parts[2].isEmpty else { return }
            self.done = true
            self.poll?.invalidate()
            let captured = Captured(uuid: parts[0], plT: parts[1], plP: parts[2])
            self.dismiss(animated: true) { self.onLogin?(captured) }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if mode == .login { look() }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url, let host = url.host else {
            decisionHandler(.allow)
            return
        }
        let site = NativeHost.site.host ?? ""
        if host == NativeHost.apiHost, url.path == "/oauth/apple/start" {
            // Apple: the app's own sheet (the browser sheet only when that cannot be shown)
            signInWithApple(fallback: url)
            decisionHandler(.cancel)
        } else if host == NativeHost.apiHost, url.path.hasPrefix("/oauth/"), url.path.hasSuffix("/start") {
            var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "app", value: "1")]
            signIn(with: parts.url!)
            decisionHandler(.cancel)
        } else if ["accounts.google.com", "appleid.apple.com", "discord.com", "www.discord.com"].contains(host) {
            signIn(with: url)
            decisionHandler(.cancel)
        } else if mode == .page, host == site, url.path == "/login" {
            // the account page logged the person out
            decisionHandler(.cancel)
            dismiss(animated: false) { self.onLogout() }
        } else if host == site || host == NativeHost.apiHost || host.hasSuffix("." + site) || url.scheme == "about" {
            decisionHandler(.allow)
        } else if navigationAction.navigationType == .linkActivated {
            UIApplication.shared.open(url)
            decisionHandler(.cancel)
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { webView.load(URLRequest(url: url)) }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        present(alert, animated: true)
    }

    // ---- Apple, Google, Discord

    private func signInWithApple(fallback url: URL) {
        let apple = AppleSignIn(
            apiHost: NativeHost.apiHost,
            onCode: { [weak self] code in self?.finishSignIn(fragment: "oauth_code=" + code) },
            onFallback: { [weak self] in
                var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
                parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "app", value: "1")]
                self?.signIn(with: parts.url!)
            })
        self.apple = apple
        apple.start()
    }

    private func signIn(with url: URL) {
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "rysteria") { [weak self] callback, _ in
            guard let self = self, let callback = callback, let fragment = callback.fragment, !fragment.isEmpty else { return }
            self.finishSignIn(fragment: fragment)
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false
        self.session = session
        session.start()
    }

    /// rysteria://oauth#oauth_code=... -> the login page with the same fragment finishes the sign in
    private func finishSignIn(fragment: String) {
        let target = URL(string: "login?next=%2F", relativeTo: NativeHost.site)!.absoluteString + "#" + fragment
        if let url = URL(string: target) { web.load(URLRequest(url: url)) }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        view.window ?? ASPresentationAnchor()
    }
}
