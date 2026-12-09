import Foundation

struct NalxFirebasePlistConfig: Codable {
    let apiKey: String
    let authDomain: String
    let projectId: String
    let storageBucket: String
    let messagingSenderId: String
    let appId: String
    let clientId: String
    let reversedClientId: String

    static func loadFromBundle() -> NalxFirebasePlistConfig {
        if let path = Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist"),
           let dict = NSDictionary(contentsOfFile: path) as? [String: Any] {
            let apiKey = (dict["API_KEY"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let projectId = (dict["PROJECT_ID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "olxfree-beb5e"
            let storageBucket = (dict["STORAGE_BUCKET"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "\(projectId).firebasestorage.app"
            let senderId = (dict["GCM_SENDER_ID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "1073265779161"
            let appId = (dict["GOOGLE_APP_ID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "1:1073265779161:ios:e116fb568c2464c51779c8"
            let clientId = (dict["CLIENT_ID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let reversedClientId = (dict["REVERSED_CLIENT_ID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            if !apiKey.isEmpty {
                return NalxFirebasePlistConfig(
                    apiKey: apiKey,
                    authDomain: "auth.olxfree.com",
                    projectId: projectId,
                    storageBucket: storageBucket,
                    messagingSenderId: senderId,
                    appId: appId,
                    clientId: clientId,
                    reversedClientId: reversedClientId
                )
            }
        }

        // Safe fallback using NALX Firebase project public metadata if plist is not bundled yet
        return NalxFirebasePlistConfig(
            apiKey: "AIzaSyBLEM0k2H334ZpHDqhDsI1SZPGEjzdLsRs",
            authDomain: "auth.olxfree.com",
            projectId: "olxfree-beb5e",
            storageBucket: "olxfree-beb5e.firebasestorage.app",
            messagingSenderId: "1073265779161",
            appId: "1:1073265779161:ios:e116fb568c2464c51779c8",
            clientId: "",
            reversedClientId: ""
        )
    }

    func toJSONString() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self),
              let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
    }
}
