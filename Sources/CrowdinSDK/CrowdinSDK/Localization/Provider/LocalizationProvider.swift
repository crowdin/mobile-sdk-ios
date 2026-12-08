//
//  BaseProvider.swift
//  CrowdinSDK
//
//  Created by Serhii Londar on 2/13/19.
//

import Foundation

protocol LocalizationProviderProtocol {
    init(localization: String, localStorage: LocalLocalizationStorageProtocol, remoteStorage: RemoteLocalizationStorageProtocol)
    var localStorage: LocalLocalizationStorageProtocol { get }
    var remoteStorage: RemoteLocalizationStorageProtocol { get }

    var localization: String { get }
    var localizations: [String] { get }

    func refreshLocalization()
    func refreshLocalization(completion: @escaping ((Error?) -> Void))

    func prepare(with completion: @escaping () -> Void)

    func deintegrate()
    func setLocalization(_ localization: String, completion: @escaping ((Error?) -> Void))
    func localizedString(for key: String) -> String?
    /// `localizedString(for:)` with the arguments it reads, which must match the bundled string's for it to be used.
    func translation(for key: String) -> LocalizedTranslation?
    func key(for string: String) -> String?
    func values(for string: String, with format: String) -> [Any]?
    func set(string: String, for key: String)
}

extension LocalizationProviderProtocol {
    /// For providers without plurals: `localizedString(for:)` read as a plain string. A value with a `%#@name@`
    /// reference may be a `.stringsdict` lookup with unknown variants, so it has no signature.
    func translation(for key: String) -> LocalizedTranslation? {
        guard let value = localizedString(for: key) else { return nil }
        let isPlain = FormatSignature.scan(value, referencesReadArguments: true)?.references.isEmpty == true
        return LocalizedTranslation(value: value, signature: isPlain ? FormatSignature(value) : nil)
    }
}

class LocalizationProvider: NSObject, LocalizationProviderProtocol {
    private enum Strings: String {
        case plurals = "Plurals"
        case localizableStringsdict = "Localizable.stringsdict"
    }
    // Public
    var localization: String
    var localizations: [String] { return remoteStorage.localizations }

    var localStorage: LocalLocalizationStorageProtocol
    var remoteStorage: RemoteLocalizationStorageProtocol

    // Internal
    var strings: [String: String] { return localStorage.strings }
    var plurals: [AnyHashable: Any] { return localStorage.plurals }
    var pluralsFolder: FolderProtocol
    var pluralsBundle: DictionaryBundleProtocol?
    var stringsDataSource: AnyLocalizationDataSource<[String: String]>
    var pluralsDataSource: AnyLocalizationDataSource<[AnyHashable: Any]>
    /// Signatures of the entries in `pluralsBundle`, read once per bundle rather than on every lookup.
    private let pluralSignatures = Atomic<(bundle: AnyObject?, signatures: [AnyHashable: FormatSignature])>((nil, [:]))

    required init(localization: String, localStorage: LocalLocalizationStorageProtocol, remoteStorage: RemoteLocalizationStorageProtocol) {
        self.localization = localization
        self.localStorage = localStorage
        self.remoteStorage = remoteStorage
        self.pluralsFolder = Folder(path: CrowdinFolder.shared.path + String.pathDelimiter + Strings.plurals.rawValue)
        self.stringsDataSource = AnyLocalizationDataSource(StringsLocalizationDataSource(strings: [:]))
        self.pluralsDataSource = AnyLocalizationDataSource(PluralsLocalizationDataSource(plurals: [:]))
        super.init()
        // Key detection formats the plurals bundle's string for a key, not `NSLocalizedString`'s: in a UI test runner,
        // where screenshots are taken, the main bundle has none of the app's strings.
        self.pluralsDataSource = AnyLocalizationDataSource(PluralsLocalizationDataSource(plurals: [:]) { [weak self] key in
            self?.pluralFormat(for: key)
        })
        self.refreshLocalization()
    }

    func deintegrate() {
        let isLocalStorageUsingRoot = (localStorage as? LocalLocalizationStorage)?.localizationFolder.path == CrowdinFolder.shared.path
        if !isLocalStorageUsingRoot {
            try? CrowdinFolder.shared.remove()
        }
        try? pluralsFolder.remove()
        pluralsBundle?.remove()
        remoteStorage.deintegrate()
        localStorage.deintegrate()
    }

    func refreshLocalization() {
        refreshLocalization(completion: { _ in })
    }

    func refreshLocalization(completion: @escaping ((Error?) -> Void)) {
        loadLocalLocalization { [weak self] _ in
            guard let self = self else { return }
            self.fetchRemoteLocalization(completion: completion)
        }
    }

    func prepare(with completion: @escaping () -> Void) {
        let shouldFetchLocalization = self.localizations.count == 0 // Remote storage doesn't contain any languages. Probably first run, no information about supported localizations.
        remoteStorage.prepare { [weak self] in
            guard let self = self else { return }
            if shouldFetchLocalization {
                self.refreshLocalization { _ in
                    completion()
                }
            } else {
                completion()
            }
        }
    }

    func setLocalization(_ localization: String, completion: @escaping ((Error?) -> Void)) {
        self.localization = localization
        self.refreshLocalization(completion: completion)
    }

