import Foundation
import PerchKit

/// What the iPhone app and its share extension share for clips: the outbox in the App Group, the token in the
/// shared Keychain access group, and the Relay address the app last saved. Built into both targets.
enum PhoneClips {
    private static let relayKey = "clipRelayURL"
    private static let areaKey = "clipArea"

    /// The App Group's preferences: the app writes the Relay address here, so the extension can send a clip.
    private static var defaults: UserDefaults? { UserDefaults(suiteName: SharedStore.groupID) }

    static var outbox: ClipOutbox? {
        SharedStore.container.map { ClipOutbox(directory: $0.appendingPathComponent("Outbox", isDirectory: true)) }
    }

    /// The Relay's `perch-share` token, in the Keychain group the app and the extension share
    /// (`PerchKeychainAccessGroup` in each Info.plist, from `keychain-access-groups` in each entitlements file).
    static var token: ClipTokenStore {
        ClipTokenStore(
            keychain: SystemKeychain(),
            service: PerchConfiguration.main.keychainService,
            accessGroup: Bundle.main.object(forInfoDictionaryKey: "PerchKeychainAccessGroup") as? String
        )
    }

    /// The Relay address from the app's Agents settings, as the app last saved it. Nil when it isn't one Perch sends to.
    static var relayURL: URL? {
        guard let text = defaults?.string(forKey: relayKey) else { return nil }
        return usable(text)
    }

    /// The app calls this whenever the Relay address is saved.
    static func setRelayAddress(_ text: String) {
        defaults?.set(text.trimmingCharacters(in: .whitespacesAndNewlines), forKey: relayKey)
    }

    /// The same rule as the Relay connection in Settings: https, or a Relay on this device.
    static func usable(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https" || url.host == "localhost" else { return nil }
        return url
    }

    /// The area last chosen in the share sheet.
    static var area: ClipEnvelope.Area {
        get { defaults?.string(forKey: areaKey).flatMap(ClipEnvelope.Area.init(rawValue:)) ?? .personal }
        set { defaults?.set(newValue.rawValue, forKey: areaKey) }
    }

    /// Ready to send, when there is both an address and a token.
    static func uploader() -> ClipUploader? {
        guard let url = relayURL, let token = token.load() else { return nil }
        return ClipUploader(baseURL: url, token: token)
    }

    /// A failed clip, in a sentence for Settings.
    static func describe(_ failure: ClipOutbox.Failure) -> String {
        "The Relay refused it (HTTP \(failure.status)): \(failure.reason)"
    }

    /// What went wrong, in a sentence for Settings.
    static func describe(_ failure: ClipUploader.Failure) -> String {
        switch failure {
        case .refused: return "The Relay refused the clip token: it is wrong, or lacks the clip scope. Paste it again and save it."
        case let .rejected(status, reason): return "The Relay refused a clip (HTTP \(status)): \(reason)"
        case let .status(code): return "The Relay answered with an error (HTTP \(code)). The clips are kept and tried again."
        case .network: return "Can't reach the Relay. The clips are kept and sent once it answers."
        case .unreadable: return "A waiting clip couldn't be read."
        }
    }
}
