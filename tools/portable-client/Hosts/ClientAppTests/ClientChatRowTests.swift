@testable import ClientApp
import Foundation
import LoomCore
import Postbox
@testable import TelegramCore
import XCTest

final class ClientChatRowTests: XCTestCase {
    private let mira = PeerAndThreadId(peerId: SamplePeers.id(2), threadId: nil), tomas = PeerAndThreadId(peerId: SamplePeers.id(3), threadId: nil), noor = PeerAndThreadId(peerId: SamplePeers.id(5), threadId: nil)
    private let oskar = PeerAndThreadId(peerId: SamplePeers.id(6), threadId: nil), group = PeerAndThreadId(peerId: SamplePeers.id(7, Namespaces.Peer.CloudGroup), threadId: nil)
    private let forum = PeerAndThreadId(peerId: ClientSample.forum.id, threadId: nil), topic = PeerAndThreadId(peerId: ClientSample.forum.id, threadId: 4)

    private func start() throws -> SampleApp {
        let sample = try SampleApp(self, opensSettings: false)
        try sample.settle("chats") { Set(sample.rows).isSuperset(of: [mira, tomas, noor, oskar, group, forum]) }
        return sample
    }

    private func row(_ place: PeerAndThreadId, _ sample: SampleApp) -> [String: Value] {
        let lists = sample.app.screens["chats"]?.value("rows").fields
        let rows = ["pinned", "rest"].flatMap { lists?[$0]?.asList ?? [] }
        return rows.first { $0.fields?["id"] == .string(place.row) }?.fields?.reduce(into: [:]) { $0[$1.key] = $1.value } ?? [:]
    }

    private func images(_ place: PeerAndThreadId, _ sample: SampleApp) -> [String] {
        var images: [String] = []
        sample.app.screens["chats"]?.root.forEachDescendant { if $0.style.id == place.row { $0.forEachDescendant { images.append($0.style.image) } } }
        return images
    }

    private func previews(_ place: PeerAndThreadId, _ sample: SampleApp) -> [String] { row(place, sample)["mediaPreviews"]?.asList?.compactMap { $0.fields?["image"]?.asString } ?? [] }

    private func text(_ place: PeerAndThreadId, _ sample: SampleApp) -> String { row(place, sample)["text"]?.asList?.compactMap { $0.fields?["text"]?.asString }.joined() ?? "" }

    private func count(_ kind: MessageCounterKind, _ number: Int32, in place: PeerAndThreadId, _ sample: SampleApp) {
        _ = first(sample.account.postbox.transaction {
            $0.resetMessageCounter(MessageCounterKey(peerId: place.peerId, threadId: place.threadId, kind: kind), holeUpperBound: number * 1000, count: number, confirmed: true, answerMessageIds: [])
        })
    }

    private func receive(_ media: [Media], _ attributes: [MessageAttribute] = [], text: String = "", id: Int32, in place: PeerAndThreadId, space: MessageId.Namespace = Namespaces.Message.Cloud, _ sample: SampleApp) {
        let message = StoreMessage(id: MessageId(peerId: place.peerId, namespace: space, id: id), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: Int32(Date().timeIntervalSince1970) + id - 9000, flags: [.Incoming],
                                   tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: tomas.peerId, text: text, attributes: attributes, media: media)
        _ = first(sample.account.postbox.transaction { ClientSample.keep([message], in: place.peerId, last: id, $0) })
    }

    func testAnUnseenMentionTakesThePlaceOfASingleUnreadMessage() throws {
        let sample = try start()
        XCTAssertEqual(row(tomas, sample)["badge"], "1")
        count(.mention, 1, in: tomas, sample)
        try sample.settle("the mention") { images(tomas, sample).contains("icon.chatListMention") }
        XCTAssertEqual(row(tomas, sample)["badge"], "")
        count(.mention, 0, in: tomas, sample)
        try sample.settle("no mention") { !images(tomas, sample).contains("icon.chatListMention") }
        XCTAssertEqual(row(tomas, sample)["badge"], "1")
        for (kind, icon) in [(.reaction, "icon.chatListReaction"), (.pollVote, "icon.chatListPoll")] as [(MessageCounterKind, String)] {
            count(kind, 1, in: tomas, sample)
            try sample.settle(icon) { images(tomas, sample).contains(icon) }
            XCTAssertEqual(row(tomas, sample)["badge"], "1")
            count(kind, 0, in: tomas, sample)
            try sample.settle("no \(icon)") { !images(tomas, sample).contains(icon) }
        }
    }

