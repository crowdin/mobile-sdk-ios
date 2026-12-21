//
//  PluralsFormatValidatorTests.swift
//  CrowdinSDK-Unit-Core_Tests
//
//  CWE-134: the arguments a `.stringsdict` entry makes `String(format:)` read, variants included.
//

import XCTest
@testable import CrowdinSDK

class PluralsFormatValidatorTests: XCTestCase {
    private func variable(valueType: String = "d", _ variants: [String: String]) -> [String: Any] {
        var variable: [String: Any] = ["NSStringFormatSpecTypeKey": "NSStringPluralRuleType", "NSStringFormatValueTypeKey": valueType]
        variants.forEach { variable[$0.key] = $0.value }
        return variable
    }

    private func entry(format: String = "%#@n@", valueType: String = "d", variants: [String: String]) -> [AnyHashable: Any] {
        return ["NSStringLocalizedFormatKey": format, "n": variable(valueType: valueType, variants)]
    }

    private func arguments(_ entry: [AnyHashable: Any]) -> [Int: FormatSignature.Argument]? {
        return PluralsFormatValidator.signature(of: entry)?.arguments
    }

    /// Formats `entry` as the app does: a real `.stringsdict` lookup passed to `String(format:)`.
    private func format(_ entry: [AnyHashable: Any], _ arguments: [CVarArg]) -> String {
        let bundle = DictionaryBundle(path: NSTemporaryDirectory() + "plural-\(UUID().uuidString)", fileName: "Localizable.stringsdict", dictionary: ["k": entry])
        defer { bundle.remove() }
        let format = bundle.bundle?.localizedString(forKey: "k", value: nil, table: nil) ?? ""
        return String(format: format, locale: Locale(identifier: "en"), arguments: arguments)
    }

    func testReferenceReadsANumberOfItsValueType() {
        let entry = self.entry(variants: ["one": "%d item", "other": "%d items"])
        XCTAssertEqual(arguments(entry), [1: .int32])
        XCTAssertEqual(format(entry, [5]), "5 items")
        XCTAssertEqual(arguments(self.entry(valueType: "lld", variants: ["other": "items"])), [1: .int64])
    }

    func testVariantsReadingAnotherArgument() {
        let entry = self.entry(variants: ["one": "%d файл у %@", "other": "%d файлів у %@"])
        XCTAssertEqual(arguments(entry), [1: .int32, 2: .object])
        XCTAssertEqual(format(entry, [5, "Docs"]), "5 файлів у Docs")
        let positional = self.entry(variants: ["one": "%1$d файл у %2$@", "other": "%1$d файлів у %2$@"])
        XCTAssertEqual(arguments(positional), [1: .int32, 2: .object])
    }

    func testVariantsStartAtTheirReferencesArgument() {
        let xcstrings = entry(format: "%1$@ has %2$#@n@", valueType: "lld", variants: ["one": "%2$lld item", "other": "%2$lld items"])
        XCTAssertEqual(arguments(xcstrings), [1: .object, 2: .int64])
        let unpositioned = entry(format: "%1$@ has %2$#@n@", variants: ["one": "%d item", "other": "%d items"])
        XCTAssertEqual(arguments(unpositioned), [1: .object, 2: .int32])
        XCTAssertEqual(format(unpositioned, ["Alice", 5]), "Alice has 5 items")
        let afterNumber = entry(format: "%d %#@n@", variants: ["other": "%d items"])
        XCTAssertEqual(arguments(afterNumber), [1: .int32, 2: .int32])
        XCTAssertEqual(format(afterNumber, [1, 5]), "1 5 items")
    }

    func testUnpositionedReferenceTakesTheFirstArgumentDespitePositionedConversions() {
        let entry = self.entry(format: "%2$@: %#@n@", valueType: "lld", variants: ["one": "%lld файл", "other": "%lld файлів"])
        XCTAssertEqual(arguments(entry), [1: .int64, 2: .object])
        XCTAssertEqual(format(entry, [5, "Docs"]), "Docs: 5 файлів")
    }

    func testCoversEveryArgumentAnyVariantReads() {
        // A translation's variants may read past what the bundled entry reads: its signature then differs.
        XCTAssertEqual(arguments(entry(variants: ["other": "%d %d"])), [1: .int32, 2: .int32])
        XCTAssertEqual(arguments(entry(variants: ["other": "%9$d items"])), [1: .int32, 9: .int32])
        XCTAssertEqual(arguments(entry(variants: ["one": "%d item", "other": "%d items %x %x"])), [1: .int32, 2: .int32, 3: .int32])
        XCTAssertEqual(arguments(entry(variants: ["other": "%127$d"])), [1: .int32, 127: .int32])
        XCTAssertNil(arguments(entry(variants: ["other": "%128$d"])), "Foundation fails above position 127")
        let uk = ["one": "%d файл у %@", "few": "%d файли у %@", "many": "%d файлів у %@", "other": "%d файлу у %@"]
        XCTAssertEqual(arguments(entry(variants: uk)), [1: .int32, 2: .object])
    }

