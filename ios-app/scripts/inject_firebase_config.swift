#!/usr/bin/env swift
import Foundation

// Pure Swift build helper (ZERO Ruby!) that reads NALX/GoogleService-Info.plist
// and ensures REVERSED_CLIENT_ID is registered in NALX/Info.plist CFBundleURLTypes.

let args = CommandLine.arguments
let rootDir = args.count > 1 ? args[1] : FileManager.default.currentDirectoryPath
let googlePlistPath = (rootDir as NSString).appendingPathComponent("NALX/GoogleService-Info.plist")
let infoPlistPath = (rootDir as NSString).appendingPathComponent("NALX/Info.plist")

guard FileManager.default.fileExists(atPath: googlePlistPath) else {
    print("WARN: GoogleService-Info.plist not found at \(googlePlistPath); skipping URL scheme patch.")
    exit(0)
}

guard let googleDict = NSDictionary(contentsOfFile: googlePlistPath) as? [String: Any] else {
    fputs("ERROR: Failed to parse \(googlePlistPath)\n", stderr)
    exit(1)
}

let bundleId = (googleDict["BUNDLE_ID"] as? String) ?? ""
if bundleId != "app.nalx.ios" {
    fputs("ERROR: GoogleService-Info.plist BUNDLE_ID mismatch: expected app.nalx.ios, got '\(bundleId)'\n", stderr)
    exit(1)
}

let reversedClientId = ((googleDict["REVERSED_CLIENT_ID"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
print("OK: Verified GoogleService-Info.plist for bundle \(bundleId) (GOOGLE_APP_ID=\(googleDict["GOOGLE_APP_ID"] ?? "unknown"))")

if !reversedClientId.isEmpty {
    guard let infoDict = NSMutableDictionary(contentsOfFile: infoPlistPath) else {
        fputs("ERROR: Could not read \(infoPlistPath)\n", stderr)
        exit(1)
    }
    var urlTypes = (infoDict["CFBundleURLTypes"] as? [[String: Any]]) ?? []
    let alreadyPresent = urlTypes.contains { item in
        let schemes = (item["CFBundleURLSchemes"] as? [String]) ?? []
        return schemes.contains(reversedClientId)
    }
    if !alreadyPresent {
        urlTypes.append([
            "CFBundleTypeRole": "Editor",
            "CFBundleURLName": "google-oauth-pkce",
            "CFBundleURLSchemes": [reversedClientId],
        ])
        infoDict["CFBundleURLTypes"] = urlTypes
        if !infoDict.write(toFile: infoPlistPath, atomically: true) {
            fputs("ERROR: Failed writing updated Info.plist\n", stderr)
            exit(1)
        }
        print("OK: Registered REVERSED_CLIENT_ID URL scheme in Info.plist")
    } else {
        print("OK: REVERSED_CLIENT_ID already registered in Info.plist")
    }
}
