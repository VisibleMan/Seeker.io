import AuthenticationServices
import UIKit

/// Sign in with Apple, the app's own sheet (Face ID / the Apple Account on the phone), no browser.
///
/// The sheet gives an authorization code made for this app (its bundle id). The master
/// (POST /oauth/apple/native) trades it with Apple, finds or starts the account exactly like the
/// website's Apple button does, and answers with the one time code the game page turns into a
/// login (#oauth_code=...). When the sheet cannot be shown (an unsigned build, a phone without an
/// Apple Account) `onFallback` is called and the app uses the browser sheet instead.
final class AppleSignIn: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private let apiHost: String
    private let onCode: (String) -> Void
    private let onFallback: () -> Void
    private var controller: ASAuthorizationController?

    init(apiHost: String, onCode: @escaping (String) -> Void, onFallback: @escaping () -> Void) {
        self.apiHost = apiHost
        self.onCode = onCode
        self.onFallback = onFallback
    }

    func start() {
        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.requestedScopes = [.fullName, .email]
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        self.controller = controller
        controller.performRequests()
    }

    func authorizationController(controller: ASAuthorizationController,
                                 didCompleteWithAuthorization authorization: ASAuthorization) {
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let data = credential.authorizationCode,
              let code = String(data: data, encoding: .utf8) else {
            onFallback()
            return
        }
        var request = URLRequest(url: URL(string: "https://\(apiHost)/oauth/apple/native")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["code": code])
        request.timeoutInterval = 20
        URLSession.shared.dataTask(with: request) { [weak self] data, response, _ in
            guard let self = self else { return }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200, let data = data,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let oauthCode = json["oauth_code"] as? String {
                DispatchQueue.main.async { self.onCode(oauthCode) }
            } else {
                DispatchQueue.main.async { self.onFallback() }
            }
        }.resume()
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        // the person closed the sheet: that is an answer, nothing more to do
        if (error as? ASAuthorizationError)?.code == .canceled { return }
        onFallback()
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.windows.first { $0.isKeyWindow } }
            .first ?? ASPresentationAnchor()
    }
}
