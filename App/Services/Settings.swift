import FitnessCore
import Foundation
import Security

/// Names of plain preferences. Secrets go in the Keychain.
enum Pref {
    static let calories = "goalCalories", protein = "goalProtein", carbs = "goalCarbs", fat = "goalFat"
    static let bodyFat = "bodyFatPercent", weight = "fallbackWeight", about = "aboutMe"
    static let maintenanceNotify = "maintenanceNotify", maintenanceSeen = "maintenanceSeen"
    static let shareStrava = "shareStravaWithClaude"
    /// Starting values. A personal.json in Resources, kept out of git, replaces the generic ones.
    private struct Defaults: Decodable {
        var calories = 2000.0, protein = 120.0, carbs = 230.0, fat = 65.0, bodyFat = 22.0, weight = 160.0, about = ""
    }
    static func registerDefaults() {
        let own = Bundle.main.url(forResource: "personal", withExtension: "json").flatMap { try? JSONDecoder().decode(Defaults.self, from: Data(contentsOf: $0)) }
        let d = own ?? Defaults()
        UserDefaults.standard.register(defaults: [calories: d.calories, protein: d.protein, carbs: d.carbs, fat: d.fat, shareStrava: true,
                                                  bodyFat: d.bodyFat, weight: d.weight, about: d.about])
    }
    static var goals: Macros {
        get {
            let d = UserDefaults.standard
            return Macros(calories: d.double(forKey: calories), protein: d.double(forKey: protein), carbs: d.double(forKey: carbs), fat: d.double(forKey: fat))
        }
        set {
            let d = UserDefaults.standard
            d.set(newValue.calories, forKey: calories); d.set(newValue.protein, forKey: protein); d.set(newValue.carbs, forKey: carbs); d.set(newValue.fat, forKey: fat)
        }
    }
}

enum Secret: String {
    case claudeKey, stravaClientID, stravaClientSecret, stravaToken

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "fitlog", kSecAttrAccount as String: rawValue]
    }
    var value: String? {
        get {
            var q = query
            q[kSecReturnData as String] = true
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        }
        nonmutating set {
            SecItemDelete(query as CFDictionary)
            guard let newValue, !newValue.isEmpty else { return }
            var q = query
            q[kSecValueData as String] = Data(newValue.utf8)
            q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            SecItemAdd(q as CFDictionary, nil)
        }
    }
}

struct AppError: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
