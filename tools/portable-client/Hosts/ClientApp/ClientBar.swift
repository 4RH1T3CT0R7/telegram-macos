import CLoomHost
import Foundation
import LoomCore
import Postbox
import SwiftSignalKit
import TelegramCore

enum ClientBar: Equatable {
    case field, join, returnGroup, start, unblock, remove, mute
    case news(isMember: Bool, isInNews: Bool)
    case restricted(String)

    static let toChats = ClientBar.news(isMember: false, isInNews: true)

    static func of(_ peer: Peer?, main: Peer? = nil, cached: CachedPeerData? = nil, topic: MessageHistoryThreadData? = nil, isEmpty: Bool = false, isScheduled: Bool = false, labels: ClientLabels) -> ClientBar {
        let person = cached as? CachedUserData, isBlocked = person?.isBlocked == true
        if ChatBotForumControls.showsStart(isBot: (peer as? TelegramUser)?.botInfo != nil, isScheduled: isScheduled, historyCount: isEmpty ? 0 : nil, threadId: nil, isBlocked: isBlocked,
                                           isInvitedBotChat: person?.peerStatusSettings?.botInviterId != nil) { return .start }
        guard let peer, !peer.id.isReplies else { return .mute }
        switch peer {
        case let channel as TelegramChannel: return channel.bar(cached as? CachedChannelData, topic, labels)
        case let group as TelegramGroup:
            switch group.membership {
            case .Left: return .returnGroup
            case .Removed: return .remove
            case .Member: return group.hasPermission(.sendSomething) ? .field : .restricted(labels.refusal(bannedPermission(from: group, for: .banSendText)))
            }
        case let secret as TelegramSecretChat where secret.embeddedState == .terminated: return .remove
        case let secret as TelegramSecretChat where secret.embeddedState == .handshake:
            return .restricted(labels.text("Chat.Input.SecretChat.WaitingToUserOnline", (main as? TelegramUser)?.firstName ?? labels.person(main)))
        default: return isBlocked ? .unblock : peer.isDeleted ? .mute : .field
        }
    }

    func facts(_ labels: ClientLabels, isMuted: Bool) -> Value {
        let key: String
        switch self {
        case .field: return .null
        case .news: return ["kind": "newsChannel"]
        case let .restricted(text): return ["kind": "restricted", "text": .string(text)]
        case .join: key = "Join"
        case .returnGroup: key = "Return"
        case .start: key = "StartBot"
        case .unblock: key = "Unblock"
        case .remove: key = "Delete"
        case .mute: key = isMuted ? "Unmute" : "Mute"
        }
        return ["kind": self == .start ? "botStart" : "action", "key": 0, "title": .string(labels.text("Chat.Input." + key)), "accent": .bool(self == .join)]
    }

    func request(_ id: PeerId, _ client: ClientAccount) -> Signal<Never, ClientFailure>? {
        let peers = client.peers, postbox = client.account.postbox, own = client.account.peerId
        func read<T>(_ value: @escaping (Transaction) -> T) -> Signal<T, ClientFailure> { postbox.transaction(value) |> castError(ClientFailure.self) |> deliverOnMainQueue }
        switch self {
        case .join: return peers.join(id, forNews: false)
        case .news(isMember: false, isInNews: false): return peers.join(id, forNews: true)
        case .news(isMember: false, isInNews: true):
            return peers.join(id, forNews: false) |> then(client.engine.peers.updatePeerMuteSetting(peerId: id, threadId: nil, muteInterval: Int32.max) |> castError(ClientFailure.self) |> ignoreValues)
        case .returnGroup:
            return read { $0.getPeer(id) } |> mapToSignal { group -> Signal<Never, ClientFailure> in group.map { peers.add(own, to: $0) |> ignoreValues } ?? .complete() }
        case .unblock: return read { ($0.getPeer(id) as? TelegramSecretChat)?.regularPeerId ?? id } |> mapToSignal { peers.unblock($0) }
        case .field, .start, .remove, .mute, .news, .restricted: return nil
        }
    }
}

