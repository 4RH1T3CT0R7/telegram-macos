import Postbox
import TelegramCore

enum ChatMentionParticipants {
    static func matches(_ peer: Peer, query: String) -> Bool {
        return query.isEmpty || peer.indexName.matchesByTokens(query) || peer.addressName?.lowercased().hasPrefix(query) == true
    }

    static func sorted(_ participants: [Peer], latest messages: [Message], title: (Peer) -> String) -> [Peer] {
        let latestIds = messages.compactMap { message -> PeerId? in
            return message.media.first is TelegramMediaAction ? nil : message.author?.id
        }
        return participants.sorted { lhs, rhs in
            switch (latestIds.firstIndex(of: lhs.id), latestIds.firstIndex(of: rhs.id)) {
            case let (lhsIndex?, rhsIndex?): return lhsIndex < rhsIndex
            case (nil, _?): return false
            case (_?, nil): return true
            case (nil, nil): return title(lhs) < title(rhs)
            }
        }
    }
}
