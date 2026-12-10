import AuthenticationServices
import CryptoKit
import Foundation
import Security
import UIKit

enum NativeAuthError: LocalizedError {
    case cancelled
    case missingClientId
    case missingToken
    case invalidCallback
    case tokenExchangeFailed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled:
            return "User cancelled sign-in."
        case .missingClientId:
            return "Google iOS CLIENT_ID is missing from GoogleService-Info.plist."
        case .missingToken:
            return "Authentication identity token was not returned."
        case .invalidCallback:
            return "OAuth callback parameters were invalid or mismatched."
        case .tokenExchangeFailed(let detail):
            return "Google OAuth token exchange failed: \(detail)"
        }
    }
}

struct AppleSignInPayload: Codable {
    let identityToken: String
    let rawNonce: String
    let authorizationCode: String
    let givenName: String
    let familyName: String
    let email: String
    let userIdentifier: String
}

struct GoogleSignInPayload: Codable {
    let idToken: String
    let accessToken: String
    let clientId: String
}

final class NativeAuthManager: NSObject,
    ASAuthorizationControllerDelegate,
    ASAuthorizationControllerPresentationContextProviding,
    ASWebAuthenticationPresentationContextProviding
{
    private weak var presentationAnchorWindow: UIWindow?

    // Strong references held for the full duration of Face ID / ASWebAuthenticationSession
    private var authController: ASAuthorizationController?
    private var webAuthSession: ASWebAuthenticationSession?

    private var currentAppleRawNonce: String?
    private var appleCompletion: ((Result<AppleSignInPayload, Error>) -> Void)?

    private static let appleGivenNamePrefix = "nalx_apple_given_name_"
    private static let appleFamilyNamePrefix = "nalx_apple_family_name_"

    init(window: UIWindow?) {
        self.presentationAnchorWindow = window
        super.init()
    }

    func updateWindow(_ window: UIWindow?) {
        self.presentationAnchorWindow = window
    }

    // MARK: - Cryptographic Helpers (Nonce & PKCE S256)

    static func randomURLSafeString(byteCount: Int = 32) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            for idx in bytes.indices {
                bytes[idx] = UInt8.random(in: 0...255)
            }
        }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func sha256Hex(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func pkceS256Challenge(verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: - Sign in with Apple (ASAuthorizationAppleIDProvider)

    func signInWithApple(completion: @escaping (Result<AppleSignInPayload, Error>) -> Void) {
        DispatchQueue.main.async {
            let rawNonce = Self.randomURLSafeString(byteCount: 32)
            let hashedNonce = Self.sha256Hex(rawNonce)

            let provider = ASAuthorizationAppleIDProvider()
            let request = provider.createRequest()
            request.requestedScopes = [.fullName, .email]
            request.nonce = hashedNonce

            self.currentAppleRawNonce = rawNonce
            self.appleCompletion = completion

            let controller = ASAuthorizationController(authorizationRequests: [request])
            controller.delegate = self
            controller.presentationContextProvider = self
            // Hold strong reference throughout Face ID / Touch ID authorization flow
            self.authController = controller
            controller.performRequests()
        }
    }

    func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithAuthorization authorization: ASAuthorization
    ) {
        defer {
            self.authController = nil
            self.currentAppleRawNonce = nil
            self.appleCompletion = nil
        }

        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let tokenData = credential.identityToken,
              let identityToken = String(data: tokenData, encoding: .utf8),
              let rawNonce = self.currentAppleRawNonce else {
            appleCompletion?(.failure(NativeAuthError.missingToken))
            return
        }

        let userId = credential.user
        let authCode = credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let defaults = UserDefaults.standard

        // Apple only sends givenName/familyName on first authorization; persist in UserDefaults immediately
        let givenKey = Self.appleGivenNamePrefix + userId
        let familyKey = Self.appleFamilyNamePrefix + userId

        let freshGiven = credential.fullName?.givenName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let freshFamily = credential.fullName?.familyName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if !freshGiven.isEmpty { defaults.set(freshGiven, forKey: givenKey) }
        if !freshFamily.isEmpty { defaults.set(freshFamily, forKey: familyKey) }

        let resolvedGiven = !freshGiven.isEmpty ? freshGiven : (defaults.string(forKey: givenKey) ?? "")
        let resolvedFamily = !freshFamily.isEmpty ? freshFamily : (defaults.string(forKey: familyKey) ?? "")
        let resolvedEmail = credential.email ?? ""

        let payload = AppleSignInPayload(
            identityToken: identityToken,
            rawNonce: rawNonce,
            authorizationCode: authCode,
            givenName: resolvedGiven,
            familyName: resolvedFamily,
            email: resolvedEmail,
            userIdentifier: userId
        )
        appleCompletion?(.success(payload))
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        defer {
            self.authController = nil
            self.currentAppleRawNonce = nil
            self.appleCompletion = nil
        }
        let nsErr = error as NSError
        if nsErr.domain == ASAuthorizationError.errorDomain && nsErr.code == ASAuthorizationError.canceled.rawValue {
            appleCompletion?(.failure(NativeAuthError.cancelled))
        } else {
            appleCompletion?(.failure(error))
        }
    }

    // MARK: - Google Sign-In via ASWebAuthenticationSession + PKCE S256

    func signInWithGoogle(
        config: NalxFirebasePlistConfig,
        completion: @escaping (Result<GoogleSignInPayload, Error>) -> Void
    ) {
        let clientId = config.clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let reversedClientId = config.reversedClientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientId.isEmpty, !reversedClientId.isEmpty else {
            completion(.failure(NativeAuthError.missingClientId))
            return
        }

        let codeVerifier = Self.randomURLSafeString(byteCount: 48)
        let codeChallenge = Self.pkceS256Challenge(verifier: codeVerifier)
        let state = Self.randomURLSafeString(byteCount: 24)
        let nonce = Self.randomURLSafeString(byteCount: 24)
        let redirectUri = "\(reversedClientId):/oauth2redirect"

        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectUri),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "openid email profile"),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: nonce),
            URLQueryItem(name: "prompt", value: "select_account"),
        ]

        guard let authURL = components.url else {
            completion(.failure(NativeAuthError.invalidCallback))
            return
        }

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let session = ASWebAuthenticationSession(
                url: authURL,
                callbackURLScheme: reversedClientId
            ) { [weak self] callbackURL, error in
                self?.webAuthSession = nil
                if let error = error as NSError? {
                    if error.domain == ASWebAuthenticationSessionErrorDomain &&
                        error.code == ASWebAuthenticationSessionError.canceledLogin.rawValue {
                        completion(.failure(NativeAuthError.cancelled))
                    } else {
                        completion(.failure(error))
                    }
                    return
                }
                guard let callbackURL = callbackURL,
                      let items = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems else {
                    completion(.failure(NativeAuthError.invalidCallback))
                    return
                }
                if let oauthError = items.first(where: { $0.name == "error" })?.value {
                    completion(.failure(oauthError == "access_denied" ? NativeAuthError.cancelled : NativeAuthError.tokenExchangeFailed(oauthError)))
                    return
                }
                let returnedState = items.first(where: { $0.name == "state" })?.value ?? ""
                let code = items.first(where: { $0.name == "code" })?.value ?? ""
                guard !code.isEmpty, returnedState == state else {
                    completion(.failure(NativeAuthError.invalidCallback))
                    return
                }

                Self.exchangeGooglePkceCode(
                    code: code,
                    codeVerifier: codeVerifier,
                    redirectUri: redirectUri,
                    clientId: clientId,
                    completion: completion
                )
            }

            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.webAuthSession = session
            session.start()
        }
    }

    private static func exchangeGooglePkceCode(
        code: String,
        codeVerifier: String,
        redirectUri: String,
        clientId: String,
        completion: @escaping (Result<GoogleSignInPayload, Error>) -> Void
    ) {
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        var bodyItems = URLComponents()
        bodyItems.queryItems = [
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "code_verifier", value: codeVerifier),
            URLQueryItem(name: "redirect_uri", value: redirectUri),
            URLQueryItem(name: "client_id", value: clientId),
        ]
        req.httpBody = bodyItems.percentEncodedQuery?.data(using: .utf8)

        URLSession.shared.dataTask(with: req) { data, response, err in
            if let err = err {
                DispatchQueue.main.async { completion(.failure(err)) }
                return
            }
            guard let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                DispatchQueue.main.async {
                    completion(.failure(NativeAuthError.tokenExchangeFailed("Invalid token JSON response")))
                }
                return
            }
            if let idToken = json["id_token"] as? String, !idToken.isEmpty {
                let accessToken = (json["access_token"] as? String) ?? ""
                DispatchQueue.main.async {
                    completion(.success(GoogleSignInPayload(idToken: idToken, accessToken: accessToken, clientId: clientId)))
                }
            } else {
                let reason = (json["error_description"] as? String) ?? (json["error"] as? String) ?? "Missing id_token"
                DispatchQueue.main.async {
                    completion(.failure(NativeAuthError.tokenExchangeFailed(reason)))
                }
            }
        }.resume()
    }

    // MARK: - Presentation Anchors

    private func resolveAnchor() -> ASPresentationAnchor {
        if let w = presentationAnchorWindow {
            return w
        }
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        return scene?.windows.first { $0.isKeyWindow } ?? UIWindow()
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        resolveAnchor()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        resolveAnchor()
    }
}