    func testWholeStringPlural() {
        let entry = self.entry(format: "%lld files in %@", valueType: "lld", variants: ["one": "%lld файл у %@", "other": "%lld файлів у %@"])
        XCTAssertEqual(arguments(entry), [1: .int64, 2: .object])
    }

    func testRejectsArgumentsReadAsDifferentTypes() {
        // The plural number is read as an object or a C string.
        XCTAssertNil(arguments(entry(variants: ["other": "%@ items"])))
        XCTAssertNil(arguments(entry(variants: ["other": "%s items"])))
        XCTAssertNil(arguments(entry(format: "%1$@ has %2$#@n@", variants: ["one": "%1$d item", "other": "%1$d items"])))
        // Argument 2 is `%@` in the format key.
        XCTAssertNil(arguments(entry(format: "%#@n@ in %@", variants: ["other": "%1$d in %2$d"])))
    }

    func testRejectsVariantsOutsideTheAllowList() {
        for variant in ["%*d items", "%n", "%P", "%99999d", "%1$d %d"] {
            XCTAssertNil(arguments(entry(variants: ["other": variant])), variant)
        }
    }

    func testRejectsNonNumericValueType() {
        XCTAssertNil(arguments(entry(valueType: "@", variants: ["other": "items"])))
        XCTAssertNil(arguments(entry(valueType: "s", variants: ["other": "items"])))
    }

    func testRejectsEntryWithoutFormatKey() {
        XCTAssertNil(PluralsFormatValidator.signature(of: ["n": ["other": "%d"]]))
        XCTAssertNil(PluralsFormatValidator.signature(of: "%d items"))
    }

    func testRejectsReferenceToUnknownVariable() {
        // Foundation reads no argument for `%#@arg@`, so `%@` reads the number and crashes.
        let entry: [AnyHashable: Any] = ["NSStringLocalizedFormatKey": "%#@arg@ in %@",
                                         "arg1": variable(valueType: "lld", ["one": "%lld file", "other": "%lld files"])]
        XCTAssertNil(arguments(entry))
        XCTAssertNil(arguments(self.entry(variants: ["other": " у %#@m@%@"])))
    }

    func testRejectsReferenceToMalformedVariable() {
        // Each crashes Foundation for `%#@a@ in %@` with [5, "Docs"].
        let noValueType: [String: Any] = ["NSStringFormatSpecTypeKey": "NSStringPluralRuleType", "one": "%d file", "other": "%d files"]
        var nestedRule = variable(valueType: "lld", ["one": "%lld file"])
        nestedRule["other"] = ["x": "%lld files"]
        let deviceSpecific: [String: Any] = ["NSStringFormatSpecTypeKey": "NSStringDeviceSpecificRuleType",
                                             "iphone": variable(["other": "%d items %@"]),
                                             "other": "%d items"]
        let variables: [Any] = ["junk", ["x"], 7, [String: Any](), noValueType, nestedRule, deviceSpecific]
        for variable in variables {
            XCTAssertNil(arguments(["NSStringLocalizedFormatKey": "%#@a@ in %@", "a": variable]), "\(variable)")
        }
    }

    func testReferenceWithAValueTypeReadsItsArgumentEvenIfNoVariantApplies() {
        // Foundation prints no variant for these, but still reads the number, so "%d" reads argument 2.
        let noOther = variable(["one": "%d file"])
        var noRuleType = variable(["one": "%d file", "other": "%d files"])
        noRuleType["NSStringFormatSpecTypeKey"] = nil
        for variable in [noOther, noRuleType] {
            let entry: [AnyHashable: Any] = ["NSStringLocalizedFormatKey": "[%#@a@] | %d", "a": variable]
            XCTAssertEqual(arguments(entry), [1: .int32, 2: .int32])
            XCTAssertTrue(format(entry, [5, 7]).hasSuffix("] | 7"), format(entry, [5, 7]))
        }
    }

    func testCoversEveryReferenceOfAVariable() {
        // The variable is formatted at arguments 1 and 2, so `%d %lld` at argument 2 reads argument 3 as a long long.
        XCTAssertNil(arguments(entry(format: "%#@n@ %#@n@ in ", variants: ["other": "%d %lld"])))
        XCTAssertEqual(arguments(entry(format: "%#@n@ %#@n@ in ", variants: ["other": "%d"])), [1: .int32, 2: .int32])
    }

