import Foundation
import LoomCore
import LoomTelegramAPI
import Postbox
import SwiftSignalKit
import TelegramCore

final class ClientSuggestions: LoomSuggestionTarget {
    typealias Place = (chat: PeerAndThreadId, isEditing: Bool)

    private struct Query: Equatable {
        let chat: PeerAndThreadId
        let kind: String
        let text: String
    }

    private enum Choice {
        case person(Peer), command(PeerCommand), hashtag(String)

        var id: String {
            switch self {
            case let .person(peer): return "peer.\(peer.id.toInt64())"
            case let .command(command): return "command.\(command.peer.id.toInt64()).\(command.command.text)"
            case let .hashtag(tag): return "hashtag.\(tag)"
            }
        }
    }

    let screen: Screen
    private unowned let app: ClientApp
    private let account: Account
    private let engine: TelegramEngine
    private let composer: ClientComposer
    private let peers: ClientPeers
    private let labels: ClientLabels
    private let avatars: ClientAvatars
    private let place: () -> Place?
    private let send: (_ command: String) -> Void
    private let finding = MetaDisposable()
    private var query: Query?
    private var choices: [String: Choice] = [:]
    private var passed = false

    init(_ app: ClientApp, account: Account, composer: ClientComposer, peers: ClientPeers, labels: ClientLabels, avatars: ClientAvatars, place: @escaping () -> Place?, send: @escaping (_ command: String) -> Void) throws {
        (self.app, self.account, self.composer, self.peers, self.labels, self.avatars, self.place, self.send) = (app, account, composer, peers, labels, avatars, place, send)
        engine = TelegramEngine(account: account)
        var libraries: LoomLibraries?
        screen = try app.screen("chat.inputcontext", background: "#00000000") { libraries = $0 }
        screen.resized = { [weak screen] in screen?.show(["width": .double(Double($0.width))]) }
        screen.emitted = { _, _ in true }
        avatars.attach(screen)
        composer.suggestions = self
        app.place(screen, "suggestions")
        guard let libraries else { return }
        bindSuggestions(libraries)
        libraries.implementAction("ui.pass") { [weak self] _, _ in self?.passed = true }
        libraries.implementAction("ui.scrollTop") { [weak self] _, _ in self?.screen.scroller?.scrollOffset.y = 0 }
        libraries.implementAction("ui.revealMinimal") { [weak self] arguments, _ in
            if arguments.count > 1, let id = arguments[0].asString { self?.reveal(id, atTop: arguments[1] == "top") }
        }
    }

    deinit { finding.dispose() }

    private var rows: [(id: String, height: CGFloat)] {
        (screen.value("rows").asList ?? []).map { ($0.fields?["id"]?.asString ?? "", CGFloat($0.fields?["height"]?.asDouble ?? 0)) }
    }

    private func reveal(_ id: String, atTop: Bool) {
        let rows = rows
        guard let list = screen.scroller, let index = rows.firstIndex(where: { $0.id == id }) else { return }
        let top = rows[..<index].reduce(0) { $0 + $1.height }, bottom = top + rows[index].height
        guard top < list.scrollOffset.y || bottom > list.scrollOffset.y + list.frame.height else { return }
        list.scrollOffset.y = min(max(0, atTop ? top : bottom - list.frame.height), list.maxScrollOffset)
    }

    func key(_ name: String) -> Bool {
        guard !choices.isEmpty else { return false }
        passed = false
        screen.send("navKey", [.string(name == "enter" ? "return" : name), .string(composer.input.string)])
        return !passed
    }

    func update() {
        let input = composer.input
        guard let place = place(), let (range, type, _) = textInputStateContextQueryRangeAndType(input.textInputState(), includeContext: false) else { return clear() }
        let kind: String
        switch type {
        case .mention: kind = "mentions"
        case .command where !place.isEditing: kind = "commands"
        case .hashtag where !place.isEditing: kind = "hashtags"
        default: return clear()
        }
        let wanted = Query(chat: place.chat, kind: kind, text: String(input.string[range]).lowercased())
        guard wanted != query else { return }
        if wanted.chat != query?.chat || wanted.kind != query?.kind { clear() }
        query = wanted
        finding.set((find(wanted) |> deliverOnMainQueue).start(next: { [weak self] in self?.show($0) }))
    }

