import UIKit

/// the host the game code means (the `user` pointer of the table)
private func me(_ user: UnsafeMutableRawPointer?) -> NativeHost {
    Unmanaged<NativeHost>.fromOpaque(user!).takeUnretainedValue()
}

/// What the browser gave the game on the web, the app gives it here: the table `rr_host`
/// (rrolf/Client/Native/Host.h). The game calls these on the main thread.
final class NativeHost {
    static let site = URL(string: Bundle.main.object(forInfoDictionaryKey: "GameURL") as? String ?? "https://game.parshwa.blog/")!
    static let apiHost = Bundle.main.object(forInfoDictionaryKey: "ApiHost") as? String ?? "api-game.parshwa.blog"

    unowned let view: GameView
    unowned let controller: UIViewController
    // the game code keeps the address of this table: it must stay where it is
    private let tablePointer = UnsafeMutablePointer<rr_host>.allocate(capacity: 1)
    private var table: rr_host {
        get { tablePointer.pointee }
        set { tablePointer.pointee = newValue }
    }
    private let socket = GameSocket()
    private var fields: [String: UITextField] = [:]
    private var fieldDelegates: [String: LimitDelegate] = [:]
    private let defaults = UserDefaults.standard
    lazy var auth = AuthFlow(controller: controller)

    /// which request for a server is the current one
    private var serverRequest = 0

    init(view: GameView, controller: UIViewController) {
        self.view = view
        self.controller = controller
        if let font = Bundle.main.path(forResource: "Ubuntu-Bold", ofType: "ttf") { rr_native_set_font(font) }
        tablePointer.initialize(to: rr_host())
        tablePointer.pointee.user = Unmanaged.passUnretained(self).toOpaque()
        fill()
    }

    /// starts the game code (it asks for the login by itself, see auth_start)
    func begin() {
        rr_native_init(tablePointer)
        socket.onEvent = { type, data, value in
            if type == 2 {
                data.withUnsafeBytes { raw in
                    rr_native_socket_event(type, raw.bindMemory(to: UInt8.self).baseAddress, UInt32(data.count))
                }
            } else {
                // opened, or closed (the value is the close code)
                rr_native_socket_event(type, nil, value)
            }
        }
    }

    private func fill() {
        // ---- the socket
        table.socket_open = { user, url in
            guard let url = url, let target = URL(string: String(cString: url)) else { return }
            me(user).openWhenServerIsUp(target)
        }
        table.socket_close = { user in
            me(user).serverRequest += 1
            me(user).socket.close()
        }
        table.socket_send = { user, data, length in
            guard let data = data else { return }
            me(user).socket.send(Data(bytes: data, count: Int(length)))
        }

        // ---- storage (UserDefaults, strings by key)
        table.storage_get = { user, key, out, max in
            guard let key = key, let out = out else { return 0 }
            guard let value = me(user).defaults.string(forKey: "rr." + String(cString: key)) else { return 0 }
            let bytes = Array(value.utf8.prefix(Int(max)))
            for (i, byte) in bytes.enumerated() { out[i] = CChar(bitPattern: byte) }
            return UInt32(bytes.count)
        }
        table.storage_set = { user, key, value in
            guard let key = key, let value = value else { return }
            me(user).defaults.set(String(cString: value), forKey: "rr." + String(cString: key))
        }

        // ---- text boxes
        table.text_create = { user, name, limit in
            guard let name = name else { return }
            me(user).createField(String(cString: name), limit: Int(limit))
        }
        table.text_mode = { user, name, mode in
            guard let name = name, let field = me(user).fields[String(cString: name)] else { return }
            field.isSecureTextEntry = mode == 1
            field.keyboardType = mode == 2 ? .numberPad : .default
        }
        table.text_show = { user, name in
            guard let name = name, let field = me(user).fields[String(cString: name)] else { return }
            if field.isHidden { field.isHidden = false }
        }
        table.text_hide = { user, name in
            guard let name = name, let field = me(user).fields[String(cString: name)] else { return }
            if !field.isHidden {
                field.isHidden = true
                if field.isFirstResponder { field.resignFirstResponder() }
            }
        }
        table.text_position = { user, name, x, y, w, h in
            let host = me(user)
            guard let name = name, let field = host.fields[String(cString: name)] else { return }
            let scale = host.view.window?.screen.scale ?? UIScreen.main.scale
            let frame = CGRect(x: CGFloat(x - w / 2) / scale, y: CGFloat(y - h / 2) / scale,
                               width: CGFloat(w) / scale, height: CGFloat(h) / scale)
            if field.frame != frame {
                field.frame = frame
                field.font = UIFont(name: "Ubuntu-Bold", size: frame.height * 0.7) ?? .boldSystemFont(ofSize: frame.height * 0.7)
            }
        }
        table.text_get = { user, name, out, max in
            guard let name = name, let out = out, max > 0,
                  let field = me(user).fields[String(cString: name)] else { return }
            let bytes = Array((field.text ?? "").utf8.prefix(Int(max) - 1))
            for (i, byte) in bytes.enumerated() { out[i] = CChar(bitPattern: byte) }
            out[bytes.count] = 0
        }
        table.text_set = { user, name, text in
            guard let name = name, let text = text, let field = me(user).fields[String(cString: name)] else { return }
            field.text = String(cString: text)
        }
        table.text_focus = { user, name in
            guard let name = name, let field = me(user).fields[String(cString: name)] else { return }
            field.becomeFirstResponder()
        }
        table.text_blur = { user, name in
            guard let name = name, let field = me(user).fields[String(cString: name)] else { return }
            field.resignFirstResponder()
        }
        table.text_has_focus = { user, name in
            guard let name = name, let field = me(user).fields[String(cString: name)] else { return 0 }
            return field.isFirstResponder ? 1 : 0
        }

        // ---- the phone
        table.copy = { _, text in
            if let text = text { UIPasteboard.general.string = String(cString: text) }
        }
        table.open_page = { user, url in
            guard let url = url else { return }
            me(user).openPage(String(cString: url))
        }
        table.safe_inset = { user, axis in
            let insets = me(user).view.safeAreaInsets
            return Float(axis == 0 ? max(insets.left, insets.right) : max(insets.top, insets.bottom))
        }

        // ---- the account
        table.auth_start = { user in me(user).auth.start() }
        table.auth_account = { user in me(user).auth.showAccount() }
        table.auth_logout = { user in me(user).auth.logout() }

        // ---- the changelog of the site
        table.changelog_request = { user in
            var request = URLRequest(url: NativeHost.site.appendingPathComponent("changelog.txt"))
            request.timeoutInterval = 15
            URLSession.shared.dataTask(with: request) { data, response, _ in
                DispatchQueue.main.async {
                    let ok = (response as? HTTPURLResponse)?.statusCode == 200 && data != nil
                    let bytes = [UInt8](data ?? Data())
                    bytes.withUnsafeBufferPointer { buffer in
                        buffer.baseAddress.map {
                            $0.withMemoryRebound(to: CChar.self, capacity: bytes.count) {
                                rr_native_changelog($0, UInt32(bytes.count), ok ? 1 : 0)
                            }
                        } ?? rr_native_changelog("", 0, 0)
                    }
                }
            }.resume()
        }
    }

