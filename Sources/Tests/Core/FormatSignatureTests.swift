//
//  FormatSignatureTests.swift
//  CrowdinSDK-Unit-Core_Tests
//
//  CWE-134: the arguments a format string reads, from an allow-list of `%` sequences.
//

import XCTest
@testable import CrowdinSDK

class FormatSignatureTests: XCTestCase {
    private func arguments(_ format: String) -> [Int: FormatSignature.Argument]? {
        return FormatSignature(format)?.arguments
    }

    /// What `long`, `size_t` and `ptrdiff_t` are read as: 64-bit, or 32-bit on watchOS's arm64_32.
    private let long: FormatSignature.Argument = MemoryLayout<Int>.size == 8 ? .int64 : .int32

    func testReadsArgumentsByPosition() {
        XCTAssertEqual(arguments("Hello %@, you have %d messages"), [1: .object, 2: .int32])
        XCTAssertEqual(arguments("%2$@ has %1$d messages"), [1: .int32, 2: .object])
        XCTAssertEqual(FormatSignature("Hello %@, you have %d messages"), FormatSignature("%2$d Nachrichten für %1$@"))
        XCTAssertEqual(arguments("%1$@ %1$@"), [1: .object])
    }

    func testPlainTextReadsNothing() {
        XCTAssertEqual(FormatSignature("Settings"), .empty)
        XCTAssertEqual(FormatSignature(""), .empty)
        XCTAssertEqual(FormatSignature("🎉"), .empty)
    }

    func testLiteralPercentReadsNothing() {
        XCTAssertEqual(arguments("Progress: 100%%"), [:])
        XCTAssertEqual(arguments("100%% done: %@"), [1: .object])
        XCTAssertEqual(arguments("%%%"), [:])
        // Foundation drops a trailing "%" and reads nothing for it.
        XCTAssertEqual(String(format: "Akku 100 %"), "Akku 100 ")
        XCTAssertEqual(arguments("Akku 100 %"), [:])
        XCTAssertEqual(arguments("100%"), [:])
    }

    func testEscapedPercentDoesNotHideConversions() {
        // "%%%d" is a literal "%" followed by "%d".
        XCTAssertEqual(arguments("%%%d %%%d"), [1: .int32, 2: .int32])
        XCTAssertEqual(arguments("Score: %%%@"), [1: .object])
    }

    func testReadsFlagsWidthPrecisionAndLength() {
        XCTAssertEqual(arguments("%-10@|%5.2f|%+d|%#x|%lld|%05d|%1.3lf|% d|🎉 %@"),
                       [1: .object, 2: .double, 3: .int32, 4: .int32, 5: .int64, 6: .int32, 7: .double, 8: .int32, 9: .object])
        // "100% done" is "100", "% d" and "one".
        XCTAssertEqual(arguments("100% done"), [1: .int32])
    }

    func testConversionsReadingTheSameTypeMatch() {
        let sameType = [("%d", "%i"), ("%d", "%x"), ("%d", "%hhd"), ("%d", "%c"), ("%d", "%C"),
                        ("%ld", "%lu"), ("%lld", "%qd"), ("%f", "%lf"), ("%f", "%G"), ("%D", "%U"),
                        // Two integer sizes: 32-bit and 64-bit.
                        ("%ld", "%zd"), ("%ld", "%td"), ("%ld", "%D"), ("%lld", "%jd")]
        for (format, other) in sameType {
            XCTAssertEqual(FormatSignature(format), FormatSignature(other), "\(format) vs \(other)")
        }
        // `long` is as wide as a pointer, so `%ld` reads what `%lld` reads only on a 64-bit platform.
        XCTAssertEqual(FormatSignature("%ld"), FormatSignature(MemoryLayout<Int>.size == 8 ? "%lld" : "%d"))
    }

    func testLongSizedIntegersAreAsWideAsAPointer() {
        // On watchOS's arm64_32, `long`, `size_t` and `ptrdiff_t` are 32-bit: a translation reading `%lld` there,
        // where the app's string reads `%ld`, would read 64 bits of a 32-bit argument.
        for format in ["%ld", "%lu", "%lx", "%zd", "%zu", "%td", "%D", "%O", "%U"] {
            XCTAssertEqual(arguments(format), [1: long], format)
        }
        for format in ["%lld", "%llu", "%qd", "%qu", "%jd", "%ju"] {
            XCTAssertEqual(arguments(format), [1: .int64], format)
        }
        XCTAssertEqual(FormatSignature.Argument(valueType: "ld"), long)
        XCTAssertEqual(FormatSignature.Argument(valueType: "zu"), long)
        XCTAssertEqual(FormatSignature.Argument(valueType: "lld"), .int64)
        XCTAssertEqual(MemoryLayout<CLong>.size, MemoryLayout<Int>.size)
    }

