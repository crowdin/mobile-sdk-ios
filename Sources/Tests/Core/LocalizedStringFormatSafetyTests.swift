//
//  LocalizedStringFormatSafetyTests.swift
//  CrowdinSDK-Unit-Core_Tests
//
//  CWE-134 end to end: the swizzled `localizedString(forKey:value:table:)`, as `NSLocalizedString` and
//  `cw_localized` call it, returns a downloaded translation only if it reads the same arguments as the
//  string the app ships for its key, or none.
//

import XCTest
@testable import CrowdinSDK

private class TranslationsLocalStorage: LocalLocalizationStorageProtocol {
    var localization: String
    var localizations: [String] { [] }
    var strings: [String: String]
    var plurals: [AnyHashable: Any]

    init(localization: String, strings: [String: String], plurals: [AnyHashable: Any]) {
        self.localization = localization
        self.strings = strings
        self.plurals = plurals
    }

    func fetchData(completion: LocalizationStorageCompletion, errorHandler: LocalizationStorageError?) {
        completion(localizations, localization, strings, plurals)
    }
    func saveLocalizaion(strings: [String: String]?, plurals: [AnyHashable: Any]?, for localization: String) {}
    func save() {}
    func fetchData() {}
    func deintegrate() {}
}

private class EmptyRemoteStorage: RemoteLocalizationStorageProtocol {
    var localization: String
    var localizations: [String] = []
    var name: String = "EmptyRemoteStorage"

    init(localization: String) { self.localization = localization }

    func prepare(with completion: @escaping () -> Void) { completion() }
    func fetchData(completion: @escaping LocalizationStorageCompletion, errorHandler: LocalizationStorageError?) {
        completion(localizations, localization, [:], [:])
    }
    func deintegrate() {}
}

/// A provider that implements only `localizedString(for:)`, so it gets the protocol's `translation(for:)`.
private class StringsOnlyProvider: LocalizationProviderProtocol {
    var localStorage: LocalLocalizationStorageProtocol
    var remoteStorage: RemoteLocalizationStorageProtocol
    var localization: String
    var localizations: [String] { [] }
    var translations: [String: String] = [:]

    required init(localization: String, localStorage: LocalLocalizationStorageProtocol, remoteStorage: RemoteLocalizationStorageProtocol) {
        self.localization = localization
        self.localStorage = localStorage
        self.remoteStorage = remoteStorage
    }

    func refreshLocalization() {}
    func refreshLocalization(completion: @escaping ((Error?) -> Void)) { completion(nil) }
    func prepare(with completion: @escaping () -> Void) { completion() }
    func deintegrate() {}
    func setLocalization(_ localization: String, completion: @escaping ((Error?) -> Void)) {
        self.localization = localization
        completion(nil)
    }
    func localizedString(for key: String) -> String? { translations[key] }
    func key(for string: String) -> String? { nil }
    func values(for string: String, with format: String) -> [Any]? { nil }
    func set(string: String, for key: String) { translations[key] = string }
}

class LocalizedStringFormatSafetyTests: XCTestCase {
    private var provider: LocalizationProvider?
    private var bundlePaths = [String]()

    override func tearDown() {
        Bundle.unswizzle()
        Localization.current = nil
        provider?.pluralsBundle?.remove()
        provider = nil
        bundlePaths.forEach { try? FileManager.default.removeItem(atPath: $0) }
        bundlePaths = []
        super.tearDown()
    }

    /// Starts the SDK with downloaded `strings` and `plurals`.
    private func startSDK(strings: [String: String] = [:], plurals: [AnyHashable: Any] = [:]) {
        let localStorage = TranslationsLocalStorage(localization: "en", strings: strings, plurals: plurals)
        let provider = LocalizationProvider(localization: "en", localStorage: localStorage, remoteStorage: EmptyRemoteStorage(localization: "en"))
        Localization.current = Localization(provider: provider)
        Bundle.swizzle()
        self.provider = provider
    }

    /// A bundle that ships `strings` in `Localizable.strings`, `plurals` in `Localizable.stringsdict`, and other `tables`.
    private func makeBundle(strings: [String: String] = [:], plurals: [String: Any] = [:], tables: [String: [String: String]] = [:]) -> Bundle {
        let path = NSTemporaryDirectory() + "bundled-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        bundlePaths.append(path)
        (strings as NSDictionary).write(toFile: path + "/Localizable.strings", atomically: true)
        (plurals as NSDictionary).write(toFile: path + "/Localizable.stringsdict", atomically: true)
        tables.forEach { ($0.value as NSDictionary).write(toFile: path + "/\($0.key).strings", atomically: true) }
        // swiftlint:disable:next force_unwrapping
        return Bundle(path: path)!
    }

