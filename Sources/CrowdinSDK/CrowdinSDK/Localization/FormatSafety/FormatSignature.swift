//
//  FormatSignature.swift
//  CrowdinSDK
//

import Foundation

/// The arguments a format string reads: the C type of each argument, by 1-based position.
///
/// The app writes its `String(format:)` arguments for the strings it ships, so a downloaded translation
/// is used only where it reads those arguments, or the first of them (see `LocalizedTranslation`). Signatures
/// come from an allow-list of `%` sequences: a string with any other `%` sequence has no signature.
struct FormatSignature: Equatable {
    /// The C type an argument is read as. Conversions that read the same type share a case.
    enum Argument: Equatable {
        /// `%@`
        case object
        /// `%d %i %o %u %x %X %c %C`, also with `hh` or `h`
        case int
        /// `%ld` and the like
        case long
        /// `%lld`, `%qd` and the like
        case longLong
        /// `%zd` and the like
        case size
        /// `%td` and the like
        case ptrdiff
        /// `%jd` and the like
        case intmax
        /// `%D %O %U`
        case legacyLong
        /// `%a %e %f %g`, in upper case too, also with `l`
        case double
        /// `%s`
        case cString
        /// `%p`
        case pointer
    }

    /// Argument type by 1-based position.
    private(set) var arguments: [Int: Argument]

    /// Signature of a string that reads no arguments.
    static let empty = FormatSignature(arguments: [:])

    /// Highest argument position Foundation formats: above it formatting fails and `String(format:)` crashes,
    /// even for a position in a reference that a plain string prints as is.
    static let maxPosition = 127

    /// Records that the argument at `slot` is read as `argument`.
    /// - Returns: `false` if it is already read as another type.
    mutating func add(_ argument: Argument, at slot: Int) -> Bool {
        if let existing = arguments[slot] { return existing == argument }
        arguments[slot] = argument
        return true
    }

    /// Whether this reads only the first arguments: every position from 1 up to its argument count,
    /// each as the type `other` reads it as.
    func isPrefix(of other: FormatSignature) -> Bool {
        return arguments.allSatisfy { $0.key <= arguments.count && other.arguments[$0.key] == $0.value }
    }

    /// Adds the arguments `other` reads.
    /// - Returns: `false` if `other` reads an argument as another type.
    mutating func formUnion(_ other: FormatSignature) -> Bool {
        for (slot, argument) in other.arguments where !add(argument, at: slot) {
            return false
        }
        return true
    }
}

// MARK: - Reading format strings.
extension FormatSignature {
    /// A format string read by `scan(_:referencesReadArguments:firstSequentialSlot:isVariant:)`.
    struct Scan {
        var signature = FormatSignature.empty
        /// Every `%#@name@`, in order, with the argument it reads.
        var references = [(name: String, slot: Int)]()
        /// Every conversion, in order: the argument it reads, its length and conversion characters such as `lld`,
        /// and for one without a position, the UTF-16 offset a position would go at, right after its `%`.
        var conversions = [(slot: Int, valueType: String, positionOffset: Int?)]()
    }

    /// Signature of a plain string, where Foundation prints `%#@name@` as is.
    /// `nil` if the string has a `%` sequence outside the allow-list.
    init?(_ format: String) {
        let key = format as NSString
        let signature: FormatSignature?
        if let cached = FormatSignature.plainSignatures.object(forKey: key) {
            signature = cached.signature
        } else {
            signature = FormatSignature.scan(format, referencesReadArguments: false)?.signature
            FormatSignature.plainSignatures.setObject(CachedSignature(signature), forKey: key)
        }
        guard let signature = signature else { return nil }
        self = signature
    }

    /// Signatures of plain strings already read: each lookup reads its translation's and the bundled string's again.
    private static let plainSignatures: NSCache<NSString, CachedSignature> = {
        let cache = NSCache<NSString, CachedSignature>()
        cache.countLimit = 10_000
        return cache
    }()

    private final class CachedSignature {
        let signature: FormatSignature?

        init(_ signature: FormatSignature?) {
            self.signature = signature
        }
    }

