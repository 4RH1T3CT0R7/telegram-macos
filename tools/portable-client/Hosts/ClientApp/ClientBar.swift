import Foundation
import LoomCore
import Postbox
import SwiftSignalKit
import TelegramCore

enum ClientBar: Equatable {
    case field, join, returnGroup, start, unblock, remove, mute
    case restricted(String)

    static let sending: TelegramChatBannedRightsFlags = [
        .banSendText, .banSendInstantVideos, .banSendVoice, .banSendPhotos, .banSendVideos, .banSendStickers, .banSendGifs, .banSendPolls, .banSendFiles, .banSendInline, .banSendMusic,
    ]

    static func of(_ peer: Peer?, main: Peer? = nil, cached: CachedPeerData? = nil, topic: MessageHistoryThreadData? = nil, isEmpty: Bool = false, labels: ClientLabels) -> ClientBar {
        let person = cached as? CachedUserData, isBlocked = person?.isBlocked == true
        if (peer as? TelegramUser)?.botInfo != nil, isBlocked || (isEmpty && person?.peerStatusSettings?.botInviterId == nil) { return .start }
        guard let peer, !peer.id.isReplies else { return .mute }
        switch peer {
        case let channel as TelegramChannel: return channel.bar(cached as? CachedChannelData, topic, labels)
        case let group as TelegramGroup:
            switch group.membership {
            case .Left: return .returnGroup
            case .Removed: return .remove
            case .Member: return group.hasPermission(.sendSomething) ? .field : .restricted(labels.refusal(nil))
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
        case .join: return peers.join(id)
        case .returnGroup:
            return read { $0.getPeer(id) } |> mapToSignal { group -> Signal<Never, ClientFailure> in group.map { peers.add(own, to: $0) |> ignoreValues } ?? .complete() }
        case .unblock: return read { ($0.getPeer(id) as? TelegramSecretChat)?.regularPeerId ?? id } |> mapToSignal { peers.unblock($0) }
        case .field, .start, .remove, .mute, .restricted: return nil
        }
    }
}

private extension TelegramChannel {
    func bar(_ data: CachedChannelData?, _ topic: MessageHistoryThreadData?, _ labels: ClientLabels) -> ClientBar {
        let isAdmin = adminRights != nil || flags.contains(.isCreator)
        if flags.contains(.isGigagroup), participationStatus != .left, !isAdmin { return .mute }
        if topic?.locks(self) == true { return .restricted(labels.text("Chat.Input.TopicClosed")) }
        if participationStatus != .member, flags.contains(.isMonoforum) { return .field }
        if participationStatus == .left { return .join }
        if participationStatus == .kicked { return .remove }
        if case .broadcast = info { return hasPermission(.sendText) ? .field : .mute }
        let boosts = data?.boostsToUnrestrict ?? 0, isBoosted = boosts > 0 && (data?.appliedBoosts ?? 0) >= boosts
        let banned = (isBoosted ? [] : defaultBannedRights?.flags ?? []).union(bannedRights?.flags ?? [])
        return isAdmin || !banned.isSuperset(of: ClientBar.sending) ? .field : .restricted(labels.refusal(hasBannedPermission(.banSendText, ignoreDefault: isBoosted)))
    }
}

final class ClientBarPanel {
    let screen: Screen
    private let composer: Screen
    private var facts: Value = .null
    private var isPending = false

    init(_ app: ClientApp, press: @escaping () -> Void) throws {
        let measure = ClientMeasure()
        screen = try app.screen("chat.input.state", background: ClientHistory.background, libraries: measure.install)
        composer = try app.screen("chat.input", libraries: measure.install)
        measure.screen = screen
        screen.emitted = { name, _ in
            if name == "partTap" { press() }
            return name == "partTap"
        }
        screen.resized = { [weak self] in self?.layout($0) }
        composer.emitted = { [weak screen] name, arguments in name == "screenResult" && arguments.first?.fields?["panel"].flatMap { screen?.send("update", [$0]) } == true }
    }

    func show(_ facts: Value, isPending: Bool) {
        (self.facts, self.isPending) = (facts, isPending)
        layout(screen.size)
    }

    private func layout(_ size: CGSize) {
        composer.send("stateLayout", [facts, ["width": .double(Double(size.width)), "height": .double(Double(size.height)), "background": "palette.background@0.4", "accent": "palette.accent", "standard": true,
                                              "appearance": "", "hidden": false, "pending": .bool(isPending), "motion": ["duration": 0]], [], .null, .null])
    }
}
