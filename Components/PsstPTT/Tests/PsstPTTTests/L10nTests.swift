// PSST (R-2701 F): every walkie-talkie text exists in English and Slovak, every key used in the code (package and app
// glue) is defined, and the spec texts and Slovak plural forms are right.
import Foundation
@testable import PsstPTT
import Testing

@Suite struct PTTL10nTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let appDirs = ["../../ElementX/Sources/Other/PsstPTT"]

    func table(_ lang: String) throws -> [String: String] {
        let url = Self.root.appendingPathComponent("Sources/PsstPTT/Resources/\(lang).lproj/Localizable.strings")
        return try #require(NSDictionary(contentsOf: url) as? [String: String])
    }

    static func swiftFiles(_ path: String) -> [URL] {
        let url = root.appendingPathComponent(path)
        return (FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
            .filter { $0.pathExtension == "swift" }
    }

    @Test func englishAndSlovakHaveTheSameKeysAndPlaceholders() throws {
        let en = try table("en"), sk = try table("sk")
        #expect(Set(en.keys) == Set(sk.keys), "only en: \(Set(en.keys).subtracting(sk.keys)), only sk: \(Set(sk.keys).subtracting(en.keys))")
        let ph = try NSRegularExpression(pattern: #"%\d\$@|\{app\}"#)
        func placeholders(_ s: String) -> [String] { ph.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { String(s[Range($0.range, in: s)!]) }.sorted() }
        for (k, v) in en { #expect(placeholders(v) == placeholders(sk[k] ?? ""), "placeholders differ: \(k)") }
    }

    @Test func allKeysUsedInCodeExistAndAllKeysAreUsed() throws {
        let en = try table("en")
        let re = try NSRegularExpression(pattern: #"pttTr\("([a-z0-9_]+)""#)
        let plural = try NSRegularExpression(pattern: #"pttPlural\("([a-z0-9_]+)""#)
        let ternary = try NSRegularExpression(pattern: #""((?:ptt|walkie)_[a-z0-9_]+)""#) // PSST (R-2701-UX): walkie_ keys too
        var used = Set<String>()
        for file in Self.swiftFiles("Sources") + Self.appDirs.flatMap(Self.swiftFiles) {
            let s = try String(contentsOf: file, encoding: .utf8)
            for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) { used.insert(String(s[Range(m.range(at: 1), in: s)!])) }
            for m in ternary.matches(in: s, range: NSRange(s.startIndex..., in: s)) { used.insert(String(s[Range(m.range(at: 1), in: s)!])) }
            for m in plural.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
                let base = String(s[Range(m.range(at: 1), in: s)!])
                used.formUnion(["\(base)_one", "\(base)_few", "\(base)_other"])
            }
        }
        used.subtract(used.filter { k in used.contains { $0 != k && $0.hasPrefix(k + "_") } && en[k] == nil }) // plural bases
        #expect(used.subtracting(en.keys).isEmpty, "missing: \(used.subtracting(en.keys).sorted())")
        #expect(Set(en.keys).subtracting(used).isEmpty, "unused: \(Set(en.keys).subtracting(used).sorted())")
    }

    @Test func specTexts() throws {
        let sk = try table("sk"), en = try table("en")
        #expect(sk["ptt_title"] == "Vysielačka" && en["ptt_title"] == "Walkie-talkie")
        #expect(sk["ptt_transmitting"] == "Vysielaš" && en["ptt_transmitting"] == "You are talking")
        // PSST (R-2701-UX A6)
        let a6: [(String, String, String)] = [
            ("walkie_new", "+ Nová vysielačka", "+ New walkie-talkie"),
            ("walkie_kind_direct", "S jedným kontaktom", "With one contact"),
            ("walkie_kind_group", "Izba s viacerými ľuďmi", "Room with several people"),
            ("walkie_kind_community", "Pre komunitu", "For a community"),
            ("walkie_community_new_room", "Nová izba pre celú komunitu", "New room for the whole community"),
            ("walkie_community_existing", "Zapnúť v existujúcej skupine alebo kanáli", "Turn on in an existing group or channel"),
            ("walkie_hold_to_talk", "Drž a hovor", "Hold to talk"),
            ("walkie_free", "Voľné", "Free"),
            ("walkie_speaking", "Hovorí %1$@", "%1$@ is talking"),
            ("walkie_not_connected", "Nepripojené", "Not connected"),
            ("ptt_connect", "Pripojiť", "Connect"),
            ("ptt_disconnect", "Odpojiť", "Disconnect"),
            ("walkie_chat", "Rozhovor", "Chat"),
            ("walkie_connected_names", "Pripojení: %1$@", "Connected: %1$@"),
            ("walkie_nobody_connected", "Nikto nie je pripojený", "Nobody is connected"),
            ("walkie_enable", "Zapnúť vysielačku", "Turn on walkie-talkie"),
            // PSST (R-2701-IOS D): every transmission is saved as an encrypted voice message.
            ("walkie_empty", "Vysielačka je hlasový kanál ako vysielačka: podržte tlačidlo a hovorte, ostatní vás hneď počujú. Každé vysielanie sa uloží do rozhovoru ako šifrovaná hlasová správa; server vidí len metadáta.",
             "A walkie-talkie is a voice channel: hold the button and talk, the others hear you right away. Every transmission is saved to the chat as an encrypted voice message; the server sees only metadata."),
            ("walkie_enable_text", "Členovia sa budú môcť jedným ťuknutím pripojiť a hovoriť podržaním tlačidla. Hovoriť môže vždy len jeden.",
             "Members can join with one tap and talk by holding the button. Only one person can talk at a time.")
        ]
        for (key, skText, enText) in a6 {
            #expect(sk[key] == skText, "\(key)")
            #expect(en[key] == enText, "\(key)")
        }
        #expect(sk["ptt_speaking"] == "Hovorí %1$@")
        #expect(PsstPTTSpecs.roomName == "Vysielačka")
    }

    @Test func slovakPlurals() throws {
        let sk = try table("sk")
        func fill(_ key: String, _ n: Int) -> String { (sk[key] ?? "").replacingOccurrences(of: "%1$@", with: "\(n)") }
        #expect(fill("ptt_connected_count_one", 1) == "1 pripojený")
        #expect(fill("ptt_connected_count_few", 3) == "3 pripojení")
        #expect(fill("ptt_connected_count_other", 5) == "5 pripojených")
    }

    @Test func tonesAreShortScripts() {
        for tone in PsstPTTTone.allCases {
            let script = PsstPTTTones.javaScript(tone)
            #expect(script.hasPrefix("(function(){") && script.hasSuffix("return true;})()"))
            #expect(!script.contains("\n"))
            #expect(PsstPTTTones.beeps(tone).reduce(0) { $0 + $1.duration + $1.pause } < 0.5)
        }
    }
}
