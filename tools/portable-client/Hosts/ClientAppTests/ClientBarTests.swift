@testable import ClientApp
import Foundation
import LoomCore
import Postbox
import SwiftSignalKit
import TelegramCore
import XCTest

final class ClientBarTests: XCTestCase {
    private final class CountingPeers: ClientPeers {
        private let peers: ClientPeers
        private(set) var joined: [PeerId] = []
        var failure: ClientFailure?

        init(_ peers: ClientPeers) { self.peers = peers }

        func join(_ id: PeerId) -> Signal<Never, ClientFailure> {
            joined.append(id)
            return failure.map { .fail($0) } ?? peers.join(id)
        }

        func unblock(_ id: PeerId) -> Signal<Never, ClientFailure> { peers.unblock(id) }

        func search(_ text: String) -> Signal<[Peer], NoError> { peers.search(text) }

        func members(_ id: PeerId, after offset: Int) -> Signal<[ClientMember]?, NoError> { peers.members(id, after: offset) }

        func add(_ person: PeerId, to peer: Peer) -> Signal<ClientMember?, ClientFailure> { peers.add(person, to: peer) }

        func change(_ action: ClientMemberAction, _ person: PeerId, in peer: Peer, rights: TelegramChatAdminRightsFlags) -> Signal<ClientMember?, ClientFailure> { peers.change(action, person, in: peer, rights: rights) }
    }

    private let news = SamplePeers.id(8, Namespaces.Peer.CloudChannel), mira = SamplePeers.id(2), denied = "Sending messages is not allowed in this group."

    private func open(_ peer: PeerId, in sample: SampleApp? = nil) throws -> SampleApp {
        let sample = try sample ?? SampleApp(self, opensSettings: false)
        sample.app.main?.open(peer)
        try sample.settle("the chat \(peer)") { sample.history?.peerId == peer && sample.app.window?.value("chat") != .null }
        return sample
    }

    private func change(_ sample: SampleApp, _ body: @escaping (Transaction) -> Void) { let _ = sample.account.postbox.transaction { body($0) }.start() }

    private func topic(isClosed: Bool, isMine: Bool = false) -> MessageHistoryThreadData {
        MessageHistoryThreadData(creationDate: 0, isOwnedByMe: isMine, author: mira, info: EngineMessageHistoryThread.Info(title: "Topic", icon: nil, iconColor: 0), incomingUnreadCount: 0, isMarkedUnread: false, maxIncomingReadId: 0,
                                 maxKnownMessageId: 0, maxOutgoingReadId: 0, isClosed: isClosed, isHidden: false, notificationSettings: .defaultSettings, isMessageFeeRemoved: false)
    }