    func testATopicShowsItsOwnMarksAndWhoIsTyping() throws {
        let sample = try start()
        try sample.tap(forum.row)
        try sample.settle("topics") { sample.shows(topic.row) }
        count(.mention, 1, in: topic, sample)
        count(.reaction, 1, in: topic, sample)
        try sample.settle("the marks") { Set(images(topic, sample)).isSuperset(of: ["icon.chatListMention", "icon.chatListReaction"]) }
        XCTAssertEqual(row(topic, sample)["badge"], "2")
        XCTAssertFalse(images(PeerAndThreadId(peerId: forum.peerId, threadId: 3), sample).contains("icon.chatListMention"))
        let typing = try activities(sample)
        typing.addActivity(chatPeerId: topic.space, peerId: mira.peerId, activity: .typingText)
        try sample.settle("somebody typing") { sample.texts(topic.row).contains("Mira Lindqvist is typing") }
        typing.removeActivity(chatPeerId: topic.space, peerId: mira.peerId, activity: .typingText)
        try sample.settle("nobody typing") { !sample.texts(topic.row).contains("Mira Lindqvist is typing") }
    }

    private func activities(_ sample: SampleApp) throws -> PeerInputActivityManager {
        try XCTUnwrap(Mirror(reflecting: sample.account).children.first { $0.label == "peerInputActivityManager" }?.value as? PeerInputActivityManager)
    }

    func testTheRowSaysWhatPeopleAreDoing() throws {
        let sample = try start(), manager = try activities(sample)
        for (place, activity, text, kind) in [
            (tomas, .typingText, "typing", 1), (tomas, .uploadingPhoto(progress: 1), "sending a photo", 2), (group, .recordingVoice, "Tomas Berg is recording voice", 3), (group, .choosingSticker, "Tomas Berg is choosing a sticker", 4),
        ] as [(PeerAndThreadId, PeerInputActivity, String, Int)] {
            manager.addActivity(chatPeerId: place.space, peerId: tomas.peerId, activity: activity)
            try sample.settle(text) { sample.texts(place.row).contains(text) }
            XCTAssertEqual(row(place, sample)["activity"]?.fields?["kind"], .int(kind))
            manager.removeActivity(chatPeerId: place.space, peerId: tomas.peerId, activity: activity)
            try sample.settle("nothing after \(text)") { !sample.texts(place.row).contains(text) }
        }
    }

    func testTheAutoDeleteTimerIsNamedOnThePicture() throws {
        let sample = try start()
        for (seconds, label) in [(86_400, "1d"), (604_800, "7d")] as [(Int32, String)] {
            _ = first(sample.account.postbox.transaction { [tomas] in
                $0.updatePeerCachedData(peerIds: [tomas.peerId]) { _, _ in CachedUserData().withUpdatedAutoremoveTimeout(.known(CachedPeerAutoremoveTimeout.Value(peerValue: seconds))) }
            })
            try sample.settle(label) { sample.texts(tomas.row).contains(label) }
        }
    }

    func testOnlyOpenMediaHasAThumbnail() throws {
        let sample = try start(), photo = ClientSampleChannels.photo(1, id: 9300)
        receive(photo, text: "From the pier", id: 9001, in: tomas, sample)
        try sample.settle("a thumbnail") { previews(tomas, sample).count == 1 }
        let name = try XCTUnwrap(previews(tomas, sample).first)
        try sample.settle("the picture") { images(tomas, sample).contains(name) }
        XCTAssertEqual(text(tomas, sample), "From the pier")
        receive(photo, id: 9002, in: tomas, sample)
        try sample.settle("the next picture") { previews(tomas, sample).first.map { $0 != name } == true && images(tomas, sample).contains(previews(tomas, sample)[0]) }
        XCTAssertEqual(text(tomas, sample), "Photo")
        receive(photo, [MediaSpoilerMessageAttribute()], id: 9003, in: tomas, sample)
        try sample.settle("nothing of a spoiler") { previews(tomas, sample).isEmpty }
        receive(photo, id: 9004, in: tomas, sample)
        try sample.settle("a thumbnail again") { previews(tomas, sample).count == 1 }
        let drafts = ClientDraftStore(engine: TelegramEngine(account: sample.account))
        drafts.schedule(place: tomas, text: "Half a thought", entities: [], reply: nil, isEditing: false)
        drafts.flush()
        try sample.settle("nothing beside a draft") { previews(tomas, sample).isEmpty && text(tomas, sample).hasSuffix("Half a thought") }
        drafts.clear(place: tomas)
        try sample.settle("a thumbnail after the draft") { previews(tomas, sample).count == 1 }
        receive(photo, [AutoclearTimeoutMessageAttribute(timeout: 10, countdownBeginTime: nil)], id: 9005, in: tomas, sample)
        try sample.settle("nothing of a self-destructing photo") { previews(tomas, sample).isEmpty }
    }