    private func variable(valueType: String = "d", _ variants: [String: String]) -> [String: Any] {
        var variable: [String: Any] = ["NSStringFormatSpecTypeKey": "NSStringPluralRuleType", "NSStringFormatValueTypeKey": valueType]
        variants.forEach { variable[$0.key] = $0.value }
        return variable
    }

    private func pluralEntry(format: String = "%#@n@", valueType: String = "d", _ variants: [String: String]) -> [String: Any] {
        return ["NSStringLocalizedFormatKey": format, "n": variable(valueType: valueType, variants)]
    }

    // MARK: - Plain strings

    func testNSLocalizedStringUsesTranslationReadingTheBundledArguments() {
        let bundle = makeBundle(strings: ["greeting": "Hello %@, you have %d messages", "reordered": "Hello %@, you have %d messages", "percent": "Done: %@"])
        startSDK(strings: ["greeting": "Hallo %@, du hast %d Nachrichten", "reordered": "%2$d Nachrichten für %1$@", "percent": "100%% done: %@"])

        XCTAssertEqual(String(format: NSLocalizedString("greeting", bundle: bundle, comment: ""), "Alice", 3), "Hallo Alice, du hast 3 Nachrichten")
        XCTAssertEqual(String(format: NSLocalizedString("reordered", bundle: bundle, comment: ""), "Alice", 3), "3 Nachrichten für Alice")
        XCTAssertEqual(String(format: NSLocalizedString("percent", bundle: bundle, comment: ""), "Alice"), "100% done: Alice")
    }

    func testNSLocalizedStringFallsBackToBundledStringWhenTranslationReadsOtherArguments() {
        let translations = [
            "excess": "Hallo %@ %x %x %x %x %x %x",
            "objects": "Hallo %@ %@ %@ %@ %@",
            "otherType": "Hallo %d",
            "escapes": "%%%@ %%%@",
            "escapedNumbers": "%%%d %%%d %%%d %%%d %%%d %%%d",
            "flagged": "%#x %#x %#x %#x %#x %#x",
            "star": "Hallo %*d",
            "stars": "%*d%*d%*d%*d",
            "percentN": "Hallo %n",
            "upperP": "Hallo %P",
            "oddReference": "Hallo %#@ @",
            "referencePointers": "%#@a%p%p%p%p@",
            "lengths": "Hallo %lllp",
            "reorderedModifiers": "%l+p %5-p %l5p",
            "width": "Hallo %999999999@"
        ]
        let bundle = makeBundle(strings: translations.mapValues { _ in "Hello %@" })
        startSDK(strings: translations)

        for key in translations.keys {
            let format = NSLocalizedString(key, bundle: bundle, comment: "")
            XCTAssertEqual(format, "Hello %@", key)
            XCTAssertEqual(String(format: format, "Alice"), "Hello Alice", key)
        }
    }

    func testTranslationReadingAnObjectWhereTheAppPassesANumberFallsBack() {
        // `%@` would dereference the number as an object pointer.
        let bundle = makeBundle(strings: ["score": "Score: %d", "progress": "Progress: %f"])
        startSDK(strings: ["score": "Punkte: %@", "progress": "Fortschritt: %@"])

        XCTAssertEqual(String(format: NSLocalizedString("score", bundle: bundle, comment: ""), 5), "Score: 5")
        XCTAssertEqual(String(format: NSLocalizedString("progress", bundle: bundle, comment: ""), locale: Locale(identifier: "en"), 0.5), "Progress: 0.500000")
    }

    func testTranslationReadingNoArgumentsIsUsed() {
        let bundle = makeBundle(strings: ["delete": "Delete %d files", "battery": "Battery 100%", "sale": "Save 50% now"])
        startSDK(strings: ["delete": "Dateien löschen", "battery": "Akku 100 %", "sale": "Économisez 50%"])

        XCTAssertEqual(NSLocalizedString("delete", bundle: bundle, comment: ""), "Dateien löschen")
        XCTAssertEqual(NSLocalizedString("battery", bundle: bundle, comment: ""), "Akku 100 %")
        XCTAssertEqual(NSLocalizedString("sale", bundle: bundle, comment: ""), "Économisez 50%")
    }