    func testConversionsReadingDifferentTypesDiffer() {
        let formats = ["%@", "%d", "%lld", "%f", "%s", "%p"]
        for (index, format) in formats.enumerated() {
            for other in formats[(index + 1)...] {
                XCTAssertNotEqual(FormatSignature(format), FormatSignature(other), "\(format) vs \(other)")
            }
        }
    }

    func testRejectsSequencesOutsideTheAllowList() {
        let formats = [
            // Width or precision read from an argument.
            "%*d", "%.*f", "%1$*2$d",
            // `%n` writes to memory; Foundation crashes on `%P` and `%S`.
            "%n", "%N", "%P", "%S", "%lP", "%1$S",
            // Lengths outside the allow-list.
            "%lc", "%ls", "%Lf", "%Ld", "%hf", "%l@", "%lp",
            // Modifiers Foundation reads in any order or repeated.
            "%lllp", "%llld", "%hhhp", "%lllx", "%l+p", "%5-p", "%l5p", "%1.2.3f",
            // Foundation prints these as is, but they are not allow-listed.
            "%'d", "%y", "%B", "50 % Rabatt", "%5%d", "% %d", "100 % ",
            // `#` on `%@`: Foundation reads `%#@` as a reference where it can.
            "%#@ @", "%#@a%p%p@", "%#@a%x%x%x@", "%1$#@a%p@", "%-#@name@",
            // Malformed positions.
            "%0$d", "%+1$d", "%1$2$d", "%l1$d", "%99999999999999999999$d",
            // Width and precision that make `String(format:)` allocate gigabytes.
            "%1000d", "%.1000f", "%999999999@", "%99999999d", "%.99999999f"
        ]
        for format in formats {
            XCTAssertNil(FormatSignature(format), format)
        }
    }

    func testReadsUppercaseConversionsFoundationSupports() {
        XCTAssertEqual(arguments("%X %E %G %A %F"), [1: .int32, 2: .double, 3: .double, 4: .double, 5: .double])
        XCTAssertEqual(arguments("%D %O %U %C"), [1: long, 2: long, 3: long, 4: .int32])
    }

    func testOnlyAllowListedConversionLettersHaveASignature() {
        // Foundation crashes on `%P` and `%S`, writes memory for `%n`, and prints unknown letters as is.
        let allowed = Set("aAcCdDeEfFgGioOpsuUxX")
        let letters = (UInt8(ascii: "A")...UInt8(ascii: "Z")).map { Character(UnicodeScalar($0)) }
            + (UInt8(ascii: "a")...UInt8(ascii: "z")).map { Character(UnicodeScalar($0)) }
        for letter in letters {
            let format = "Items: %\(letter)"
            if allowed.contains(letter) {
                XCTAssertEqual(FormatSignature(format)?.arguments.count, 1, format)
            } else {
                XCTAssertNil(FormatSignature(format), format)
            }
        }
    }

    func testPositionsFoundationCannotFormatHaveNoSignature() {
        // Above position 127 formatting fails and `String(format:)` crashes, even for a reference a plain string
        // prints as is: such a translation would read no arguments and replace any string.
        XCTAssertEqual(arguments("%127$d"), [127: .int32])
        XCTAssertEqual(arguments(String(repeating: "%d", count: 127))?.count, 127)
        for format in ["%128$d", "%999999999$d", "Hallo %128$#@n@", "Hallo %128$#@n@ %@", String(repeating: "%d", count: 128)] {
            XCTAssertNil(FormatSignature(format), format)
        }
        XCTAssertFalse(canReplace("Hallo %128$#@n@ %@", bundled: "Hello %@"))
        XCTAssertNil(FormatSignature.scan("%#@n@", referencesReadArguments: true, firstSequentialSlot: Int.max))
    }

    func testRejectsMixedPositionedAndUnpositionedConversions() {
        XCTAssertNil(FormatSignature("%1$d %d"))
        XCTAssertNil(FormatSignature("%d %1$d"))
    }

    func testRejectsAnArgumentReadAsTwoTypes() {
        XCTAssertNil(FormatSignature("%1$d %1$@"))
    }

