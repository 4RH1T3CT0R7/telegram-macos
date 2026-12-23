@testable import ClientApp
import Foundation
import LoomCore
import Postbox
import SwiftSignalKit
import TelegramCore
import XCTest

final class ClientSuggestionsTests: XCTestCase {
    private let club = ClientSampleChannels.club.id, own = SamplePeers.id(1)

    private func open(_ peer: PeerId, _ sample: SampleApp) throws {
        sample.app.main?.open(peer)
        try sample.settle("the chat") { sample.history?.peerId == peer && sample.history?.isLoading == false && sample.app.window?.editing == true }
    }

    private func list(_ sample: SampleApp) -> [String] { sample.app.screens["suggestions"]?.value("rows").asList?.compactMap { $0.fields?["id"]?.asString } ?? [] }

    private func selected(_ sample: SampleApp) -> String? { sample.app.screens["suggestions"]?.value("selected").asString }

    private func row(_ number: Int) -> String { "peer.\(ClientSampleChannels.flyers[number - 1].id.toInt64())" }

    private func draft(_ sample: SampleApp) -> Updated_ChatTextInputState { sample.app.main?.composer.input ?? Updated_ChatTextInputState() }

    private func sent(_ sample: SampleApp, in peer: PeerId) -> [Message] {
        first(sample.account.postbox.transaction { transaction in
            var found: [Message] = []
            transaction.withAllMessages(peerId: peer, namespace: Namespaces.Message.Local) { message in
                found.append(message)
                return true
            }
            return found
        }) ?? []
    }

    private func bot(_ sample: SampleApp) -> TelegramUser {
        let bot = SamplePeers.user(77, "Helper", isBot: true).withUpdatedUsername("helper_sample_bot"), own = own, group = SamplePeers.id(7, Namespaces.Peer.CloudGroup)
        let info = BotInfo(description: "", photo: nil, video: nil, commands: [BotCommand(text: "start", description: "Begin"), BotCommand(text: "stop", description: "End")], menuButton: .commands, privacyPolicyUrl: nil, appSettings: nil, verifierSettings: nil)
        let _ = first(sample.account.postbox.transaction { transaction in
            transaction.updatePeersInternal([bot]) { $1 }
            transaction.updatePeerCachedData(peerIds: [bot.id]) { _, _ in CachedUserData().withUpdatedBotInfo(info) }
            transaction.updatePeerCachedData(peerIds: [group]) { ($1 as? CachedGroupData)?.withUpdatedBotInfos([CachedPeerBotInfo(peerId: bot.id, botInfo: info)]) }
            ClientSample.keep([StoreMessage(id: MessageId(peerId: bot.id, namespace: Namespaces.Message.Cloud, id: 1), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: Int32(Date().timeIntervalSince1970) - 60, flags: [],
                                            tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: own, text: "Hello", attributes: [], media: [])], in: bot.id, last: 1, transaction)
        })
        return bot
    }

    func testMembersComeLatestWriterFirstAndNarrowWithEveryLetter() throws {
        let sample = try SampleApp(self, opensSettings: false)
        try open(club, sample)
        sample.type("@")
        try sample.settle("members") { self.list(sample).count == 150 }
        XCTAssertEqual(Array(list(sample).prefix(13)), [1, 3, 5, 6, 2, 7, 4, 8, 9, 10, 11, 12, 100].map(row))
        XCTAssertEqual(selected(sample), row(1))
        sample.draw(2)
        let scroller = try XCTUnwrap(sample.app.screens["suggestions"]?.scroller)
        XCTAssertGreaterThan(scroller.maxScrollOffset, 0)
        sample.press("up")
        XCTAssertEqual(scroller.scrollOffset.y, scroller.maxScrollOffset)
        sample.press("down")
        XCTAssertEqual(scroller.scrollOffset.y, 0)
        sample.type("12")
        try sample.settle("fewer members") { self.list(sample).count == 11 }
        XCTAssertEqual(list(sample), ([12] + (120 ... 129)).map(row))
        sample.type(" ")
        try sample.settle("no members") { self.list(sample).isEmpty && sample.app.window?.value("suggestions").asDouble == 0 }
    }