    func testTranslationWithPercentOutsideTheAllowListFallsBack() {
        // "% R" is outside the allow-list, so the app's string is used even though Foundation would print it as is.
        let bundle = makeBundle(strings: ["discount": "50% off"])
        startSDK(strings: ["discount": "50 % Rabatt"])

        XCTAssertEqual(NSLocalizedString("discount", bundle: bundle, comment: ""), "50% off")
    }

    func testKeyMissingFromTheBundleIsComparedWithTheKeyOrValue() {
        // Without a bundled string the lookup returns `value`, or the key: what the app shows without the SDK.
        let bundle = makeBundle()
        startSDK(strings: ["promo": "Sale today", "promo_name": "Sale %@", "Hello, %@": "Hallo, %@", "promo_value": "Rabatt %@"])

        XCTAssertEqual(NSLocalizedString("promo", bundle: bundle, comment: ""), "Sale today")
        XCTAssertEqual(NSLocalizedString("promo_name", bundle: bundle, comment: ""), "promo_name")
        XCTAssertEqual(NSLocalizedString("Hello, %@", bundle: bundle, comment: ""), "Hallo, %@")
        XCTAssertEqual(NSLocalizedString("promo_value", bundle: bundle, value: "Sale %@", comment: ""), "Rabatt %@")
    }

    func testTranslationIsComparedWithTheBundledStringOfTheRequestedTable() {
        let bundle = makeBundle(strings: ["title": "Title"], tables: ["Other": ["title": "Hello %@"]])
        startSDK(strings: ["title": "Hallo %@"])

        XCTAssertEqual(NSLocalizedString("title", tableName: "Other", bundle: bundle, comment: ""), "Hallo %@")
        XCTAssertEqual(NSLocalizedString("title", bundle: bundle, comment: ""), "Title")
    }

    func testCwLocalized() {
        // `Bundle.main` has no string for these keys, so each key is its own bundled string.
        let key = "Hello %@, you have %d messages"
        let unsafeKey = "Hello %@"
        let scoreKey = "Score: %d"
        startSDK(strings: [key: "Hallo %@, du hast %d Nachrichten", unsafeKey: "Hallo %@ %x %x %x %x %x %x", scoreKey: "Punkte: %@"])

        XCTAssertEqual(key.cw_localized(with: ["Alice", 3]), "Hallo Alice, du hast 3 Nachrichten")
        XCTAssertEqual(unsafeKey.cw_localized(with: ["Alice"]), "Hello Alice")
        XCTAssertEqual(scoreKey.cw_localized(with: [5]), "Score: 5")
    }

    func testTranslationMayLeaveTheLastArgumentsUnread() {
        let key = "%@ has %d items"
        startSDK(strings: [key: "%@ має елементи"])

        XCTAssertEqual(key.cw_localized(with: ["Groceries", 3]), "Groceries має елементи")
    }

    func testProviderWithoutSignaturesGetsTheSameCheck() {
        // A custom provider implements only `localizedString(for:)`; the protocol reads the signature from the value.
        let bundle = makeBundle(strings: ["greeting": "Hello %@", "unsafe": "Hello %@", "files": "%d files"])
        let provider = StringsOnlyProvider(localization: "en",
                                           localStorage: TranslationsLocalStorage(localization: "en", strings: [:], plurals: [:]),
                                           remoteStorage: EmptyRemoteStorage(localization: "en"))
        provider.translations = ["greeting": "Hallo %@", "unsafe": "Hallo %@ %x %x %x", "files": "%#@n@ Dateien",
                                 "Bye %@": "Tschüss %@", "Score: %d": "Punkte: %@"]
        Localization.current = Localization(provider: provider)
        Bundle.swizzle()

        XCTAssertEqual(NSLocalizedString("greeting", bundle: bundle, comment: ""), "Hallo %@")
        XCTAssertEqual(NSLocalizedString("unsafe", bundle: bundle, comment: ""), "Hello %@")
        // `%#@n@` may be a `.stringsdict` lookup whose variants read more arguments.
        XCTAssertEqual(NSLocalizedString("files", bundle: bundle, comment: ""), "%d files")
        XCTAssertEqual("Bye %@".cw_localized(with: ["Alice"]), "Tschüss Alice")
        XCTAssertEqual("Score: %d".cw_localized(with: [5]), "Score: 5")
    }

