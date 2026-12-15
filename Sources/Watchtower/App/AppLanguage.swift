import AppKit
import WatchtowerReplayKit

/// The app's interface language. English is the default; Turkish is the other choice.
///
/// macOS picks a bundle's localization from the `AppleLanguages` preference, so the choice is written there for the
/// app and for the Replay Buffer agent (its own bundle and defaults domain). It takes effect at the next launch,
/// which is why changing it offers a restart.
enum AppLanguage: String, CaseIterable, Identifiable {
    case english = "en"
    case turkish = "tr"

    var id: String { rawValue }
    static let defaultsKey = "appLanguage"
    static let replayDomain = "io.watchtower.replay"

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

    /// The language the running process actually loaded (it can differ from `current` until a restart).
    static var loaded: AppLanguage {
        Bundle.main.preferredLocalizations.first == "tr" ? .turkish : .english
    }

    /// Writes the chosen language for the app and the Replay agent. Called at launch before any text is loaded.
    static func applyPreference() {
        if WT.isDemo { return }   // the demo copy gets its language from its arguments and must not change the user's
        let langs = [current.rawValue]
        if UserDefaults.standard.stringArray(forKey: "AppleLanguages") != langs {
            UserDefaults.standard.set(langs, forKey: "AppleLanguages")
        }
        if let replay = UserDefaults(suiteName: replayDomain), replay.stringArray(forKey: "AppleLanguages") != langs {
            replay.set(langs, forKey: "AppleLanguages")
        }
    }

    static func choose(_ language: AppLanguage) {
        UserDefaults.standard.set(language.rawValue, forKey: defaultsKey)
        applyPreference()
    }

    /// Quits and opens Watchtower again, and restarts the Replay Buffer agent if it runs, so both show the new language.
    @MainActor static func restartForLanguage() {
        let uid = getuid()
        let agent = Process()
        agent.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        agent.arguments = ["kickstart", "-k", "gui/\(uid)/\(Replay.label)"]
        agent.standardOutput = FileHandle.nullDevice
        agent.standardError = FileHandle.nullDevice
        // Only when the agent is loaded: kickstart of an unknown label just fails.
        try? agent.run()

        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? relaunch.run()
        NSApp.terminate(nil)
    }
}