private extension TelegramChannel {
    func bar(_ data: CachedChannelData?, _ topic: MessageHistoryThreadData?, _ labels: ClientLabels) -> ClientBar {
        let isAdmin = adminRights != nil || flags.contains(.isCreator)
        if flags.contains(.isGigagroup), participationStatus != .left, !isAdmin { return .mute }
        if topic?.locks(self) == true { return .restricted(labels.text("Chat.Input.TopicClosed")) }
        if participationStatus != .member, flags.contains(.isMonoforum) { return .field }
        if participationStatus == .kicked { return .remove }
        let isMember = participationStatus == .member
        if case .broadcast = info { return isMember && hasPermission(.sendText) ? .field : .news(isMember: isMember, isInNews: flags.contains(.isInNews)) }
        if !isMember { return .join }
        return canSendSomething(ignoreDefault: canBypassChatRestrictions(data)) ? .field : .restricted(labels.refusal(bannedPermission(from: self, for: .banSendText, cachedData: data)))
    }
}

final class ClientBarPanel {
    private let labels: ClientLabels
    private let composer: Screen
    private let state: Screen
    private let news: Screen
    private var peer: PeerId?
    private var bar = ClientBar.field
    private var isMuted = false
    private var entering: [ClientBar] = []
    private var kept: Value = .null
    private var expiry: ClientTimer?

    var screen: Screen { if case .news = bar { news } else { state } }

    init(_ app: ClientApp, _ labels: ClientLabels, press: @escaping (ClientBar) -> Void, menu: @escaping () -> Void) throws {
        self.labels = labels
        composer = try app.screen("chat.input", libraries: { _ in })
        state = try app.screen("chat.input.state", background: ClientHistory.background, libraries: { _ in })
        news = try app.screen("chat.input.news", background: ClientHistory.background, libraries: { _ in })
        for screen in [state, news] {
            screen.resized = { [weak self] in self?.layout($0, motion: ["duration": 0]) }
            screen.emitted = { [weak self] name, _ in
                switch name {
                case "partTap": if let self { press(kept.fields?["mode"]?.fields?["kind"] == "offer" ? .toChats : bar) }
                case "partMenu": menu()
                default: return false
                }
                return true
            }
        }
        composer.emitted = { [weak self] name, arguments in
            guard let self, name == "screenResult", let plan = arguments.first?.fields, let panel = plan["panel"] else { return false }
            kept = plan["news"] ?? .null
            return screen.send("update", [panel])
        }
    }

    func show(_ bar: ClientBar, of peer: PeerId, isMuted: Bool, entering: [ClientBar]) {
        if peer != self.peer { (kept, expiry) = (.null, nil) }
        (self.bar, self.peer, self.isMuted, self.entering) = (bar, peer, isMuted, entering)
        layout(screen.size)
    }

    private func layout(_ size: CGSize, motion: Value = .null, expired: Double = 0) {
        let clock = news.clock, time = clock.media + clock.now - clock.advanced, joins = entering.contains(.toChats)
        var data: Value = .null
        if case let .news(isMember, isInNews) = bar {
            data = ["member": .bool(isMember), "muted": .bool(isMuted), "inNews": .bool(isInNews), "adding": .bool(!entering.isEmpty), "joining": .bool(joins),
                    "time": .double(time), "expired": .double(expired), "refresh": false, "scale": 1, "motion": motion]
        }
        composer.send("stateLayout", [bar.facts(labels, isMuted: isMuted), ["width": .double(Double(size.width)), "height": .double(Double(size.height)), "background": "palette.background@0.4", "accent": "palette.accent", "standard": true,
                                                                            "appearance": "", "hidden": false, "pending": .bool(!entering.isEmpty), "menuPending": .bool(joins), "motion": ["duration": 0]], [], kept, data])
        guard let delay = kept.fields?["delay"]?.asDouble else { return }
        expiry = ClientTimer(delay, repeats: false) { [weak self] in
            if let self { layout(screen.size, expired: time) }
            loom_host_redraw()
        }
    }
}