    func testTranslationWithAPositionFoundationCannotFormatFallsBack() {
        // As a plain string `%128$#@n@` reads nothing, but Foundation fails on its position and `String(format:)` crashes.
        let bundle = makeBundle(strings: ["greeting": "Hello %@", "title": "Title"])
        startSDK(strings: ["greeting": "Hallo %128$#@n@ %@", "title": "Titel %128$#@n@"])

        XCTAssertEqual(String(format: NSLocalizedString("greeting", bundle: bundle, comment: ""), "Alice"), "Hello Alice")
        XCTAssertEqual(String(format: NSLocalizedString("title", bundle: bundle, comment: "")), "Title")
    }

    func testStringBundledForTheSDKLocalizationIsCheckedToo() {
        // It comes from every table of the main bundle, which may have another string for the key.
        let bundle = makeBundle(strings: ["count": "%d items", "total": "Total: %d"])
        startSDK(strings: ["count": "%@ Artikel"])
        Localization.current.extractor.localizationDict = ["count": "Items in %@", "total": "Gesamt: %d"]

        XCTAssertEqual(String(format: NSLocalizedString("count", bundle: bundle, comment: ""), 5), "5 items")
        XCTAssertEqual(String(format: NSLocalizedString("total", bundle: bundle, comment: ""), 5), "Gesamt: 5")
    }

    // MARK: - Plurals

    func testPluralTranslationReadingTheBundledArgumentsIsUsed() {
        let bundle = makeBundle(plurals: ["files": pluralEntry(["one": "%d file in %@", "other": "%d files in %@"])])
        startSDK(plurals: ["files": pluralEntry(["one": "%d файл у %@", "other": "%d файлів у %@"])])

        let format = NSLocalizedString("files", bundle: bundle, comment: "")
        XCTAssertEqual(String(format: format, locale: Locale(identifier: "en"), arguments: [5, "Docs"]), "5 файлів у Docs")
    }

    func testPluralTranslationOfAStringCatalogEntryIsUsed() {
        // Xcode compiles "%@ has %#@arg2@" in a String Catalog to "%@ has %2$#@arg2@".
        let bundle = makeBundle(plurals: ["items": pluralEntry(format: "%@ has %2$#@n@", valueType: "lld", ["one": "%2$lld item", "other": "%2$lld items"])])
        startSDK(plurals: ["items": pluralEntry(format: "%2$#@n@ у %@", valueType: "lld", ["one": "%2$lld елемент", "other": "%2$lld елементів"])])

        let format = NSLocalizedString("items", bundle: bundle, comment: "")
        XCTAssertEqual(String(format: format, locale: Locale(identifier: "en"), arguments: ["Docs", 5]), "5 елементів у Docs")
    }

    func testPluralTranslationReadingPastTheBundledArgumentsFallsBack() {
        let bundled = pluralEntry(["one": "%d file", "other": "%d files"])
        let bundle = makeBundle(plurals: ["files": bundled, "excess": bundled])
        startSDK(plurals: ["files": pluralEntry(["one": "%d файл у %@", "other": "%d файлів у %@"]),
                           "excess": pluralEntry(["one": "%d файл", "other": "%d файлів %x %x %x %x"])])

        for key in ["files", "excess"] {
            let format = NSLocalizedString(key, bundle: bundle, comment: "")
            XCTAssertEqual(String(format: format, locale: Locale(identifier: "en"), arguments: [5]), "5 files", key)
        }
    }

    func testPluralTranslationReadingAnArgumentAsAnotherTypeFallsBack() {
        // The app passes two numbers: `%@` would dereference the second one.
        let bundle = makeBundle(plurals: ["files": pluralEntry(["one": "%d file in %d", "other": "%d files in %d"])])
        startSDK(plurals: ["files": pluralEntry(["one": "%d файл у %@", "other": "%d файлів у %@"])])

        let format = NSLocalizedString("files", bundle: bundle, comment: "")
        XCTAssertEqual(String(format: format, locale: Locale(identifier: "en"), arguments: [5, 6]), "5 files in 6")
    }

