// PSST (L2-A): every channel / topic text exists in English and Slovak, every key used in the code (package and app
// glue) is defined, and no user-facing text is hard-coded.
import Foundation
@testable import PsstRooms
import Testing

@Suite struct RoomsL10nTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// App-target files that use `roomsTr` (PSST L2-A glue).
    static let appFiles = ["../../ElementX/Sources/Other/PsstRooms/PsstRoomsGlue.swift",
                           "../../ElementX/Sources/Screens/HomeScreen/View/HomeScreen.swift"]

    func table(_ lang: String) throws -> [String: String] {
        let url = Self.root.appendingPathComponent("Sources/PsstRooms/Resources/\(lang).lproj/Localizable.strings")
        return try #require(NSDictionary(contentsOf: url) as? [String: String])
    }

    static func swiftFiles(_ path: String) -> [URL] {
        let url = root.appendingPathComponent(path)
        if url.pathExtension == "swift" { return FileManager.default.fileExists(atPath: url.path) ? [url] : [] }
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
        let re = try NSRegularExpression(pattern: #"roomsTr\("([a-z0-9_]+)""#)
        let plural = try NSRegularExpression(pattern: #"roomsPlural\("([a-z0-9_]+)""#)
        var used = Set<String>()
        for file in Self.swiftFiles("Sources") + Self.appFiles.flatMap(Self.swiftFiles) {
            let s = try String(contentsOf: file, encoding: .utf8)
            for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) { used.insert(String(s[Range(m.range(at: 1), in: s)!])) }
            // PSST (R-2701): roomsPlural("base", n) uses base_one / base_few / base_other.
            for m in plural.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
                let base = String(s[Range(m.range(at: 1), in: s)!])
                used.formUnion(["\(base)_one", "\(base)_few", "\(base)_other"])
            }
        }
        // PSST (R-2701-UX C/H): the help topic titles are looked up by slug.
        used.formUnion(PsstHelp.topics.map { PsstHelp.titleKey(topic: $0) })
        #expect(used.count > 60)
        #expect(used.subtracting(en.keys).isEmpty, "missing: \(used.subtracting(en.keys).sorted())")
        #expect(Set(en.keys).subtracting(used).isEmpty, "unused: \(Set(en.keys).subtracting(used).sorted())")
        #expect(roomsPlural("channel_comments", 3).contains("3"))
    }

    /// The app recognises anchors in the discussion timeline by this prefix before parsing their JSON.
    @Test func anchorBodiesStartWithTheSpeechBalloonInEveryLanguage() throws {
        for lang in ["en", "sk"] {
            #expect(try table(lang)["channel_anchor_body"]?.hasPrefix("💬") == true, "\(lang)")
        }
    }

    @Test func slovakIsNotEnglish() throws {
        let en = try table("en"), sk = try table("sk")
        let same = en.filter { sk[$0.key] == $0.value && $0.value.count > 3 && $0.key != "help_topic_lora" }.map(\.key) // LoRa in both
        #expect(same.isEmpty, "untranslated: \(same)")
    }
}

@Suite struct RoomsNoHardcodedTextTests {
    /// Gallery.swift holds mock chat CONTENT (what users would type), not UI texts, so it is exempt.
    static let exempt: Set<String> = ["Gallery.swift"]

    static func files() -> [URL] {
        // Only psst lab L2-A code: the existing app files (e.g. HomeScreen.swift with its "LoRa" label) are not ours.
        (RoomsL10nTests.swiftFiles("Sources") + RoomsL10nTests.swiftFiles("../../ElementX/Sources/Other/PsstRooms"))
            .filter { !exempt.contains($0.lastPathComponent) }
    }

