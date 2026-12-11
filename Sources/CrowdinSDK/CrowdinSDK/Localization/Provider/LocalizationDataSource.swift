//
//  LocalizationDataSource.swift
//  CrowdinSDK
//
//  Created by Serhii Londar on 3/10/19.
//

import Foundation

protocol LocalizationDataSourceProtocol {
    associatedtype Values
    func findKey(for string: String) -> String?
    func findValues(for string: String, with format: String) -> [Any]?
    func update(with values: Values)
}

class AnyLocalizationDataSource<T>: LocalizationDataSourceProtocol {
    typealias Values = T
    
    private let _findKey: (String) -> String?
    private let _findValues: (String, String) -> [Any]?
    private let _update: (T) -> Void
    
    init<DS: LocalizationDataSourceProtocol>(_ dataSource: DS) where DS.Values == T {
        self._findKey = dataSource.findKey
        self._findValues = dataSource.findValues
        self._update = dataSource.update
    }
    
    func findKey(for string: String) -> String? { _findKey(string) }
    
    func findValues(for string: String, with format: String) -> [Any]? { _findValues(string, format) }
    
    func update(with values: T) { _update(values) }
}

class StringsLocalizationDataSource: LocalizationDataSourceProtocol {
    typealias Values = [String: String]
    
    private let accessQueue = DispatchQueue(label: "com.crowdin.StringsLocalizationDataSource.accessQueue")
    private var _strings: [String: String]
    var strings: [String: String] {
        get {
            var strings: [String: String] = [:]
            accessQueue.sync {
                strings = self._strings
            }
            return strings
        }
    }

    init(strings: [String: String]) {
        self._strings = strings
    }

    func update(with values: [String: String]) {
        accessQueue.sync {
            self._strings = values
        }
    }

    func findKey(for string: String) -> String? {
        // Access _strings directly within the queue to avoid reentrant sync on accessQueue.
        var result: String?
        accessQueue.sync {
            // Simple strings
            for (key, value) in self._strings {
                if string == value {
                    result = key
                    return
                }
            }
            // Formated strings
            for (key, value) in self._strings {
                // The values fit only the translation they are read with, so it is formatted rather than
                // `NSLocalizedString(key)`, which a UI test runner, with none of the app's strings, doesn't localize.
                // `String(format:)` crashes or hangs on translations outside the allow-list. A plain string's
                // reference reads no argument, yet a value would be read for it.
                // Value detection misses some specifiers, such as "% s", so the values may not fit what is read.
                if String.findMatch(for: value, with: string),
                   let scan = FormatSignature.scan(value, referencesReadArguments: true), scan.references.isEmpty {
                    if let values = String.findValues(for: string, with: value) as? [CVarArg],
                       scan.signature.arguments.keys.allSatisfy({ $0 <= values.count }),
                       scan.signature.accepts(values) {
                        if String(format: value, locale: String.crowdinLocale, arguments: values) == string {
                            result = key
                            return
                        }
                    }
                }
            }
        }
        return result
    }

    func findValues(for string: String, with format: String) -> [Any]? {
        return String.findValues(for: string, with: format)
    }
}

class PluralsLocalizationDataSource: LocalizationDataSourceProtocol {
    typealias Values = [AnyHashable: Any]
    
    private enum Keys: String {
        case NSStringLocalizedFormatKey
        case NSStringFormatSpecTypeKey
        case NSStringFormatValueTypeKey
    }

    private enum Rules: String {
        case zero
        case one
        case two
        case few
        case many
        case other
    }

    private let accessQueue = DispatchQueue(label: "com.crowdin.PluralsLocalizationDataSource.accessQueue")
    private var _plurals: [AnyHashable: Any]
    var plurals: [AnyHashable: Any] {
        get {
            var plurals: [AnyHashable: Any] = [:]
            accessQueue.sync {
                plurals = self._plurals
            }
            return plurals
        }
    }

    /// The string a key is localized to, which key detection formats with the values it reads.
    private let localizedFormat: (String) -> String?