    func testThreeLettersInASmallGroupAskOnceAndATopicAsksForItsOwnPeople() throws {
        let sample = try SampleApp(self, opensSettings: false), peers = ClientEnginePeers(TelegramEngine(account: sample.account)), finding = MetaDisposable(), club = club
        var asked: [ChannelMembersCategory] = [], answers = 0
        peers.find = { _, category in
            Signal { subscriber in
                asked.append(category)
                subscriber.putNext([])
                subscriber.putCompletion()
                return EmptyDisposable
            }
        }
        _ = first(sample.account.postbox.transaction { transaction in
            let small = CachedChannelParticipantsSummary(memberCount: 12, adminCount: 1, bannedCount: 0, kickedCount: 0)
            transaction.updatePeerCachedData(peerIds: [club]) { ($1 as? CachedChannelData)?.withUpdatedParticipantsSummary(small) }
        })
        for text in ["k", "ki", "kit"] {
            finding.set((peers.members(PeerAndThreadId(peerId: club, threadId: nil), matching: text) |> deliverOnMainQueue).start(next: { _ in answers += 1 }))
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        try sample.settle("one answer") { answers == 1 }
        guard asked.count == 1, case .recent(.all) = asked[0] else { return XCTFail("\(asked)") }
        _ = first(peers.members(PeerAndThreadId(peerId: club, threadId: 7), matching: "kit"))
        guard asked.count == 2, case let .mentions(topic, .search(text)) = asked[1] else { return XCTFail("\(asked)") }
        XCTAssertEqual(topic, MessageId(peerId: club, namespace: Namespaces.Message.Cloud, id: 7))
        XCTAssertEqual(text, "kit")
    }

    func testReturnPutsTheNameInAndOnlyTheNextOneSends() throws {
        let sample = try SampleApp(self, opensSettings: false)
        try open(club, sample)
        sample.type("Hi @")
        try sample.settle("members") { !self.list(sample).isEmpty }
        sample.press("down")
        sample.press("enter")
        let mentioned = ClientSampleChannels.flyers[2].id
        XCTAssertEqual(draft(sample), Updated_ChatTextInputState(string: "Hi Kite ", attributes: [.uid(3 ..< 7, mentioned.id._internalGetInt64Value())]))
        XCTAssertEqual(sample.app.window?.value("draft"), "Hi Kite ")
        XCTAssertEqual(list(sample), [])
        XCTAssertEqual(sent(sample, in: club).count, 0)
        sample.press("enter")
        try sample.settle("the message") { !self.sent(sample, in: self.club).isEmpty }
        XCTAssertEqual(sent(sample, in: club).map(\.text), ["Hi Kite"])
        XCTAssertEqual(sent(sample, in: club).first?.textEntitiesAttribute?.entities, [MessageTextEntity(range: 3 ..< 7, type: .TextMention(peerId: mentioned))])
    }

    func testAClickKeepsTheCaretAndUndoTakesTheNameOut() throws {
        let sample = try SampleApp(self, opensSettings: false)
        try open(club, sample)
        sample.app.main?.composer.show(Updated_ChatTextInputState(string: "Ask @ first", selectionRange: 5 ..< 5))
        try sample.tap(row(3))
        XCTAssertEqual(draft(sample).string, "Ask Kite  first")
        XCTAssertEqual(draft(sample).attributes, [.uid(4 ..< 8, ClientSampleChannels.flyers[2].id.id._internalGetInt64Value())])
        XCTAssertEqual(draft(sample).selectionRange, 9 ..< 9)
        XCTAssertEqual(sample.app.window?.editing, true)
        sample.app.window?.key("z", modifiers: 16)
        XCTAssertEqual(draft(sample), Updated_ChatTextInputState(string: "Ask @ first", selectionRange: 5 ..< 5))
        XCTAssertEqual(sent(sample, in: club).count, 0)
    }

    func testMessagesTakeClicksBesideTheList() throws {
        let sample = try SampleApp(self, opensSettings: false)
        try open(club, sample)
        sample.type("@")
        try sample.settle("the list") { sample.shows(self.row(1)) }
        let window = try XCTUnwrap(sample.app.window)
        for y in stride(from: 100, to: 700, by: 50) where window.value("menu") == .null {
            window.down(CGPoint(x: 700, y: y), button: 1, clicks: 1, modifiers: 0)
            window.up(CGPoint(x: 700, y: y), button: 1, clicks: 1, modifiers: 0)
            sample.draw()
        }
        XCTAssertNotEqual(window.value("menu"), .null)
        XCTAssertFalse(list(sample).isEmpty)
    }

    func testEscapeGivesReturnBackToTheMessage() throws {
        let sample = try SampleApp(self, opensSettings: false)
        try open(club, sample)
        sample.type("@")
        try sample.settle("members") { self.selected(sample) == self.row(1) }
        XCTAssertEqual(Desktop.back?(), true)
        XCTAssertEqual(selected(sample), "")
        XCTAssertEqual(draft(sample).string, "@")
        XCTAssertEqual(Desktop.back?(), false)
        sample.press("enter")
        try sample.settle("the message") { self.sent(sample, in: self.club).map(\.text) == ["@"] }
        XCTAssertEqual(draft(sample).string, "")
    }

    func testReturnThatEndsACompositionChoosesNobody() throws {
        let sample = try SampleApp(self, opensSettings: false)
        try open(club, sample)
        sample.type("@")
        try sample.settle("members") { !self.list(sample).isEmpty }
        let composer = try XCTUnwrap(sample.app.main?.composer)
        var edit = LoomTextEdit("@", multiline: true)
        edit.mark(with: "k")
        XCTAssertNil(composer.take(edit))
        XCTAssertFalse(composer.key("enter", modifiers: 0))
        XCTAssertEqual(composer.input.string, "@k")
        edit.unmark()
        XCTAssertNil(composer.take(edit))
        XCTAssertTrue(composer.key("enter", modifiers: 0))
        XCTAssertEqual(composer.input.string, "Kite ")
    }

    func testABotCommandIsCompletedByTabAndSentByReturn() throws {
        let sample = try SampleApp(self, opensSettings: false), bot = bot(sample), commands = ["start", "stop"].map { "command.\(bot.id.toInt64()).\($0)" }
        try open(bot.id, sample)
        sample.type("/")
        try sample.settle("commands") { self.list(sample) == commands }
        XCTAssertEqual(Desktop.taken?("tab"), true)
        XCTAssertEqual(draft(sample).string, "/start ")
        XCTAssertEqual(Desktop.taken?("tab"), false)
        XCTAssertEqual(sent(sample, in: bot.id).count, 0)
        sample.app.main?.composer.show(Updated_ChatTextInputState(string: "/st"))
        try sample.settle("commands") { self.list(sample) == commands }
        sample.press("down")
        sample.press("enter")
        try sample.settle("the command") { !self.sent(sample, in: bot.id).isEmpty }
        XCTAssertEqual(sent(sample, in: bot.id).map(\.text), ["/stop"])
        XCTAssertEqual(draft(sample).string, "")
        let group = SamplePeers.id(7, Namespaces.Peer.CloudGroup)
        try open(group, sample)
        sample.type("/st")
        try sample.settle("commands of the group") { self.list(sample) == commands }
        try sample.tap(commands[0])
        try sample.settle("the command for one bot") { self.sent(sample, in: group).map(\.text) == ["/start@helper_sample_bot"] }
    }

    func testACommandInTheScheduledListAsksForATime() throws {
        let sample = try SampleApp(self, opensSettings: false), bot = bot(sample)
        try open(bot.id, sample)
        _ = sample.app.main?.handle("scheduledOpened", [])
        try sample.settle("the scheduled list") { sample.history?.isScheduled == true && sample.app.window?.editing == true }
        sample.type("/st")
        try sample.settle("commands") { self.list(sample).count == 2 }
        sample.press("enter")
        try sample.settle("the time") { sample.sheet == sample.app.strings.localized("ScheduleController.Title") }
        XCTAssertEqual(draft(sample).string, "/start")
        XCTAssertEqual(sent(sample, in: bot.id).count, 0)
    }

    func testAnEditedMessageOffersNoCommands() throws {
        let sample = try SampleApp(self, opensSettings: false), bot = bot(sample)
        try open(bot.id, sample)
        let main = try XCTUnwrap(sample.app.main), history = try XCTUnwrap(sample.history)
        main.history(history, menu: try XCTUnwrap(history.message(MessageId(peerId: bot.id, namespace: Namespaces.Message.Cloud, id: 1))), asGroup: false)
        try sample.pick("Edit")
        try sample.settle("the edited text") { self.draft(sample).string == "Hello" }
        main.composer.show(Updated_ChatTextInputState(string: "/"))
        sample.draw(20)
        XCTAssertEqual(list(sample), [])
        _ = main.handle("quoteClosed", [])
        try sample.settle("the old draft") { sample.app.window?.value("quote") == .null }
        main.composer.show(Updated_ChatTextInputState(string: "/"))
        try sample.settle("commands") { self.list(sample).count == 2 }
    }

    func testHashtagsThatWereSentAreOfferedByPrefix() throws {
        let sample = try SampleApp(self, opensSettings: false), mira = SamplePeers.id(2)
        try open(mira, sample)
        sample.type("Notes on #spacing, #Spring and #colour")
        sample.press("enter")
        try sample.settle("the message") { !self.sent(sample, in: mira).isEmpty }
        sample.type("#sp")
        try sample.settle("hashtags") { Set(self.list(sample)) == ["hashtag.spacing", "hashtag.Spring"] }
        sample.type("a")
        try sample.settle("one hashtag") { self.list(sample) == ["hashtag.spacing"] }
        XCTAssertEqual(selected(sample), "")
        sample.press("down")
        sample.press("enter")
        XCTAssertEqual(draft(sample).string, "#spacing ")
        XCTAssertEqual(sent(sample, in: mira).count, 1)
        for text in ["a#sp", "a@b", "@"] {
            sample.app.main?.composer.show(Updated_ChatTextInputState(string: text))
            sample.draw(20)
            XCTAssertEqual(list(sample), [], text)
        }
    }
}
