import Foundation

enum AppSettings {
    // Networking is intentionally conservative by default so the app doesn't
    // monopolize the machine during large-library operations.
    static let maxConnectionsKey = "network.maxConnectionsPerHost"
    static let tagMinWeightKey = "tags.minWeight"
    static let tagTTLHoursKey = "tags.ttlHours"
    static let defaultTagMinWeight = 2
    static let defaultTagTTLHours = 24

    static func maxConnectionsPerHost(defaultValue: Int = 8) -> Int {
        let v = UserDefaults.standard.integer(forKey: maxConnectionsKey)
        // `integer(forKey:)` returns 0 if unset.
        let clamped = max(1, min(32, v == 0 ? defaultValue : v))
        return clamped
    }

    static func tagMinWeight(defaults: UserDefaults = .standard) -> Int {
        guard defaults.object(forKey: tagMinWeightKey) != nil else {
            return defaultTagMinWeight
        }
        return max(0, defaults.integer(forKey: tagMinWeightKey))
    }

    static func tagTTLHours(defaults: UserDefaults = .standard) -> Int {
        guard defaults.object(forKey: tagTTLHoursKey) != nil else {
            return defaultTagTTLHours
        }
        let stored = defaults.integer(forKey: tagTTLHoursKey)
        return stored > 0 ? stored : defaultTagTTLHours
    }

    static func tagSuggestionSettings(defaults: UserDefaults = .standard) -> TagSuggestionStore.Settings {
        TagSuggestionStore.Settings(
            minWeight: tagMinWeight(defaults: defaults),
            ttlSeconds: tagTTLHours(defaults: defaults) * 60 * 60
        )
    }
}