    /// Game servers run on demand: the master is asked for the one in the address
    /// (<name>-game.parshwa.blog) and the socket opens when it is up. When too many
    /// are on, the game is told the connection closed, and it tries again later
    private func openWhenServerIsUp(_ target: URL, tries: Int = 0, request: Int? = nil) {
        if request == nil { serverRequest += 1 }
        let mine = request ?? serverRequest
        guard let host = target.host, let dash = host.range(of: "-game."),
              let ask = URL(string: "https://\(NativeHost.apiHost)/play?server=\(host[..<dash.lowerBound])")
        else { socket.open(target); return }
        URLSession.shared.dataTask(with: ask) { [weak self] data, _, _ in
            DispatchQueue.main.async {
                guard let self = self, self.serverRequest == mine else { return }
                let reply = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
                switch reply?["state"] as? String {
                case "starting" where tries < 60:
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        guard self.serverRequest == mine else { return }
                        self.openWhenServerIsUp(target, tries: tries + 1, request: mine)
                    }
                case "full":
                    rr_native_socket_event(1, nil, 1013)
                default:
                    self.socket.open(target)
                }
            }
        }.resume()
    }

    private func createField(_ name: String, limit: Int) {
        let field = UITextField()
        field.isHidden = true
        field.backgroundColor = .clear
        field.textColor = .black
        field.borderStyle = .none
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.returnKeyType = .done
        let delegate = LimitDelegate(limit: limit)
        field.delegate = delegate
        fieldDelegates[name] = delegate
        fields[name] = field
        view.addSubview(field)
    }

    /// a page of the site (a path) in the app, another site in Safari
    private func openPage(_ address: String) {
        let url = address.hasPrefix("/") ? URL(string: address, relativeTo: NativeHost.site)?.absoluteURL : URL(string: address)
        guard let target = url else { return }
        if target.host == NativeHost.site.host { auth.showPage(target) } else { UIApplication.shared.open(target) }
    }
}

/// a text box that takes at most `limit` characters; Return puts the keyboard away
final class LimitDelegate: NSObject, UITextFieldDelegate {
    let limit: Int
    init(limit: Int) { self.limit = limit }
    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
        let current = textField.text ?? ""
        guard let r = Range(range, in: current) else { return true }
        return current.replacingCharacters(in: r, with: string).utf8.count <= limit
    }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }
}

/// the websocket to a game server. Events go to the game code: 0 opened, 1 closed (the code), 2 data
final class GameSocket: NSObject, URLSessionWebSocketDelegate {
    var onEvent: ((UInt8, Data, UInt32) -> Void)?
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var generation = 0
    private var closedReported = false

    func open(_ url: URL) {
        close()
        generation += 1
        closedReported = false
        var request = URLRequest(url: url)
        // the servers expect the page's origin, like a browser sends
        request.setValue("https://game.parshwa.blog", forHTTPHeaderField: "Origin")
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        self.session = session
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 4 * 1024 * 1024
        self.task = task
        task.resume()
        receive(generation, task)
    }

    func close() {
        generation += 1
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
    }

    func send(_ data: Data) {
        task?.send(.data(data)) { _ in }
    }

    private func receive(_ generation: Int, _ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, generation == self.generation else { return }
                switch result {
                case .success(let message):
                    if case .data(let data) = message { self.onEvent?(2, data, UInt32(data.count)) }
                    self.receive(generation, task)
                case .failure:
                    self.reportClosed(1006)
                }
            }
        }
    }

    private func reportClosed(_ code: Int) {
        if closedReported { return }
        closedReported = true
        onEvent?(1, Data(), UInt32(code))
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        guard webSocketTask === task else { return }
        onEvent?(0, Data(), 0)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        guard webSocketTask === task else { return }
        reportClosed(closeCode.rawValue)
    }
}
