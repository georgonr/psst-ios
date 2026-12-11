// PSST (L2-A): localization of the channel / topic texts (Resources/{en,sk}.lproj/Localizable.strings in this package).
import Foundation

/// App name shown in texts: "psst" in psst, "psst lab" in the test app.
var roomsAppName: String {
    (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? "psst"
}

/// Localized channel / topic text; `{app}` is replaced by the app name, `%1$@`… by the arguments
/// (any value, via String(describing:)). Named `roomsTr` so it never clashes with other modules' helpers.
public func roomsTr(_ key: String, _ args: Any...) -> String {
    let format = Bundle.module.localizedString(forKey: key, value: nil, table: nil).replacingOccurrences(of: "{app}", with: roomsAppName)
    guard !args.isEmpty else { return format }
    return String(format: format, arguments: args.map { String(describing: $0) as NSString as CVarArg })
}

// MARK: - PSST (R-2701): plural forms

/// Plural categories psst uses (CLDR): Slovak has one (1), few (2–4) and other (0, 5+, …); English has one and other.
public enum PsstPlural {
    public enum Category: String, Sendable {
        case one, few, other
    }

    public static func category(_ count: Int, language: String) -> Category {
        let n = abs(count)
        if language.hasPrefix("sk") || language.hasPrefix("cs") {
            if n == 1 { return .one }
            if (2...4).contains(n) { return .few }
            return .other
        }
        return n == 1 ? .one : .other
    }

    /// The language the package's strings are shown in right now.
    public static var currentLanguage: String {
        Bundle.module.preferredLocalizations.first ?? "en"
    }
}

/// Localized plural text: the key `<base>_one`, `<base>_few` or `<base>_other` for `count` in the current language
/// (English has no `_few` form in use, its table repeats `_other`), with `%1$@` = count.
public func roomsPlural(_ base: String, _ count: Int, language: String? = nil) -> String {
    let category = PsstPlural.category(count, language: language ?? PsstPlural.currentLanguage)
    return roomsTr("\(base)_\(category.rawValue)", count)
}
