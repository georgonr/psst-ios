//
// PSST (D111): psst links — builder and parser tests (every row of the D111 spec table and every accepted form).
//

import Foundation
@testable import PsstLinks
import Testing

struct PsstLinksBuilderTests {
    // MARK: Spec table

    @Test
    func userLink() {
        #expect(PsstLinks.userPermalink("@alice:psst.pro") == "https://psst.pro/u/@alice:psst.pro")
    }

    @Test
    func roomAliasLinkEncodesHash() {
        #expect(PsstLinks.roomAliasPermalink("#general:psst.pro") == "https://psst.pro/r/%23general:psst.pro")
        #expect(PsstLinks.roomAliasPermalink("#general:psst.pro")?.contains("#") == false)
    }

    @Test
    func roomIDLinkWithVia() {
        #expect(PsstLinks.roomPermalink("!AbCd:psst.pro", via: ["psst.pro"]) == "https://psst.pro/r/!AbCd:psst.pro?via=psst.pro")
    }

    @Test
    func roomIDLinkWithoutVia() {
        #expect(PsstLinks.roomPermalink("!AbCd:psst.pro") == "https://psst.pro/r/!AbCd:psst.pro")
    }

    @Test
    func roomIDLinkWithSeveralVias() {
        #expect(PsstLinks.roomPermalink("!AbCd:psst.pro", via: ["psst.pro", "matrix.org", "example.com:8448"])
            == "https://psst.pro/r/!AbCd:psst.pro?via=psst.pro&via=matrix.org&via=example.com:8448")
    }

    @Test
    func eventInRoomIDLink() {
        #expect(PsstLinks.eventPermalink("$evtId", roomID: "!AbCd:psst.pro", via: ["psst.pro"])
            == "https://psst.pro/r/!AbCd:psst.pro/$evtId?via=psst.pro")
    }

    @Test
    func eventInRoomAliasLink() {
        #expect(PsstLinks.eventPermalink("$evtId", roomAlias: "#general:psst.pro") == "https://psst.pro/r/%23general:psst.pro/$evtId")
    }

    @Test
    func viaIsOnlyForRoomIDLinks() {
        #expect(PsstLinks.permalink(for: .init(id: .roomAlias("#general:psst.pro"), via: ["psst.pro"])) == "https://psst.pro/r/%23general:psst.pro")
        #expect(PsstLinks.permalink(for: .init(id: .user("@alice:psst.pro"), via: ["psst.pro"])) == "https://psst.pro/u/@alice:psst.pro")
        #expect(PsstLinks.permalink(for: .init(id: .eventOnRoomAlias(alias: "#g:psst.pro", eventID: "$e"), via: ["psst.pro"]))
            == "https://psst.pro/r/%23g:psst.pro/$e")
    }

    // MARK: Encoding

    @Test
    func segmentEncodingIsEncodeURIComponentKeepingSigils() {
        #expect(PsstLinks.encodeSegment("@a:b") == "@a:b")
        #expect(PsstLinks.encodeSegment("!x:y") == "!x:y")
        #expect(PsstLinks.encodeSegment("$e") == "$e")
        #expect(PsstLinks.encodeSegment("#r:s") == "%23r:s")
        #expect(PsstLinks.encodeSegment("a/b") == "a%2Fb")
        #expect(PsstLinks.encodeSegment("a?b&c=d") == "a%3Fb%26c%3Dd")
        #expect(PsstLinks.encodeSegment("a b+c%") == "a%20b%2Bc%25")
        #expect(PsstLinks.encodeSegment("-_.!~*'()") == "-_.!~*'()")
        #expect(PsstLinks.encodeSegment("ž") == "%C5%BE")
    }

    @Test
    func historicalUserIDWithSlashStaysOneSegment() throws {
        let userID = "@abc.def_-=/x:psst.pro"
        let link = try #require(PsstLinks.userPermalink(userID))
        #expect(link == "https://psst.pro/u/@abc.def_-%3D%2Fx:psst.pro")
        #expect(PsstLinks.parse(link) == .user(userID))
    }

    @Test
    func eventIDWithSlashAndPlusIsEncoded() throws {
        let link = try #require(PsstLinks.eventPermalink("$a/b+c", roomID: "!r:psst.pro"))
        #expect(link == "https://psst.pro/r/!r:psst.pro/$a%2Fb%2Bc")
        #expect(PsstLinks.parse(link) == .event("$a/b+c", inRoom: "!r:psst.pro"))
    }

    @Test
    func roomVersion12RoomIDWithoutServer() {
        #expect(PsstLinks.roomPermalink("!AbCdEf", via: ["psst.pro"]) == "https://psst.pro/r/!AbCdEf?via=psst.pro")
    }

    @Test
    func everyBuiltLinkIsAValidURL() {
        let links: [PsstLink] = [.user("@alice:psst.pro"), .roomAlias("#general:psst.pro"), .room("!AbCd:psst.pro", via: ["psst.pro"]),
                                 .event("$evtId", inRoom: "!AbCd:psst.pro", via: ["psst.pro"]), .event("$evtId", inRoomAlias: "#general:psst.pro")]
        for link in links {
            let url = PsstLinks.permalinkURL(for: link)
            #expect(url?.host == "psst.pro")
            #expect(url?.fragment == nil)
            #expect(url?.absoluteString.hasPrefix("https://psst.pro/") == true)
        }
    }

    // MARK: Invalid input

    @Test
    func malformedIdentifiersBuildNothing() {
        #expect(PsstLinks.userPermalink("alice") == nil)
        #expect(PsstLinks.userPermalink("@alice") == nil)
        #expect(PsstLinks.userPermalink("This1sN0tV4lid!@#$%^&*()") == nil)
        #expect(PsstLinks.userPermalink("") == nil)
        #expect(PsstLinks.roomAliasPermalink("general:psst.pro") == nil)
        #expect(PsstLinks.roomAliasPermalink("#general") == nil)
        #expect(PsstLinks.roomPermalink("AbCd:psst.pro") == nil)
        #expect(PsstLinks.eventPermalink("evt", roomID: "!AbCd:psst.pro") == nil)
        #expect(PsstLinks.userPermalink("@al ice:psst.pro") == nil)
    }
}

