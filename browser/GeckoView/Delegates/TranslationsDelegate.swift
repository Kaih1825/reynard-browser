//
//  TranslationsDelegate.swift
//  Reynard
//

import Foundation

/// The engine only reports a page's language while the session listens for it.
func newTranslationsHandler(_ session: GeckoSession) -> GeckoSessionHandler {
    let handler = GeckoSessionHandler(
        moduleName: "GeckoViewTranslations",
        events: ["GeckoView:Translations:StateChange", "GeckoView:Translations:Offer"],
        session: session
    ) { @MainActor session, _, type, message in
        guard type == "GeckoView:Translations:StateChange",
              let data = message?["data"] as? [String: Any?] else {
            return nil
        }
        let detected = data["detectedLanguages"] as? [String: Any?]
        let requested = data["requestedLanguagePair"] as? [String: Any?]
        session.translationState = PageTranslationState(
            pageLanguage: PayloadValue.string(detected?["docLangTag"] ?? nil),
            translatedFrom: PayloadValue.string(requested?["sourceLanguage"] ?? nil),
            translatedTo: PayloadValue.string(requested?["targetLanguage"] ?? nil)
        )
        return nil
    }
    handler.setDelegate(true)
    return handler
}
