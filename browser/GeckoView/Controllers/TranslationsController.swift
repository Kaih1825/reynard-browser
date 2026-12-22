//
//  TranslationsController.swift
//  Reynard
//
//  The engine's on-device page translation: languages, models, and per-page requests.
//

import Foundation

public struct TranslationLanguage {
    public let code: String
    public let name: String
    
    public init(code: String, name: String) {
        self.code = code
        self.name = name
    }
}

public struct TranslationModel {
    public let code: String
    public let name: String
    public let isDownloaded: Bool
    public let size: Int64
}

public struct PageTranslationState {
    public var pageLanguage: String?
    public var translatedFrom: String?
    public var translatedTo: String?
}

public enum TranslationsController {
    private static func query(_ name: String, _ message: [String: Any?] = [:]) async throws -> [String: Any?] {
        let response = try await GeckoEventDispatcherWrapper.runtimeInstance.query(
            type: "GeckoView:Translations:\(name)",
            message: message
        )
        return response as? [String: Any?] ?? [:]
    }
    
    /// Languages a page can be translated from and into.
    public static func languages() async throws -> (sources: [TranslationLanguage], targets: [TranslationLanguage]) {
        let response = try await query("TranslationInformation")
        func list(_ key: String) -> [TranslationLanguage] {
            (response[key] as? [[String: Any?]] ?? []).compactMap { item in
                guard let code = PayloadValue.string(item["langTag"]) else {
                    return nil
                }
                return TranslationLanguage(code: code, name: PayloadValue.string(item["displayName"]) ?? code)
            }
        }
        return (list("sourceLanguages"), list("targetLanguages"))
    }
    
    public static func models() async throws -> [TranslationModel] {
        let response = try await query("ModelInformation")
        return (response["models"] as? [[String: Any?]] ?? []).compactMap { item in
            guard let code = PayloadValue.string(item["langTag"]) else {
                return nil
            }
            return TranslationModel(
                code: code,
                name: PayloadValue.string(item["displayName"]) ?? code,
                isDownloaded: PayloadValue.bool(item["isDownloaded"]) ?? false,
                size: PayloadValue.int64(item["size"]) ?? 0
            )
        }
    }
    
    public static func download(language: String) async throws {
        _ = try await query("ManageModel", ["operation": "download", "operationLevel": "language", "language": language])
    }
    
    public static func delete(language: String) async throws {
        _ = try await query("ManageModel", ["operation": "delete", "operationLevel": "language", "language": language])
    }
    
    /// Bytes still to be downloaded before this pair can be translated.
    public static func downloadSize(from: String, to: String) async throws -> Int64 {
        let response = try await query("GetTranslateDownloadSize", ["fromLanguage": from, "toLanguage": to])
        return PayloadValue.int64(response["bytes"]) ?? 0
    }
}