    // Private method
    private func loadLocalLocalization(completion: @escaping ((Error?) -> Void)) {
        self.localStorage.localization = localization
        self.localStorage.fetchData(completion: { [weak self] localizations, localization, strings, plurals in
            guard let self = self else { return }
            guard localization == self.localization else { return }
            self.setup(with: localizations, strings: strings, plurals: plurals)
            CrowdinLogsCollector.shared.add(log: CrowdinLog(type: .info, message: "Localization fetched from local storage"))
            completion(nil)
        }, errorHandler: completion)
    }

    private func fetchRemoteLocalization(completion: @escaping ((Error?) -> Void)) {
        self.remoteStorage.localization = localization
        self.remoteStorage.fetchData(completion: { [weak self] localizations, localization, strings, plurals in
            guard let self = self else { return }

            guard localization == self.localization else {
                self.saveLocalization(strings: strings, plurals: plurals, for: localization)
                completion(nil)
                return
            }
            self.setup(with: localizations, strings: strings, plurals: plurals)
            completion(nil)
        }, errorHandler: completion)
    }

    private
    func setup(with localizations: [String]?, strings: [String: String]?, plurals: [AnyHashable: Any]?) {
        if let strings = strings {
            self.localStorage.strings.merge(with: strings)
        }
        if let plurals = plurals {
            self.localStorage.plurals.merge(with: plurals)
        }
        self.localStorage.save()
        self.setupStrings()
        self.setupPlurals()
    }

    // Setup plurals
    private
    func setupPlurals() {
        setupPluralsBundle()
        pluralsDataSource.update(with: pluralsBundle?.dictionary ?? [:])
    }

    private
    func setupPluralsBundle() {
		pluralsBundle?.remove()
		pluralsFolder.directories.forEach { try? $0.remove() }
        let localizationFolderName = localStorage.localization + String.minus + UUID().uuidString
        // Entries Foundation can't format safely whatever the arguments are left out.
        let plurals = PluralsFormatValidator.validated(self.plurals)
        let bundle = DictionaryBundle(path: pluralsFolder.path + String.pathDelimiter + localizationFolderName,
                                      fileName: Strings.localizableStringsdict.rawValue,
                                      dictionary: plurals.plurals)
        // Before the bundle is looked up in.
        pluralSignatures.mutate { $0 = (bundle, plurals.signatures) }
        pluralsBundle = bundle
    }

    // Setup strings
    private
    func setupStrings() {
        stringsDataSource.update(with: strings)
    }

    private func saveLocalization(strings: [String: String]?, plurals: [AnyHashable: Any]?, for localization: String) {
        self.localStorage.saveLocalizaion(strings: strings, plurals: plurals, for: localization)
    }

    // Localization methods
    func localizedString(for key: String) -> String? {
        return translation(for: key)?.value
    }

    func translation(for key: String) -> LocalizedTranslation? {
        // Check plurals first - if a key has plurals defined, those take precedence over simple strings
        // This fixes the issue where keys exist in both .strings and .stringsdict files
        let pluralsBundle = self.pluralsBundle
        var string: String?
        if let bundle = pluralsBundle?.bundle {
            // Use swizzled_LocalizedString only when Bundle is swizzled (methods are exchanged),
            // otherwise call localizedString directly to avoid infinite recursion.
            if Bundle.isSwizzled {
                string = bundle.swizzled_LocalizedString(forKey: key, value: nil, table: nil)
            } else {
                string = bundle.localizedString(forKey: key, value: nil, table: nil)
            }
            // Plurals localization works as default bundle localization.
            // In case localized string for key is missing the key string will be returned.
            // To prevent issues with localization where key equals value(for example for english language) we need to set nil here.
            if string == key {
                string = nil
            }
        }
        if let string = string {
            // Foundation formats the entry's variants with the app's arguments too.
            return LocalizedTranslation(value: string, signature: pluralSignature(for: key, in: pluralsBundle))
        }

        // If no plural exists, fall back to simple strings
        guard let string = self.strings[key] else { return nil }
        return LocalizedTranslation(value: string, signature: FormatSignature(string))
    }

    /// Signature of the entry for `key` in `pluralsBundle`.
    private func pluralSignature(for key: String, in pluralsBundle: DictionaryBundleProtocol?) -> FormatSignature? {
        guard let pluralsBundle = pluralsBundle else { return nil }
        let cache = pluralSignatures.value
        // A lookup racing `setupPluralsBundle()` may hold another bundle.
        guard cache.bundle === pluralsBundle as AnyObject else {
            return pluralsBundle.dictionary[key].flatMap { PluralsFormatValidator.signature(of: $0) }
        }
        return cache.signatures[key]
    }

    /// The plurals bundle's string for `key`, which `String(format:)` formats with the entry's variants.
    private func pluralFormat(for key: String) -> String? {
        guard let bundle = pluralsBundle?.bundle else { return nil }
        let format = bundle.cw_bundledString(forKey: key, value: nil, table: nil)
        return format == key ? nil : format
    }

    func key(for string: String) -> String? {
        var key = stringsDataSource.findKey(for: string)
        guard key == nil else { return key }
        key = pluralsDataSource.findKey(for: string)
        return key
    }

    func values(for string: String, with format: String) -> [Any]? {
        var values = self.stringsDataSource.findValues(for: string, with: format)
        if values == nil {
            values = self.pluralsDataSource.findValues(for: string, with: format)
        }
        return values
    }

    func set(string: String, for key: String) {
        self.localStorage.strings[key] = string
        stringsDataSource.update(with: self.strings)
    }
}
