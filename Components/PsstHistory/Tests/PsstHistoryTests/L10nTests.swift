// PSST (L2-E): every text exists in English and Slovak, every key used exists, no hard-coded user-facing strings.
import Foundation
@testable import PsstHistory
import Testing

@Suite struct L10nTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    /// App-target glue of clear history (checked too, so a missing key fails here and not on the phone).
    static let appFiles = ["../../ElementX/Sources/Other/PsstHistory",
                           "../../ElementX/Sources/Screens/RoomDetailsScreen/View/PsstHistoryRoomSection.swift"]

    func table(_ lang: String) throws -> [String: String] {
        let url = Self.root.appendingPathComponent("Sources/PsstHistory/Resources/\(lang).lproj/Localizable.strings")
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
        func placeholders(_ s: String) -> [String] { Set(ph.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { String(s[Range($0.range, in: s)!]) }).sorted() }
        for (k, v) in en { #expect(placeholders(v) == placeholders(sk[k] ?? ""), "placeholders differ: \(k)") }
    }

    @Test func allKeysUsedInCodeExist() throws {
        let en = try table("en")
        let re = try NSRegularExpression(pattern: #"\bhistoryTr\("([a-z0-9_]+)""#)
        var used = Set<String>()
        for file in Self.swiftFiles(["Sources"] + Self.appFiles) {
            let s = try String(contentsOf: file, encoding: .utf8)
            for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) { used.insert(String(s[Range(m.range(at: 1), in: s)!])) }
        }
        #expect(used.count > 30)
        #expect(used.subtracting(en.keys).isEmpty, "missing: \(used.subtracting(en.keys).sorted())")
        #expect(Set(en.keys).subtracting(used).isEmpty, "unused: \(Set(en.keys).subtracting(used).sorted())")
        #expect(historyTr("history_progress_redacting", 3, 10).contains("10"))
        #expect(!historyTr("history_local_footer").contains("{app}"))
    }

    @Test func noSlovakLiteralsOutsideTheStringsFiles() throws {
        let files = Self.swiftFiles(["Sources/PsstHistory/Model", "Sources/PsstHistory/Server", "Sources/PsstHistory/UI"] + Self.appFiles)
        let literal = try NSRegularExpression(pattern: #""(?:[^"\\\n]|\\.)*""#)
        let slovak = try NSRegularExpression(pattern: "[áäčďéíĺľňóôŕšťúýžÁČĎÉÍĽŇÓŠŤÚÝŽ]")
        var hits: [String] = []
        for f in files {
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

    /// Word-bearing literals passed directly to SwiftUI text APIs must go through historyTr().
    @Test func viewTextsAreLocalized() throws {
        let files = Self.swiftFiles(["Sources/PsstHistory/UI"] + Self.appFiles)
        let call = try NSRegularExpression(pattern: #"(?:Text|Label|Button|navigationTitle|Section|Toggle|accessibilityLabel)\(\s*"((?:[^"\\\n]|\\.)*)""#)
        var hits: [String] = []
        for f in files {
            for (i, line) in try String(contentsOf: f, encoding: .utf8).components(separatedBy: "\n").enumerated() {
                for m in call.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                    let lit = String(line[Range(m.range(at: 1), in: line)!])
                    if lit.range(of: "[A-Za-z]{2,}", options: .regularExpression) != nil { hits.append("\(f.lastPathComponent):\(i + 1) \(lit)") }
                }
            }
        }
        #expect(hits.isEmpty, "unlocalized view texts: \(hits)")
    }

    @Test func galleryHasEveryScreen() async {
        let ids = await MainActor.run { PsstHistoryGallery.screens.map(\.id) }
        #expect(ids == ["history-dm-both", "history-dm-own-only", "history-group", "history-progress", "history-rate-limit",
                        "history-done", "history-offline", "history-swipe"])
    }
}
