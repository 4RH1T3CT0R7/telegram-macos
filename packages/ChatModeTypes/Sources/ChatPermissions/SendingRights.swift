import Postbox
import TelegramCore

private let banSendMediaSubFlags: TelegramChatBannedRightsFlags = [
    .banSendPhotos,
    .banSendVideos,
    .banSendGifs,
    .banSendMusic,
    .banSendFiles,
    .banSendVoice,
    .banSendInstantVideos,
    .banEmbedLinks,
    .banSendPolls,
    .banSendReactions,
]

let sendingRightsFlags: TelegramChatBannedRightsFlags = [
    .banSendText,
    .banSendInstantVideos,
    .banSendVoice,
    .banSendPhotos,
    .banSendVideos,
    .banSendStickers,
    .banSendGifs,
    .banSendPolls,
    .banSendFiles,
    .banSendInline,
    .banSendMusic
]

public func canBypassChatRestrictions(_ cachedData: CachedPeerData?) -> Bool {
    guard let cachedData = cachedData as? CachedChannelData,
          let required = cachedData.boostsToUnrestrict, required > 0,
          let applied = cachedData.appliedBoosts else {
        return false
    }
    return applied >= required
}

public extension TelegramChannel {
    func canSendSomething(ignoreDefault: Bool = false) -> Bool {
        if case .broadcast = self.info {
            return hasPermission(.sendSomething)
        }
        if self.flags.contains(.isCreator) || self.adminRights != nil {
            return true
        }
        let defaultFlags: TelegramChatBannedRightsFlags = ignoreDefault ? [] : self.defaultBannedRights?.flags ?? []
        let flags = defaultFlags.union(self.bannedRights?.flags ?? [])
        return flags.intersection(sendingRightsFlags) != sendingRightsFlags
    }
}

public func bannedPermission(from peer: Peer?, for flags: TelegramChatBannedRightsFlags, cachedData: CachedPeerData? = nil) -> (until: Int32, personal: Bool)? {
    guard let peer = peer else {
        return nil
    }
    let ignoreDefault = canBypassChatRestrictions(cachedData)
    let get: (TelegramChatBannedRightsFlags) -> (Int32, Bool)? = { flags in
        if let channel = peer as? TelegramChannel {
            return channel.hasBannedPermission(flags, ignoreDefault: ignoreDefault)
        } else if let group = peer as? TelegramGroup {
            return group.hasBannedPermission(flags) ? (Int32.max, false) : nil
        } else {
            return nil
        }
    }
    if let banned = get(flags) {
        return banned
    }
    if flags.rawValue != 0, (flags.rawValue & (flags.rawValue - 1)) == 0, banSendMediaSubFlags.contains(flags) {
        return get(.banSendMedia)
    }
    return nil
}
