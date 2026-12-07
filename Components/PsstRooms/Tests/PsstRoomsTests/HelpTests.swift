// PSST (R-2701-UX C/H): help topics link to https://psst.pro/docs/<sk|en>/<slug>.
import Foundation
@testable import PsstRooms
import Testing

@Suite struct HelpTests {
    @Test func topicURLs() {
        #expect(PsstHelp.topics.count == 20)
        #expect(PsstHelp.topics.first == "first-steps" && PsstHelp.topics.last == "changelog")
        #expect(PsstHelp.url(topic: "walkie-talkie", language: "sk").absoluteString == "https://psst.pro/docs/sk/walkie-talkie")
        #expect(PsstHelp.url(topic: "threads", language: "en").absoluteString == "https://psst.pro/docs/en/threads")
        #expect(PsstHelp.indexURL(language: "sk").absoluteString == "https://psst.pro/docs/sk/")
    }

    @Test func languageIsSlovakOnlyForSlovak() {
        #expect(PsstHelp.language("sk") == "sk")
        #expect(PsstHelp.language("sk-SK") == "sk")
        #expect(PsstHelp.language("en") == "en")
        #expect(PsstHelp.language("de") == "en")
    }

    @Test func everyTopicHasATitleInBothLanguages() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for lang in ["en", "sk"] {
            let url = root.appendingPathComponent("Sources/PsstRooms/Resources/\(lang).lproj/Localizable.strings")
            let table = try #require(NSDictionary(contentsOf: url) as? [String: String])
            for slug in PsstHelp.topics {
                #expect(table["help_topic_" + slug.replacingOccurrences(of: "-", with: "_")]?.isEmpty == false, "\(lang) \(slug)")
            }
        }
        let sk = try #require(NSDictionary(contentsOf: root.appendingPathComponent("Sources/PsstRooms/Resources/sk.lproj/Localizable.strings")) as? [String: String])
        #expect(sk["help_topic_screen_protection"] == "Ochrana obrazovky a zákaz preposielania")
        #expect(sk["help_title"] == "Pomocník" && sk["help_documentation"] == "Dokumentácia")
    }
}