    init(plurals: [AnyHashable: Any], localizedFormat: @escaping (String) -> String? = { NSLocalizedString($0, comment: .empty) }) {
        self._plurals = plurals
        self.localizedFormat = localizedFormat
    }

    func update(with values: [AnyHashable: Any]) {
        accessQueue.async(flags: .barrier) {
            self._plurals = values
        }
    }

    func findKey(for string: String) -> String? {
        // Access _plurals directly within the queue to avoid reentrant sync on accessQueue.
        var result: String?
        accessQueue.sync {
            result = findKeyAndValues(for: self._plurals, for: string).key
        }
        return result
    }

    func findValues(for string: String, with format: String) -> [Any]? {
        // Access _plurals directly within the queue to avoid reentrant sync on accessQueue.
        var result: [Any]?
        accessQueue.sync {
            result = findKeyAndValues(for: self._plurals, for: string).values
        }
        return result
    }

    func findKeyAndValues(for plurals: [AnyHashable: Any], for text: String) -> (key: String?, values: [Any]?) {
        guard let plurals = plurals as? [String: Any] else { return (nil, nil) }
        for (key, plural) in plurals {
            guard let plural = plural as? [AnyHashable: Any] else { continue }
            for(pluralKey, value) in plural {
                guard let strinKey = pluralKey as? String else { continue }
                if strinKey == Keys.NSStringLocalizedFormatKey.rawValue { continue }
                guard let value = value as? [String: String] else { continue }
                for (rule, formatedString) in value {
                    guard rule != Keys.NSStringFormatSpecTypeKey.rawValue else { continue }
                    guard rule != Keys.NSStringFormatValueTypeKey.rawValue else { continue }
                    // As plurals can be simple string then check whether it is equal to text. If not do the same as for formated string.
                    if formatedString == text {
                        if let rules = Rules(rawValue: rule) {
                            return (key, [valueForRule(rules)])
                        } else {
                            return (key, [])
                        }
                    }
                    if String.findMatch(for: formatedString, with: text),
                       let values = String.findValues(for: text, with: formatedString) as? [CVarArg],
                       let format = localizedFormat(key),
                       let arguments = formatArguments(values, for: plural) {
                        // Check if localized string is equal to text.
                        if String(format: format, locale: String.crowdinLocale, arguments: arguments) == text {
                            return (key, values)
                        }
                    }
                }
            }
        }
        return (nil, nil)
    }

    /// Arguments to format `plural` with, from the `values` read with one of its variants. The entry may read more:
    /// the number in "5 file" matches "%d file" but selects "%d files in %@". Zeros stand in for the missing values,
    /// and empty strings for `%@` and `%s`: in a variant, Foundation on x86_64 reads another value for a NULL one.
    /// The values are read with the variant's own positions, which may not be the entry's: a variant of a reference
    /// to argument 2 reads its first value at argument 2.
    /// - Returns: `nil` if the entry has no signature, or a value is not of the type its argument is read as.
    private func formatArguments(_ values: [CVarArg], for plural: [AnyHashable: Any]) -> [CVarArg]? {
        guard let signature = PluralsFormatValidator.signature(of: plural) else { return nil }
        guard signature.accepts(values) else { return nil }
        var arguments = values
        let lastSlot = signature.arguments.keys.max() ?? 0
        while arguments.count < lastSlot {
            switch signature.arguments[arguments.count + 1] {
            case .double?: arguments.append(Double(0))
            case .object?: arguments.append("")
            case .cString?: arguments.append(PluralsLocalizationDataSource.emptyCString.utf8Start)
            default: arguments.append(0)
            }
        }
        return arguments
    }

    /// What `%s` reads where a value is missing.
    private static let emptyCString: StaticString = ""

    private func valueForRule(_ rule: Rules) -> UInt {
        switch rule {
        case .zero:
            return 0
        case .one:
            return 1
        case .two:
            return 2
        case .few:
            return 3
        case .many:
            return 11
        case .other:
            return 1000000
        }
    }
}