    @Test func noSlovakLiteralsOutsideTheStringsFiles() throws {
        let literal = try NSRegularExpression(pattern: #""(?:[^"\\\n]|\\.)*""#)
        let slovak = try NSRegularExpression(pattern: "[áäčďéíĺľňóôŕšťúýžÁČĎÉÍĽŇÓŠŤÚÝŽ]")
        var hits: [String] = []
        for f in Self.files() {
            for (i, line) in try String(contentsOf: f, encoding: .utf8).components(separatedBy: "\n").enumerated() {
                if line.trimmingCharacters(in: .whitespaces).hasPrefix("//") { continue }
                for m in literal.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                    let lit = String(line[Range(m.range, in: line)!])
                    if slovak.firstMatch(in: lit, range: NSRange(lit.startIndex..., in: lit)) != nil { hits.append("\(f.lastPathComponent):\(i + 1) \(lit)") }
                }
            }
        }
        #expect(hits.isEmpty, "hardcoded Slovak: \(hits)")
    }

    /// A word-bearing literal passed straight to a SwiftUI text API must go through roomsTr.
    @Test func viewTextsAreLocalized() throws {
        let call = try NSRegularExpression(pattern: #"(?:Text|Label|Button|navigationTitle|LabeledContent|Section|TextField|Toggle|accessibilityLabel)\(\s*"((?:[^"\\\n]|\\.)*)""#)
        var hits: [String] = []
        for f in Self.files() {
            for (i, line) in try String(contentsOf: f, encoding: .utf8).components(separatedBy: "\n").enumerated() {
                for m in call.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                    var lit = String(line[Range(m.range(at: 1), in: line)!])
                    lit = lit.replacingOccurrences(of: #"\\\([^)]*\)+"#, with: "", options: .regularExpression)
                    if lit.range(of: "[A-Za-z]{2,}", options: .regularExpression) != nil { hits.append("\(f.lastPathComponent):\(i + 1) \(lit)") }
                }
            }
        }
        #expect(hits.isEmpty, "unlocalized view texts: \(hits)")
    }

    // MARK: PSST (R-2701): plural forms (B2 subscribers, B4 comments)

    @Test func slovakPluralCategories() {
        #expect(PsstPlural.category(0, language: "sk") == .other)
        #expect(PsstPlural.category(1, language: "sk") == .one)
        for n in 2...4 { #expect(PsstPlural.category(n, language: "sk") == .few) }
        for n in [5, 11, 21, 22, 100] { #expect(PsstPlural.category(n, language: "sk") == .other) }
        #expect(PsstPlural.category(1, language: "en") == .one)
        #expect(PsstPlural.category(2, language: "en") == .other)
        #expect(PsstPlural.category(0, language: "en") == .other)
    }

    @Test func slovakAndEnglishPluralTexts() throws {
        let sk = try RoomsL10nTests().table("sk"), en = try RoomsL10nTests().table("en")
        func fill(_ s: String?, _ n: Int) -> String { (s ?? "").replacingOccurrences(of: "%1$@", with: "\(n)") }
        #expect(fill(sk["channel_comments_one"], 1) == "1 komentár")
        #expect(fill(sk["channel_comments_few"], 3) == "3 komentáre")
        #expect(fill(sk["channel_comments_other"], 5) == "5 komentárov")
        #expect(sk["channel_comments_none"] == "Komentovať")
        #expect(fill(en["channel_comments_one"], 1) == "1 comment")
        #expect(fill(en["channel_comments_other"], 7) == "7 comments")
        #expect(en["channel_comments_none"] == "Comment")
        #expect(fill(sk["channel_subscribers_one"], 1) == "1 odberateľ")
        #expect(fill(sk["channel_subscribers_few"], 2) == "2 odberatelia")
        #expect(fill(sk["channel_subscribers_other"], 5) == "5 odberateľov")
        #expect(fill(sk["channel_subscribers_other"], 0) == "0 odberateľov")
        #expect(fill(en["channel_subscribers_one"], 1) == "1 subscriber")
        #expect(fill(en["channel_subscribers_other"], 12) == "12 subscribers")
    }

    @Test func commentsLabelUsesPluralForms() {
        #expect(PsstChannelPostSummary.empty.commentsLabel == roomsTr("channel_comments_none"))
        let one = PsstChannelPostSummary(anchorEventID: "$a", commentCount: 1, reactions: [])
        #expect(one.commentsLabel == roomsPlural("channel_comments", 1))
        #expect(one.commentsLabel.contains("1"))
        #expect(roomsPlural("channel_comments", 3, language: "sk") == roomsTr("channel_comments_few", 3))
    }
}