    func testEveryChatGetsTheStateOfTheMacApp() throws {
        let labels = try SamplePeers.labels(), all = ClientBar.sending, bot = SamplePeers.user(5, isBot: true), blocked = CachedUserData().withUpdatedIsBlocked(true)
        func expect(_ bar: ClientBar, _ peer: Peer?, _ cached: CachedPeerData? = nil, topic: MessageHistoryThreadData? = nil, isEmpty: Bool = false, line: UInt = #line) {
            XCTAssertEqual(ClientBar.of(peer, main: SamplePeers.user(6, "Ada"), cached: cached, topic: topic, isEmpty: isEmpty, labels: labels), bar, line: line)
        }
        func secret(_ state: SecretChatEmbeddedPeerState) -> TelegramSecretChat {
            TelegramSecretChat(id: SamplePeers.id(1, Namespaces.Peer.SecretChat), creationDate: 0, regularPeerId: SamplePeers.id(6), accessHash: 0, role: .creator, embeddedState: state, messageAutoremoveTimeout: nil)
        }
        expect(.join, SamplePeers.channel(1, nil, broadcast: true, .left))
        expect(.join, SamplePeers.channel(1, nil, .left))
        expect(.join, SamplePeers.channel(1, nil, .left).withUpdatedFlags(.isGigagroup))
        expect(.field, SamplePeers.channel(1, nil, .left).withUpdatedFlags(.isMonoforum))
        expect(.remove, SamplePeers.channel(1, nil, .kicked))
        expect(.mute, SamplePeers.channel(1, nil, broadcast: true))
        expect(.mute, SamplePeers.channel(1, [.canEditMessages], broadcast: true))
        expect(.field, SamplePeers.channel(1, [.canPostMessages], broadcast: true))
        expect(.mute, SamplePeers.channel(1, nil).withUpdatedFlags(.isGigagroup))
        expect(.field, SamplePeers.channel(1, nil))
        expect(.field, SamplePeers.channel(1, nil, banned: .banSendText))
        expect(.restricted(denied), SamplePeers.channel(1, nil, banned: all))
        expect(.field, SamplePeers.channel(1, [], banned: all))
        expect(.field, SamplePeers.channel(1, nil, owner: true, banned: all))
        expect(.restricted(denied), SamplePeers.channel(1, nil, banned: all), CachedChannelData().withUpdatedBoostsToUnrestrict(2).withUpdatedAppliedBoosts(1))
        expect(.field, SamplePeers.channel(1, nil, banned: all), CachedChannelData().withUpdatedBoostsToUnrestrict(2).withUpdatedAppliedBoosts(2))
        let forever = TelegramChatBannedRights(flags: .banSendText, untilDate: Int32.max)
        expect(.field, SamplePeers.channel(1, nil, personal: forever))
        expect(.restricted("The admins of this group have restricted your ability to send messages."), SamplePeers.channel(1, nil, banned: all.subtracting(.banSendText), personal: forever))
        expect(.restricted("The topic is closed"), SamplePeers.channel(1, nil), topic: topic(isClosed: true))
        expect(.field, SamplePeers.channel(1, []), topic: topic(isClosed: true))
        expect(.field, SamplePeers.channel(1, nil), topic: topic(isClosed: true, isMine: true))
        expect(.field, SamplePeers.channel(1, nil), topic: topic(isClosed: false))
        expect(.returnGroup, SamplePeers.group(1, members: 3, .Left))
        expect(.remove, SamplePeers.group(1, members: 3, .Removed))
        expect(.field, SamplePeers.group(1, members: 3, banned: .banSendText))
        expect(.restricted(denied), SamplePeers.group(1, members: 3, banned: all))
        expect(.start, bot, isEmpty: true)
        expect(.field, bot)
        expect(.start, bot, blocked)
        expect(.unblock, SamplePeers.user(6), blocked)
        expect(.field, SamplePeers.user(6), isEmpty: true)
        expect(.mute, SamplePeers.user(6, nil))
        expect(.mute, SamplePeers.user(1_271_266_957, "Replies"))
        expect(.mute, nil)
        expect(.remove, secret(.terminated))
        expect(.restricted("Waiting for Ada to get online..."), secret(.handshake))
        expect(.field, secret(.active))
        expect(.unblock, secret(.active), blocked)
    }

    func testABanWithAnEndNamesTheDate() throws {
        let banned = SamplePeers.channel(1, nil, personal: TelegramChatBannedRights(flags: ClientBar.sending, untilDate: 1_800_000_000))
        guard case let .restricted(text) = ClientBar.of(banned, labels: try SamplePeers.labels()) else { return XCTFail("no reason") }
        XCTAssertTrue(text.hasPrefix("The admins of this group have restricted you from messaging until Jan 1") && text.contains(", 2027 at "), text)
    }

    func testJoiningAsksOnceAndThenOffersMute() throws {
        let sample = try open(news), account = try XCTUnwrap(sample.app.main?.pages.account), peers = CountingPeers(account.peers)
        account.peers = peers
        try sample.settle("Join") { sample.shows("Join") && !sample.shows("draft") }
        peers.failure = .text("Join.ChannelsTooMuch")
        try sample.tap("Join")
        try sample.settle("the reason") { sample.dialog.hasPrefix("Sorry, you are a member of too many groups and channels.") }
        try sample.tap("dialog-ok")
        XCTAssertEqual(peers.joined, [news])
        peers.failure = nil
        for _ in 0 ..< 2 { try sample.tap("Join") }
        XCTAssertTrue(sample.shows("spinner"))
        XCTAssertEqual(sample.app.screens["bar"]?.emitted?("partTap", [""]), true)
        XCTAssertEqual(peers.joined, [news, news])
        try sample.settle("Mute") { sample.shows("Mute") && !sample.shows("spinner") && !sample.shows("draft") }
        try sample.tap("Mute")
        try sample.settle("Unmute") { sample.shows("Unmute") }
        XCTAssertEqual(peers.joined.count, 2)
    }