    /// Whether Foundation reads other arguments for an unpositioned conversion after a positioned reference in a
    /// plural variant. It does on x86_64 and reads the right ones on arm64; other architectures aren't checked, so
    /// they're treated as x86_64.
    private static let misreadsAfterPositionedReferences: Bool = {
        #if arch(arm64)
        return false
        #else
        return true
        #endif
    }()

    /// - Parameters:
    ///   - referencesReadArguments: `true` for a `.stringsdict` format key or variant, where `%#@name@` reads a number;
    ///     `false` for a plain string, where Foundation prints it as is.
    ///   - firstSequentialSlot: Position of the first unpositioned conversion; in a plural variant, its reference's.
    ///   - isVariant: `true` for a plural variant, where, except on arm64, no unpositioned conversion may follow a
    ///     positioned reference.
    /// - Returns: `nil` if `format` has a `%` sequence outside the allow-list, mixes positioned and
    ///   unpositioned conversions, reads one argument as two types, or reads past `maxPosition`; for a variant, except
    ///   on arm64, also if an unpositioned conversion follows a positioned reference.
    static func scan(_ format: String, referencesReadArguments: Bool, firstSequentialSlot: Int = 1, isVariant: Bool = false) -> Scan? {
        let string = format as NSString
        var result = Scan()
        var nextSlot = firstSequentialSlot
        var isPositioned = false
        var isSequential = false
        var isAfterPositionedReference = false
        var location = 0
        while true {
            let percent = string.range(of: "%", options: .literal, range: NSRange(location: location, length: string.length - location))
            // Foundation drops a trailing "%" and reads nothing for it: "100 %" formats to "100 ".
            guard percent.location != NSNotFound, percent.location + 1 < string.length else { return result }
            let rest = NSRange(location: percent.location, length: string.length - percent.location)
            guard let match = token.firstMatch(in: format, options: .anchored, range: rest) else { return nil }
            location = NSMaxRange(match.range)
            func group(_ index: Int) -> String? {
                let range = match.range(at: index)
                return range.location == NSNotFound ? nil : string.substring(with: range)
            }
            if group(Group.percent) != nil { continue }

            var position: Int?
            if let digits = group(Group.position) {
                guard let value = Int(digits) else { return nil }
                position = value
            }
            let slot = position ?? nextSlot
            // Also keeps `nextSlot` from overflowing.
            guard slot <= maxPosition else { return nil }
            if let name = group(Group.reference) {
                if referencesReadArguments {
                    if position == nil {
                        nextSlot += 1
                    } else if isVariant && misreadsAfterPositionedReferences {
                        // In a variant, Foundation on x86_64 reads other arguments for an unpositioned conversion after
                        // a positioned reference, as in "%1$#@m@ %d". It reads the right ones before the reference, as
                        // in macOS's own "%d %2$#@m@", and in a format key such as "%@ has %2$#@n@", which Xcode
                        // compiles String Catalogs to.
                        isAfterPositionedReference = true
                    }
                    result.references.append((name, slot))
                } else if position != nil {
                    // A plain string prints the reference as is, but Foundation still checks its position.
                    return nil
                }
                continue
            }

            guard let conversion = group(Group.conversion),
                  let argument = Argument(conversion: conversion, length: group(Group.length), flags: group(Group.flags) ?? "") else { return nil }
            if position == nil {
                guard !isAfterPositionedReference else { return nil }
                isSequential = true
                nextSlot += 1
            } else {
                isPositioned = true
            }
            guard !(isPositioned && isSequential), result.signature.add(argument, at: slot) else { return nil }
            result.conversions.append((slot, (group(Group.length) ?? "") + conversion, position == nil ? percent.location + 1 : nil))
        }
    }

    private enum Group {
        static let percent = 1
        static let position = 2
        static let reference = 3
        static let flags = 4
        static let length = 5
        static let conversion = 6
    }

