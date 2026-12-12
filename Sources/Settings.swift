import Foundation
import Security

/// UserDefaults keys, shared by @AppStorage in the settings view and by the view model.
enum SettingsKey {
    static let ollamaPort = "ollamaPort"
    static let lmStudioPort = "lmStudioPort"
    static let mlxPort = "mlxPort"
    static let mlxPath = "mlxPath"
    static let mlxExtraArguments = "mlxExtraArguments"
    static let hfCachePath = "hfCachePath"
    static let reserveGB = "reserveGB"
}

struct AppSettings {
    var ollamaPort: Int
    var lmStudioPort: Int
    var mlxPort: Int
    var mlxPath: String
    var mlxExtraArguments: String
    var hfCachePath: String
    var reserveGB: Int

    static var current: AppSettings {
        let defaults = UserDefaults.standard
        func int(_ key: String, _ fallback: Int) -> Int {
            let value = defaults.integer(forKey: key)
            return value > 0 ? value : fallback
        }
        func text(_ key: String, _ fallback: String) -> String {
            let value = defaults.string(forKey: key) ?? ""
            return value.trimmingCharacters(in: .whitespaces).isEmpty ? fallback : value
        }
        return AppSettings(
            ollamaPort: int(SettingsKey.ollamaPort, 11434),
            lmStudioPort: int(SettingsKey.lmStudioPort, 1234),
            mlxPort: int(SettingsKey.mlxPort, 8080),
            mlxPath: text(SettingsKey.mlxPath, MLXSupport.defaultExecutablePath),
            mlxExtraArguments: defaults.string(forKey: SettingsKey.mlxExtraArguments) ?? "",
            hfCachePath: text(SettingsKey.hfCachePath, MLXSupport.defaultCachePath),
            reserveGB: int(SettingsKey.reserveGB, 4)
        )
    }
}

/// LM Studio API token, kept in the login keychain and cached in memory so polling never touches the keychain.
enum LMStudioToken {
    private static let service = "Headroom"
    private static let account = "lmstudio-api-token"
    private static var cached: String?
    private static var loaded = false

    static var value: String {
        if !loaded {
            cached = read()
            loaded = true
        }
        return cached ?? ""
    }

    static func save(_ newValue: String) {
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        if !trimmed.isEmpty {
            var item = base
            item[kSecValueData as String] = Data(trimmed.utf8)
            SecItemAdd(item as CFDictionary, nil)
        }
        cached = trimmed
        loaded = true
    }

    private static func read() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
