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
        private(set) var news: [Bool] = []
        var failure: ClientFailure?
        var gate: Signal<Never, ClientFailure> = .complete()

        init(_ peers: ClientPeers) { self.peers = peers }

        func join(_ id: PeerId, forNews: Bool) -> Signal<Never, ClientFailure> {
            joined.append(id)
            news.append(forNews)
            return failure.map { .fail($0) } ?? (gate |> then(peers.join(id, forNews: forNews)))
        }

        func unblock(_ id: PeerId) -> Signal<Never, ClientFailure> { peers.unblock(id) }

        func search(_ text: String) -> Signal<[Peer], NoError> { peers.search(text) }

        func members(_ id: PeerId, after offset: Int) -> Signal<[ClientMember]?, NoError> { peers.members(id, after: offset) }

        func add(_ person: PeerId, to peer: Peer) -> Signal<ClientMember?, ClientFailure> { peers.add(person, to: peer) }

        func change(_ action: ClientMemberAction, _ person: PeerId, in peer: Peer, rights: TelegramChatAdminRightsFlags) -> Signal<ClientMember?, ClientFailure> { peers.change(action, person, in: peer, rights: rights) }
    }

    private let news = SamplePeers.id(8, Namespaces.Peer.CloudChannel), mira = SamplePeers.id(2), runs = SamplePeers.id(31, Namespaces.Peer.CloudChannel), denied = "Sending messages is not allowed in this group."

    private func open(_ peer: PeerId, in sample: SampleApp? = nil) throws -> SampleApp {
        let sample = try sample ?? SampleApp(self, opensSettings: false)
        sample.app.main?.open(peer)
        try sample.settle("the chat \(peer)") { sample.history?.peerId == peer && sample.app.window?.value("chat") != .null }
        return sample
    }

    private func counted(_ sample: SampleApp) throws -> CountingPeers {
        let account = try XCTUnwrap(sample.app.main?.pages.account), peers = CountingPeers(account.peers)
        account.peers = peers
        return peers
    }

    private func openLeftGroup() throws -> SampleApp {
        let sample = try open(mira), left = ClientSample.channel(31, "Harbour Runs", .group(TelegramChannelGroupInfo(flags: [])), status: .left)
        change(sample) { $0.updatePeersInternal([left]) { $1 } }
        return try open(runs, in: sample)
    }

    private func offers(_ label: String, _ sample: SampleApp) -> Bool { sample.app.window?.value("bar") == true && sample.element("pill")?.style.accessibilityLabel == label && !sample.shows("draft") }

    private func change(_ sample: SampleApp, _ body: @escaping (Transaction) -> Void) { let _ = sample.account.postbox.transaction { body($0) }.start() }

    private func topic(isClosed: Bool, isMine: Bool = false) -> MessageHistoryThreadData {
        MessageHistoryThreadData(creationDate: 0, isOwnedByMe: isMine, author: mira, info: EngineMessageHistoryThread.Info(title: "Topic", icon: nil, iconColor: 0), incomingUnreadCount: 0, isMarkedUnread: false, maxIncomingReadId: 0,
                                 maxKnownMessageId: 0, maxOutgoingReadId: 0, isClosed: isClosed, isHidden: false, notificationSettings: .defaultSettings, isMessageFeeRemoved: false)
    }

    func testEveryChatGetsTheStateOfTheMacApp() throws {
        let labels = try SamplePeers.labels(), all = sendingRightsFlags, bot = SamplePeers.user(5, isBot: true), blocked = CachedUserData().withUpdatedIsBlocked(true)
        func expect(_ bar: ClientBar, _ peer: Peer?, _ cached: CachedPeerData? = nil, topic: MessageHistoryThreadData? = nil, isEmpty: Bool = false, line: UInt = #line) {
            XCTAssertEqual(ClientBar.of(peer, main: SamplePeers.user(6, "Ada"), cached: cached, topic: topic, isEmpty: isEmpty, labels: labels), bar, line: line)
        }
        func secret(_ state: SecretChatEmbeddedPeerState) -> TelegramSecretChat {
            TelegramSecretChat(id: SamplePeers.id(1, Namespaces.Peer.SecretChat), creationDate: 0, regularPeerId: SamplePeers.id(6), accessHash: 0, role: .creator, embeddedState: state, messageAutoremoveTimeout: nil)
        }
        expect(.news(isMember: false, isInNews: false), SamplePeers.channel(1, nil, broadcast: true, .left))
        expect(.toChats, SamplePeers.channel(1, nil, broadcast: true, .left).withUpdatedFlags(.isInNews))
        expect(.join, SamplePeers.channel(1, nil, .left))
        expect(.join, SamplePeers.channel(1, nil, .left).withUpdatedFlags(.isGigagroup))
        expect(.field, SamplePeers.channel(1, nil, .left).withUpdatedFlags(.isMonoforum))
        expect(.remove, SamplePeers.channel(1, nil, .kicked))
        expect(.news(isMember: true, isInNews: false), SamplePeers.channel(1, nil, broadcast: true))
        expect(.news(isMember: true, isInNews: false), SamplePeers.channel(1, [.canEditMessages], broadcast: true))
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
        expect(.mute, SamplePeers.user(1_271_266_957, "Replies"))
        expect(.mute, nil)
        expect(.remove, secret(.terminated))
        expect(.restricted("Waiting for Ada to get online..."), secret(.handshake))
        expect(.field, secret(.active))
        expect(.unblock, secret(.active), blocked)
    }

    func testADeletedAccountOffersMute() throws { XCTAssertEqual(ClientBar.of(SamplePeers.user(6, nil), labels: try SamplePeers.labels()), .mute) }

    func testABanWithAnEndNamesTheDate() throws {
        let banned = SamplePeers.channel(1, nil, personal: TelegramChatBannedRights(flags: sendingRightsFlags, untilDate: 1_800_000_000))
        guard case let .restricted(text) = ClientBar.of(banned, labels: try SamplePeers.labels()) else { return XCTFail("no reason") }
        XCTAssertTrue(text.hasPrefix("The admins of this group have restricted you from messaging until Jan 1") && text.contains(", 2027 at "), text)
    }

    func testJoiningAGroupAsksOnceAndOpensTheField() throws {
        let sample = try openLeftGroup(), peers = try counted(sample)
        try sample.settle("Join") { sample.shows("Join") && !sample.shows("draft") }
        peers.failure = .text("Join.ChannelsTooMuch")
        try sample.tap("Join")
        try sample.settle("the reason") { sample.dialog.hasPrefix("Sorry, you are a member of too many groups and channels.") }
        try sample.tap("dialog-ok")
        XCTAssertEqual(peers.joined, [runs])
        peers.failure = nil
        for _ in 0 ..< 2 { try sample.tap("Join") }
        XCTAssertTrue(sample.shows("spinner"))
        XCTAssertEqual(sample.app.screens["bar"]?.emitted?("partTap", [""]), true)
        XCTAssertEqual(peers.joined, [runs, runs])
        try sample.settle("the field") { sample.shows("draft") && !sample.shows("Join") }
        XCTAssertEqual(peers.news, [false, false])
    }

    func testAChannelGoesToNewsAndFromItsMenuToChats() throws {
        let sample = try open(news), peers = try counted(sample)
        try sample.settle("Add to News") { offers("Add to News", sample) }
        peers.failure = .text("UnknownError")
        try sample.tap("pill")
        try sample.settle("the reason") { !sample.dialog.isEmpty }
        try sample.tap("dialog-ok")
        try sample.settle("Add to News again") { offers("Add to News", sample) }
        peers.failure = nil
        try sample.tap("pill")
        XCTAssertTrue(offers("Add to Chats", sample))
        try sample.settle("the toast") { sample.app.window?.value("toast") == "Layout News added to News tab." }
        try sample.settle("Added to News") { offers("Added to News", sample) }
        XCTAssertEqual(peers.news, [true, true])
        try sample.tap("pill")
        try sample.settle("the menu") { sample.shows("Remove from News") }
        try sample.pick("Add to Chats")
        try sample.settle("Added to Chats") { offers("Added to Chats", sample) && peers.joined.count == 3 }
        try sample.settle("a muted chat") { sample.app.window?.value("toast") == "Layout News added to Chats." && sample.shows("theme:Icon_FilterMuted:text") }
        try sample.tap("pill")
        try sample.pick("Notify")
        try sample.settle("a chat with sound") { sample.shows("theme:Icon_FilterUnmuted:text") }
        try sample.tap("pill")
        try sample.settle("the menu") { sample.shows("Do Not Notify") && sample.shows("Archive") }
        try sample.pick("Remove from Chats")
        try sample.settle("a question") { sample.dialog == "Layout News" }
        try sample.tap("dialog-ok")
        try sample.settle("no chat") { sample.history == nil }
        XCTAssertEqual(peers.news, [true, true, false])
    }

    func testAddToChatsWaitsForTheRequestOfNews() throws {
        let sample = try open(news), peers = try counted(sample), answer = ValuePipe<Void>()
        peers.gate = answer.signal() |> take(1) |> castError(ClientFailure.self) |> ignoreValues
        try sample.settle("Add to News") { offers("Add to News", sample) }
        for _ in 0 ..< 3 { try sample.tap("pill") }
        sample.draw(5)
        XCTAssertTrue(offers("Added to Chats", sample) && !sample.shows("Remove from News"))
        XCTAssertEqual(peers.news, [true])
        peers.gate = .complete()
        answer.putNext(())
        try sample.settle("the toast") { sample.app.window?.value("toast") == "Layout News added to Chats." }
        XCTAssertTrue(offers("Added to Chats", sample))
        XCTAssertEqual(peers.news, [true, false])
    }

    func testThePanelOfTheLastChatIsGoneInTheFirstFrameOfTheNextOne() throws {
        let sample = try openLeftGroup(), main = try XCTUnwrap(sample.app.main)
        try sample.settle("Join") { sample.shows("Join") }
        main.open(PeerAndThreadId(peerId: mira, threadId: nil))
        sample.draw()
        XCTAssertEqual(sample.app.window?.value("bar"), false)
        _ = try open(runs, in: sample)
        try sample.settle("Join again") { sample.shows("Join") }
        main.historyRemoved(try XCTUnwrap(sample.history))
        sample.draw()
        XCTAssertEqual(sample.app.window?.value("bar"), false)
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
        change(sample) { $0.updatePeersInternal([SamplePeers.group(7, members: 6, banned: sendingRightsFlags)]) { $1 } }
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