    private func clear() {
        guard query != nil else { return }
        finding.set(nil)
        query = nil
        show([])
    }

    private func find(_ query: Query) -> Signal<[Choice], NoError> {
        switch query.kind {
        case "commands": return engine.peers.peerCommands(id: query.chat.peerId) |> map { $0.commands.filter { $0.command.text.hasPrefix(query.text) }.map(Choice.command) }
        case "hashtags": return engine.messages.recentlyUsedHashtags() |> map { $0.filter { $0.lowercased().hasPrefix(query.text) }.map(Choice.hashtag) }
        default:
            let chat = query.chat, account = account, labels = labels, peers = peers
            return account.postbox.loadedPeerWithId(chat.peerId) |> mapToSignal { peer -> Signal<[Choice], NoError> in
                guard labels.isGroup(peer) else { return .single([]) }
                let newest = account.viewTracker.aroundMessageOfInterestHistoryViewForLocation(chat.location, count: 100) |> take(1) |> map { $0.0.entries.reversed().map(\.message) }
                return combineLatest(peers.members(chat.peerId, matching: query.text) |> take(1), newest) |> map { members, newest in
                    Self.ordered(members.filter { $0.id != account.peerId && Self.matches($0, query.text) }, newest, labels).map(Choice.person)
                }
            }
        }
    }

    private static func matches(_ peer: Peer, _ text: String) -> Bool {
        !peer.isDeleted && (text.isEmpty || peer.indexName.matchesByTokens(text) || peer.addressName?.lowercased().hasPrefix(text) == true)
    }

    private static func ordered(_ members: [Peer], _ newest: [Message], _ labels: ClientLabels) -> [Peer] {
        var ranks: [PeerId: Int] = [:]
        for message in newest where !message.media.contains(where: { $0 is TelegramMediaAction }) {
            if let id = message.author?.id, ranks[id] == nil { ranks[id] = ranks.count }
        }
        return members.map { (peer: $0, rank: ranks[$0.id] ?? .max, name: labels.person($0)) }.sorted { ($0.rank, $0.name) < ($1.rank, $1.name) }.map { $0.peer }
    }

    private func show(_ found: [Choice]) {
        let isNew = !found.contains { choices[$0.id] != nil }
        choices = Dictionary(found.map { ($0.id, $0) }) { first, _ in first }
        if let query, !found.isEmpty {
            screen.send("update", [.list(found.map(record)), .string(query.kind), -1, .bool(isNew), .string(composer.input.string)])
            screen.send("placed")
        } else {
            screen.send("clear")
        }
        app.show(["suggestions": .double(Double(rows.reduce(0) { $0 + $1.height }))])
    }

    private func record(_ choice: Choice) -> Value {
        switch choice {
        case let .person(peer): return LoomSuggestion.peer(labels.person(peer), peer.addressName, peer.isScam, peer.isFake, peer.isVerified).record(choice.id, avatar: avatars.name(peer))
        case let .command(command): return LoomSuggestion.command(command.command.text, command.command.description).record(choice.id, avatar: avatars.name(command.peer._asPeer()))
        case let .hashtag(tag): return LoomSuggestion.hashtag(tag).record(choice.id)
        }
    }

    func choose(_ id: String, completing: Bool, replacement: String) -> Bool {
        guard let query, let choice = choices[id] else { return false }
        if case let .command(command) = choice, !completing {
            let bot = query.chat.peerId.namespace == Namespaces.Peer.CloudUser ? nil : command.peer.addressName
            send("/" + command.command.text + (bot.map { "@" + $0 } ?? ""))
            return false
        }
        let input = composer.input
        guard let (range, _, _) = textInputStateContextQueryRangeAndType(input.textInputState(), includeContext: false) else { return false }
        var text = Updated_ChatTextInputState(string: replacement)
        if case let .person(peer) = choice {
            let name = peer.addressName.map { "@" + $0 } ?? labels.given(peer)
            text = Updated_ChatTextInputState(string: name + " ", attributes: peer.addressName == nil ? [.uid(0 ..< name.utf16.count, peer.id.id._internalGetInt64Value())] : [])
        }
        app.window?.focus(on: ClientComposer.field)
        composer.insert(text, over: range.lowerBound.utf16Offset(in: input.string) - 1 ..< input.selectionRange.upperBound)
        return false
    }

    func viewStickerSet(_ id: String) {}
}
