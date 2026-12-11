// PSST (LORA-CORE): texts of LoRa (Resources/{en,sk}.lproj/Localizable.strings in this package, spec §8).
import Foundation

public enum PsstCoreL10n {
    /// Localized text; `%1$@`… are replaced by the arguments (any value, via String(describing:)).
    public static func tr(_ key: String, _ args: Any...) -> String {
        let format = Bundle.module.localizedString(forKey: key, value: nil, table: nil)
        guard !args.isEmpty else { return format }
        return String(format: format, arguments: args.map { String(describing: $0) as NSString as CVarArg })
    }

    /// The bundle with the texts (tests read the .strings files through it).
    public static var bundle: Bundle { Bundle.module }

    /// "," in Slovak, "." otherwise (radio parameters).
    public static var decimalSeparator: String {
        (Bundle.module.preferredLocalizations.first ?? "en").hasPrefix("sk") ? "," : "."
    }
}
