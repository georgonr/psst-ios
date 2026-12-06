// PSST (R-2701): the exact JSON examples of the shared spec (compact, sorted keys = PsstJSON.string).
import Foundation
@testable import PsstCommunities
import PsstRooms
import Testing

@Suite struct CommunityCodecTests {
    @Test func communityState() {
        #expect(PsstCommunityState(announcementsRoomID: "!a:psst.pro").json == #"{"announcements":"!a:psst.pro","version":1}"#)
        let parsed = PsstCommunityState(json: #"{"announcements":"!a:psst.pro","version":1}"#)
        #expect(parsed?.announcementsRoomID == "!a:psst.pro")
        #expect(PsstCommunityState(json: "{}") == nil)
        #expect(PsstCommunityState(json: #"{"version":2,"announcements":"!a:psst.pro","future":true}"#)?.version == 2)
    }

    @Test func spaceChildren() {
        #expect(PsstSpaceChildContent(via: ["psst.pro"]).json == #"{"via":["psst.pro"]}"#)
        #expect(PsstSpaceChildContent.announcements(via: ["psst.pro"]).json == #"{"order":"0","suggested":true,"via":["psst.pro"]}"#)
        #expect(PsstSpaceChildContent(json: "{}") == nil) // removed child
        #expect(PsstSpaceChildContent(json: #"{"order":"0","suggested":true,"via":["psst.pro"]}"#) == .announcements(via: ["psst.pro"]))
        #expect(PsstSpaceLink.removedJSON == "{}")
    }

    @Test func spaceParent() {
        #expect(PsstSpaceParentContent(via: ["psst.pro"]).json == #"{"canonical":true,"via":["psst.pro"]}"#)
        #expect(PsstSpaceParentContent(json: #"{"canonical":true,"via":["psst.pro"]}"#)?.canonical == true)
        #expect(PsstSpaceParentContent(json: "{}") == nil)
    }

    @Test func joinRules() {
        #expect(PsstJSON.string(PsstJoinRulesContent.restricted(toSpace: "!s:psst.pro"))
            == #"{"allow":[{"room_id":"!s:psst.pro","type":"m.room_membership"}],"join_rule":"restricted"}"#)
        #expect(PsstJSON.string(PsstJoinRulesContent.knock) == #"{"join_rule":"knock"}"#)
        #expect(PsstJoinRulesContent.joinRule(ofJSON: #"{"join_rule":"invite"}"#) == "invite")
    }

    @Test func createRoomBodyPublic() {
        let request = PsstCommunityCreationRequest(name: " ZŠ Hlavná ", description: "Škola", creatorUserID: "@jana:psst.pro")
        let spec = PsstCommunitySpecs.space(request)
        #expect(PsstJSON.string(spec.createRoomBody) == #"{"creation_content":{"type":"m.space"},"initial_state":[{"content":{"join_rule":"public"},"state_key":"","type":"m.room.join_rules"},{"content":{"history_visibility":"shared"},"state_key":"","type":"m.room.history_visibility"}],"name":"ZŠ Hlavná","power_level_content_override":{"ban":100,"events_default":100,"invite":0,"kick":100,"redact":100,"state_default":100,"users":{"@jana:psst.pro":100}},"preset":"private_chat","topic":"Škola","visibility":"private"}"#)
        #expect(spec.isEncrypted == false)
    }

    @Test func createRoomBodyOnApproval() {
        let request = PsstCommunityCreationRequest(name: "Rada", access: .onApproval, creatorUserID: "@jana:psst.pro")
        let spec = PsstCommunitySpecs.space(request)
        #expect(spec.topic == nil)
        #expect(spec.invite == 100)
        #expect(PsstJSON.string(spec.createRoomBody).contains(#"{"content":{"join_rule":"knock"},"state_key":"","type":"m.room.join_rules"}"#))
        #expect(PsstJSON.string(spec.createRoomBody).contains(#""invite":100"#))
        #expect(PsstJSON.string(spec.createRoomBody).contains("topic") == false)
    }

    @Test func announcementsChannelIsRestrictedToTheSpace() {
        let request = PsstCommunityCreationRequest(name: "ZŠ", creatorUserID: "@jana:psst.pro", announcementsName: "Oznámenia")
        let channel = PsstChannelSpecs.channelRoom(PsstCommunitySpecs.announcements(request, spaceID: "!s:psst.pro"))
        #expect(channel.name == "Oznámenia")
        #expect(channel.joinRule == .restricted(roomID: "!s:psst.pro"))
        #expect(channel.isEncrypted)
        #expect(channel.powerLevels.eventsDefault == PsstChannelSpecs.posterLevel)
        #expect(channel.aliasLocalPart == nil)
    }

    @Test func groups() {
        let members = PsstCommunitySpecs.group(name: " Rodičia ", topic: " ", visibility: .members, spaceID: "!s:psst.pro")
        #expect(members.name == "Rodičia")
        #expect(members.topic == nil)
        #expect(members.joinRule == .restricted(roomID: "!s:psst.pro"))
        #expect(members.isEncrypted)
        #expect(PsstCommunitySpecs.group(name: "Rada", topic: nil, visibility: .onApproval, spaceID: "!s").joinRule == .knock)
    }

    @Test func publicChannelOfACommunityStaysPublic() {
        var request = PsstChannelCreationRequest(name: "Novinky", access: .publicLink, creatorUserID: "@jana:psst.pro")
        request.communitySpaceID = "!s:psst.pro"
        #expect(PsstChannelSpecs.channelRoom(request).joinRule == .publicJoin)
        request.access = .inviteOnly
        #expect(PsstChannelSpecs.channelRoom(request).joinRule == .restricted(roomID: "!s:psst.pro"))
    }

    @Test func inviteLinks() {
        #expect(PsstCommunitySpecs.inviteLink(spaceID: "!s:psst.pro", canonicalAlias: nil, serverName: "psst.pro") == "https://psst.pro/c/!s:psst.pro?via=psst.pro")
        #expect(PsstCommunitySpecs.inviteLink(spaceID: "!s:psst.pro", canonicalAlias: "#zs:psst.pro", serverName: "psst.pro") == "https://psst.pro/c/%23zs:psst.pro?via=psst.pro")
    }
}

@Suite struct WelcomeAndForwardCodecTests {
    @Test func welcomeEvents() {
        #expect(PsstWelcomeContent(body: "Ahoj").json == #"{"body":"Ahoj","version":1}"#)
        #expect(PsstWelcomeContent(body: "Ahoj", repostOf: "$orig").json == #"{"body":"Ahoj","repost_of":"$orig","version":1}"#)
        #expect(PsstWelcomeContent(eventJSON: #"{"type":"eu.macet.psst.welcome","content":{"body":"Ahoj","repost_of":"$orig","version":1}}"#)?.repostOf == "$orig")
        #expect(PsstWelcomeContent(eventJSON: #"{"body":"","version":1}"#) == nil)
        #expect(PsstWelcomeContent.normalized(String(repeating: "a", count: 1200)).count == 1000)
    }

