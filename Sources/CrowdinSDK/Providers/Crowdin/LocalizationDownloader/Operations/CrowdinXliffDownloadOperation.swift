//
//  CrowdinXliffDownloadOperation.swift
//  BaseAPI
//
//  Created by Serhii Londar on 12.04.2020.
//

import Foundation

typealias CrowdinXliffDownloadOperationCompletion = ([String: String]?, [AnyHashable: Any]?, Error?) -> Void

extension String {
    fileprivate var isXib: Bool { hasSuffix(".xib") }
    fileprivate var isStorybaord: Bool { hasSuffix(".storyboard") }
}

class XliffDictionaryParser {
    static func parse(xliffDict: [AnyHashable: Any]) -> ([String: String], [AnyHashable: Any]) {
        var strings = [String: String]()
        var plurals = [AnyHashable: Any]()
        if let xliff = xliffDict["xliff"] as? [AnyHashable: Any], let files = xliff["file"] as? [[AnyHashable: Any]] {
            for file in files {
                if let attributes = file["XMLParserAttributesKey"] as? [String: String], let original = attributes["original"] {
                    if original.isStrings || original.isXib || original.isStorybaord { // Parse strings
                        if let body = file["body"] as? [AnyHashable: Any], let transUnits = body["trans-unit"] as? [[String: Any]] {
                            for transUnit in transUnits {
                                if let attributes = transUnit["XMLParserAttributesKey"] as? [String: String],
                                    let id = attributes["id"], let target = transUnit["target"] as? [String: Any],
                                    let textKey = target["XMLParserTextKey"] as? String {
                                    strings[id] = textKey
                                }
                            }
                        }
                    } else if original.isStringsDict { // Parse Plurals
                        if let body = file["body"] as? [AnyHashable: Any], let transUnits = body["trans-unit"] as? [[String: Any]] {
                            for transUnit in transUnits {
                                if let attributes = transUnit["XMLParserAttributesKey"] as? [String: String],
                                    let id = attributes["id"], let target = transUnit["target"] as? [String: Any],
                                    let textKey = target["XMLParserTextKey"] as? String {
                                    var path = id.split(separator: "/").map({ String($0) }).map({ $0.split(separator: ":").map({ String($0) }) })
                                    if path.count > 1 {
                                        path.removeLast()
                                        path[path.count - 1][1] = "string"
                                    }
                                    var currentDict = [AnyHashable: Any]()
                                    for index in (0..<path.count).reversed() {
                                        let currentPath = path[index]
                                        if currentPath.count == 2, currentPath[1] == "dict" {
                                            let key = currentPath[0]
                                            currentDict = [key: currentDict]
                                            strings.removeValue(forKey: key)
                                        } else if currentPath.count == 2, currentPath[1] == "string" {
                                            let key = currentPath[0]
                                            currentDict[key] = textKey
                                            currentDict["NSStringFormatValueTypeKey"] = "u"
                                            currentDict["NSStringFormatSpecTypeKey"] = "NSStringPluralRuleType"
                                        }
                                    }
                                    plurals.mergeRecursively(with: currentDict)
                                }
                            }
                        }
                    }
                }
            }
        }
        return (strings, plurals.mapValues { ($0 as? [AnyHashable: Any]).map(inferringValueTypes) ?? $0 })
    }

    /// XLIFF has no value types, so each plural variable above reads its number as "u". Sets the type to the one
    /// the variable's variants read the number as, if any: "u" would contradict `%ld` variants, for example.
    private static func inferringValueTypes(_ entry: [AnyHashable: Any]) -> [AnyHashable: Any] {
        guard let format = entry["NSStringLocalizedFormatKey"] as? String,
              var references = FormatSignature.scan(format, referencesReadArguments: true)?.references else { return entry }
        var entry = entry
        var visited = Set<String>()
        while let reference = references.popLast() {
            guard visited.insert(reference.name).inserted, var variable = entry[reference.name] as? [AnyHashable: Any] else { continue }
            var valueType: String?
            for (key, value) in variable.sorted(by: { "\($0.key)" < "\($1.key)" }) {
                guard let rule = key as? String, rule != "NSStringFormatValueTypeKey", rule != "NSStringFormatSpecTypeKey",
                      let variant = value as? String,
                      // Unpositioned conversions in a variant start at its reference's argument, the number.
                      let scan = FormatSignature.scan(variant, referencesReadArguments: true, firstSequentialSlot: reference.slot) else { continue }
                references.append(contentsOf: scan.references)
                valueType = valueType ?? scan.conversions.first(where: {
                    $0.slot == reference.slot && FormatSignature.Argument(valueType: $0.valueType) != nil
                })?.valueType
            }
            if let valueType = valueType {
                variable["NSStringFormatValueTypeKey"] = valueType
                entry[reference.name] = variable
            }
        }
        return entry
    }
}

class CrowdinXliffDownloadOperation: CrowdinDownloadOperation {
    var completion: CrowdinXliffDownloadOperationCompletion? = nil
    var strings: [String: String]?
    var plurals: [AnyHashable: Any]?
    var timestamp: TimeInterval?
    var eTagStorage: AnyEtagStorage

    init(filePath: String, localization: String, timestamp: TimeInterval?, contentDeliveryAPI: CrowdinContentDeliveryAPI, completion: CrowdinXliffDownloadOperationCompletion?) {
        self.timestamp = timestamp
        self.eTagStorage = FileEtagStorage(localization: localization)
        super.init(filePath: filePath, contentDeliveryAPI: contentDeliveryAPI)
        self.completion = completion
    }

    required init(filePath: String, localization: String, timestamp: TimeInterval?, contentDeliveryAPI: CrowdinContentDeliveryAPI) {
        self.timestamp = timestamp
        self.eTagStorage = FileEtagStorage(localization: localization)
        super.init(filePath: filePath, contentDeliveryAPI: contentDeliveryAPI)
    }

    override func main() {
        let etag = eTagStorage.etag(for: filePath)
        contentDeliveryAPI.getXliff(filePath: filePath, etag: etag, timestamp: timestamp) { [weak self] (xliffDict, etag, error) in
            guard let self = self else { return }
            if let xliffDict = xliffDict {
                let parseResult = XliffDictionaryParser.parse(xliffDict: xliffDict)
                self.strings = parseResult.0
                self.plurals = parseResult.1
            }
            self.eTagStorage.save(etag: etag, for: self.filePath)
            self.completion?(self.strings, self.plurals, error)
            self.finish(with: error != nil)
        }
    }
}