    func testPluralTranslationReferencingAMissingVariableFallsBack() {
        // `%#@arg@` names no variable: Foundation reads no argument for it, so `%@` would read the number.
        let bundle = makeBundle(plurals: ["files": pluralEntry(format: "%#@n@ in %@", ["one": "%d file", "other": "%d files"])])
        let unsafe: [String: Any] = ["NSStringLocalizedFormatKey": "%#@arg@ in %@",
                                     "arg1": variable(valueType: "lld", ["one": "%lld файл", "other": "%lld файлів"])]
        startSDK(plurals: ["files": unsafe])

        let format = NSLocalizedString("files", bundle: bundle, comment: "")
        XCTAssertEqual(String(format: format, locale: Locale(identifier: "en"), arguments: [5, "Docs"]), "5 files in Docs")
    }

    func testNestedPluralTranslationFallsBack() {
        // A variant with a reference of its own is not checked, so the bundled string is used.
        let nested: [String: Any] = ["NSStringLocalizedFormatKey": "%#@arg1@",
                                     "arg1": variable(valueType: "lld", ["one": "%1$lld файл у %2$#@arg2@", "other": "%1$lld файлів у %2$#@arg2@"]),
                                     "arg2": variable(valueType: "lld", ["one": "%2$lld папці", "other": "%2$lld папках"])]
        let bundle = makeBundle(plurals: ["count": pluralEntry(["one": "%d file", "other": "%d files"])])
        startSDK(plurals: ["count": nested])

        let count = NSLocalizedString("count", bundle: bundle, comment: "")
        XCTAssertEqual(String(format: count, locale: Locale(identifier: "en"), arguments: [5]), "5 files")
    }

    func testXliffPluralTranslationIsUsed() {
        // XLIFF has no value types: the downloaded variable reads its number as "u", its variants as "%lld".
        let bundle = makeBundle(plurals: ["files": pluralEntry(valueType: "lld", ["one": "%lld file", "other": "%lld files"])])
        startSDK(plurals: ["files": pluralEntry(valueType: "u", ["one": "%lld Datei", "other": "%lld Dateien"])])

        let format = NSLocalizedString("files", bundle: bundle, comment: "")
        XCTAssertEqual(String(format: format, locale: Locale(identifier: "en"), arguments: [5]), "5 Dateien")
    }

    func testPlainTranslationOfBundledPlural() {
        let bundled = pluralEntry(["one": "%d file", "other": "%d files"])
        let inFolder = pluralEntry(format: "%#@n@ in %@", ["one": "%d file", "other": "%d files"])
        let bundle = makeBundle(plurals: ["files": bundled, "folders": bundled, "inFolder": inFolder])
        startSDK(strings: ["files": "%d Dateien", "folders": "%@ Ordner", "inFolder": "%#@n@ in %@"])

        XCTAssertEqual(String(format: NSLocalizedString("files", bundle: bundle, comment: ""), 5), "5 Dateien")
        let format = NSLocalizedString("folders", bundle: bundle, comment: "")
        XCTAssertEqual(String(format: format, locale: Locale(identifier: "en"), arguments: [5]), "5 files", "`%@` would read the number")
        // As a plain string `%#@n@` reads nothing, so `%@` would read the number too.
        let sameText = NSLocalizedString("inFolder", bundle: bundle, comment: "")
        XCTAssertEqual(String(format: sameText, locale: Locale(identifier: "en"), arguments: [5, "Docs"]), "5 files in Docs")
    }

    func testPluralTranslationOfBundledPlainString() {
        let bundle = makeBundle(strings: ["files": "%d files"])
        startSDK(plurals: ["files": pluralEntry(["one": "%d Datei", "other": "%d Dateien"])])

        let format = NSLocalizedString("files", bundle: bundle, comment: "")
        XCTAssertEqual(String(format: format, locale: Locale(identifier: "en"), arguments: [5]), "5 Dateien")
    }

    func testPluralTranslationVaryingByDeviceIsDropped() {
        // Foundation returns the device's variant instead of the format key the signature would be read from.
        let bundle = makeBundle(strings: ["greeting": "Hello %@"])
        let devices = ["iphone": "%@ %@ %@", "ipad": "%@ %@ %@", "mac": "%@ %@ %@", "other": "%@ %@ %@"]
        startSDK(plurals: ["greeting": ["NSStringLocalizedFormatKey": "Hallo", "NSStringDeviceSpecificRuleType": devices]])

        XCTAssertEqual(String(format: NSLocalizedString("greeting", bundle: bundle, comment: ""), "Alice"), "Hello Alice")
    }