    func testTheProfileTellsWhyJoiningFailed() throws {
        let sample = try SampleApp(self, opensSettings: false), pages = try XCTUnwrap(sample.app.main?.pages), peers = CountingPeers(pages.account.peers)
        pages.account.peers = peers
        peers.failure = .text("Group.UsersTooMuchError")
        pages.profile(news)
        try sample.tap("join")
        try sample.settle("the reason") { sample.dialog.hasPrefix("Sorry, this group is full.") }
        XCTAssertEqual(peers.joined, [news])
    }

    func testABlockedPersonIsUnblockedAndTheDraftStays() throws {
        let sample = try open(mira), mira = mira
        try sample.settle("the field") { sample.app.window?.editing == true }
        sample.type("Half a thought")
        change(sample) { $0.updatePeerCachedData(peerIds: [mira]) { ($1 as? CachedUserData ?? CachedUserData()).withUpdatedIsBlocked(true) } }
        try sample.settle("Unblock user") { sample.shows("Unblock user") && !sample.shows("draft") }
        try sample.tap("Unblock user")
        try sample.settle("the field again") { sample.shows("draft") }
        XCTAssertEqual(sample.app.window?.value("draft"), "Half a thought")
        XCTAssertEqual(sample.app.main?.composer.input.string, "Half a thought")
    }

    func testANewBotIsStartedOnlyWhenItsHistoryIsLoaded() throws {
        let sample = try open(mira), bot = SamplePeers.user(40, "Robot", isBot: true)
        change(sample) { $0.updatePeersInternal([bot]) { $1 } }
        _ = try open(bot.id, in: sample)
        sample.draw(20)
        XCTAssertEqual(sample.history?.isLoading, true)
        XCTAssertTrue(sample.shows("draft") && !sample.shows("Start"))
        change(sample) { $0.closeHistoryRange(peerId: bot.id, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, range: 1 ... Int32.max - 1) }
        try sample.settle("Start") { sample.shows("Start") && !sample.shows("draft") }
        try sample.tap("Start")
        try sample.settle("the field") { sample.shows("draft") && sample.history?.count ?? 0 > 0 }
    }

    func testAnEditOpensTheFieldWhereWritingIsSwitchedOff() throws {
        let group = SamplePeers.id(7, Namespaces.Peer.CloudGroup), sample = try open(group), denied = denied
        change(sample) { $0.updatePeersInternal([SamplePeers.group(7, members: 6, banned: ClientBar.sending)]) { $1 } }
        try sample.settle("the reason") { sample.shows(denied) && !sample.shows("draft") }
        let own = MessageId(peerId: group, namespace: Namespaces.Message.Cloud, id: 204)
        try sample.settle("an own message") { sample.history?.message(own) != nil }
        let main = try XCTUnwrap(sample.app.main), history = try XCTUnwrap(sample.history)
        main.history(history, menu: try XCTUnwrap(history.message(own)), asGroup: false)
        try sample.settle("the menu") { sample.shows("Edit") }
        XCTAssertFalse(sample.shows("Reply"))
        try sample.pick("Edit")
        try sample.settle("the field") { sample.shows("draft") && !sample.shows(denied) }
        XCTAssertTrue(main.handle("quoteClosed", []))
        try sample.settle("the reason again") { sample.shows(denied) && !sample.shows("draft") }
    }

    func testARemovedMemberDeletesTheChat() throws {
        let sample = try open(news), gone = ClientSample.channel(8, "Layout News", .broadcast(TelegramChannelBroadcastInfo(flags: [])), status: .kicked)
        change(sample) { $0.updatePeersInternal([gone]) { $1 } }
        try sample.tap("Delete and Leave")
        try sample.settle("a question") { sample.dialog == "Layout News" }
        try sample.tap("dialog-ok")
        try sample.settle("no chat") { sample.history == nil }
    }
}
