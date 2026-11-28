// PSST (L2-F): localization of the contact-name texts (Resources/{en,sk}.lproj/Localizable.strings in this package).
import Foundation

public enum PsstContactsL10n {
    /// App name shown in texts: "psst" in psst, "psst lab" in the test app.
    public static var appName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? "psst"
    }
}

/// Localized text; `{app}` is replaced by the app name, `%1$@`… by the arguments (via String(describing:)).
/// (Unique name: several psst packages are linked into one app, each with its own helper.)
public func contactsTr(_ key: String, _ args: Any...) -> String {
    let format = Bundle.module.localizedString(forKey: key, value: nil, table: nil)
        .replacingOccurrences(of: "{app}", with: PsstContactsL10n.appName)
    guard !args.isEmpty else { return format }
    return String(format: format, arguments: args.map { String(describing: $0) as NSString as CVarArg })
}
