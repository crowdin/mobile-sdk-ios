//
//  PluralsFormatValidator.swift
//  CrowdinSDK
//

import Foundation

/// Reads the arguments a `.stringsdict` entry makes `String(format:)` read. Foundation formats the variants
/// with the app's arguments too, so an entry's signature covers its format key and every variant of every
/// variable it references, nested ones included.
enum PluralsFormatValidator {
    private static let formatKey = "NSStringLocalizedFormatKey"
    private static let valueTypeKey = "NSStringFormatValueTypeKey"
    private static let specTypeKey = "NSStringFormatSpecTypeKey"
    private static let deviceRuleKey = "NSStringDeviceSpecificRuleType"

    /// Caps the text expanded from references: Foundation expands every `%#@name@` occurrence,
    /// so nested references grow exponentially and hang `String(format:)`. Also caps the text read to validate an entry.
    private static let maxExpandedLength = 50_000

    /// Caps the strings read to validate an entry: an empty variant adds no text, yet is read again at every
    /// argument its variable is referenced at.
    private static let maxScannedStrings = 1_000

    /// Caps nested references: Foundation expands them recursively and overflows the stack of a secondary
    /// thread at about 100 levels.
    private static let maxNesting = 10

    /// Whether Foundation reads an argument wrongly after stepping over a double it doesn't know of as an integer.
    /// On arm64 every argument takes one 8-byte slot, so it lands right; on x86_64 a double is passed apart from
    /// integers, so it doesn't. Other architectures aren't checked, so they're treated as x86_64.
    private static let misreadsArgumentsAboveUnknownDoubles: Bool = {
        #if arch(arm64)
        return false
        #else
        return true
        #endif
    }()

    private typealias Definition = (argument: FormatSignature.Argument, variants: [String])

    /// Entries of `plurals` that have a signature, without the variables their format keys don't reach. Foundation
    /// crashes or hangs on the other entries whatever the arguments. It never reads those variables, but key
    /// detection reads every variable's variants, so their text is left out too.
    static func sanitized(_ plurals: [AnyHashable: Any]) -> [AnyHashable: Any] {
        return validated(plurals).plurals
    }

    /// `sanitized(_:)`, and the signature of each entry it keeps, by key.
    static func validated(_ plurals: [AnyHashable: Any]) -> (plurals: [AnyHashable: Any], signatures: [AnyHashable: FormatSignature]) {
        var sanitized = [AnyHashable: Any]()
        var signatures = [AnyHashable: FormatSignature]()
        for (key, entry) in plurals {
            guard let dictionary = entry as? [AnyHashable: Any], let reading = reading(entry) else { continue }
            sanitized[key] = dictionary.filter {
                guard let name = $0.key as? String else { return false }
                return name == formatKey || reading.variables.contains(name)
            }
            signatures[key] = reading.signature
        }
        return (sanitized, signatures)
    }

    /// Arguments `entry` makes `String(format:)` read. `nil` if the entry is malformed, varies by device (Foundation
    /// then returns a device's variant instead of the format key), a reference names no valid variable (Foundation
    /// then reads no argument for it, or crashes), references form a cycle (endless recursion) or nest too deep,
    /// the expansion is too long, two places read one argument as different types, or Foundation, except on arm64,
    /// would step over a double it doesn't know of to read an argument above it.
    static func signature(of entry: Any) -> FormatSignature? {
        return reading(entry)?.signature
    }

