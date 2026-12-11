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

    /// `.xcstrings` substitution nesting another one: "5 files in 3 folders".
    private var nestedEntry: [AnyHashable: Any] {
        return ["NSStringLocalizedFormatKey": "%#@arg1@",
                "arg1": variable(valueType: "lld", ["one": "%1$lld file in %2$#@arg2@", "other": "%1$lld files in %2$#@arg2@"]),
                "arg2": variable(valueType: "lld", ["one": "%2$lld folder", "other": "%2$lld folders"])]
    }

    func testReferenceReadsANumberOfItsValueType() {
        let entry = self.entry(variants: ["one": "%d item", "other": "%d items"])
        XCTAssertEqual(arguments(entry), [1: .int])
        XCTAssertEqual(format(entry, [5]), "5 items")
        XCTAssertEqual(arguments(self.entry(valueType: "lld", variants: ["other": "items"])), [1: .longLong])
    }

    func testVariantsReadingAnotherArgument() {
        let entry = self.entry(variants: ["one": "%d файл у %@", "other": "%d файлів у %@"])
        XCTAssertEqual(arguments(entry), [1: .int, 2: .object])
        XCTAssertEqual(format(entry, [5, "Docs"]), "5 файлів у Docs")
        let positional = self.entry(variants: ["one": "%1$d файл у %2$@", "other": "%1$d файлів у %2$@"])
        XCTAssertEqual(arguments(positional), [1: .int, 2: .object])
    }

    func testVariantsStartAtTheirReferencesArgument() {
        let xcstrings = entry(format: "%1$@ has %2$#@n@", valueType: "lld", variants: ["one": "%2$lld item", "other": "%2$lld items"])
        XCTAssertEqual(arguments(xcstrings), [1: .object, 2: .longLong])
        let unpositioned = entry(format: "%1$@ has %2$#@n@", variants: ["one": "%d item", "other": "%d items"])
        XCTAssertEqual(arguments(unpositioned), [1: .object, 2: .int])
        XCTAssertEqual(format(unpositioned, ["Alice", 5]), "Alice has 5 items")
        let afterNumber = entry(format: "%d %#@n@", variants: ["other": "%d items"])
        XCTAssertEqual(arguments(afterNumber), [1: .int, 2: .int])
        XCTAssertEqual(format(afterNumber, [1, 5]), "1 5 items")
    }

    func testUnpositionedReferenceTakesTheFirstArgumentDespitePositionedConversions() {
        let entry = self.entry(format: "%2$@: %#@n@", valueType: "lld", variants: ["one": "%lld файл", "other": "%lld файлів"])
        XCTAssertEqual(arguments(entry), [1: .longLong, 2: .object])
        XCTAssertEqual(format(entry, [5, "Docs"]), "Docs: 5 файлів")
    }

    func testCoversEveryArgumentAnyVariantReads() {
        // A translation's variants may read past what the bundled entry reads: its signature then differs.
        XCTAssertEqual(arguments(entry(variants: ["other": "%d %d"])), [1: .int, 2: .int])
        XCTAssertEqual(arguments(entry(variants: ["other": "%9$d items"])), [1: .int, 9: .int])
        XCTAssertEqual(arguments(entry(variants: ["one": "%d item", "other": "%d items %x %x"])), [1: .int, 2: .int, 3: .int])
        XCTAssertEqual(arguments(entry(variants: ["other": "%127$d"])), [1: .int, 127: .int])
        XCTAssertNil(arguments(entry(variants: ["other": "%128$d"])), "Foundation fails above position 127")
        let uk = ["one": "%d файл у %@", "few": "%d файли у %@", "many": "%d файлів у %@", "other": "%d файлу у %@"]
        XCTAssertEqual(arguments(entry(variants: uk)), [1: .int, 2: .object])
    }

    func testWholeStringPlural() {
        let entry = self.entry(format: "%lld files in %@", valueType: "lld", variants: ["one": "%lld файл у %@", "other": "%lld файлів у %@"])
        XCTAssertEqual(arguments(entry), [1: .longLong, 2: .object])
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
            XCTAssertEqual(arguments(entry), [1: .int, 2: .int])
            XCTAssertTrue(format(entry, [5, 7]).hasSuffix("] | 7"), format(entry, [5, 7]))
        }
    }

    func testNestedReference() {
        XCTAssertEqual(arguments(nestedEntry), [1: .longLong, 2: .longLong])
        XCTAssertEqual(format(nestedEntry, [5, 3]), "5 files in 3 folders")
        // Unpositioned: `%#@arg2@` reads argument 2, and its `%lld` starts there.
        let unpositioned: [AnyHashable: Any] = ["NSStringLocalizedFormatKey": "%#@arg1@",
                                                "arg1": variable(valueType: "lld", ["other": "%lld files in %#@arg2@"]),
                                                "arg2": variable(valueType: "lld", ["other": "%lld folders"])]
        XCTAssertEqual(arguments(unpositioned), [1: .longLong, 2: .longLong])
        XCTAssertEqual(format(unpositioned, [5, 3]), "5 files in 3 folders")
        var objectInNested = nestedEntry
        objectInNested["arg2"] = variable(valueType: "lld", ["other": "%2$lld in %3$@"])
        XCTAssertEqual(arguments(objectInNested), [1: .longLong, 2: .longLong, 3: .object])
    }

    func testRejectsNestedReferenceContradictingTheFormatKey() {
        // Argument 2 is `%@` in the key, so a nested plural there would read an object as a number.
        let entry: [AnyHashable: Any] = ["NSStringLocalizedFormatKey": "%#@a@ %@",
                                         "a": variable(valueType: "lld", ["other": "%lld in %#@b@"]),
                                         "b": variable(valueType: "lld", ["other": "%lld"])]
        XCTAssertNil(arguments(entry))
    }

    func testCoversEveryReferenceOfAVariable() {
        // The variable is formatted at arguments 1 and 2, so `%d %ld` at argument 2 reads argument 3 as a long.
        XCTAssertNil(arguments(entry(format: "%#@n@ %#@n@ in ", variants: ["other": "%d %ld"])))
        XCTAssertEqual(arguments(entry(format: "%#@n@ %#@n@ in ", variants: ["other": "%d"])), [1: .int, 2: .int])
    }

    func testRejectsUnpositionedConversionsAfterAPositionedReferenceInAVariantExceptOnArm64() {
        // Foundation on x86_64 reads other arguments for these, and crashes on "%2$#@m@% d%s". arm64 reads the right
        // ones: from the reference's argument on, as a positioned reference doesn't move them on.
        let m = variable(valueType: "i", ["one": "%i x", "other": "%i xs"])
        func entryWithM(format: String = "%2$#@n@ %1$d", _ variant: String, other: String = "%2$d files") -> [AnyHashable: Any] {
            var entry = self.entry(format: format, variants: ["one": variant, "other": other])
            entry["m"] = m
            return entry
        }
        guard let string = strdup("s") else { return XCTFail("No memory for a C string") }
        defer { free(string) }
        let afterReference: [(entry: [AnyHashable: Any], arguments: [Int: FormatSignature.Argument], values: [CVarArg], text: String)] = [
            (entryWithM("%2$#@m@ %d"), [1: .int, 2: .int], [7, 1], "1 x 1 7"),
            (entryWithM("%d %2$#@m@ %d"), [1: .int, 2: .int, 3: .int], [7, 1, 9], "1 1 x 9 7"),
            // With a locale, Foundation ignores the space flag, as it does without a reference.
            (entryWithM("%2$#@m@% d%s"), [1: .int, 2: .int, 3: .cString], [7, 1, string], "1 x1s 7"),
            // Also under a reference to the first argument.
            (entryWithM(format: "%#@n@", "%1$#@m@ %d", other: "%d files"), [1: .int], [1], "1 x 1")
        ]
        for test in afterReference {
            #if arch(arm64)
            XCTAssertEqual(arguments(test.entry), test.arguments, test.text)
            XCTAssertEqual(format(test.entry, test.values), test.text)
            #else
            XCTAssertNil(arguments(test.entry), test.text)
            #endif
        }
        // Before one, as macOS nests plurals: "%1$#@rows@" with "%lu rows, %2$#@columns@".
        let nested: [AnyHashable: Any] = ["NSStringLocalizedFormatKey": "%1$#@rows@",
                                          "rows": variable(valueType: "lu", ["one": "%lu row, %2$#@columns@", "other": "%lu rows, %2$#@columns@"]),
                                          "columns": variable(valueType: "lu", ["one": "%lu column", "other": "%lu columns"])]
        XCTAssertEqual(arguments(nested), [1: .long, 2: .long])
        XCTAssertEqual(format(nested, [3, 1]), "3 rows, 1 column")
        // All positioned, or an unpositioned reference.
        var positioned = entry(format: "%2$#@n@ %1$d", variants: ["one": "%2$#@m@ %3$d", "other": "%2$d files"])
        positioned["m"] = m
        XCTAssertEqual(arguments(positioned), [1: .int, 2: .int, 3: .int])
        XCTAssertEqual(format(positioned, [7, 1, 9]), "1 x 9 7")
        var unpositioned = entry(format: "%2$#@n@ %1$d", variants: ["one": "%#@m@ %3$d", "other": "%2$d files"])
        unpositioned["m"] = m
        XCTAssertEqual(arguments(unpositioned), [1: .int, 2: .int, 3: .int])
        XCTAssertEqual(format(unpositioned, [7, 1, 9]), "1 x 9 7")
    }

    func testFormatKeysMayMixPositionedReferencesWithUnpositionedConversions() {
        // Xcode compiles "%@ has %#@arg2@" in a String Catalog to "%@ has %2$#@arg2@", and a translation
        // "%#@arg2@ у %@" to "%2$#@arg2@ у %@": the conversions read from the first argument on.
        let variants = ["one": "%2$lld item", "other": "%2$lld items"]
        let catalog = entry(format: "%@ has %2$#@n@", valueType: "lld", variants: variants)
        XCTAssertEqual(arguments(catalog), [1: .object, 2: .longLong])
        XCTAssertEqual(format(catalog, ["Docs", 5]), "Docs has 5 items")
        let reordered = entry(format: "%2$#@n@ у %@", valueType: "lld", variants: variants)
        XCTAssertEqual(arguments(reordered), [1: .object, 2: .longLong])
        XCTAssertEqual(format(reordered, ["Docs", 5]), "5 items у Docs")
        // A reference does not move them on: after "%1$#@n@" a conversion reads the first argument again.
        let number = ["one": "%1$lld item", "other": "%1$lld items"]
        let again = entry(format: "%1$#@n@ of %lld", valueType: "lld", variants: number)
        XCTAssertEqual(arguments(again), [1: .longLong])
        XCTAssertEqual(format(again, [5, 7]), "5 items of 5")
        // So "%1$#@n@ for %@" reads the number as an object, and `String(format:)` crashes.
        XCTAssertNil(arguments(entry(format: "%1$#@n@ for %@", valueType: "lld", variants: number)))
    }

    func testRejectsArgumentsAboveADoubleOnlyVariantsReadExceptOnArm64() {
        // Foundation steps over the arguments below a reference's, and below the format key's, as integers unless the
        // format key reads them. Above a double, x86_64 then reads 0, the double, or memory past the arguments; arm64,
        // where every argument takes one 8-byte slot, reads the right one.
        let m = variable(["one": "%d m", "other": "%d ms"])
        let k = variable(valueType: "f", ["one": "%.1f k", "other": "%.1f ks"])
        let c = variable(["one": "%2$d c %3$.1f", "other": "%2$d cs %3$.1f"])
        func entryWithVariables(_ format: String, _ variant: String) -> [AnyHashable: Any] {
            var entry = self.entry(format: format, variants: ["one": variant, "other": variant])
            entry["m"] = m
            entry["k"] = k
            entry["c"] = c
            return entry
        }
        let misread: [(entry: [AnyHashable: Any], arguments: [CVarArg], text: String)] = [
            (entryWithVariables("%#@n@", "%d %.1f a %#@m@"), [2, 1.5, 3], "2 1.5 a 3 ms"),
            (entryWithVariables("%#@n@", "%d %.1f a %3$#@m@"), [2, 1.5, 3], "2 1.5 a 3 ms"),
            (entryWithVariables("%#@n@", "%1$d %2$.1f a %3$#@m@"), [2, 1.5, 3], "2 1.5 a 3 ms"),
            (entryWithVariables("%#@n@", "%d a %#@k@ b %#@m@"), [2, 1.5, 3], "2 a 1.5 ks b 3 ms"),
            // x86_64 reads (null) for "%3$@".
            (entryWithVariables("%#@n@ %3$@", "%d %.1f items"), [3, 1.5, "kg"], "3 1.5 items kg"),
            // A conversion also knows the arguments its own string reads, but not those only nested variants read:
            // with c "%2$d c %3$.1f", x86_64 reads 0 for "%4$d" and (null) for "%4$@".
            (entryWithVariables("%#@n@", "%1$d a %2$#@c@ b %4$d"), [7, 2, 2.5, 9], "7 a 2 cs 2.5 b 9"),
            (entryWithVariables("%#@n@", "%1$d a %2$#@c@ b %4$@"), [7, 2, 2.5, "z"], "7 a 2 cs 2.5 b z")
        ]
        for test in misread {
            #if arch(arm64)
            XCTAssertNotNil(arguments(test.entry), test.text)
            XCTAssertEqual(format(test.entry, test.arguments), test.text)
            #else
            XCTAssertNil(arguments(test.entry), test.text)
            #endif
        }
        var nested = entry(variants: ["one": "%1$d a %2$#@c@", "other": "%1$d a %2$#@c@"])
        nested["c"] = variable(["one": "%2$d c %3$.1f %4$d", "other": "%2$d cs %3$.1f %4$d"])
        XCTAssertEqual(arguments(nested), [1: .int, 2: .int, 3: .double, 4: .int])
        XCTAssertEqual(format(nested, [7, 2, 2.5, 9]), "7 a 2 cs 2.5 9")
        // It steps over a double the format key reads, and a variant's conversions read their arguments in order.
        let catalog = entry(format: "%.1f km, %2$#@n@", valueType: "lld", variants: ["one": "%2$lld stop", "other": "%2$lld stops"])
        XCTAssertEqual(arguments(catalog), [1: .double, 2: .longLong])
        XCTAssertEqual(format(catalog, [2.5, 3]), "2.5 km, 3 stops")
        let conversions = entry(variants: ["one": "%d file, %.1f MB, %d folders", "other": "%d files, %.1f MB, %d folders"])
        XCTAssertEqual(arguments(conversions), [1: .int, 2: .double, 3: .int])
        XCTAssertEqual(format(conversions, [3, 1.5, 2]), "3 files, 1.5 MB, 2 folders")
    }

    func testRejectsReferenceCycles() {
        // Foundation recurses until it crashes.
        let selfReference: [AnyHashable: Any] = ["NSStringLocalizedFormatKey": "%#@a@",
                                                 "a": variable(["other": "%#@a@"])]
        let twoStep: [AnyHashable: Any] = ["NSStringLocalizedFormatKey": "%#@a@",
                                           "a": variable(["other": "%2$#@b@"]),
                                           "b": variable(["other": "%1$#@a@"])]
        XCTAssertNil(arguments(selfReference))
        XCTAssertNil(arguments(twoStep))
    }

    /// `v0` → `v1` → … → `%1$d`, each variable referencing the next one `width` times.
    private func chain(depth: Int, width: Int = 1) -> [AnyHashable: Any] {
        var entry: [AnyHashable: Any] = ["NSStringLocalizedFormatKey": "%#@v0@"]
        for level in 0..<depth {
            let variant = level == depth - 1 ? "%1$d" : Array(repeating: "%1$#@v\(level + 1)@", count: width).joined(separator: " ")
            entry["v\(level)"] = variable(["other": variant])
        }
        return entry
    }

    func testRejectsExponentialExpansion() {
        // Each level expands the next one 4 times, so the text Foundation builds grows exponentially with depth.
        XCTAssertEqual(arguments(chain(depth: 3, width: 4)), [1: .int])
        XCTAssertNil(arguments(chain(depth: 8, width: 4)))
    }

    func testRejectsDeepNesting() {
        // Foundation expands nested references recursively and overflows a secondary thread's stack at about 100 levels.
        XCTAssertEqual(arguments(chain(depth: 10)), [1: .int])
        XCTAssertEqual(format(chain(depth: 10), [5]), "5")
        XCTAssertNil(arguments(chain(depth: 11)))
        XCTAssertNil(arguments(chain(depth: 5_000)))
    }

    /// `v1` → `v2` → … → `%1$d`, the format key referencing the variables at `levels` in that order.
    private func chain(depth: Int, referencing levels: [Int]) -> [AnyHashable: Any] {
        var entry: [AnyHashable: Any] = ["NSStringLocalizedFormatKey": levels.map { "%1$#@v\($0)@" }.joined(separator: " ")]
        for level in 1...depth {
            entry["v\(level)"] = variable(["other": level == depth ? "%1$d" : "%1$#@v\(level + 1)@"])
        }
        return entry
    }

    func testRejectsDeepNestingReachedThroughShorterPaths() {
        // The format key references the chain from its deep end up, 9 variables at a time, so each variable is first
        // expanded through a short path. Foundation still nests the whole chain under `v1`.
        XCTAssertNil(arguments(chain(depth: 150, referencing: Array(stride(from: 150, through: 1, by: -9)) + [1])))
        XCTAssertEqual(arguments(chain(depth: 10, referencing: [10, 1])), [1: .int])
        XCTAssertNil(arguments(chain(depth: 11, referencing: [11, 1])))
    }

    func testReadsBoundedText() {
        // 100 references expand a variable at 100 arguments, reading its 6 variants each time: 60,000 characters.
        let variants = Dictionary(uniqueKeysWithValues: ["zero", "one", "two", "few", "many", "other"].map {
            ($0, String(repeating: "x", count: 98) + "%d")
        })
        let format = (1...100).map { "%\($0)$#@n@" }.joined()
        XCTAssertNil(arguments(entry(format: format, variants: variants)))
        XCTAssertEqual(arguments(entry(format: (1...10).map { "%\($0)$#@n@" }.joined(), variants: variants))?.count, 10)
    }

    func testReadsBoundedStrings() {
        // Empty variants add no text, yet referenced at 20 arguments, a variable's 100 variants are read 20 times.
        let variants = Dictionary(uniqueKeysWithValues: (0..<100).map { ("v\($0)", "") })
        XCTAssertNil(arguments(entry(format: (1...20).map { "%\($0)$#@n@" }.joined(), variants: variants)))
        XCTAssertEqual(arguments(entry(format: (1...5).map { "%\($0)$#@n@" }.joined(), variants: variants))?.count, 5)
        // More variants than an entry may read.
        XCTAssertNil(arguments(entry(variants: Dictionary(uniqueKeysWithValues: (0..<2_000).map { ("v\($0)", "") }))))
    }

    func testRejectsPositionsFoundationCannotFormat() {
        // The variant's `%d` reads the argument after its reference's: past `Int.max` it would trap.
        XCTAssertNil(arguments(entry(format: "%9223372036854775807$#@n@", variants: ["other": "%d files"])))
        XCTAssertNil(arguments(entry(format: "%9223372036854775807$#@n@", variants: ["other": "x %#@n@"])))
        XCTAssertNil(arguments(entry(format: "%128$#@n@", variants: ["other": "files"])))
        XCTAssertEqual(arguments(entry(format: "%127$#@n@", variants: ["other": "files"])), [127: .int])
    }

    func testRejectsEntryVaryingByDevice() {
        // Foundation returns the device's variant instead of the format key, and formats it with the app's arguments.
        var entry = self.entry(variants: ["other": "%d items"])
        entry["NSStringDeviceSpecificRuleType"] = ["iphone": "%@ %@ %@", "mac": "%@ %@ %@", "other": "%@ %@ %@"]
        XCTAssertNil(arguments(entry))
        XCTAssertNil(arguments(["NSStringLocalizedFormatKey": "Hello", "NSStringDeviceSpecificRuleType": ["other": "%@ %@ %@"]]))
        XCTAssertTrue(PluralsFormatValidator.sanitized(["greeting": entry]).isEmpty)
    }

    func testBundledEntryVaryingByDeviceReadsWhatEveryVariantReads() {
        // Xcode compiles a string varying by device and plural to device variants with their own format key.
        let device: [String: Any] = ["NSStringLocalizedFormatKey": "%#@value@",
                                     "value": variable(valueType: "lld", ["one": "%lld file in %@", "other": "%lld files in %@"])]
        let bundled: [AnyHashable: Any] = ["NSStringDeviceSpecificRuleType": ["iphone": device, "mac": device]]
        XCTAssertEqual(PluralsFormatValidator.bundledSignature(of: bundled)?.arguments, [1: .longLong, 2: .object])
        let strings: [AnyHashable: Any] = ["NSStringDeviceSpecificRuleType": ["iphone": "Tap %@", "other": "Click %@"]]
        XCTAssertEqual(PluralsFormatValidator.bundledSignature(of: strings)?.arguments, [1: .object])
        // Which variant Foundation returns depends on the device.
        let differing: [AnyHashable: Any] = ["NSStringDeviceSpecificRuleType": ["iphone": "Tap %@", "mac": "Click %d"]]
        XCTAssertNil(PluralsFormatValidator.bundledSignature(of: differing))
        var withFormatKey = entry(valueType: "lld", variants: ["other": "%lld files"])
        withFormatKey["NSStringDeviceSpecificRuleType"] = ["iphone": device]
        XCTAssertNil(PluralsFormatValidator.bundledSignature(of: withFormatKey))
        XCTAssertNil(PluralsFormatValidator.bundledSignature(of: ["NSStringDeviceSpecificRuleType": ["iphone": "%#@n@"]]))
        XCTAssertEqual(PluralsFormatValidator.bundledSignature(of: entry(variants: ["other": "%d items"]))?.arguments, [1: .int])
    }

    func testXcstringsPluralWithPositionalVariantsHasASignature() {
        // The value type comes from the variants: "%1$lld" is a `lld` too.
        let json = """
        {"sourceLanguage": "en", "version": "1.0", "strings": {"files": {"localizations": {"de": {"variations": {"plural": {
            "one": {"stringUnit": {"state": "translated", "value": "%1$lld Datei"}},
            "other": {"stringUnit": {"state": "translated", "value": "%1$lld Dateien"}}}}}}}}}
        """
        let plurals = XcstringsParser.parse(data: Data(json.utf8), localization: "de").plurals
        let entry = plurals?["files"] as? [AnyHashable: Any]
        XCTAssertEqual(entry.flatMap { arguments($0) }, [1: .longLong])
    }

    /// The entry `XcstringsParser` makes of `key` varying by plural in `localization`; `variants` maps each language to its variants.
    private func xcstringsEntry(key: String = "files", localization: String = "de", _ variants: [String: [String: String]]) -> [AnyHashable: Any]? {
        let localizations = variants.mapValues { variants -> [String: Any] in
            ["variations": ["plural": variants.mapValues { ["stringUnit": ["state": "translated", "value": $0]] }]]
        }
        let json: [String: Any] = ["sourceLanguage": "en", "version": "1.0", "strings": [key: ["localizations": localizations]]]
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return XcstringsParser.parse(data: data, localization: localization).plurals?[key] as? [AnyHashable: Any]
    }

    private func valueType(_ entry: [AnyHashable: Any]?, of name: String = "files") -> String? {
        return (entry?[name] as? [AnyHashable: Any])?["NSStringFormatValueTypeKey"] as? String
    }

    func testXcstringsPluralWhoseNumberIsALaterArgument() {
        // Xcode compiles "%@ has %lld files" to a format key referencing argument 2, and positions the variants' conversions.
        let entry = xcstringsEntry(["en": ["one": "%@ has %lld file", "other": "%@ has %lld files"],
                                    "de": ["one": "%@ hat eine Datei", "other": "%@ hat %lld Dateien"]])
        XCTAssertEqual(entry?["NSStringLocalizedFormatKey"] as? String, "%2$#@files@")
        XCTAssertEqual(valueType(entry), "lld")
        let variable = entry?["files"] as? [AnyHashable: Any]
        XCTAssertEqual(variable?["one"] as? String, "%1$@ hat eine Datei")
        XCTAssertEqual(variable?["other"] as? String, "%1$@ hat %2$lld Dateien")
        XCTAssertEqual(entry.flatMap { arguments($0) }, [1: .object, 2: .longLong])
        XCTAssertEqual(entry.map { format($0, ["Bob", 5]) }, "Bob hat 5 Dateien")
        XCTAssertEqual(entry.map { format($0, ["Bob", 1]) }, "Bob hat eine Datei")

        let positioned = xcstringsEntry(["de": ["one": "%1$@ hat eine Datei", "other": "%1$@ hat %2$lld Dateien"]])
        XCTAssertEqual(positioned?["NSStringLocalizedFormatKey"] as? String, "%2$#@files@")
        XCTAssertEqual((positioned?["files"] as? [AnyHashable: Any])?["other"] as? String, "%1$@ hat %2$lld Dateien")
        XCTAssertEqual(positioned.flatMap { arguments($0) }, [1: .object, 2: .longLong])
    }

    func testXcstringsPluralValueTypeIsTheConversionReadingTheNumber() {
        // Letters after a conversion are text: "%lld件" reads a `lld`.
        XCTAssertEqual(valueType(xcstringsEntry(localization: "ja", ["ja": ["other": "%lld件のファイル"]])), "lld")
        let distance = xcstringsEntry(["de": ["one": "%.1f km", "other": "%.1f km"]])
        XCTAssertEqual(valueType(distance), "f")
        XCTAssertEqual(distance.flatMap { arguments($0) }, [1: .double])
        XCTAssertEqual(valueType(xcstringsEntry(["de": ["one": "Eine Datei", "other": "%d Dateien"]])), "d")
    }

    func testXcstringsPluralWithoutTheNumberTakesItFromTheSourceLanguageOrTheKey() {
        // Xcode compiles the bundled entry from the source language's variants, which print the number.
        let fromSource = xcstringsEntry(["en": ["one": "%lld file", "other": "%lld files"], "de": ["one": "Eine Datei", "other": "Dateien"]])
        XCTAssertEqual(fromSource.flatMap { arguments($0) }, [1: .longLong])
        let fromKey = xcstringsEntry(key: "%lld files", ["de": ["one": "Eine Datei", "other": "Dateien"]])
        XCTAssertEqual(fromKey.flatMap { arguments($0) }, [1: .longLong])
        XCTAssertEqual(xcstringsEntry(["de": ["other": "Dateien"]]).flatMap { arguments($0) }, [1: .int], "\"u\" if unknown")
    }

    /// The plural entries `XliffDictionaryParser` reads from a `.stringsdict` file's trans-units, by id.
    private func xliffPlurals(_ units: [String: String]) -> [AnyHashable: Any] {
        let transUnits: [[String: Any]] = units.map { ["XMLParserAttributesKey": ["id": $0.key], "target": ["XMLParserTextKey": $0.value]] }
        let file: [AnyHashable: Any] = ["XMLParserAttributesKey": ["original": "en.lproj/Localizable.stringsdict"],
                                        "body": ["trans-unit": transUnits]]
        return XliffDictionaryParser.parse(xliffDict: ["xliff": ["file": [file]]]).1
    }

    func testXliffPluralReadsTheNumberAsItsVariantsDo() {
        // XLIFF has no value types: "u" would read an int where the variants read a long.
        let plurals = xliffPlurals(["/files:dict/NSStringLocalizedFormatKey:dict/:string": "%@ hat %#@n@",
                                    "/files:dict/n:dict/one:dict/:string": "eine Datei",
                                    "/files:dict/n:dict/other:dict/:string": "%ld Dateien"])
        let entry = PluralsFormatValidator.sanitized(plurals)["files"] as? [AnyHashable: Any]
        XCTAssertEqual(valueType(entry, of: "n"), "ld")
        XCTAssertEqual(entry.flatMap { arguments($0) }, [1: .object, 2: .long])
        XCTAssertEqual(entry.map { format($0, ["Bob", 5]) }, "Bob hat 5 Dateien")

        let noNumber = xliffPlurals(["/files:dict/NSStringLocalizedFormatKey:dict/:string": "%#@n@",
                                     "/files:dict/n:dict/other:dict/:string": "Dateien"])
        XCTAssertEqual(valueType(noNumber["files"] as? [AnyHashable: Any], of: "n"), "u")
    }

    func testSanitizedKeepsEntriesWithASignature() {
        let plurals: [AnyHashable: Any] = [
            "good": entry(variants: ["other": "%d items"]),
            "bad": entry(variants: ["other": "%@ items"])
        ]
        XCTAssertEqual(Set(PluralsFormatValidator.sanitized(plurals).keys), ["good"])
        XCTAssertEqual(PluralsFormatValidator.validated(plurals).signatures["good"], FormatSignature("%d"))
        XCTAssertNil(PluralsFormatValidator.validated(plurals).signatures["bad"])
    }

    func testSanitizedLeavesOutVariablesTheFormatKeyDoesNotReach() {
        // Foundation never reads `unused`, but key detection reads every variable's variants.
        var entry = self.entry(variants: ["one": "%d item", "other": "%d items"])
        entry["unused"] = variable(["other": "Seite %20000000$d"])
        entry["NSStringFormatValueTypeKey"] = "u"
        let sanitized = PluralsFormatValidator.sanitized(["k": entry])["k"] as? [AnyHashable: Any]
        XCTAssertEqual(Set(sanitized?.keys.compactMap { $0 as? String } ?? []), ["NSStringLocalizedFormatKey", "n"])
        XCTAssertEqual(sanitized.flatMap { arguments($0) }, [1: .int])
        let nested = PluralsFormatValidator.sanitized(["k": nestedEntry])["k"] as? [AnyHashable: Any]
        XCTAssertEqual(Set(nested?.keys.compactMap { $0 as? String } ?? []), ["NSStringLocalizedFormatKey", "arg1", "arg2"])
    }
}