    func testRejectsNestedReference() {
        // A variant with a reference of its own is not checked: the entry falls back to the bundled string.
        let nested: [AnyHashable: Any] = ["NSStringLocalizedFormatKey": "%#@arg1@",
                                          "arg1": variable(valueType: "lld", ["one": "%1$lld file in %2$#@arg2@", "other": "%1$lld files in %2$#@arg2@"]),
                                          "arg2": variable(valueType: "lld", ["one": "%2$lld folder", "other": "%2$lld folders"])]
        XCTAssertNil(arguments(nested))
        XCTAssertNil(arguments(entry(variants: ["other": "%d items %#@n@"])), "references itself")
    }

    func testNumberMayBeReadAtEitherIntegerSize() {
        // XLIFF has no value types, so a downloaded variable reads its number as "u" where its variants read "%lld".
        let xliff = entry(valueType: "u", variants: ["one": "%lld Datei", "other": "%lld Dateien"])
        XCTAssertEqual(arguments(xliff), [1: .int64])
        XCTAssertEqual(format(xliff, [5]), "5 Dateien")
        let bundled = entry(valueType: "lld", variants: ["one": "%lld file", "other": "%lld files"])
        XCTAssertEqual(PluralsFormatValidator.signature(of: xliff), PluralsFormatValidator.signature(of: bundled))
        // An integer and a double are passed differently.
        XCTAssertNil(arguments(entry(valueType: "f", variants: ["other": "%d items"])))
        XCTAssertNil(arguments(entry(valueType: "d", variants: ["other": "%.1f items"])))
    }

    func testRejectsPositionsFoundationCannotFormat() {
        // The variant's `%d` reads the argument after its reference's: past `Int.max` it would trap.
        XCTAssertNil(arguments(entry(format: "%9223372036854775807$#@n@", variants: ["other": "%d files"])))
        XCTAssertNil(arguments(entry(format: "%9223372036854775807$#@n@", variants: ["other": "x %#@n@"])))
        XCTAssertNil(arguments(entry(format: "%128$#@n@", variants: ["other": "files"])))
        XCTAssertEqual(arguments(entry(format: "%127$#@n@", variants: ["other": "files"])), [127: .int32])
    }

    func testRejectsEntryVaryingByDevice() {
        // Foundation returns the device's variant instead of the format key, and formats it with the app's arguments.
        var entry = self.entry(variants: ["other": "%d items"])
        entry["NSStringDeviceSpecificRuleType"] = ["iphone": "%@ %@ %@", "mac": "%@ %@ %@", "other": "%@ %@ %@"]
        XCTAssertNil(arguments(entry))
        XCTAssertNil(arguments(["NSStringLocalizedFormatKey": "Hello", "NSStringDeviceSpecificRuleType": ["other": "%@ %@ %@"]]))
    }

    func testBundledEntryVaryingByDeviceReadsWhatEveryVariantReads() {
        // Xcode compiles a string varying by device and plural to device variants with their own format key.
        let device: [String: Any] = ["NSStringLocalizedFormatKey": "%#@value@",
                                     "value": variable(valueType: "lld", ["one": "%lld file in %@", "other": "%lld files in %@"])]
        let bundled: [AnyHashable: Any] = ["NSStringDeviceSpecificRuleType": ["iphone": device, "mac": device]]
        XCTAssertEqual(PluralsFormatValidator.bundledSignature(of: bundled)?.arguments, [1: .int64, 2: .object])
        let strings: [AnyHashable: Any] = ["NSStringDeviceSpecificRuleType": ["iphone": "Tap %@", "other": "Click %@"]]
        XCTAssertEqual(PluralsFormatValidator.bundledSignature(of: strings)?.arguments, [1: .object])
        // Which variant Foundation returns depends on the device.
        let differing: [AnyHashable: Any] = ["NSStringDeviceSpecificRuleType": ["iphone": "Tap %@", "mac": "Click %d"]]
        XCTAssertNil(PluralsFormatValidator.bundledSignature(of: differing))
        var withFormatKey = entry(valueType: "lld", variants: ["other": "%lld files"])
        withFormatKey["NSStringDeviceSpecificRuleType"] = ["iphone": device]
        XCTAssertNil(PluralsFormatValidator.bundledSignature(of: withFormatKey))
        XCTAssertNil(PluralsFormatValidator.bundledSignature(of: ["NSStringDeviceSpecificRuleType": ["iphone": "%#@n@"]]))
        XCTAssertEqual(PluralsFormatValidator.bundledSignature(of: entry(variants: ["other": "%d items"]))?.arguments, [1: .int32])
    }
}
