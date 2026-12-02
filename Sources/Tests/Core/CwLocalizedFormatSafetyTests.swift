//
//  CwLocalizedFormatSafetyTests.swift
//  CrowdinSDK-Unit-Core_Tests
//
//  End-to-end CWE-134 tests: Bundle swizzle -> NSLocalizedString -> cw_localized(with:).
//

import XCTest
@testable import CrowdinSDK

private class FormatSafetyLocalStorage: LocalLocalizationStorageProtocol {
    var localization: String
    var localizations: [String] { [] }
    var strings: [String: String] = [:]
    var plurals: [AnyHashable: Any] = [:]

    init(localization: String) { self.localization = localization }

    func fetchData(completion: LocalizationStorageCompletion, errorHandler: LocalizationStorageError?) {
        completion(localizations, localization, strings, plurals)
    }
    func saveLocalizaion(strings: [String: String]?, plurals: [AnyHashable: Any]?, for localization: String) {}
    func save() {}
    func fetchData() {}
    func deintegrate() {}
}

private class FormatSafetyRemoteStorage: RemoteLocalizationStorageProtocol {
    var localization: String
    var localizations: [String] = []
    var name: String = "FormatSafetyRemoteStorage"

    init(localization: String) { self.localization = localization }

    func prepare(with completion: @escaping () -> Void) { completion() }
    func fetchData(completion: @escaping LocalizationStorageCompletion, errorHandler: LocalizationStorageError?) {
        completion(localizations, localization, [:], [:])
    }
    func deintegrate() {}
}

/// Stub provider returning arbitrary OTA translations.
private class MaliciousTranslationProvider: LocalizationProviderProtocol {
    var localStorage: LocalLocalizationStorageProtocol
    var remoteStorage: RemoteLocalizationStorageProtocol
    var localization: String
    var localizations: [String] { [] }
    var translations: [String: String] = [:]
    var pluralEntries: [String: [AnyHashable: Any]] = [:]

    required init(localization: String, localStorage: LocalLocalizationStorageProtocol, remoteStorage: RemoteLocalizationStorageProtocol) {
        self.localization = localization
        self.localStorage = localStorage
        self.remoteStorage = remoteStorage
    }

    func refreshLocalization() {}
    func refreshLocalization(completion: @escaping ((Error?) -> Void)) { completion(nil) }
    func setLocalization(_ localization: String, completion: @escaping ((Error?) -> Void)) {
        self.localization = localization
        completion(nil)
    }
    func prepare(with completion: @escaping () -> Void) { completion() }
    func deintegrate() {}

    func localizedString(for key: String) -> String? { translations[key] }
    func key(for string: String) -> String? { nil }
    func values(for string: String, with format: String) -> [Any]? { nil }
    func set(string: String, for key: String) { translations[key] = string }
    func pluralEntry(for key: String) -> [AnyHashable: Any]? { pluralEntries[key] }
}

class CwLocalizedFormatSafetyTests: XCTestCase {
    private var provider: MaliciousTranslationProvider?
    private var pluralBundles: [DictionaryBundle] = []

    override func tearDown() {
        Bundle.unswizzle()
        Localization.current = nil
        provider = nil
        pluralBundles.forEach { $0.remove() }
        pluralBundles = []
        super.tearDown()
    }

    private func startSDK(translations: [String: String]) {
        let local = FormatSafetyLocalStorage(localization: "en")
        let remote = FormatSafetyRemoteStorage(localization: "en")
        let provider = MaliciousTranslationProvider(localization: "en", localStorage: local, remoteStorage: remote)
        provider.translations = translations
        Localization.current = Localization(provider: provider)
        Bundle.swizzle()
        self.provider = provider
    }

    func testCwLocalizedFallsBackWhenOTATranslationHasExcessSpecifiers() {
        let key = "__cwe134_greeting_key__"
        startSDK(translations: [key: "Hallo %@ %x %x %x %x %x %x"])

        let result = key.cw_localized(with: ["Alice"])

        // Unbundled test keys fall back to the key itself, confirming the OTA string was skipped.
        XCTAssertEqual(result, key)
    }

