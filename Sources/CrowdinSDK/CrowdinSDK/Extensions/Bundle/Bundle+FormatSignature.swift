//
//  Bundle+FormatSignature.swift
//  CrowdinSDK
//

import Foundation

// MARK: - Strings the app ships, which its format arguments are written for.
extension Bundle {
    /// `.stringsdict` files read by `stringsdictSignature(forKey:table:)`, by path.
    private static let stringsdicts = Atomic<[String: Stringsdict]>([:])

    /// A `.stringsdict` file's entries, and the signatures of those read so far.
    private struct Stringsdict {
        let entries: [AnyHashable: Any]
        var signatures = [String: FormatSignature?]()
    }

    /// `localizedString(forKey:value:table:)` without Crowdin translations: the string the app ships for `key`.
    func cw_bundledString(forKey key: String, value: String?, table tableName: String?) -> String {
        // While swizzled, the `swizzled_` selector runs the original implementation.
        guard Bundle.isSwizzled else { return localizedString(forKey: key, value: value, table: tableName) }
        return swizzled_LocalizedString(forKey: key, value: value, table: tableName)
    }

    /// Signature of `string`, the localization of `key` this bundle returns from `tableName`. For a `.stringsdict`
    /// entry the lookup returns only the format key, whose variants read arguments too, so the entry is read from the file.
    func cw_formatSignature(of string: String, forKey key: String, table tableName: String?) -> FormatSignature? {
        if string.contains("#@"), let signature = stringsdictSignature(forKey: key, table: tableName) {
            return signature
        }
        return FormatSignature(string)
    }

    /// Whether `translation` reads only arguments the app passes for `key` from `tableName`: those of the string it ships,
    /// the first of them, or none.
    func cw_canUse(_ translation: LocalizedTranslation, forKey key: String, table tableName: String?) -> Bool {
        return translation.canReplace(cw_formatSignature(of: cw_bundledString(forKey: key, value: nil, table: tableName),
                                                         forKey: key, table: tableName))
    }

    /// `PluralsFormatValidator.bundledSignature(of:)` of the `.stringsdict` entry for `key` in `tableName`, read once
    /// per file and key; `nil` if there is no entry.
    private func stringsdictSignature(forKey key: String, table tableName: String?) -> FormatSignature?? {
        let table = tableName.flatMap { $0.isEmpty ? nil : $0 } ?? "Localizable"
        guard let path = path(forResource: table, ofType: "stringsdict") else { return nil }
        var signature: FormatSignature??
        Bundle.stringsdicts.mutate { stringsdicts in
            if stringsdicts[path] == nil {
                stringsdicts[path] = Stringsdict(entries: NSDictionary(contentsOfFile: path) as? [AnyHashable: Any] ?? [:])
            }
            if let cached = stringsdicts[path]?.signatures[key] {
                signature = cached
                return
            }
            guard let entry = stringsdicts[path]?.entries[key] else { return }
            let entrySignature = PluralsFormatValidator.bundledSignature(of: entry)
            stringsdicts[path]?.signatures.updateValue(entrySignature, forKey: key)
            signature = entrySignature
        }
        return signature
    }
}
