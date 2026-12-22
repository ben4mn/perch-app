import Foundation

/// The iPhone's clip token: the Relay's `perch-share` agent, which may only add clips. It is kept in a Keychain
/// access group the app and its share extension share, so a share can be sent the moment it is made. Typed
/// in Settings, never written to a file or a log.
///
/// The Mac keeps its token with its other secrets (`KeychainSecrets`, key `clipTokenKey`) instead.
public struct ClipTokenStore: Sendable {
    public static let account = "perch-share"

    public let keychain: KeychainItems
    /// Where the token is kept: the shared access group when the build has one.
    public let item: KeychainItem

    /// `accessGroup` is the full group name, with the team prefix (`TEAMID.<group>`), or nil for the app's own.
    public init(keychain: KeychainItems, service: String, accessGroup: String?) {
        self.keychain = keychain
        let group = accessGroup.flatMap { $0.isEmpty || $0.hasPrefix("$(") ? nil : $0 }
        item = KeychainItem(service: service + ".clips", account: Self.account, accessGroup: group)
    }

    /// The same item outside the shared group, where a build without the group's entitlement keeps it.
    private var ungrouped: KeychainItem? {
        item.accessGroup == nil ? nil : KeychainItem(service: item.service, account: item.account)
    }

    public func load() -> String? {
        for candidate in [item] + [ungrouped].compactMap({ $0 }) {
            if case let .found(data) = keychain.read(candidate) {
                let token = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if !token.isEmpty { return token }
            }
        }
        return nil
    }

    /// Saves the token, trimmed. False when it is empty or the Keychain wouldn't keep it.
    @discardableResult
    public func save(_ token: String) -> Bool {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return false }
        let data = Data(token.utf8)
        if write(data, to: item) { return true }
        // The build has no entitlement for the shared group (a build without a team): keep it in the app's own.
        guard let ungrouped else { return false }
        return write(data, to: ungrouped)
    }

    public func delete() {
        _ = keychain.delete(item)
        if let ungrouped { _ = keychain.delete(ungrouped) }
    }

    private func write(_ data: Data, to target: KeychainItem) -> Bool {
        switch keychain.update(target, data: data) {
        case .done: return true
        case .notFound: return keychain.add(target, data: data, label: "Perch clips") == .done
        case .duplicate, .refused: return false
        }
    }
}