    /// `%@` for an `Int` would dereference the integer as an object pointer.
    func testCwLocalizedFallsBackWhenOTATranslationSwapsSpecifierCategory() {
        let key = "__cwe134_score_key__"
        startSDK(translations: [key: "Score: %@"])

        let result = key.cw_localized(with: [5])

        XCTAssertEqual(result, key)
    }

    func testCwLocalizedUsesOTATranslationWhenSpecifiersMatch() {
        let key = "__cwe134_safe_key__"
        startSDK(translations: [key: "Hello %@, you have %d messages"])

        let result = key.cw_localized(with: ["Alice", 3])

        XCTAssertEqual(result, "Hello Alice, you have 3 messages")
    }

    /// Specifiers after `%%` escapes (`%%%d` = literal `%` + `%d`) still consume arguments.
    func testCwLocalizedFallsBackWhenOTATranslationHidesSpecifiersBehindEscapedPercent() {
        let key = "__cwe134_escaped_greeting_key__"
        startSDK(translations: [key: "%%%d %%%d %%%d %%%d %%%d %%%d"])

        let result = key.cw_localized(with: ["Alice"])

        XCTAssertEqual(result, key)
    }

    func testCwLocalizedUsesOTATranslationWithLiteralPercentEscape() {
        let key = "__cwe134_percent_key__"
        startSDK(translations: [key: "100%% done: %@"])

        let result = key.cw_localized(with: ["Alice"])

        XCTAssertEqual(result, "100% done: Alice")
    }

    /// `%#x` must be counted as a specifier so excess arguments are rejected.
    func testCwLocalizedFallsBackWhenOTATranslationUsesFlaggedSpecifiers() {
        let key = "__cwe134_flagged_key__"
        startSDK(translations: [key: "%#x %#x %#x %#x %#x %#x"])

        XCTAssertEqual(key.cw_localized(with: [3]), key)
    }

    func testCwLocalizedFallsBackWhenOTATranslationUsesStarWidth() {
        let key = "__cwe134_star_key__"
        startSDK(translations: [key: "%*d%*d%*d%*d"])

        XCTAssertEqual(key.cw_localized(with: [3]), key)
    }

    func testCwLocalizedFallsBackWhenOTATranslationHidesSpecifiersInsideReferenceName() {
        let key = "__cwe134_ref_bypass_key__"
        startSDK(translations: [key: "%#@a%p%p%p%p@"])

        XCTAssertEqual(key.cw_localized(with: ["Alice"]), key)
    }

    func testCwLocalizedFallsBackWhenOTATranslationUsesTripleLengthOrReorderedModifiers() {
        let key1 = "__cwe134_lll_key__"
        let key2 = "__cwe134_reordered_key__"
        startSDK(translations: [
            key1: "%lllp %lllp %lllp",
            key2: "%l+p %5-p %l5p"
        ])

        XCTAssertEqual(key1.cw_localized(with: []), key1)
        XCTAssertEqual(key2.cw_localized(with: []), key2)
    }

    /// `%P` (lowercased to `%p` before the fix) crashed CoreFoundation instead of falling back.
    func testCwLocalizedFallsBackWhenOTATranslationUsesUppercasePointer() {
        let key = "__cwe134_uppercase_pointer_key__"
        startSDK(translations: [key: "Items: %P"])

        XCTAssertEqual(key.cw_localized(with: [3]), key)
    }

    /// `%#@ @` is parsed by CoreFoundation as `%#@` (object) and crashed on a scalar argument.
    func testCwLocalizedFallsBackWhenOTATranslationUsesNonIdentifierReferenceName() {
        let key = "__cwe134_odd_reference_key__"
        startSDK(translations: [key: "Items: %#@ @"])

        XCTAssertEqual(key.cw_localized(with: [3]), key)
    }

    // MARK: - Plural (.stringsdict) translations

    private func pluralVariable(valueType: String = "d", _ variants: [String: String]) -> [String: Any] {
        var variable: [String: Any] = ["NSStringFormatSpecTypeKey": "NSStringPluralRuleType", "NSStringFormatValueTypeKey": valueType]
        variants.forEach { variable[$0.key] = $0.value }
        return variable
    }

