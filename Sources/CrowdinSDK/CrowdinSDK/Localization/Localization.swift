//
//  Localization.swift
//  CrowdinSDK
//
//  Created by Serhii Londar on 1/25/19.
//

import Foundation

/// Helper class for working with localization providers and extractors. Store all needed information such as: mode, current localization value, ect.
class Localization {
    // swiftlint:disable identifier_name
    var _provider: Atomic<LocalizationProviderProtocol>
    /// Current localization provider.
    var provider: LocalizationProviderProtocol {
        get {
            return _provider.value
        }
        set {
            _provider.mutate({ $0 = newValue })
        }
    }

    /// Localization extractor.
    var extractor: LocalLocalizationExtractor

    /// Keys whose ignored translation is logged.
    private let ignoredTranslationKeys = Atomic(Set<String>())

    // swiftlint:disable implicitly_unwrapped_optional
    /// Instance of shared @Localization class instance.
    static var current: Localization! = nil

    /// Property for detecting and storing curent localization value depending on current SDK mode.
    static var currentLocalization: String? {
		set {
            setCurrentLocalization(newValue)
		}
		get {
            return customLocalization
		}
	}

    static func setCurrentLocalization(_ localization: String?) {
        setCurrentLocalization(localization, completion: { _ in })
    }

    static func setCurrentLocalization(_ localization: String?, completion: @escaping ((Error?) -> Void)) {
        self.customLocalization = localization
        let targetLocalization = localization ?? autoDetectedLocalization
        Localization.current?.extractor.localization = targetLocalization
        guard let provider = Localization.current?.provider else {
            completion(nil)
            return
        }
        provider.setLocalization(targetLocalization, completion: completion)
    }

    /// Auto detects localization.
    /// For detection uses localizations from the bundle and from the current provider.
    /// Return "en" if SDK isn't initialized or there are no languages ether on crowdin and bundle.
    private static var autoDetectedLocalization: String {
        if let avalaibleLocalizations = Localization.current?.avalaibleLocalizations {
            return Bundle.main.preferredLanguage(with: avalaibleLocalizations)
        }
        return defaultLocalization
    }

    /// Property for storing specific localization value in UserDefaults. This value used for custom in SDK localization.
    private static var customLocalization: String? {
        set {
            UserDefaults.standard.customLocalization = newValue
        }
        get {
            return UserDefaults.standard.customLocalization
        }
    }

    /// Initialize object with specific localization provider.
    ///
    /// - Parameter provider: Localization provider implementation.
	init(provider: LocalizationProviderProtocol) {
        self.extractor = LocalLocalizationExtractor(localization: provider.localization)
        self._provider = Atomic(provider)
	}

	/// A list of all avalaible localization in SDK downloaded from current provider.
	var inProvider: [String] { provider.localizations }

    /// A list of all the localizations contained in the bundle.
    var inBundle: [String] { Bundle.main.inBundleLocalizations }

    var avalaibleLocalizations: [String] { Array(Set<String>(inProvider + inBundle)) }

    /// Find localization key for a given text.
    ///
    /// - Parameter text: Text to find key for.
    /// - Returns: Localization key for given text. If there are no such text in localization strings then method will return nil.
    func keyForString(_ text: String) -> String? {
        var key = provider.key(for: text)
        if key == nil {
            // TODO: Add proper method to extractor for getting keys.
            key = extractor.localizationDict.first(where: { $1 == text })?.key
        }
        return key
    }

    /// Find localization string for geiven key.
    ///
    /// - Parameter key: Key to find localization string for.
    /// - Returns: Localization key string value. If string woun't find method will return key value.
    func localizedString(for key: String) -> String? {
        return localizedTranslation(for: key)?.value
    }

    /// `localizedString(for:)` with the arguments it reads.
    func localizedTranslation(for key: String) -> LocalizedTranslation? {
        let bundled = Bundle.main.cw_bundledString(forKey: key, value: nil, table: nil)
        return translation(for: key, replacing: bundled, in: .main, table: nil)
    }

    /// Find localization string for `key` that `bundle` returns from `table`, where the app ships `bundled`.
    ///
    /// The app's `String(format:)` calls are written for `bundled`, so the downloaded translation is used only if
    /// it reads the same arguments, the first of them, or none (CWE-134). Otherwise the string bundled for the SDK's
    /// localization is used, on the same terms.
    /// - Returns: `nil` if there is neither.
    func localizedString(for key: String, replacing bundled: String, in bundle: Bundle, table: String?) -> String? {
        return translation(for: key, replacing: bundled, in: bundle, table: table)?.value
    }

    private func translation(for key: String, replacing bundled: String, in bundle: Bundle, table: String?) -> LocalizedTranslation? {
        let signature = { bundle.cw_formatSignature(of: bundled, forKey: key, table: table) }
        if let translation = provider.translation(for: key) {
            if translation.canReplace(signature()) {
                return translation
            }
            logIgnoredTranslation(for: key)
        }
        // Todo: Add proper method to extractor for getting localized string by key.
        // The extractor reads every table of the main bundle, which may have another string for `key`.
        guard let extracted = extractor.translation(for: key), extracted.canReplace(signature()) else { return nil }
        return extracted
    }

    /// Format for a realtime update of `key` to `text`: `text` if it reads the same arguments as the string the app
    /// ships for `key`, the first of them, or none; otherwise `localizedString(for:)`, or the bundled string.
    func realtimeFormat(_ text: String, for key: String) -> String {
        if Bundle.main.cw_canUse(LocalizedTranslation(value: text, signature: FormatSignature(text)), forKey: key, table: nil) {
            return text
        }
        logIgnoredTranslation(for: key)
        return localizedString(for: key) ?? Bundle.main.cw_bundledString(forKey: key, value: nil, table: nil)
    }

    /// Values `text` was formatted with, read with the string `key` is localized to, for realtime updates to format
    /// a new text with. `nil` unless that string reads all the arguments the app passes: the same as the string it
    /// ships. A new text may read any of them, so values for only the first ones are not enough, nor are those of a
    /// plural variant that reads fewer, such as "%d file" next to "%d files in %@". Each value must be of the type its
    /// argument is read as.
    func realtimeValues(in text: String, for key: String) -> [Any]? {
        guard let translation = localizedTranslation(for: key), let signature = translation.signature, signature != .empty else { return nil }
        let bundled = Bundle.main.cw_bundledString(forKey: key, value: nil, table: nil)
        guard signature == Bundle.main.cw_formatSignature(of: bundled, forKey: key, table: nil) else { return nil }
        guard let values = findValues(for: text, with: translation.value) as? [CVarArg],
              signature.arguments.keys.allSatisfy({ $0 <= values.count }), signature.accepts(values) else { return nil }
        return values
    }

    /// Logs once per key that its translation is not used, so lookups don't flood the log.
    private func logIgnoredTranslation(for key: String) {
        var isFirst = false
        ignoredTranslationKeys.mutate { isFirst = $0.insert(key).inserted }
        guard isFirst else { return }
        let message = "Translation for key '\(key)' is not used: its format specifiers don't match the string the app ships"
        CrowdinLogsCollector.shared.add(log: .warning(with: message))
    }

    /// Method for detecting formated values in string by given format.
    ///
    /// - Parameters:
    ///   - string: Given localized string.
    ///   - format: String format.
    /// - Returns: Detected values. If values aren't detected than method will return nil.
	func findValues(for string: String, with format: String) -> [Any]? {
		return provider.values(for: string, with: format)
	}
}
