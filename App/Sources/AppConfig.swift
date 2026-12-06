import Foundation

/// OAuth client ids come from Config/Local.xcconfig through Info.plist. They are public client ids, not secrets.
enum AppConfig {
    static var googleClientId: String? { value("GoogleClientID") }
    static var microsoftClientId: String? { value("MicrosoftClientID") }
    static var microsoftTenant: String { value("MicrosoftTenant") ?? "common" }
    static var bundleId: String { Bundle.main.bundleIdentifier ?? "MailClient" }

    private static func value(_ key: String) -> String? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !raw.isEmpty, !raw.hasPrefix("$(") else { return nil }
        return raw
    }
}
