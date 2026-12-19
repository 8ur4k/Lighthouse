import Foundation
import ObjectiveC

/// Switches a running process's interface language without a restart.
///
/// macOS picks a bundle's localization once, at launch, from `AppleLanguages`. Measured 2026-12-15 (macOS 27):
/// SwiftUI's `Text("…")` looks up with the environment's locale (`localizedAttributedStringForKey:…localization:`), so
/// `.environment(\.locale, LiveLanguage.locale)` switches it; `String(localized:)` calls the private
/// `_localizedStringForKey:value:table:localizations:` with nil and `NSLocalizedString` calls
/// `localizedStringForKey:value:table:`. `Bundle.main` is given a subclass that answers those two from the chosen
/// language. Views drawn before the switch must be drawn again (Lighthouse rebuilds its windows' content); texts AppKit
/// itself made at launch (its standard menu items) keep the launch language until the next start.
public enum LiveLanguage {
    /// Posted in-process after a switch; `object` is the new code.
    public static let changed = Notification.Name("io.watchtower.languageChanged")
    /// Posted by Lighthouse to other processes (the Replay agent); `object` is the new code.
    public static let distributed = Notification.Name("io.watchtower.language")

    private static let lock = NSLock()
    nonisolated(unsafe) private static var bundle: Bundle?
    nonisolated(unsafe) private static var activeCode: String?
    nonisolated(unsafe) private static var installed = false
    /// The chosen language's Localizable.strings, read once. Measured 2026-12-15: `_localizedStringForKey:…` with an
    /// explicit localization list does not cache the table: every `String(localized:)` parsed the whole 3 500-line
    /// file again (the Self Control screen spent over half of the main thread on it; every screen paid for it).
    nonisolated(unsafe) private static var table: [String: String] = [:]

    /// The language lookups answer in ("en", "tr").
    public static var code: String {
        lock.lock(); defer { lock.unlock() }
        return activeCode ?? (Bundle.main.preferredLocalizations.first ?? "en")
    }

    /// For dates and numbers: the chosen language with the user's region.
    public static var locale: Locale {
        let region = Locale.current.region?.identifier
        return Locale(identifier: region.map { "\(code)_\($0)" } ?? code)
    }

    /// Makes `code` the language of every following lookup. Returns false when the bundle has no such localization.
    @discardableResult
    public static func set(_ code: String) -> Bool {
        guard let path = Bundle.main.path(forResource: code, ofType: "lproj"), let b = Bundle(path: path) else { return false }
        let strings = (NSDictionary(contentsOfFile: path + "/Localizable.strings") as? [String: String]) ?? [:]
        lock.lock()
        table = strings
        let same = activeCode == code
        bundle = b
        activeCode = code
        if !installed {
            LiveLanguageBundle.addPrivateLookup()
            object_setClass(Bundle.main, LiveLanguageBundle.self)
            installed = true
        }
        lock.unlock()
        if !same { NotificationCenter.default.post(name: changed, object: code) }
        return true
    }

    static var current: Bundle? {
        lock.lock(); defer { lock.unlock() }
        return bundle
    }

    /// The text for `key` in the chosen language from the cached table; nil = not active or not translated.
    static func cached(_ key: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard bundle != nil else { return nil }
        return table[key]
    }

    static var isActive: Bool {
        lock.lock(); defer { lock.unlock() }
        return bundle != nil
    }
}

private final class LiveLanguageBundle: Bundle, @unchecked Sendable {
    override func localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
        if let b = LiveLanguage.current {
            // A key missing from the chosen table falls back to the key itself (English), like an unlocalized text.
            return b.localizedString(forKey: key, value: value, table: tableName)
        }
        return super.localizedString(forKey: key, value: value, table: tableName)
    }

    private typealias Lookup = @convention(c) (AnyObject, Selector, NSString?, NSString?, NSString?, NSArray?) -> NSString

    /// `String(localized:)`'s lookup: with no localizations given, the chosen language is passed.
    static func addPrivateLookup() {
        let sel = NSSelectorFromString("_localizedStringForKey:value:table:localizations:")
        guard let m = class_getInstanceMethod(Bundle.self, sel), let types = method_getTypeEncoding(m) else { return }
        let original = unsafeBitCast(method_getImplementation(m), to: Lookup.self)
        let block: @convention(block) (AnyObject, NSString?, NSString?, NSString?, NSArray?) -> NSString = { me, key, value, table, locs in
            // The common case, `String(localized:)` from the main table: answered from the cached table.
            if locs == nil, table == nil || table == "Localizable", let key, LiveLanguage.isActive {
                if let t = LiveLanguage.cached(key as String) { return t as NSString }
                if let value, value.length > 0 { return value }
                return key
            }
            var locs = locs
            if locs == nil, LiveLanguage.current != nil { locs = [LiveLanguage.code] as NSArray }
            return original(me, sel, key, value, table, locs)
        }
        class_addMethod(LiveLanguageBundle.self, sel, imp_implementationWithBlock(block), types)
    }

    override var preferredLocalizations: [String] {
        if LiveLanguage.current != nil { return [LiveLanguage.code] }
        return super.preferredLocalizations
    }
}
