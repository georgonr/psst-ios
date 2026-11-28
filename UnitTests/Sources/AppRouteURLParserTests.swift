//
// Copyright 2025 Element Creations Ltd.
// Copyright 2023-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

@testable import ElementX
import Foundation
import Testing

@MainActor
struct AppRouteURLParserTests {
    var appSettings: AppSettings
    var appRouteURLParser: AppRouteURLParser
    
    init() {
        appSettings = AppSettings.volatile()
        appRouteURLParser = AppRouteURLParser(appSettings: appSettings)
    }
    
    @Test
    func oAuthCallbackRoute() {
        // Given an OAuth callback for this app.
        let callbackURL = appSettings.oAuthRedirectURL.appending(queryItems: [URLQueryItem(name: "state", value: "12345"),
                                                                              URLQueryItem(name: "code", value: "67890")])
        
        // When parsing that route.
        let route = appRouteURLParser.route(from: callbackURL)
        
        // Then it should be considered a valid OAuth callback.
        #expect(route == .oAuthCallback(url: callbackURL))
    }
    
    @Test
    func oAuthCallbackAppVariantRoute() {
        // Given an OAuth callback for a different app variant.
        let callbackURL = appSettings.oAuthRedirectURL
            .deletingLastPathComponent()
            .appending(component: "io.element.elementz")
            .appending(queryItems: [URLQueryItem(name: "state", value: "12345"),
                                    URLQueryItem(name: "code", value: "67890")])
        
        // When parsing that route in this app.
        let route = appRouteURLParser.route(from: callbackURL)
        
        // Then the route shouldn't be considered valid and should be ignored.
        #expect(route == nil)
    }
    
    @Test
    func matrixUserURL() throws {
        let userID = "@test:matrix.org"
        let url = try #require(URL(string: "https://matrix.to/#/\(userID)"))
        
        let route = appRouteURLParser.route(from: url)
        
        #expect(route == .userProfile(userID: userID))
    }
    
    @Test
    func matrixRoomIdentifierURL() throws {
        let id = "!abcdefghijklmnopqrstuvwxyz1234567890:matrix.org"
        let url = try #require(URL(string: "https://matrix.to/#/\(id)"))
        
        let route = appRouteURLParser.route(from: url)
        
        #expect(route == .room(roomID: id, via: []))
    }
    
    @Test
    func webRoomIDURL() throws {
        let id = "!abcdefghijklmnopqrstuvwxyz1234567890:matrix.org"
        let url = try #require(URL(string: "https://app.element.io/#/room/\(id)"))
        
        let route = appRouteURLParser.route(from: url)
        
        #expect(route == .room(roomID: id, via: []))
    }
    
    @Test
    func webUserIDURL() throws {
        let id = "@alice:matrix.org"
        let url = try #require(URL(string: "https://develop.element.io/#/user/\(id)"))
        
        let route = appRouteURLParser.route(from: url)
        
        #expect(route == .userProfile(userID: id))
    }
    
    // MARK: - PSST (D111): psst links
    
    @Test
    func psstUserURL() throws {
        let url = try #require(URL(string: "https://psst.pro/u/@alice:psst.pro"))
        #expect(appRouteURLParser.route(from: url) == .userProfile(userID: "@alice:psst.pro"))
    }
    
    @Test
    func psstRoomAliasURL() throws {
        let url = try #require(URL(string: "https://psst.pro/r/%23general:psst.pro"))
        #expect(appRouteURLParser.route(from: url) == .roomAlias("#general:psst.pro"))
    }
    
    @Test
    func psstRoomAliasFragmentFormURL() throws {
        let url = try #require(URL(string: "https://www.psst.pro/r/#general:psst.pro"))
        #expect(appRouteURLParser.route(from: url) == .roomAlias("#general:psst.pro"))
    }
    
    @Test
    func psstRoomIDURL() throws {
        let url = try #require(URL(string: "https://psst.pro/r/!AbCd:psst.pro?via=psst.pro"))
        #expect(appRouteURLParser.route(from: url) == .room(roomID: "!AbCd:psst.pro", via: ["psst.pro"]))
    }
    
    @Test
    func psstEventURL() throws {
        let url = try #require(URL(string: "https://psst.pro/r/!AbCd:psst.pro/$evtId?via=psst.pro"))
        #expect(appRouteURLParser.route(from: url) == .event(eventID: "$evtId", roomID: "!AbCd:psst.pro", via: ["psst.pro"]))
    }
    
    @Test
    func psstWebClientRoomURL() throws {
        let url = try #require(URL(string: "https://app.psst.pro/#/room/!AbCd:psst.pro"))
        #expect(appRouteURLParser.route(from: url) == .room(roomID: "!AbCd:psst.pro", via: []))
    }
    
    @Test
    func psstOtherPagesAreNotRoutes() throws {
        let url = try #require(URL(string: "https://psst.pro/support"))
        #expect(appRouteURLParser.route(from: url) == nil)
    }
}
