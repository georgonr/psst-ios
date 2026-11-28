// PSST (L2-F): every text exists in English and Slovak, every key used in the code (package and app glue) is defined,
// and no Slovak / user-facing literal sneaks into the code.
import Foundation
@testable import PsstContacts
import SwiftUI
import Testing

@Suite struct ContactsL10nTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The app-side glue of this feature (it uses contactsTr too).
    static let appFiles = ["../../ElementX/Sources/Other/PsstContacts"]

    func table(_ lang: String) throws -> [String: String] {
        let url = Self.root.appendingPathComponent("Sources/PsstContacts/Resources/\(lang).lproj/Localizable.strings")
        return try #require(NSDictionary(contentsOf: url) as? [String: String])
    }

    static func swiftFiles(_ paths: [String]) -> [URL] {
        paths.flatMap { path -> [URL] in
            let url = root.appendingPathComponent(path)
            if url.pathExtension == "swift" { return FileManager.default.fileExists(atPath: url.path) ? [url] : [] }
            return (FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? [])
                .filter { $0.pathExtension == "swift" }
        }
    }

    @Test func englishAndSlovakHaveTheSameKeysAndPlaceholders() throws {
        let en = try table("en"), sk = try table("sk")
        #expect(Set(en.keys) == Set(sk.keys))
        let ph = try NSRegularExpression(pattern: #"%\d\$@|\{app\}"#)
        func placeholders(_ s: String) -> [String] { ph.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { String(s[Range($0.range, in: s)!]) }.sorted() }
        for (k, v) in en { #expect(placeholders(v) == placeholders(sk[k] ?? ""), "placeholders differ: \(k)") }
        #expect(sk["contacts_edit_name"] == "Upraviť meno")
        #expect(sk["contacts_restore_name"] == "Obnoviť pôvodné meno")
    }

    @Test func allKeysUsedInCodeExist() throws {
        let en = try table("en")
        let re = try NSRegularExpression(pattern: #"contactsTr\("([a-z0-9_]+)""#)
        var used = Set<String>()
        for f in Self.swiftFiles(["Sources"] + Self.appFiles) {
            let s = try String(contentsOf: f, encoding: .utf8)
            for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) { used.insert(String(s[Range(m.range(at: 1), in: s)!])) }
        }
        #expect(used.subtracting(en.keys).isEmpty, "missing: \(used.subtracting(en.keys).sorted())")
        #expect(Set(en.keys).subtracting(used).isEmpty, "unused: \(Set(en.keys).subtracting(used).sorted())")
        #expect(contactsTr("contacts_too_long", 64).contains("64"))
        #expect(!contactsTr("contacts_store_notice_body").contains("{app}"))
    }
}

@Suite struct ContactsNoHardcodedSlovakTests {
    @Test func noSlovakLiteralsOutsideTheStringsFiles() throws {
        let literal = try NSRegularExpression(pattern: #""(?:[^"\\\n]|\\.)*""#)
        let slovak = try NSRegularExpression(pattern: "[áäčďéíĺľňóôŕšťúýžÁČĎÉÍĽŇÓŠŤÚÝŽ]")
        var hits: [String] = []
        for f in ContactsL10nTests.swiftFiles(["Sources"] + ContactsL10nTests.appFiles) {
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

    /// Word-bearing literals passed directly to SwiftUI text APIs must go through contactsTr.
    @Test func viewTextsAreLocalized() throws {
        let call = try NSRegularExpression(pattern: #"(?:Text|Label|Button|navigationTitle|LabeledContent|Section|TextField|Toggle|accessibilityLabel)\(\s*"((?:[^"\\\n]|\\.)*)""#)
        var hits: [String] = []
        let views = ContactsL10nTests.swiftFiles(["Sources"] + ContactsL10nTests.appFiles)
        for f in views {
            for (i, line) in try String(contentsOf: f, encoding: .utf8).components(separatedBy: "\n").enumerated() {
                for m in call.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                    var lit = String(line[Range(m.range(at: 1), in: line)!])
                    lit = lit.replacingOccurrences(of: #"\\\([^)]*\)+"#, with: "", options: .regularExpression)
                    if lit.rangeOfCharacter(from: .letters) != nil { hits.append("\(f.lastPathComponent):\(i + 1) \(lit)") }
                }
            }
        }
        #expect(hits.isEmpty, "unlocalized view texts: \(hits)")
    }
}

@MainActor @Suite struct ContactsGalleryTests {
    @Test func everyScreenIsListedOnce() {
        let screens = PsstContactsGallery.screens
        #expect(screens.count >= 5)
        #expect(Set(screens.map(\.id)).count == screens.count)
        for id in ["contacts.profile-nickname", "contacts.profile-empty", "contacts.editor", "contacts.room-list"] {
            #expect(screens.contains { $0.id == id }, "missing \(id)")
        }
    }

    @Test func profileModelEditAndRestore() {
        let store = PsstNicknameStore(directory: nil)
        var saved: [String?] = []
        let model = PsstNicknameProfileModel(userID: jan, originalName: "Ján", store: store) { name in
            saved.append(name)
            store.setLocal(name, for: jan, now: 1)
        }
        #expect(!model.hasNickname)
        model.beginEditing()
        #expect(model.draft == "Ján")
        model.draft = "  Janko "
        model.commit()
        #expect(saved == ["Janko"])
        #expect(model.nickname == "Janko")
        #expect(model.shownName == "Janko")
        model.beginEditing()
        model.draft = "Ján" // typing the original back = no custom name
        model.commit()
        #expect(saved == ["Janko", nil])
        model.restoreOriginal() // nothing to restore
        #expect(saved.count == 2)
    }
}
