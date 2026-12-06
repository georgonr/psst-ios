// PSST (R-2701): every community / welcome / forwarding text exists in English and Slovak, every key used in the code
// (package and app glue) is defined, and Slovak plural forms are right.
import Foundation
@testable import PsstCommunities
import Testing

@Suite struct CommunitiesL10nTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let appDirs = ["../../ElementX/Sources/Other/PsstCommunities"]

    func table(_ lang: String) throws -> [String: String] {
        let url = Self.root.appendingPathComponent("Sources/PsstCommunities/Resources/\(lang).lproj/Localizable.strings")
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
        let re = try NSRegularExpression(pattern: #"communitiesTr\("([a-z0-9_]+)""#)
        let plural = try NSRegularExpression(pattern: #"communitiesPlural\("([a-z0-9_]+)""#)
        var used = Set<String>()
        for file in Self.swiftFiles("Sources") + Self.appDirs.flatMap(Self.swiftFiles) {
            let s = try String(contentsOf: file, encoding: .utf8)
            for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) { used.insert(String(s[Range(m.range(at: 1), in: s)!])) }
            for m in plural.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
                let base = String(s[Range(m.range(at: 1), in: s)!])
                used.formUnion(["\(base)_one", "\(base)_few", "\(base)_other"])
            }
        }
        #expect(used.subtracting(en.keys).isEmpty, "missing: \(used.subtracting(en.keys).sorted())")
        #expect(Set(en.keys).subtracting(used).isEmpty, "unused: \(Set(en.keys).subtracting(used).sorted())")
    }

    @Test func specNamesAndTexts() throws {
        let sk = try table("sk"), en = try table("en")
        #expect(sk["community"] == "Komunita" && sk["communities"] == "Komunity")
        #expect(en["community"] == "Community" && en["communities"] == "Communities")
        #expect(sk["community_announcements_name"] == "Oznámenia" && en["community_announcements_name"] == "Announcements")
        #expect(sk["community_remove_reason"] == "Odstránený z komunity" && en["community_remove_reason"] == "Removed from the community")
        #expect(sk["community_child_join"] == "Pridať sa" && sk["community_child_request"] == "Požiadať o vstup" && sk["community_child_open"] == "Otvoriť")
        #expect(sk["community_access_approval"] == "Vstup na schválenie" && en["community_access_approval"] == "Join on approval")
        #expect(sk["community_open_to_members"] == "Sprístupniť členom komunity" && en["community_open_to_members"] == "Open to community members")
        #expect(sk["community_admins"] == "Správcovia" && sk["community_remove_member"] == "Odstrániť z komunity")
        #expect(sk["welcome_title"] == "Uvítacia správa" && en["welcome_title"] == "Welcome message")
        #expect(sk["forwarded_from"] == "Preposlané z %1$@" && en["forwarded_from"] == "Forwarded from %1$@")
        func fill(_ s: String?, _ n: Int) -> String { (s ?? "").replacingOccurrences(of: "%1$@", with: "\(n)") }
        #expect(fill(sk["community_members_one"], 1) == "1 člen")
        #expect(fill(sk["community_members_few"], 4) == "4 členovia")
        #expect(fill(sk["community_members_other"], 5) == "5 členov")
    }

    @Test func slovakIsNotEnglish() throws {
        let en = try table("en"), sk = try table("sk")
        let same = en.filter { sk[$0.key] == $0.value && $0.value.count > 3 }.map(\.key)
        #expect(same.isEmpty, "untranslated: \(same)")
    }

    @MainActor @Test func galleryHasEveryScreenOnce() {
        let ids = PsstCommunitiesGallery.screens.map(\.id)
        #expect(ids.count == Set(ids).count)
        #expect(ids.count == 8)
    }
}
