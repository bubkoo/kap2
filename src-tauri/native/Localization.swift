import Foundation

protocol Kap2DisplayError: LocalizedError {
    var localizationKey: String { get }
}

extension Kap2DisplayError {
    var errorDescription: String? { L10n.englishText(localizationKey) }
}

enum L10n {
    private static let english = "en"
    private static let system = "system"
    private static let preferenceKey = "languagePreference"
    private static let bundles: [String: Bundle] = {
        let main = Bundle.main
        let directories = [main.resourceURL, main.executableURL?.deletingLastPathComponent()].compactMap { $0 }
        for directory in directories {
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            let localizations = files.compactMap { url -> (String, Bundle)? in
                guard url.pathExtension == "lproj", let bundle = Bundle(url: url) else { return nil }
                return (url.deletingPathExtension().lastPathComponent, bundle)
            }
            if !localizations.isEmpty { return Dictionary(uniqueKeysWithValues: localizations) }
        }
        return [:]
    }()

    private static let systemLanguage = Bundle.main.preferredLocalizations.first { bundles[$0] != nil }
        ?? Bundle.preferredLocalizations(from: bundles.keys.sorted()).first
        ?? english
    static let language = nextLanguage

    static var languagePreference: String {
        guard let value = UserDefaults.standard.string(forKey: preferenceKey), bundles[value] != nil else {
            return system
        }
        return value
    }

    static var languageRequiresRestart: Bool { nextLanguage != language }

    private static var nextLanguage: String {
        let preferred = languagePreference
        return preferred == system ? systemLanguage : preferred
    }

    static func setLanguagePreference(_ preference: String) -> Bool {
        guard preference == system || bundles[preference] != nil else { return false }
        _ = language // Keep the active language fixed until the next launch.
        if preference == system {
            UserDefaults.standard.removeObject(forKey: preferenceKey)
        } else {
            UserDefaults.standard.set(preference, forKey: preferenceKey)
        }
        return true
    }

    static func text(_ key: String, _ arguments: [String: String] = [:]) -> String {
        render(key, language: language, arguments)
    }

    static func englishText(_ key: String, _ arguments: [String: String] = [:]) -> String {
        render(key, language: english, arguments)
    }

    static func describe(_ error: any Error) -> String {
        guard let error = error as? any Kap2DisplayError else { return error.localizedDescription }
        return text(error.localizationKey)
    }

    static let pluginHostMessages: [String: String] = {
        let prefix = "plugins.host."
        guard let file = bundles[english]?.url(forResource: "Localizable", withExtension: "strings"),
              let data = try? Data(contentsOf: file),
              let defaults = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: String]
        else { return [:] }
        return Dictionary(uniqueKeysWithValues: defaults.keys.filter { $0.hasPrefix(prefix) }.map { key in
            (String(key.dropFirst(prefix.count)), text(key))
        })
    }()

    private static func render(_ key: String, language: String, _ arguments: [String: String]) -> String {
        let fallback = bundles[english]?.localizedString(forKey: key, value: key, table: nil) ?? key
        let template = bundles[language]?.localizedString(forKey: key, value: fallback, table: nil) ?? fallback
        guard !arguments.isEmpty else { return template }
        return template.replacing(/\{([A-Za-z][A-Za-z0-9_]*)\}/) { match in
            arguments[String(match.1)] ?? String(match.0)
        }
    }

    struct Message: Codable, Sendable {
        let key: String
        let arguments: [String: String]
        private let detailKey: String?

        init(_ key: String, _ arguments: [String: String] = [:], error: (any Error)? = nil) {
            self.key = key
            var values = arguments
            if let error { values["detail"] = error.localizedDescription }
            self.arguments = values
            detailKey = (error as? any Kap2DisplayError)?.localizationKey
        }

        var english: String { L10n.englishText(key, arguments) }

        var localized: String {
            var values = arguments
            if let detailKey { values["detail"] = L10n.text(detailKey) }
            return L10n.text(key, values)
        }
    }
}
