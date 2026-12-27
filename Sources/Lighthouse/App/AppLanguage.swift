import AppKit
import SwiftUI
import LighthouseReplayKit

/// The app's interface language. English is the default; Turkish is the other choice.
///
/// The choice is written to `AppleLanguages` for the app and the Replay Buffer and Connect agents (their own bundles and defaults
/// domains), so each launch starts in it, and applied at once to the running app (`LiveLanguage`, windows rebuilt via
/// `LanguageState`) and to the running agents (distributed notification). No restart.
enum AppLanguage: String, CaseIterable, Identifiable {
    case english = "en"
    case turkish = "tr"

    var id: String { rawValue }
    static let defaultsKey = "appLanguage"
    static let agentDomains = [Replay.label, Connect.label]

    /// Each language is named in itself, so it can be found whatever the current language is.
    var title: String {
        switch self {
        case .english: return "English"
        case .turkish: return "Türkçe"
        }
    }

    static var current: AppLanguage {
        let d = UserDefaults.standard
        if let v = d.string(forKey: defaultsKey) { return AppLanguage(rawValue: v) ?? .english }
        // Up to 1.5 the interface was Turkish only: a copy that was already set up keeps Turkish, a new one starts in English.
        let lang: AppLanguage = d.bool(forKey: "onboardingDone") ? .turkish : .english
        d.set(lang.rawValue, forKey: defaultsKey)
        return lang
    }

    /// The language the running process shows.
    static var loaded: AppLanguage { AppLanguage(rawValue: LiveLanguage.code) ?? .english }

    /// Writes the chosen language for the app and the agents. Called at launch before any text is loaded.
    static func applyPreference() {
        if WT.isDemo { return }   // the demo copy gets its language from its arguments and must not change the user's
        let langs = [current.rawValue]
        if UserDefaults.standard.stringArray(forKey: "AppleLanguages") != langs {
            UserDefaults.standard.set(langs, forKey: "AppleLanguages")
        }
        for domain in agentDomains {
            if let d = UserDefaults(suiteName: domain), d.stringArray(forKey: "AppleLanguages") != langs { d.set(langs, forKey: "AppleLanguages") }
        }
    }

    /// Switches the running app (and the running agents) to `language` and keeps it for later launches.
    /// The demo copy switches only itself: it shares the user's defaults domain.
    @MainActor static func choose(_ language: AppLanguage) {
        if !WT.isDemo {
            UserDefaults.standard.set(language.rawValue, forKey: defaultsKey)
            applyPreference()
            DistributedNotificationCenter.default().postNotificationName(LiveLanguage.distributed, object: language.rawValue,
                                                                         userInfo: nil, deliverImmediately: true)
        }
        LiveLanguage.set(language.rawValue)
        LanguageState.shared.code = language.rawValue
        // Texts the models keep (findings, health summary) are made again in the new language.
        if WT.isDemo { DemoData.relocalize(AppModel.shared) } else { AppModel.shared.evaluate() }
    }
}

/// Observed by every window's root view: a change rebuilds the content in the new language.
@MainActor @Observable final class LanguageState {
    static let shared = LanguageState()
    var code: String = LiveLanguage.code
}

extension View {
    /// Draws this window's content in the chosen language and rebuilds it when the language changes.
    func liveLanguage() -> some View { modifier(LiveLanguageRoot()) }
}

private struct LiveLanguageRoot: ViewModifier {
    func body(content: Content) -> some View {
        let code = LanguageState.shared.code
        content
            .environment(\.locale, LiveLanguage.locale)
            .id(code)
    }
}