    func testPluralTranslationOfBundledEntryVaryingByDevice() {
        // Xcode compiles a string varying by device and plural to device variants with their own format key.
        let device: [String: Any] = ["NSStringLocalizedFormatKey": "%#@value@",
                                     "value": variable(valueType: "lld", ["one": "%lld file in %@", "other": "%lld files in %@"])]
        let bundle = makeBundle(plurals: ["files": ["NSStringDeviceSpecificRuleType": ["iphone": device, "ipad": device, "mac": device, "other": device]]])
        startSDK(plurals: ["files": pluralEntry(valueType: "lld", ["one": "%lld Datei in %@", "other": "%lld Dateien in %@"])])

        let format = NSLocalizedString("files", bundle: bundle, comment: "")
        XCTAssertEqual(String(format: format, locale: Locale(identifier: "en"), arguments: [5, "Docs"]), "5 Dateien in Docs")
    }

    // MARK: - Key detection

    func testKeyDetectionWithoutTheAppsStrings() {
        // `Bundle.main` ships none of these keys, as in a UI test runner taking screenshots. Key detection formats each
        // translation with the values it reads from it, so it needs no string of the app's.
        startSDK(strings: ["welcome_user": "Willkommen, %@!", "Hello, %@!": "Hallo, %d!", "Score: %d": "Punkte: %d"],
                 plurals: ["files_count": pluralEntry(["one": "%d Datei", "other": "%d Dateien"])])
        let localization = Localization.current

        XCTAssertEqual(localization?.keyForString("Willkommen, Bob!"), "welcome_user")
        XCTAssertEqual(localization?.keyForString("5 Dateien"), "files_count")
        XCTAssertEqual(localization?.keyForString("Punkte: 5"), "Score: %d")
        // The values fit the translation they are read from, whatever arguments the app passes for its key.
        XCTAssertEqual(localization?.keyForString("Hallo, 5!"), "Hello, %@!")
    }

    func testKeyDetectionFormatsOnlyTranslationsInTheAllowList() {
        // Formatted, "%5000@" would give this text. `String(format:)` takes gigabytes for "%999999999@".
        let text = String(format: "Hallo %5000@", "Bob")
        startSDK(strings: ["greeting": "Hallo %5000@"])

        XCTAssertNil(Localization.current?.keyForString(text))
    }

    func testPluralKeyDetectionWithAVariantReadingFewerArgumentsThanTheSelectedOne() {
        startSDK(plurals: ["files": pluralEntry(["one": "%d file", "other": "%d files in %@"])])

        XCTAssertEqual(Localization.current?.keyForString("1 file"), "files")
        // Matches "%d file", but 5 selects "other", which reads a second argument.
        XCTAssertNil(Localization.current?.keyForString("5 file"))
    }

    func testPluralKeyDetectionDoesNotPassANumberForAnObject() {
        // "5 files" matches a variant, yet the entry's first argument is the `%@` before it.
        startSDK(plurals: ["files": pluralEntry(format: "%@ has %#@n@", ["one": "%d file", "other": "%d files"])])

        XCTAssertNil(Localization.current?.keyForString("5 files"))
    }

    func testPluralKeyDetectionFormatsNoValueAsAnotherType() {
        // The variant reads arguments 2 and 3, but the text gives its values as 1 and 2, so "Docs" would be formatted
        // as the double. On x86_64 that made `%@` read 4 and crash.
        let entry = pluralEntry(format: "%2$#@n@ (%1$f)", ["one": "%3$@ has %2$d file", "other": "%3$@ has %2$d files"])
        startSDK(plurals: ["files": entry])

        XCTAssertNotNil(provider?.pluralsBundle?.dictionary["files"])
        XCTAssertNil(Localization.current?.keyForString("Docs has 4 files (2.500000)"))
    }

    func testPluralKeyDetectionPassesNoNullObjectOrCString() {
        // "3 file" matches "%d file", so the arguments after 3 are filled in. On x86_64 Foundation reads another value
        // for a NULL `%@` or `%s` in a variant, and crashes.
        startSDK(plurals: ["object": pluralEntry(format: "%d %td %#@n@", ["one": "%d file", "other": "%d files in %@"]),
                           "string": pluralEntry(format: "%d %td %#@n@", ["one": "%d file", "other": "%d files in %s"])])

        XCTAssertNotNil(provider?.pluralsBundle?.dictionary["object"])
        XCTAssertNotNil(provider?.pluralsBundle?.dictionary["string"])
        XCTAssertNil(Localization.current?.keyForString("3 file"))
    }