struct PsstLinksParserTests {
    // MARK: Generated form (spec table)

    @Test
    func parsesGeneratedForms() {
        #expect(PsstLinks.parse("https://psst.pro/u/@alice:psst.pro") == .user("@alice:psst.pro"))
        #expect(PsstLinks.parse("https://psst.pro/r/%23general:psst.pro") == .roomAlias("#general:psst.pro"))
        #expect(PsstLinks.parse("https://psst.pro/r/!AbCd:psst.pro?via=psst.pro") == .room("!AbCd:psst.pro", via: ["psst.pro"]))
        #expect(PsstLinks.parse("https://psst.pro/r/!AbCd:psst.pro/$evtId?via=psst.pro") == .event("$evtId", inRoom: "!AbCd:psst.pro", via: ["psst.pro"]))
        #expect(PsstLinks.parse("https://psst.pro/r/%23general:psst.pro/$evtId") == .event("$evtId", inRoomAlias: "#general:psst.pro"))
    }

    @Test
    func parsesSeveralVias() {
        #expect(PsstLinks.parse("https://psst.pro/r/!AbCd:psst.pro?via=psst.pro&via=matrix.org")
            == .room("!AbCd:psst.pro", via: ["psst.pro", "matrix.org"]))
        #expect(PsstLinks.parse("https://psst.pro/r/!AbCd:psst.pro?foo=bar&via=a.org&via=")
            == .room("!AbCd:psst.pro", via: ["a.org"]))
    }

    @Test
    func parsesTrailingSlashAndPercentEncodedSigils() {
        #expect(PsstLinks.parse("https://psst.pro/u/@alice:psst.pro/") == .user("@alice:psst.pro"))
        #expect(PsstLinks.parse("https://psst.pro/u/%40alice%3Apsst.pro") == .user("@alice:psst.pro"))
        #expect(PsstLinks.parse("https://psst.pro/r/%21AbCd%3Apsst.pro/%24evt") == .event("$evt", inRoom: "!AbCd:psst.pro"))
    }

    // MARK: Fragment form

    @Test
    func parsesFragmentForm() {
        #expect(PsstLinks.parse("https://psst.pro/r/#general:psst.pro") == .roomAlias("#general:psst.pro"))
        #expect(PsstLinks.parse("https://psst.pro/r/#general:psst.pro/$evt") == .event("$evt", inRoomAlias: "#general:psst.pro"))
        #expect(PsstLinks.parse("https://psst.pro/r#general:psst.pro") == .roomAlias("#general:psst.pro"))
    }

    @Test
    func fragmentFormFromURLObject() throws {
        let url = try #require(URL(string: "https://psst.pro/r/#general:psst.pro"))
        #expect(PsstLinks.parse(url.absoluteString) == .roomAlias("#general:psst.pro"))
    }

    // MARK: Hosts

    @Test
    func parsesWWWHostAndUppercaseHostAndHTTP() {
        #expect(PsstLinks.parse("https://www.psst.pro/u/@alice:psst.pro") == .user("@alice:psst.pro"))
        #expect(PsstLinks.parse("https://www.psst.pro/r/#general:psst.pro") == .roomAlias("#general:psst.pro"))
        #expect(PsstLinks.parse("https://PSST.pro/u/@alice:psst.pro") == .user("@alice:psst.pro"))
        #expect(PsstLinks.parse("http://psst.pro/u/@alice:psst.pro") == .user("@alice:psst.pro"))
        #expect(PsstLinks.parsePsstLink("https://www.psst.pro/r/%23general:psst.pro") == .roomAlias("#general:psst.pro"))
    }

    @Test
    func rejectsOtherHostsAndPaths() {
        #expect(PsstLinks.parse("https://evil.pro/u/@alice:psst.pro") == nil)
        #expect(PsstLinks.parse("https://psst.pro.evil.com/u/@alice:psst.pro") == nil)
        #expect(PsstLinks.parse("https://psst.pro/") == nil)
        #expect(PsstLinks.parse("https://psst.pro/support") == nil)
        #expect(PsstLinks.parse("https://psst.pro/u/") == nil)
        #expect(PsstLinks.parse("https://psst.pro/u/alice") == nil)
        #expect(PsstLinks.parse("https://psst.pro/u/@alice:psst.pro/$evt") == nil)
        #expect(PsstLinks.parse("https://psst.pro/r/general:psst.pro") == nil)
        #expect(PsstLinks.parse("https://psst.pro/r/!a:b/$e/extra") == nil)
        #expect(PsstLinks.parse("https://psst.pro/x/@alice:psst.pro") == nil)
        #expect(PsstLinks.parse("ftp://psst.pro/u/@alice:psst.pro") == nil)
        #expect(PsstLinks.parse("not a link") == nil)
        #expect(PsstLinks.parse("") == nil)
        #expect(PsstLinks.parsePsstLink("https://matrix.to/#/@alice:psst.pro") == nil)
    }

    // MARK: matrix.to (old links keep opening)

    @Test
    func parsesMatrixToLinks() {
        #expect(PsstLinks.parse("https://matrix.to/#/@bob:matrix.org?via=matrix.org") == .init(id: .user("@bob:matrix.org"), via: ["matrix.org"]))
        #expect(PsstLinks.parse("https://matrix.to/#/!roomidentifier:matrix.org?via=matrix.org") == .room("!roomidentifier:matrix.org", via: ["matrix.org"]))
        #expect(PsstLinks.parse("https://matrix.to/#/%23roomalias:matrix.org") == .roomAlias("#roomalias:matrix.org"))
        #expect(PsstLinks.parse("https://matrix.to/#/#roomalias:matrix.org") == .roomAlias("#roomalias:matrix.org"))
        #expect(PsstLinks.parse("https://matrix.to/#/!roomidentifier:matrix.org/$eventidentifier?via=matrix.org")
            == .event("$eventidentifier", inRoom: "!roomidentifier:matrix.org", via: ["matrix.org"]))
        #expect(PsstLinks.parse("https://matrix.to/#/#roomalias:matrix.org/$eventidentifier")
            == .event("$eventidentifier", inRoomAlias: "#roomalias:matrix.org"))
        #expect(PsstLinks.parse("https://matrix.to/#/@abc_-=%2Fx:matrix.org") == .user("@abc_-=/x:matrix.org"))
    }

    @Test
    func rejectsInvalidMatrixToLinks() {
        #expect(PsstLinks.parse("https://matrix.to/#/someroom/someevent") == nil)
        #expect(PsstLinks.parse("https://matrix.to/") == nil)
        #expect(PsstLinks.parse("https://matrix.to/#/") == nil)
        #expect(PsstLinks.parse("https://matrix.to/#/@alice:x/$e") == nil)
        #expect(PsstLinks.parse("https://www.matrix.org") == nil)
    }

    // MARK: matrix: URIs (MSC2312)

    @Test
    func parsesMatrixURIs() {
        #expect(PsstLinks.parse("matrix:u/alice:psst.pro") == .user("@alice:psst.pro"))
        #expect(PsstLinks.parse("matrix:u/alice:psst.pro?action=chat") == .user("@alice:psst.pro"))
        #expect(PsstLinks.parse("matrix:r/general:psst.pro") == .roomAlias("#general:psst.pro"))
        #expect(PsstLinks.parse("matrix:roomid/AbCd:psst.pro?via=psst.pro&via=matrix.org")
            == .room("!AbCd:psst.pro", via: ["psst.pro", "matrix.org"]))
        #expect(PsstLinks.parse("matrix:roomid/hello:matrix.org/e/world?via=matrix.org")
            == .event("$world", inRoom: "!hello:matrix.org", via: ["matrix.org"]))
        #expect(PsstLinks.parse("matrix:r/general:psst.pro/e/evt") == .event("$evt", inRoomAlias: "#general:psst.pro"))
        #expect(PsstLinks.parse("matrix://psst.pro/u/alice:psst.pro") == .user("@alice:psst.pro"))
        #expect(PsstLinks.parse("matrix:user/alice:psst.pro") == .user("@alice:psst.pro"))
    }

    @Test
    func rejectsInvalidMatrixURIs() {
        #expect(PsstLinks.parse("matrix:") == nil)
        #expect(PsstLinks.parse("matrix:x/alice:psst.pro") == nil)
        #expect(PsstLinks.parse("matrix:u/alice") == nil)
        #expect(PsstLinks.parse("matrix:u/alice:psst.pro/e/evt") == nil)
        #expect(PsstLinks.parse("matrix:roomid/a:b/x/evt") == nil)
    }

    // MARK: Element-style web client links

    @Test
    func parsesElementStyleLinks() {
        #expect(PsstLinks.parse("https://app.psst.pro/#/room/!AbCd:psst.pro") == .room("!AbCd:psst.pro"))
        #expect(PsstLinks.parse("https://app.psst.pro/#/room/#general:psst.pro") == .roomAlias("#general:psst.pro"))
        #expect(PsstLinks.parse("https://app.psst.pro/#/room/%23general:psst.pro/$evt") == .event("$evt", inRoomAlias: "#general:psst.pro"))
        #expect(PsstLinks.parse("https://app.psst.pro/#/room/!AbCd:psst.pro/$evt?via=psst.pro")
            == .event("$evt", inRoom: "!AbCd:psst.pro", via: ["psst.pro"]))
        #expect(PsstLinks.parse("https://app.psst.pro/#/user/@alice:psst.pro") == .user("@alice:psst.pro"))
        #expect(PsstLinks.parse("https://app.element.io/#/room/!a:b", elementWebHosts: ["app.element.io"]) == .room("!a:b"))
    }

    @Test
    func elementStyleLinksNeedAConfiguredHost() {
        #expect(PsstLinks.parse("https://app.element.io/#/room/!a:b") == nil)
        #expect(PsstLinks.parse("https://app.psst.pro/#/room/!a:b", elementWebHosts: []) == nil)
        #expect(PsstLinks.parse("https://app.psst.pro/#/home") == nil)
        #expect(PsstLinks.parse("https://app.psst.pro/terms.html") == nil)
    }

    // MARK: Round trips

    static let roundTripLinks: [PsstLink] = [
        .user("@alice:psst.pro"),
        .user("@abc.def_-=/x:psst.pro"),
        .roomAlias("#general:psst.pro"),
        .roomAlias("#ž?&=:psst.pro"),
        .room("!AbCd:psst.pro", via: ["psst.pro"]),
        .room("!AbCd:psst.pro", via: ["psst.pro", "matrix.org", "example.com:8448"]),
        .room("!AbCdEf"),
        .event("$evtId", inRoom: "!AbCd:psst.pro", via: ["psst.pro"]),
        .event("$evt/Id+=", inRoom: "!AbCd:psst.pro"),
        .event("$evtId", inRoomAlias: "#general:psst.pro")
    ]

    @Test(arguments: roundTripLinks)
    func psstLinkRoundTrip(_ link: PsstLink) throws {
        let string = try #require(PsstLinks.permalink(for: link))
        #expect(PsstLinks.parse(string) == link)
        #expect(PsstLinks.parsePsstLink(string) == link)
        let url = try #require(URL(string: string))
        #expect(PsstLinks.parse(url.absoluteString) == link)
    }

    @Test(arguments: roundTripLinks)
    func matrixToConvertsToPsstAndBack(_ link: PsstLink) throws {
        // matrix.to built the way Ruma builds it (fragment, `%23` for aliases, via in the fragment query).
        var ids: [String]
        switch link.id {
        case .user(let id): ids = [id]
        case .room(let id): ids = [id]
        case .roomAlias(let id): ids = [id]
        case .eventOnRoomID(let room, let event): ids = [room, event]
        case .eventOnRoomAlias(let alias, let event): ids = [alias, event]
        }
        var matrixTo = "https://matrix.to/#/" + ids.map(PsstLinks.encodeSegment).joined(separator: "/")
        if !link.via.isEmpty {
            matrixTo += "?" + link.via.map { "via=\($0)" }.joined(separator: "&")
        }
        #expect(PsstLinks.parse(matrixTo) == link)

        let psst = try #require(PsstLinks.psstPermalink(convertingPermalink: matrixTo))
        #expect(psst.hasPrefix("https://psst.pro/"))
        #expect(!psst.contains("matrix.to"))
        #expect(PsstLinks.parse(psst) == link)
    }

    @Test
    func sdkStylePermalinksConvertToPsst() {
        #expect(PsstLinks.psstPermalink(convertingPermalink: "https://matrix.to/#/%23general:psst.pro") == "https://psst.pro/r/%23general:psst.pro")
        #expect(PsstLinks.psstPermalink(convertingPermalink: "https://matrix.to/#/!AbCd:psst.pro?via=psst.pro")
            == "https://psst.pro/r/!AbCd:psst.pro?via=psst.pro")
        #expect(PsstLinks.psstPermalink(convertingPermalink: "https://matrix.to/#/!AbCd:psst.pro/$evtId?via=psst.pro&via=matrix.org")
            == "https://psst.pro/r/!AbCd:psst.pro/$evtId?via=psst.pro&via=matrix.org")
        #expect(PsstLinks.psstPermalink(convertingPermalink: "https://matrix.to/#/%23general:psst.pro/$evtId")
            == "https://psst.pro/r/%23general:psst.pro/$evtId")
        #expect(PsstLinks.psstPermalink(convertingPermalink: "matrix:roomid/AbCd:psst.pro?via=psst.pro") == "https://psst.pro/r/!AbCd:psst.pro?via=psst.pro")
        #expect(PsstLinks.psstPermalink(convertingPermalink: "https://example.com") == nil)
    }
}

struct ComposerMentionHrefTests {
    @Test
    func mentionHrefsAreTheDocumentedException() {
        #expect(PsstLinks.composerMentionHref(userID: "@test:matrix.org") == "https://matrix.to/#/@test:matrix.org")
        #expect(PsstLinks.composerMentionHref(roomAlias: "#room-alias:matrix.org") == "https://matrix.to/#/%23room-alias:matrix.org")
        #expect(PsstLinks.composerMentionHref(userID: "alice") == nil)
        #expect(PsstLinks.composerMentionHref(for: .event("$e", inRoom: "!r:x")) == nil)
    }

    @Test
    func mentionHrefsParseBackAndConvertToPsst() throws {
        let href = try #require(PsstLinks.composerMentionHref(userID: "@alice:psst.pro"))
        #expect(PsstLinks.parse(href) == .user("@alice:psst.pro"))
        #expect(PsstLinks.psstPermalink(convertingPermalink: href) == "https://psst.pro/u/@alice:psst.pro")
    }
}