    /// One `%` sequence: `%%`, or an optional position followed by a `.stringsdict` reference
    /// or an allow-listed conversion. Anything else, such as `*`, `%n`, `%S`, `%P`, `%Lf`, `%'d` or an
    /// unknown conversion, does not match.
    private static let token: NSRegularExpression = {
        let position = "(?:([1-9][0-9]*)\\$)?"
        let reference = "#@([A-Za-z0-9_]+)@"
        // Width and precision take at most 3 digits: "%999999999@" makes `String(format:)` allocate gigabytes.
        let conversion = "([-+ #0]*)[0-9]{0,3}(?:\\.[0-9]{0,3})?(hh|h|ll|l|q|z|t|j)?([@dDiuUoOxXeEfFgGaAcCsp])"
        do {
            return try NSRegularExpression(pattern: "%(?:(%)|\(position)(?:\(reference)|\(conversion)))")
        } catch {
            fatalError("Error building the regular expression used to read format strings")
        }
    }()
}

extension FormatSignature.Argument {
    /// `nil` for combinations outside the allow-list: a length on `%@ %c %s %p`, wide `%lc %ls`, a length other
    /// than `l` on floating point, and `#` on `%@`, which Foundation reads as a reference where it can.
    init?(conversion: String, length: String?, flags: String) {
        switch conversion {
        case "d", "i", "o", "u", "x", "X":
            switch length {
            case nil, "hh", "h": self = .int
            case "l": self = .long
            case "ll", "q": self = .longLong
            case "z": self = .size
            case "t": self = .ptrdiff
            case "j": self = .intmax
            default: return nil
            }
        case "D", "O", "U":
            guard length == nil else { return nil }
            self = .legacyLong
        case "c", "C":
            guard length == nil else { return nil }
            self = .int
        case "a", "A", "e", "E", "f", "F", "g", "G":
            guard length == nil || length == "l" else { return nil }
            self = .double
        case "@":
            guard length == nil, !flags.contains("#") else { return nil }
            self = .object
        case "s":
            guard length == nil else { return nil }
            self = .cString
        case "p":
            guard length == nil else { return nil }
            self = .pointer
        default:
            return nil
        }
    }

    /// Number type of a plural variable's `NSStringFormatValueTypeKey`, such as `d`, `lu` or `f`;
    /// `nil` unless it is a number conversion with an optional length.
    init?(valueType: String) {
        guard valueType.range(of: "^(?:hh|h|ll|l|q|z|t|j)?[dDiuUoOxXeEfFgGaA]\\z", options: .regularExpression) != nil,
              let argument = FormatSignature("%" + valueType)?.arguments[1] else { return nil }
        self = argument
    }
}

// MARK: - Values read from a text.
extension FormatSignature {
    /// Whether `values`, read from a text, can be formatted with: each is of the type its argument is read as.
    /// On x86_64 a `Double` and an integer are passed in different registers, so a value of another type shifts the
    /// arguments read after it, and `%@` may read a number. No value read from a text works as the pointer `%s` or
    /// `%p` reads. Arguments past the values are not checked.
    func accepts(_ values: [CVarArg]) -> Bool {
        return arguments.allSatisfy { slot, argument in
            guard slot <= values.count else { return true }
            let value = values[slot - 1]
            switch argument {
            case .object: return value is String
            case .double: return value is Double
            case .cString, .pointer: return false
            case .int, .long, .longLong, .size, .ptrdiff, .intmax, .legacyLong:
                return value is Int || value is UInt || value is Int32
            }
        }
    }
}

/// A downloaded translation, and the arguments it reads.
struct LocalizedTranslation {
    let value: String
    /// `nil` if `value` has a `%` sequence outside the allow-list.
    let signature: FormatSignature?

    /// Whether the app can use `value` where it uses the string it ships for the same key, whose signature is
    /// `bundled` (`nil` if that string is outside the allow-list): `value` must read the same arguments, only the
    /// first of them, or none. Arguments left unread at the end are harmless. One skipped before a read argument
    /// is not allowed: `String(format:)` doesn't know its type.
    /// `bundled` is evaluated only if `value` reads arguments.
    func canReplace(_ bundled: @autoclosure () -> FormatSignature?) -> Bool {
        guard let signature = signature else { return false }
        if signature == .empty { return true }
        guard let bundled = bundled() else { return false }
        return signature == bundled || signature.isPrefix(of: bundled)
    }
}