    @Test func welcomeState() {
        #expect(PsstWelcomeState(enabled: true, eventID: "$orig").json == #"{"enabled":true,"event_id":"$orig","version":1}"#)
        #expect(PsstWelcomeState.off.json == #"{"enabled":false,"version":1}"#)
        #expect(PsstWelcomeState(enabled: false, eventID: "$orig").json == #"{"enabled":false,"version":1}"#)
        #expect(PsstWelcomeState(json: #"{"enabled":true,"event_id":"$orig","version":1}"#)?.isEnabled == true)
        #expect(PsstWelcomeState(json: #"{"enabled":false,"version":1}"#)?.isEnabled == false)
        #expect(PsstWelcomeState(json: "{}") == nil)
    }

    @Test func forwardedFrom() {
        let source = PsstForwardedFrom(eventID: "$p", roomID: "!c:psst.pro", via: ["psst.pro"])
        // The spec example lists "via" before "version"; with sorted keys (PsstJSON.string) "version" comes first.
        // Same JSON object; parsers must not depend on key order.
        #expect(PsstJSON.string(source.content) == #"{"event_id":"$p","room_id":"!c:psst.pro","version":1,"via":["psst.pro"]}"#)
        #expect(PsstForwardedFrom(messageContent: [PsstForwardedFrom.key: PsstJSON.object(#"{"event_id":"$p","room_id":"!c:psst.pro","via":["psst.pro"],"version":1}"#)!]) == source)
        #expect(source.permalink == "https://psst.pro/r/!c:psst.pro/$p?via=psst.pro")
    }

