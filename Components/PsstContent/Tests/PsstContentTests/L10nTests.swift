// PSST (L2c): every text exists in English and Slovak, every key used in the code is defined, no hard-coded texts.
import Foundation
@testable import PsstContent
import Testing

@Suite struct L10nTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    /// App-target files of L2c that use psstContentTr.
    static let appFiles = [
        "../../ElementX/Sources/Other/PsstContent/PsstContentGlue.swift",
        "../../ElementX/Sources/Screens/RoomScreen/ComposerToolbar/View/RoomAttachmentPicker.swift",
        "../../ElementX/Sources/Screens/Timeline/TimelineInteractionHandler.swift"
    ]

    func table(_ lang: String) throws -> [String: String] {
        let url = Self.root.appendingPathComponent("Sources/PsstContent/Resources/\(lang).lproj/Localizable.strings")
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
        for (k, v) in sk where k != "psst_checklist_progress" && k != "psst_checklist_ticked_by" {
            #expect(v != en[k] || v.range(of: "[a-z]{3,}", options: .regularExpression) == nil, "untranslated: \(k)")
        }
    }

    @Test func allKeysUsedInCodeExist() throws {
        let en = try table("en")
        let re = try NSRegularExpression(pattern: #"psstContentTr\(\s*"([a-z0-9_]+)""#)
        var used = Set<String>()
        for file in Self.swiftFiles(["Sources"] + Self.appFiles) {
            let s = try String(contentsOf: file, encoding: .utf8)
            for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) { used.insert(String(s[Range(m.range(at: 1), in: s)!])) }
        }
        #expect(used.count > 40)
        for file in Self.appFiles { #expect(FileManager.default.fileExists(atPath: Self.root.appendingPathComponent(file).path), "missing \(file)") }
        #expect(used.subtracting(en.keys).isEmpty, "missing: \(used.subtracting(en.keys).sorted())")
        #expect(psstContentTr("psst_checklist_progress", 2, 5) == "2/5")
    }

    @Test func galleryListsEveryScreen() async {
        let screens = await MainActor.run { PsstContentGallery.screens.map(\.id) }
        #expect(screens.count == 5)
        #expect(Set(screens).count == screens.count)
    }
}

@Suite struct NoHardcodedTextsTests {
    /// Code must not contain Slovak string literals — they would show in the English UI.
    @Test func noSlovakLiteralsOutsideTheStringsFiles() throws {
        let literal = try NSRegularExpression(pattern: #""(?:[^"\\\n]|\\.)*""#)
        let slovak = try NSRegularExpression(pattern: "[áäčďéíĺľňóôŕšťúýžÁČĎÉÍĽŇÓŠŤÚÝŽ]")
        var hits: [String] = []
        for file in L10nTests.swiftFiles(["Sources"] + L10nTests.appFiles) {
            for (i, line) in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated() {
                if line.trimmingCharacters(in: .whitespaces).hasPrefix("//") { continue }
                for m in literal.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                    let lit = String(line[Range(m.range, in: line)!])
                    if slovak.firstMatch(in: lit, range: NSRange(lit.startIndex..., in: lit)) != nil { hits.append("\(file.lastPathComponent):\(i + 1) \(lit)") }
                }
            }
        }
        #expect(hits.isEmpty, "hardcoded Slovak: \(hits)")
    }

    /// Any word-bearing literal passed directly to a SwiftUI text API must go through psstContentTr.
    @Test func viewTextsAreLocalized() throws {
        let call = try NSRegularExpression(pattern: #"(?:Text|Label|Button|navigationTitle|LabeledContent|Section|TextField|Toggle|accessibilityLabel|alert)\(\s*"((?:[^"\\\n]|\\.)*)""#)
        var hits: [String] = []
        for file in L10nTests.swiftFiles(["Sources"] + L10nTests.appFiles) {
            for (i, line) in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated() {
                for m in call.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                    var lit = String(line[Range(m.range(at: 1), in: line)!])
                    lit = lit.replacingOccurrences(of: #"\\\([^)]*\)+"#, with: "", options: .regularExpression)
                    if lit.range(of: "[A-Za-z]{2,}", options: .regularExpression) != nil { hits.append("\(file.lastPathComponent):\(i + 1) \(lit)") }
                }
            }
        }
        #expect(hits.isEmpty, "unlocalized view texts: \(hits)")
    }
}
