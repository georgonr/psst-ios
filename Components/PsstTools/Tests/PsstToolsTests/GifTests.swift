import CoreGraphics
import Foundation
@testable import PsstTools
import Testing

/// A Commons answer as the proxy returns it: formatversion 1, upload URLs already rewritten — plus one the proxy
/// missed (still upload.wikimedia.org), one foreign host, one PNG and one huge file.
let commonsFixture = #"""
{"batchcomplete":"","continue":{"gsroffset":20,"continue":"gsroffset||"},"query":{"pages":{
 "200":{"pageid":200,"ns":6,"title":"File:Dancing cat.gif","index":2,"imagerepository":"local","imageinfo":[{"url":"https://app.psst.pro/gif/media/wikipedia/commons/a/ab/Dancing_cat.gif","descriptionurl":"https://commons.wikimedia.org/wiki/File:Dancing_cat.gif","size":345678,"width":480,"height":360,"mime":"image/gif","thumburl":"https://app.psst.pro/gif/media/wikipedia/commons/thumb/a/ab/Dancing_cat.gif/220px-Dancing_cat.gif","thumbwidth":220,"thumbheight":165,"extmetadata":{"Artist":{"value":"<a href=\"//commons.wikimedia.org/wiki/User:Jana\">Jana &amp; Co</a>","source":"commons-desc-page"},"LicenseShortName":{"value":"CC BY-SA 4.0"}}}]},
 "100":{"pageid":100,"ns":6,"title":"File:Fireworks.gif","index":1,"imageinfo":[{"url":"https://upload.wikimedia.org/wikipedia/commons/1/1a/Fireworks.gif","size":1000,"width":200,"height":200,"mime":"image/gif","thumburl":"https://upload.wikimedia.org/wikipedia/commons/thumb/1/1a/Fireworks.gif/220px-Fireworks.gif","thumbwidth":220,"thumbheight":220}]},
 "300":{"pageid":300,"ns":6,"title":"File:Evil.gif","index":3,"imageinfo":[{"url":"https://evil.example.com/x.gif","size":10,"width":1,"height":1,"mime":"image/gif"}]},
 "400":{"pageid":400,"ns":6,"title":"File:Still.png","index":4,"imageinfo":[{"url":"https://app.psst.pro/gif/media/x.png","size":10,"width":1,"height":1,"mime":"image/png"}]},
 "500":{"pageid":500,"ns":6,"title":"File:Huge.gif","index":5,"imageinfo":[{"url":"https://app.psst.pro/gif/media/huge.gif","size":99000000,"width":4000,"height":3000,"mime":"image/gif"}]}
}}}
"""#

@Suite struct CommonsGifTests {
    @Test func parsesInSearchOrderAndKeepsEverythingOnTheProxy() throws {
        let items = try CommonsGifAPI.parseSearch(Data(commonsFixture.utf8))
        #expect(items.map(\.id) == [100, 200])
        let fireworks = items[0]
        #expect(fireworks.mediaURL.absoluteString == "https://app.psst.pro/gif/media/wikipedia/commons/1/1a/Fireworks.gif")
        #expect(fireworks.thumbnailURL.absoluteString == "https://app.psst.pro/gif/media/wikipedia/commons/thumb/1/1a/Fireworks.gif/220px-Fireworks.gif")
        let cat = items[1]
        #expect(cat.fileName == "Dancing cat.gif")
        #expect(cat.width == 480 && cat.height == 360 && cat.size == 345678 && cat.mimeType == "image/gif")
        #expect(cat.thumbnailWidth == 220)
        #expect(cat.artist == "Jana & Co")
        #expect(cat.license == "CC BY-SA 4.0")
        #expect(cat.attribution == "Wikimedia Commons · CC BY-SA 4.0 · Jana & Co")
        #expect(fireworks.attribution == "Wikimedia Commons")
        for item in items {
            #expect(item.mediaURL.host == "app.psst.pro" && item.thumbnailURL.host == "app.psst.pro")
        }
    }

    @Test func formatVersion2AndEmptyAnswers() throws {
        let v2 = #"{"query":{"pages":[{"pageid":7,"title":"File:A","index":1,"imageinfo":[{"url":"https://app.psst.pro/gif/media/a.gif","size":5,"width":2,"height":3,"mime":"image/gif"}]}]}}"#
        let items = try CommonsGifAPI.parseSearch(Data(v2.utf8))
        #expect(items.map(\.fileName) == ["A.gif"])
        #expect(items[0].thumbnailURL == items[0].mediaURL) // no thumbnail → the GIF itself, still via the proxy
        #expect(try CommonsGifAPI.parseSearch(Data(#"{"batchcomplete":""}"#.utf8)).isEmpty)
        #expect(throws: CommonsGifAPI.ParseError.self) { try CommonsGifAPI.parseSearch(Data("<html>".utf8)) }
    }

    @Test func urlRewriting() {
        #expect(CommonsGifAPI.proxied("https://upload.wikimedia.org/wikipedia/commons/x/y/Z%C3%A1.gif")?.absoluteString
            == "https://app.psst.pro/gif/media/wikipedia/commons/x/y/Z%C3%A1.gif")
        #expect(CommonsGifAPI.proxied("https://app.psst.pro/gif/media/a.gif")?.absoluteString == "https://app.psst.pro/gif/media/a.gif")
        #expect(CommonsGifAPI.proxied("https://commons.wikimedia.org/wiki/File:A.gif") == nil)
        #expect(CommonsGifAPI.proxied("http://upload.wikimedia.org/a.gif") == nil)
        #expect(CommonsGifAPI.proxied(nil) == nil)
    }

    @Test func requestsCarryTheMatrixToken() throws {
        let search = try #require(CommonsGifAPI.searchRequest(query: " mačka & pes ", accessToken: "tok"))
        #expect(search.url?.absoluteString == "https://app.psst.pro/gif/search?q=ma%C4%8Dka%20%26%20pes")
        #expect(search.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        #expect(CommonsGifAPI.searchRequest(query: "  ", accessToken: "tok") == nil)
        let media = try #require(CommonsGifAPI.mediaRequest(url: URL(string: "https://app.psst.pro/gif/media/a.gif")!, accessToken: "tok"))
        #expect(media.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
        #expect(CommonsGifAPI.mediaRequest(url: URL(string: "https://upload.wikimedia.org/a.gif")!, accessToken: "tok") == nil)
    }

    @Test func providerUsesTheProxyOnlyAndCaches() async throws {
        final class Transport: HTTPTransport, @unchecked Sendable {
            var seen: [URLRequest] = []
            func send(_ request: URLRequest) async throws -> (Data, Int) {
                seen.append(request)
                if request.url?.path == "/gif/search" { return (Data(commonsFixture.utf8), 200) }
                return (Data([0x47, 0x49, 0x46]), 200)
            }
        }
        let transport = Transport()
        let provider = CommonsGifProvider(transport: transport, accessToken: { "tok" })
        let items = try await provider.search("cat")
        #expect(items.count == 2)
        _ = try await provider.data(for: items[0].thumbnailURL)
        _ = try await provider.data(for: items[0].thumbnailURL)
        #expect(transport.seen.count == 2) // second thumbnail from the cache
        #expect(transport.seen.allSatisfy { $0.url?.host == "app.psst.pro" && $0.value(forHTTPHeaderField: "Authorization") == "Bearer tok" })
        await #expect(throws: GifProviderError.invalidRequest) { try await provider.data(for: URL(string: "https://upload.wikimedia.org/x.gif")!) }
        let noSession = CommonsGifProvider(transport: transport, accessToken: { nil })
        await #expect(throws: GifProviderError.noSession) { try await noSession.search("cat") }
    }

    @Test func animationDecoding() throws {
        let colors = (0..<4).map { CGColor(red: Double($0) / 4, green: 0.5, blue: 0.5, alpha: 1) }
        let data = try #require(GifAnimation.makeGIF(width: 40, height: 30, colors: colors, delay: 0.2))
        let animation = try #require(GifAnimation(data: data, maxPixelSize: nil))
        #expect(animation.frames.count == 4)
        #expect(abs(animation.duration - 0.8) < 0.01)
        #expect(animation.frameIndex(at: 0.1) == 0 && animation.frameIndex(at: 0.5) == 2 && animation.frameIndex(at: 0.9) == 0)
        #expect(GifAnimation.pixelSize(of: data)! == (40, 30))
        #expect(GifAnimation(data: Data("nope".utf8)) == nil)
    }
}