    private func startSDK(pluralKey key: String, format: String = "%#@n@", variants: [String: String]) {
        startSDK(pluralKey: key, entry: ["NSStringLocalizedFormatKey": format, "n": pluralVariable(variants)])
    }

    /// Starts the SDK with a real Foundation plural lookup of `entry` for `key`.
    private func startSDK(pluralKey key: String, entry: [AnyHashable: Any]) {
        let bundle = DictionaryBundle(path: NSTemporaryDirectory() + "plural-\(UUID().uuidString)", fileName: "Localizable.stringsdict", dictionary: [key: entry])
        pluralBundles.append(bundle)
        startSDK(translations: [key: bundle.bundle?.localizedString(forKey: key, value: nil, table: nil) ?? ""])
        provider?.pluralEntries[key] = entry
    }

    /// Report 4: valid translations whose forms use a second placeholder must still be shown.
    func testCwLocalizedKeepsPluralTranslationWithSecondPlaceholder() {
        let key = "__cwe134_plural_second_placeholder_key__"
        startSDK(pluralKey: key, variants: ["one": "%d файл у %@", "other": "%d файлів у %@"])

        XCTAssertEqual(key.cw_localized(with: [5, "Docs"]), "5 файлів у Docs")
    }

    func testCwLocalizedFallsBackWhenPluralVariantReadsPastArguments() {
        let key = "__cwe134_plural_variant_overread_key__"
        startSDK(pluralKey: key, variants: ["one": "%d файл у %@", "other": "%d файлів у %@"])

        // One argument; the form's `%@` would read past it.
        XCTAssertEqual(key.cw_localized(with: [5]), key)
    }

    func testCwLocalizedFallsBackWhenPluralVariantHasExcessSpecifiers() {
        let key = "__cwe134_plural_variant_excess_key__"
        startSDK(pluralKey: key, variants: ["one": "%d item", "other": "%d items %x %x %x %x"])

        XCTAssertEqual(key.cw_localized(with: [5]), key)
        XCTAssertEqual(key.cw_localized(with: [5, "Docs"]), key)
    }

    func testCwLocalizedFallsBackWhenPluralVariantMismatchesArgumentType() {
        let key = "__cwe134_plural_variant_type_key__"
        startSDK(pluralKey: key, variants: ["one": "%d файл у %@", "other": "%d файлів у %@"])

        XCTAssertEqual(key.cw_localized(with: [5, 6]), key, "`%@` on an Int would crash")
    }

    /// Report 5: a form nesting another substitution must still be shown.
    func testCwLocalizedKeepsPluralTranslationWithNestedReference() {
        let key = "__cwe134_plural_nested_reference_key__"
        startSDK(pluralKey: key, entry: [
            "NSStringLocalizedFormatKey": "%#@arg1@",
            "arg1": pluralVariable(valueType: "lld", ["one": "%1$lld file in %2$#@arg2@", "other": "%1$lld files in %2$#@arg2@"]),
            "arg2": pluralVariable(valueType: "lld", ["one": "%2$lld folder", "other": "%2$lld folders"])
        ])

        XCTAssertEqual(key.cw_localized(with: [5, 3]), "5 files in 3 folders")
        XCTAssertEqual(key.cw_localized(with: [5]), key, "the nested form would read past the arguments")
    }

    /// Report 5: `%#@arg@` with no `arg` variable takes no argument, so `%@` would read the number and crash.
    func testCwLocalizedFallsBackWhenPluralKeyReferencesUnknownVariable() {
        let key = "__cwe134_plural_unknown_variable_key__"
        startSDK(pluralKey: key, entry: [
            "NSStringLocalizedFormatKey": "%#@arg@ in %@",
            "arg1": pluralVariable(valueType: "lld", ["one": "%lld file", "other": "%lld files"])
        ])

        XCTAssertEqual(key.cw_localized(with: [5, "Docs"]), key)
    }
}