    // MARK: - Realtime updates

    func testRealtimeValuesAreReadOnlyWithAStringReadingTheAppsArguments() {
        // `Bundle.main` has no string for these keys, so each key is its own bundled string.
        startSDK(strings: ["Score: %d": "Punkte: %d", "Hello %@": "Hallo!", "Bye %@": "Tschüss %#@x@!"])
        let localization = Localization.current

        XCTAssertEqual(localization?.realtimeValues(in: "Punkte: 5", for: "Score: %d") as? [Int], [5])
        // These read no arguments: a realtime update reading the app's would read past the values.
        XCTAssertNil(localization?.realtimeValues(in: "Hallo!", for: "Hello %@"))
        XCTAssertNil(localization?.realtimeValues(in: "Tschüss %#@x@!", for: "Bye %@"))
    }

    func testRealtimeValuesAreNotReadWithATranslationLeavingArgumentsUnread() {
        let key = "%@ has %d items"
        startSDK(strings: [key: "%@ має елементи"])

        // A realtime update reading both arguments would read past the one value.
        XCTAssertNil(Localization.current?.realtimeValues(in: "Groceries має елементи", for: key))
    }

    func testRealtimeValuesOfAPluralCoverEveryArgument() {
        // `Bundle.main` has no string for this key, so the key is its own bundled string.
        let key = "%d files in %@"
        startSDK(plurals: [key: pluralEntry(["one": "%d file", "other": "%d files in %@"])])
        let localization = Localization.current

        XCTAssertEqual(localization?.realtimeValues(in: "5 files in Docs", for: key)?.count, 2)
        // "%d file" has no second value, which a new text may read.
        XCTAssertNil(localization?.realtimeValues(in: "1 file", for: key))
    }

    func testRealtimeValuesAreOfTheTypesTheirArgumentsAreReadAs() {
        // `Bundle.main` has no string for this key, so the key is its own bundled string.
        let key = "%d files in %@"
        startSDK(plurals: [key: pluralEntry(format: "%#@n@ in %@", ["one": "%d file", "other": "%d files"])])

        // Read with "%#@n@ in %@", the number is "5 files": a string where the plural reads a number.
        XCTAssertNil(Localization.current?.realtimeValues(in: "5 files in Docs", for: key))
    }

    func testRealtimeUpdateReadingOtherArgumentsDoesNotCrash() {
        // `Bundle.main` has no string for this key, so the key is its own bundled string.
        startSDK(strings: ["Score: %d": "Punkte: %d"])
        CWLabel.swizzle()
        defer { CWLabel.unswizzle() }
        let label = CWLabel()
        label.text = "Punkte: 5"
        XCTAssertEqual(label.localizationValues as? [Int], [5])

        // Formatted with the label's values, `%@` would read the number 5 as an object.
        label.refresh(text: "Punkte: %@")
        XCTAssertEqual(label.text, "Punkte: 5")
    }

    func testLabelKeepsNoRealtimeValuesFromAPreviousText() {
        startSDK(strings: ["Score: %d": "Punkte: %d", "Hello %@": "Hallo!"])
        let label = CWLabel()

        label.proceed(text: "Punkte: 5")
        XCTAssertEqual(label.localizationKey, "Score: %d")
        XCTAssertEqual(label.localizationValues as? [Int], [5])
        label.proceed(text: "Hallo!")
        XCTAssertEqual(label.localizationKey, "Hello %@")
        XCTAssertNil(label.localizationValues, "a realtime update of \"Hello %@\" would read 5 as an object")
    }

    func testRealtimeUpdateReadingOtherArgumentsFallsBack() {
        // `Bundle.main` has no string for this key, so the key is its own bundled string.
        let key = "Hello %@"
        startSDK(strings: [key: "Servus %@"])
        let localization = Localization.current

        XCTAssertEqual(localization?.realtimeFormat("Hallo %@", for: key), "Hallo %@")
        XCTAssertEqual(localization?.realtimeFormat("Hallo", for: key), "Hallo")
        XCTAssertEqual(localization?.realtimeFormat("Hallo %@ %x %x %x", for: key), "Servus %@")
        XCTAssertEqual(localization?.realtimeFormat("Hallo %d", for: "Bye %@"), "Bye %@")
    }
}
