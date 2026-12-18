//
//  PluralsFormatValidator.swift
//  CrowdinSDK
//

import Foundation

/// Reads the arguments a `.stringsdict` entry makes `String(format:)` read: those of its format key, and those of
/// the variants of every variable it references. Foundation formats the variant it picks with the app's arguments too.
enum PluralsFormatValidator {
    private static let formatKey = "NSStringLocalizedFormatKey"
    private static let valueTypeKey = "NSStringFormatValueTypeKey"
    private static let specTypeKey = "NSStringFormatSpecTypeKey"
    private static let deviceRuleKey = "NSStringDeviceSpecificRuleType"

    /// Arguments `entry` makes `String(format:)` read. `nil` if the entry is malformed, varies by device, references
    /// a variable that is missing or has no number type, has a variant with a reference of its own, or reads one
    /// argument as two types.
    static func signature(of entry: Any) -> FormatSignature? {
        guard let dictionary = entry as? [AnyHashable: Any],
              dictionary[deviceRuleKey] == nil,
              let format = dictionary[formatKey] as? String,
              let formatScan = FormatSignature.scan(format, referencesReadArguments: true) else { return nil }
        var signature = formatScan.signature
        var numbers = [(slot: Int, argument: FormatSignature.Argument)]()
        for reference in formatScan.references {
            guard let variable = variable(dictionary[reference.name]) else { return nil }
            numbers.append((reference.slot, variable.number))
            for variant in variable.variants {
                // Placeholders without a position in a variant start at its reference's argument.
                guard let scan = FormatSignature.scan(variant, referencesReadArguments: true, firstSequentialSlot: reference.slot),
                      scan.references.isEmpty,
                      signature.formUnion(scan.signature) else { return nil }
            }
        }
        // A reference reads the number that picks the variant.
        for number in numbers {
            if let read = signature.arguments[number.slot] {
                // Variants usually read the number too. An integer read at either size picks the same variant: XLIFF
                // has no value types, so a downloaded variable reads "u" where its variants read "%lld".
                guard read == number.argument || (read.isInteger && number.argument.isInteger) else { return nil }
            } else if !signature.add(number.argument, at: number.slot) {
                return nil
            }
        }
        return signature
    }

    /// Signature of an entry the app ships. An entry that varies by device gives Foundation one device's variant
    /// instead of its format key, so it has a signature only if every variant, and the format key if any, reads
    /// the same arguments.
    static func bundledSignature(of entry: Any) -> FormatSignature? {
        guard var dictionary = entry as? [AnyHashable: Any] else { return nil }
        guard let devices = dictionary.removeValue(forKey: deviceRuleKey) else { return signature(of: dictionary) }
        guard let variants = devices as? [AnyHashable: Any], !variants.isEmpty else { return nil }
        var signatures = variants.values.map { variant -> FormatSignature? in
            guard let string = variant as? String else { return signature(of: variant) }
            // Which variables a reference in it would read is unknown.
            return string.contains("#@") ? nil : FormatSignature(string)
        }
        if dictionary[formatKey] != nil {
            signatures.append(signature(of: dictionary))
        }
        guard let first = signatures.first, let signature = first, signatures.allSatisfy({ $0 == signature }) else { return nil }
        return signature
    }

    /// A referenced variable's number type and variants; `nil` unless it is a dictionary with a number value type
    /// and only string values. Foundation crashes on other shapes, or reads no argument without a value type.
    private static func variable(_ variable: Any?) -> (number: FormatSignature.Argument, variants: [String])? {
        guard let variable = variable as? [AnyHashable: Any],
              let valueType = variable[valueTypeKey] as? String,
              let number = FormatSignature.Argument(valueType: valueType) else { return nil }
        var variants = [String]()
        for (key, value) in variable {
            guard let variant = value as? String else { return nil }
            if let key = key as? String, key == specTypeKey || key == valueTypeKey { continue }
            variants.append(variant)
        }
        return (number, variants)
    }
}