    /// `signature(of:)`, and the variables the format key reaches.
    private static func reading(_ entry: Any) -> (signature: FormatSignature, variables: Set<String>)? {
        guard let dictionary = entry as? [AnyHashable: Any],
              dictionary[deviceRuleKey] == nil,
              let format = dictionary[formatKey] as? String else { return nil }
        var signature = FormatSignature.empty
        var definitions = [String: Definition?]() // variables read so far
        var expanded = Set<String>() // "name:slot" pairs already expanded
        var path = [String]() // variables being expanded
        var expandedLengths = [String: Int]() // longest expansion of each variable
        var heights = [String: Int]() // most variables each variable nests, itself included
        var scannedLength = 0 // text read so far
        var scannedStrings = 0 // strings read so far
        var keySlots = Set<Int>() // arguments the format key reads
        var referenceSlots = Set<Int>() // arguments references read
        var conversions = [(highest: Int, known: Set<Int>)]() // each string's highest conversion, and the arguments it reads

        func definition(_ name: String) -> Definition? {
            if let definition = definitions[name] { return definition }
            let definition = PluralsFormatValidator.definition(of: dictionary[name])
            definitions.updateValue(definition, forKey: name)
            return definition
        }

        /// Adds the arguments `string` and the variables it references read; returns the length it expands to and
        /// the most variables it nests, or `nil` if the entry is unsafe.
        func expand(_ string: String, firstSequentialSlot: Int, isVariant: Bool) -> (length: Int, height: Int)? {
            scannedLength += string.utf16.count
            scannedStrings += 1
            guard scannedLength <= maxExpandedLength, scannedStrings <= maxScannedStrings,
                  let scan = FormatSignature.scan(string, referencesReadArguments: true, firstSequentialSlot: firstSequentialSlot, isVariant: isVariant),
                  signature.formUnion(scan.signature) else { return nil }
            // Only the check for doubles after the expansion reads these.
            if misreadsArgumentsAboveUnknownDoubles {
                let read = Set(scan.signature.arguments.keys).union(scan.references.map { $0.slot })
                if !isVariant {
                    keySlots = read
                }
                referenceSlots.formUnion(scan.references.map { $0.slot })
                if let highest = scan.signature.arguments.keys.max() {
                    conversions.append((highest, read))
                }
            }
            var length = string.utf16.count
            var height = 0
            for reference in scan.references {
                guard !path.contains(reference.name),
                      let variable = definition(reference.name),
                      // The reference reads the number that selects the variant.
                      signature.add(variable.argument, at: reference.slot) else { return nil }
                if expanded.insert("\(reference.name):\(reference.slot)").inserted {
                    guard path.count < maxNesting else { return nil }
                    path.append(reference.name)
                    var longest = 0
                    var deepest = 0
                    for variant in variable.variants {
                        // Unpositioned conversions in a variant start at its reference's argument.
                        guard let expansion = expand(variant, firstSequentialSlot: reference.slot, isVariant: true) else { return nil }
                        longest = max(longest, expansion.length)
                        deepest = max(deepest, expansion.height)
                    }
                    path.removeLast()
                    expandedLengths[reference.name] = max(expandedLengths[reference.name] ?? 0, longest)
                    heights[reference.name] = deepest + 1
                }
                // Foundation nests the variable's whole chain here, also where it was expanded through a shorter path.
                guard let variableHeight = heights[reference.name], path.count + variableHeight <= maxNesting else { return nil }
                height = max(height, variableHeight)
                length += expandedLengths[reference.name] ?? 0
                guard length <= maxExpandedLength else { return nil }
            }
            return (length, height)
        }
        guard expand(format, firstSequentialSlot: 1, isVariant: false) != nil else { return nil }
        // Foundation finds an argument by stepping over the ones below, as integers unless it knows their types: for a
        // reference, those the format key reads; for a conversion, also those its own string reads. Where a double is
        // passed apart from integers, as on x86_64, it then reads another argument or past the last above a double it
        // doesn't know of: "%#@n@" with "%d %.1f a %#@m@", or with "%1$d a %2$#@c@ b %4$d" where c is "%2$d c %3$.1f".
        if misreadsArgumentsAboveUnknownDoubles {
            let doubles = signature.arguments.filter { $0.value == .double && !keySlots.contains($0.key) }.keys
            guard !referenceSlots.contains(where: { slot in doubles.contains { $0 < slot } }),
                  !conversions.contains(where: { conversion in doubles.contains { $0 < conversion.highest && !conversion.known.contains($0) } })
            else { return nil }
        }
        return (signature, Set(definitions.keys))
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
    private static func definition(of variable: Any?) -> Definition? {
        guard let variable = variable as? [AnyHashable: Any],
              // More variants than an entry may read: rejected before they are copied.
              variable.count <= maxScannedStrings,
              let valueType = variable[valueTypeKey] as? String,
              let argument = FormatSignature.Argument(valueType: valueType) else { return nil }
        var variants = [String]()
        for (key, value) in variable {
            guard let variant = value as? String else { return nil }
            if let key = key as? String, key == specTypeKey || key == valueTypeKey { continue }
            variants.append(variant)
        }
        return (argument, variants)
    }
}
