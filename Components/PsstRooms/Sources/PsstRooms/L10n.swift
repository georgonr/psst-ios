// PSST (L2-A): localization of the channel / topic texts (Resources/{en,sk}.lproj/Localizable.strings in this package).
import Foundation

/// App name shown in texts: "psst" in psst, "psst lab" in the test app.
var roomsAppName: String {
    (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? "psst"
}

/// Localized channel / topic text; `{app}` is replaced by the app name, `%1$@`… by the arguments
/// (any value, via String(describing:)). Named `roomsTr` so it never clashes with PsstMesh's `psstTr`.
public func roomsTr(_ key: String, _ args: Any...) -> String {
    let format = Bundle.module.localizedString(forKey: key, value: nil, table: nil).replacingOccurrences(of: "{app}", with: roomsAppName)
    guard !args.isEmpty else { return format }
    return String(format: format, arguments: args.map { String(describing: $0) as NSString as CVarArg })
}
