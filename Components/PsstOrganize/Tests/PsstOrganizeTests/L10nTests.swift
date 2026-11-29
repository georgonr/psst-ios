// PSST (L2-B): every text exists in English and Slovak, every key used in the code (package and app glue) is defined,
// and no Slovak / user-facing literal sneaks into the code.
import Foundation
@testable import PsstOrganize
import SwiftUI
import Testing

@Suite struct L10nTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The app-side glue files of this feature (they use PsstOrganizeL10n too).
    static let appFiles = [
        "../../ElementX/Sources/Other/PsstOrganizeGlue.swift",
        "../../ElementX/Sources/Screens/Timeline/View/ItemMenu/TimelineItemMenuAction.swift",
        "../../ElementX/Sources/Screens/Timeline/TimelineInteractionHandler.swift"
    ]

    func table(_ lang: String) throws -> [String: String] {
        let url = Self.root.appendingPathComponent("Sources/PsstOrganize/Resources/\(lang).lproj/Localizable.strings")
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
        // Slovak really is Slovak (not a copy of the English table).
        #expect(sk["org_folders_title"] == "Priečinky")
        #expect(sk["org_saved_title"] == "Uložené")
    }

    @Test func allKeysUsedInCodeExist() throws {
        let en = try table("en")
        let re = try NSRegularExpression(pattern: #"PsstOrganizeL10n\.tr\("([a-z0-9_]+)""#)
        var used = Set<String>()
        for f in Self.swiftFiles(["Sources"] + Self.appFiles) {
            let s = try String(contentsOf: f, encoding: .utf8)
            for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) { used.insert(String(s[Range(m.range(at: 1), in: s)!])) }
        }
        #expect(used.subtracting(en.keys).isEmpty, "missing: \(used.subtracting(en.keys).sorted())")
        #expect(Set(en.keys).subtracting(used).isEmpty, "unused: \(Set(en.keys).subtracting(used).sorted())")
        #expect(PsstOrganizeL10n.tr("org_folder_chat_count", 3).contains("3"))
        #expect(!PsstOrganizeL10n.tr("org_nf_explanation").contains("{app}"))
    }
}

@Suite struct NoHardcodedSlovakTests {
    @Test func noSlovakLiteralsOutsideTheStringsFiles() throws {
        let literal = try NSRegularExpression(pattern: #""(?:[^"\\\n]|\\.)*""#)
        let slovak = try NSRegularExpression(pattern: "[áäčďéíĺľňóôŕšťúýžÁČĎÉÍĽŇÓŠŤÚÝŽ]")
        var hits: [String] = []
        for f in L10nTests.swiftFiles(["Sources", "../../ElementX/Sources/Other/PsstOrganizeGlue.swift"]) {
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

    /// Word-bearing literals passed directly to SwiftUI text APIs must go through PsstOrganizeL10n.tr.
    @Test func viewTextsAreLocalized() throws {
        let call = try NSRegularExpression(pattern: #"(?:Text|Label|Button|navigationTitle|LabeledContent|Section|TextField|Toggle|accessibilityLabel)\(\s*"((?:[^"\\\n]|\\.)*)""#)
        var hits: [String] = []
        let views = L10nTests.swiftFiles(["Sources"]).filter { $0.lastPathComponent != "Gallery.swift" }
        for f in views {
            for (i, line) in try String(contentsOf: f, encoding: .utf8).components(separatedBy: "\n").enumerated() {
                for m in call.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                    var lit = String(line[Range(m.range(at: 1), in: line)!])
                    lit = lit.replacingOccurrences(of: #"\\\([^)]*\)+"#, with: "", options: .regularExpression)
                    lit = lit.replacingOccurrences(of: "99+", with: "")
                    if lit.rangeOfCharacter(from: .letters) != nil { hits.append("\(f.lastPathComponent):\(i + 1) \(lit)") }
                }
            }
        }
        #expect(hits.isEmpty, "unlocalized view texts: \(hits)")
    }
}

@MainActor @Suite struct GalleryTests {
    @Test func everyScreenIsListedOnce() {
        let screens = PsstOrganizeGallery.screens
        #expect(screens.count >= 8)
        #expect(Set(screens.map(\.id)).count == screens.count)
        for id in ["organize.folder-tabs", "organize.folder-editor", "organize.saved-pinned", "organize.no-forward-admin", "organize.no-forward-menu"] {
            #expect(screens.contains { $0.id == id }, "missing \(id)")
        }
    }

    @Test func mockTabsShowTheWorkFolder() {
        let model = MockData.foldersModel(selected: "work")
        // groups (Team, psst News is a channel → not included), + Boss explicitly, Family excluded
        #expect(model.filterRoomIDs == ["!team:psst.pro", "!boss:psst.pro"])
    }
}
