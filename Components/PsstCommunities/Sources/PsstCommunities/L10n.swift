// PSST (R-2701): localization of the community / welcome / forwarding texts (Resources/{en,sk}.lproj in this package).
import Foundation
import PsstRooms

/// App name shown in texts.
var communitiesAppName: String {
    (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? "psst"
}

/// Localized text; `{app}` is replaced by the app name, `%1$@`… by the arguments (any value, via String(describing:)).
public func communitiesTr(_ key: String, _ args: Any...) -> String {
    let format = Bundle.module.localizedString(forKey: key, value: nil, table: nil).replacingOccurrences(of: "{app}", with: communitiesAppName)
    guard !args.isEmpty else { return format }
    return String(format: format, arguments: args.map { String(describing: $0) as NSString as CVarArg })
}

/// Plural text: `<base>_one`, `<base>_few` or `<base>_other` (Slovak one / 2–4 / other, English one / other).
public func communitiesPlural(_ base: String, _ count: Int, language: String? = nil) -> String {
    let language = language ?? (Bundle.module.preferredLocalizations.first ?? "en")
    return communitiesTr("\(base)_\(PsstPlural.category(count, language: language).rawValue)", count)
}