    @Test func forwardedTextGetsTheFooter() {
        let original: [String: Any] = ["msgtype": "m.text", "body": "Voda nepôjde.",
                                       "m.relates_to": ["m.in_reply_to": ["event_id": "$x"]]]
        let content = PsstForwarding.forwardedContent(originalContent: original, channelRoomID: "!c:psst.pro", channelName: "Mesto",
                                                      postEventID: "$p", via: ["psst.pro"])
        #expect(PsstJSON.string(content) == #"{"body":"Voda nepôjde.\n\n— Mesto: https://psst.pro/r/!c:psst.pro/$p?via=psst.pro","eu.macet.psst.forwarded_from":{"event_id":"$p","room_id":"!c:psst.pro","version":1,"via":["psst.pro"]},"msgtype":"m.text"}"#)
        #expect((content["body"] as? String)?.contains("\u{2014}") == true)
        #expect(PsstForwarding.channelName(fromBody: content["body"] as? String ?? "") == "Mesto")
        let source = PsstForwardedFrom(messageContent: content)
        #expect(source?.eventID == "$p")
        #expect(PsstForwarding.bodyWithoutFooter(content["body"] as? String ?? "", source: source!) == "Voda nepôjde.")
    }

    @Test func forwardedNoticeGetsTheFooterMediaDoesNot() {
        let notice = PsstForwarding.forwardedContent(originalContent: ["msgtype": "m.notice", "body": "Info"], channelRoomID: "!c:psst.pro",
                                                     channelName: "K", postEventID: "$p", via: ["psst.pro"])
        #expect((notice["body"] as? String)?.hasSuffix("— K: https://psst.pro/r/!c:psst.pro/$p?via=psst.pro") == true)
        let image: [String: Any] = ["msgtype": "m.image", "body": "foto.jpg", "file": ["url": "mxc://psst.pro/x"]]
        let forwarded = PsstForwarding.forwardedContent(originalContent: image, channelRoomID: "!c:psst.pro", channelName: "K",
                                                        postEventID: "$p", via: ["psst.pro"])
        #expect(forwarded["body"] as? String == "foto.jpg")
        #expect((forwarded["file"] as? [String: Any])?["url"] as? String == "mxc://psst.pro/x")
        #expect(PsstForwardedFrom(messageContent: forwarded) != nil)
    }

    @Test func editedPostsForwardTheirLatestContent() {
        let current = PsstForwarding.currentContent(originalEventJSON: #"{"content":{"msgtype":"m.text","body":"old"}}"#,
                                                    latestEditJSON: #"{"content":{"msgtype":"m.text","body":"* new","m.new_content":{"msgtype":"m.text","body":"new"}}}"#)
        #expect(current?["body"] as? String == "new")
        #expect(PsstForwarding.currentContent(originalEventJSON: #"{"content":{"msgtype":"m.text","body":"old"}}"#, latestEditJSON: nil)?["body"] as? String == "old")
    }

    @Test func notForwardedMessagesHaveNoSource() {
        #expect(PsstForwardedFrom(eventJSON: #"{"content":{"msgtype":"m.text","body":"x"}}"#) == nil)
        #expect(PsstForwarding.channelName(fromBody: "just text") == nil)
    }
}