    func testOnlyAVideoHasAPlayMark() throws {
        let sample = try start(), size = PixelDimensions(width: 320, height: 180)
        var last: Int64 = 9400
        func file(_ type: String, _ attributes: [TelegramMediaFileAttribute]) -> [Media] {
            last += 1
            return [TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.LocalFile, id: last), partialReference: nil, resource: LocalFileMediaResource(fileId: last), previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil,
                               mimeType: type, size: nil, attributes: attributes, alternativeRepresentations: [])]
        }
        func video(_ flags: TelegramMediaVideoFlags = []) -> TelegramMediaFileAttribute { .Video(duration: 4, size: size, flags: flags, preloadSize: nil, coverTime: nil, videoCodec: nil) }
        let cases: [([Media], [Value])] = [
            (file("video/mp4", [video()]), [true]), (file("video/mp4", [.Animated, video()]), [false]), (file("video/mp4", [video(.instantRoundVideo)]), []),
            (file("video/webm", [.Sticker(displayText: "", packReference: nil, maskData: nil), video()]), []), (file("text/plain", [.FileName(fileName: "notes.txt")]), []),
        ]
        for (index, (media, expected)) in cases.enumerated() {
            receive(media, text: "Part \(index)", id: 9010 + Int32(index), in: tomas, sample)
            try sample.settle("part \(index)") { text(tomas, sample).hasSuffix("Part \(index)") }
            XCTAssertEqual(row(tomas, sample)["mediaPreviews"]?.asList?.map { $0.fields?["play"] ?? .null }, expected, "\(index)")
        }
    }

    func testASecretChatHasALockAndNoThumbnail() throws {
        let sample = try start(), id = SamplePeers.id(77, Namespaces.Peer.SecretChat), secret = PeerAndThreadId(peerId: id, threadId: nil)
        _ = first(sample.account.postbox.transaction { [tomas] in
            $0.updatePeersInternal([TelegramSecretChat(id: id, creationDate: 0, regularPeerId: tomas.peerId, accessHash: 1, role: .creator, embeddedState: .active, messageAutoremoveTimeout: nil)]) { $1 }
        })
        receive(ClientSampleChannels.photo(1, id: 9302), id: 9020, in: secret, space: Namespaces.Message.SecretIncoming, sample)
        try sample.settle("the secret chat") { images(secret, sample).contains("icon.chatListSecret") }
        let shown = row(secret, sample)
        XCTAssertEqual([shown["title"], shown["titleColor"], shown["mediaPreviews"]], ["Tomas Berg", "accent", []])
        XCTAssertFalse(images(tomas, sample).contains("icon.chatListSecret"))
        XCTAssertEqual(row(tomas, sample)["titleColor"], "text")
    }

    func testAPlainChatHasNoMarks() throws {
        let sample = try start(), shown = row(oskar, sample)
        for name in ["mention", "reaction", "poll", "secret", "archived"] { XCTAssertEqual(shown[name], false, name) }
        for name in ["badge", "typing", "timer"] { XCTAssertEqual(shown[name], "", name) }
        XCTAssertEqual([shown["titleColor"], shown["mediaPreviews"], shown["activity"]], ["text", [], .null])
    }

    func testAnOpenChatSeesItsMentionsAndReactions() throws {
        let sample = try start()
        for (place, icon, name) in [(group, "icon.chatListMention", "mention"), (noor, "icon.chatListReaction", "reaction")] {
            try sample.settle(name) { images(place, sample).contains(icon) }
            try sample.tap(place.row)
            try sample.settle("no \(name)") { sample.history?.place == place && row(place, sample)[name] == false && !images(place, sample).contains(icon) }
        }
    }

    func testABadgeFollowsTheRuleOfTheMacApp() throws {
        let sample = try start(), topics = try XCTUnwrap(sample.app.main?.chats?.topics)
        let mention = [MessageCounterKind.mention: MessageCounterStats(count: 1, knownMembers: 1, lowest: 1, confirmed: true)]
        for (unread, isMarked, counters, badge) in [(0, false, [:], ""), (0, true, [:], " "), (0, true, mention, ""), (1, false, [:], "1"), (1, true, mention, ""), (2, false, mention, "2")] as [(Int32, Bool, [MessageCounterKind: MessageCounterStats], Value)] {
            XCTAssertEqual(topics.marks(counters, unread: unread, isMarked: isMarked, activity: nil)["badge"], badge, "\(unread) \(isMarked) \(counters.count)")
        }
    }

    func testSeveralPeopleDoingDifferentThingsAreTyping() throws {
        let labels = try SamplePeers.labels(), people = [2, 3, 4].map { SamplePeers.user($0, "Person \($0)") }
        func kind(_ activities: PeerInputActivity...) -> Int? { labels.doing(zip(people, activities).map { ($0, $1) }, group: true)?.kind }
        XCTAssertEqual([kind(.uploadingFile(progress: 0), .uploadingFile(progress: 5)), kind(.recordingInstantVideo), kind(.choosingSticker, .choosingSticker), kind(.playingGame)], [2, 3, 4, 1])
        XCTAssertEqual([kind(.recordingVoice, .choosingSticker), kind(.recordingVoice, .typingText, .choosingSticker), kind()], [1, 1, nil])
        XCTAssertEqual(labels.activity(zip(people, [PeerInputActivity.recordingVoice, .typingText, .choosingSticker]).map { ($0, $1) }, group: true), labels.text("Peer.Activity.Chat.Multi.TypingText1", "Person 2", "2"))
    }
}