    func testPlainStringReferenceReadsNothing() {
        // Without a `.stringsdict` entry Foundation prints `%#@name@` as is.
        XCTAssertEqual(String(format: "a %#@files@ b", 3), "a %#@files@ b")
        XCTAssertEqual(arguments("%#@n@"), [:])
        XCTAssertEqual(arguments("%#@n@ %#@m@"), [:])
        XCTAssertEqual(arguments("%#@n@ %d"), [1: .int32])
        // Foundation still checks a position in it, and fails on one it can't format.
        XCTAssertNil(FormatSignature("%1$#@a@ %2$@"))
    }

    func testReferenceNamesAreIdentifiers() {
        for name in ["a", "name", "a_b", "A1", "_", "9"] {
            XCTAssertEqual(FormatSignature("Items: %#@\(name)@"), .empty, name)
        }
        // Foundation reads `%#@` followed by anything else as a `#`-flagged `%@`.
        let names = [" ", ".", "$", "=", "\"", "-", "#", "'", "ab.", "abc!", "x+", "a b", "a-b", "é", "\u{00A0}", "\u{200B}", "\t"]
        for name in names {
            XCTAssertNil(FormatSignature("Items: %#@\(name)@"), name.debugDescription)
        }
    }

    func testPlainTranslationCannotReplaceAPluralWithTheSameText() {
        // A `.stringsdict` lookup reads the number for `%#@a@`; as a plain string `%@` reads it instead.
        let plural: [AnyHashable: Any] = ["NSStringLocalizedFormatKey": "%#@a@ in %@",
                                          "a": ["NSStringFormatSpecTypeKey": "NSStringPluralRuleType", "NSStringFormatValueTypeKey": "d", "other": "%d items"]]
        let bundled = PluralsFormatValidator.signature(of: plural)
        XCTAssertEqual(bundled?.arguments, [1: .int32, 2: .object])
        for format in ["%#@a@ in %@", "%#@a@%@", "%#@a_1@ %@", "%#@a@ %-3@", "%#@a@ %#@b@ %@"] {
            XCTAssertEqual(arguments(format), [1: .object], format)
            XCTAssertFalse(LocalizedTranslation(value: format, signature: FormatSignature(format)).canReplace(bundled), format)
        }
        XCTAssertNil(FormatSignature("%#@a@ %#@ @"))
    }

    func testStringsdictReferenceReadsTheNextArgument() {
        let scan = FormatSignature.scan("%#@n@ in %@", referencesReadArguments: true)
        XCTAssertEqual(scan?.signature.arguments, [2: .object])
        XCTAssertEqual(scan?.references.map { $0.name }, ["n"])
        XCTAssertEqual(scan?.references.map { $0.slot }, [1])
        // An unpositioned reference takes the next unpositioned argument, whatever the positioned conversions.
        XCTAssertEqual(FormatSignature.scan("%2$@: %#@n@", referencesReadArguments: true)?.references.map { $0.slot }, [1])
        XCTAssertEqual(FormatSignature.scan("%1$@ has %2$#@n@", referencesReadArguments: true)?.references.map { $0.slot }, [2])
        // A variant's unpositioned conversions start at its reference's argument.
        XCTAssertEqual(FormatSignature.scan("%d %ld", referencesReadArguments: true, firstSequentialSlot: 2)?.signature.arguments,
                       [2: .int32, 3: long])
    }

    func testPluralValueTypes() {
        XCTAssertEqual(FormatSignature.Argument(valueType: "d"), .int32)
        XCTAssertEqual(FormatSignature.Argument(valueType: "lu"), long)
        XCTAssertEqual(FormatSignature.Argument(valueType: "lld"), .int64)
        XCTAssertEqual(FormatSignature.Argument(valueType: "f"), .double)
        for valueType in ["@", "s", "p", "c", "Lf", "hf", "5d", "d ", "", "%d", "d\n"] {
            XCTAssertNil(FormatSignature.Argument(valueType: valueType), valueType.debugDescription)
        }
    }

    func testFoundationReadsTheArgumentsTheSignatureNames() {
        XCTAssertEqual(String(format: "%2$d Nachrichten für %1$@", "Alice", 3), "3 Nachrichten für Alice")
        XCTAssertEqual(String(format: "%%%d|%-3@|%5.1f", 7, "a", 1.5), "%7|a|  1.5")
    }

