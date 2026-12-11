import Foundation
import Combine

/// User-facing configuration, persisted to UserDefaults and observable
/// so the menu bar and preferences window stay in sync.
final class Settings: ObservableObject {
    static let shared = Settings()

    private let defaults = UserDefaults.standard

    private enum Key {
        static let isEnabled = "isEnabled"
        static let closeEffect = "closeEffect"
        static let openEffect = "openEffect"
        static let adjustEffect = "adjustEffect"
        static let focusEffect = "focusEffect"
        static let effectParameters = "effectParameters"
        static let excludedBundleIDs = "excludedBundleIDs"
    }

    @Published var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Key.isEnabled) }
    }

    @Published var closeEffect: CloseEffect {
        didSet { defaults.set(closeEffect.rawValue, forKey: Key.closeEffect) }
    }

    @Published var openEffect: OpenEffect {
        didSet { defaults.set(openEffect.rawValue, forKey: Key.openEffect) }
    }

    @Published var adjustEffect: AdjustEffect {
        didSet { defaults.set(adjustEffect.rawValue, forKey: Key.adjustEffect) }
    }

    @Published var focusEffect: FocusEffect {
        didSet { defaults.set(focusEffect.rawValue, forKey: Key.focusEffect) }
    }

    /// Each effect's adjustments, keyed by `TunableEffect.settingsKey`,
    /// then parameter key. Anything missing falls back to its default.
    @Published private var effectParameters: [String: [String: [Double]]] {
        didSet { defaults.set(effectParameters, forKey: Key.effectParameters) }
    }

    @Published var excludedBundleIDs: Set<String> {
        didSet { defaults.set(Array(excludedBundleIDs), forKey: Key.excludedBundleIDs) }
    }

    private init() {
        Self.migrateFromOldNames(into: UserDefaults.standard)
        self.isEnabled = defaults.object(forKey: Key.isEnabled) as? Bool ?? true
        self.closeEffect = CloseEffect(rawValue: defaults.string(forKey: Key.closeEffect) ?? "") ?? .burn
        // The hand-made "energize" open effect became Burn-My-Windows' Energize A.
        let storedOpen = defaults.string(forKey: Key.openEffect).map { $0 == "energize" ? "energizeA" : $0 }
        self.openEffect = OpenEffect(rawValue: storedOpen ?? "") ?? .energizeA
        self.adjustEffect = AdjustEffect(rawValue: defaults.string(forKey: Key.adjustEffect) ?? "") ?? .wobbly
        self.focusEffect = FocusEffect(rawValue: defaults.string(forKey: Key.focusEffect) ?? "") ?? .none
        self.effectParameters = defaults.dictionary(forKey: Key.effectParameters) as? [String: [String: [Double]]] ?? [:]
        self.excludedBundleIDs = Set(defaults.stringArray(forKey: Key.excludedBundleIDs) ?? [])
    }

    /// The app was called Compiz Rejuvenated (com.craftanything.compiz-rejuvenated)
    /// and before that Combust (com.craftanything.combust). On the first launch
    /// under this ID, carry the most recent of their settings over.
    private static func migrateFromOldNames(into defaults: UserDefaults) {
        let migratedKey = "migratedFromOldNames"
        guard !defaults.bool(forKey: migratedKey) else { return }
        if defaults.object(forKey: Key.closeEffect) == nil,
           let old = ["com.craftanything.compiz-rejuvenated", "com.craftanything.combust"].lazy
               .compactMap({ defaults.persistentDomain(forName: $0) }).first {
            for (key, value) in old { defaults.set(value, forKey: key) }
        }
        defaults.set(true, forKey: migratedKey)
    }

    func values(for effect: TunableEffect) -> EffectValues {
        EffectValues(parameters: effect.parameters, stored: effectParameters[effect.settingsKey] ?? [:])
    }

    func setValue(_ value: [Double], for key: String, of effect: TunableEffect) {
        effectParameters[effect.settingsKey, default: [:]][key] = value
    }

    func resetValues(of effect: TunableEffect) {
        effectParameters[effect.settingsKey] = nil
    }

    func isExcluded(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return excludedBundleIDs.contains(bundleID)
    }
}