    func testValuesAreAcceptedOnlyAsTheTypesTheirArgumentsAreReadAs() {
        // swiftlint:disable:next force_unwrapping
        let signature = FormatSignature("%f %d %@")!
        XCTAssertTrue(signature.accepts([2.5, 4, "Docs"]))
        XCTAssertTrue(signature.accepts([2.5]), "arguments past the values are not checked")
        // On x86_64 a string passed for the double shifts the arguments after it: `%@` would read 4.
        XCTAssertFalse(signature.accepts(["Docs", 4, "x"]))
        XCTAssertFalse(signature.accepts([2.5, 4.0, "Docs"]))
        XCTAssertFalse(signature.accepts([2.5, 4, 5]))
        XCTAssertFalse(FormatSignature("%s")?.accepts(["Bob"]) ?? true)
        XCTAssertFalse(FormatSignature("%p")?.accepts([0]) ?? true)
    }

    // MARK: - Translations

    private func canReplace(_ translation: String, bundled: String) -> Bool {
        return LocalizedTranslation(value: translation, signature: FormatSignature(translation)).canReplace(FormatSignature(bundled))
    }

    func testTranslationMustReadTheBundledArguments() {
        let bundled = "Hello %@, you have %d messages"
        XCTAssertTrue(canReplace("Hallo %@, du hast %d Nachrichten", bundled: bundled))
        XCTAssertTrue(canReplace("%2$d Nachrichten für %1$@", bundled: bundled))
        XCTAssertTrue(canReplace("Hallo %@", bundled: bundled), "leaves the last argument unread")
        XCTAssertTrue(canReplace("Hallo %1$@", bundled: bundled), "leaves the last argument unread")
        XCTAssertFalse(canReplace("%2$d Nachrichten", bundled: bundled), "skips the first argument")
        XCTAssertFalse(canReplace("%d Nachrichten", bundled: bundled), "reads the first argument as another type")
        XCTAssertFalse(canReplace("Hallo %@ %x %x %x %x %x %x", bundled: bundled), "reads past the arguments")
        XCTAssertFalse(canReplace("Hallo %@ %@ %@ %@ %@", bundled: bundled), "reads past the arguments")
        XCTAssertFalse(canReplace("Hallo %d, du hast %@ Nachrichten", bundled: bundled), "reads them as other types")
        XCTAssertFalse(canReplace("Hallo %@, du hast %*d Nachrichten", bundled: bundled), "outside the allow-list")
    }

    func testTranslationReadingPastTheArgumentsBehindEscapesOrFlagsCannotReplace() {
        XCTAssertFalse(canReplace("%%%d %%%d %%%d %%%d %%%d %%%d", bundled: "Hello %@"))
        for translation in ["%#x %#x %#x", "% x % x % x", "%-+x %-+x %-+x"] {
            XCTAssertEqual(arguments(translation), [1: .int32, 2: .int32, 3: .int32], translation)
            XCTAssertFalse(canReplace(translation, bundled: "%d"), translation)
        }
    }

    func testTranslationReadingAnArgumentAsAnotherTypeCannotReplace() {
        // `%@` dereferences a number; a number, `%s` or `%p` conversion leaks or dereferences an object's address.
        XCTAssertFalse(canReplace("Score: %@", bundled: "Score: %d"))
        XCTAssertFalse(canReplace("Score: %%%@", bundled: "Score: %d"))
        XCTAssertFalse(canReplace("Progress: %@", bundled: "Progress: %f"))
        XCTAssertFalse(canReplace("Score: %x", bundled: "Score: %@"))
        XCTAssertFalse(canReplace("id=%s", bundled: "id=%@"))
        XCTAssertFalse(canReplace("id=%s", bundled: "id=%d"))
        XCTAssertFalse(canReplace("ptr=%p", bundled: "ptr=%@"))
        XCTAssertFalse(canReplace("ptr=%p", bundled: "ptr=%d"))
        XCTAssertTrue(canReplace("ID: %s", bundled: "id=%s"))
        XCTAssertTrue(canReplace("Pointer: %p", bundled: "ptr=%p"))
    }

    func testTranslationReadingNoArgumentsCanReplaceAnyString() {
        XCTAssertTrue(canReplace("Dateien löschen", bundled: "Delete %d files"))
        XCTAssertTrue(canReplace("Rabais de 50 %", bundled: "50% off"))
        // "% n" is outside the allow-list, so the bundled string has no signature.
        XCTAssertNil(FormatSignature("Save 50% now"))
        XCTAssertTrue(canReplace("Économisez 50%", bundled: "Save 50% now"))
        XCTAssertFalse(canReplace("Économisez %@", bundled: "Save 50% now"))
    }
}
