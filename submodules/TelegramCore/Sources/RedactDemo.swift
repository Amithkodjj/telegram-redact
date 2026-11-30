import Foundation
import Postbox
import SwiftSignalKit

/// Demo mode for trying Redact without a Telegram account: a local account and a
/// fictional group chat, stored only on the device. It turns on when the build has
/// no API id (a build without one cannot log in anyway), or with the launch
/// argument `-RedactDemo YES`. Nothing is ever sent to Telegram's servers.
public enum RedactDemo {
    public static let accountPeerId = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(910000001))
    public static let groupPeerId = PeerId(namespace: Namespaces.Peer.CloudGroup, id: PeerId.Id._internalFromInt64Value(910000100))

    public static func isEnabled(apiId: Int32) -> Bool {
        return apiId == 0 || UserDefaults.standard.bool(forKey: "RedactDemo")
    }

    private struct Member {
        let id: Int64
        let first: String
        let last: String
    }

    private static let members: [Member] = [
        Member(id: 910000002, first: "Maria", last: "Santos"),
        Member(id: 910000003, first: "Dmitri", last: "Volkov"),
        Member(id: 910000004, first: "Leo", last: "Chen"),
        Member(id: 910000005, first: "Sofia", last: "Rossi")
    ]

    /// (author: member index or nil for the demo account, minutes before now, text)
    private static let script: [(Int?, Int32, String)] = [
        (0, 52, "Booked it! Check-in Friday after 3pm 🎉"),
        (0, 52, "Here's the place: https://stays.example.com/rooms/48213"),
        (1, 49, "Nice. Host's number is +351 912 345 678 if anyone lands late"),
        (nil, 48, "I land at 23:40, I'll text him. Maria, can you send me the door code?"),
        (0, 47, "It's 4471. Key box is left of the blue door, Rua das Flores 28"),
        (2, 45, "Sending my share now. Receipt to leo.chen@example.com please"),
        (3, 43, "@leo_chen you still owe me for the Porto tickets 😅"),
        (2, 42, "Ha, fine. Transfer ref PT-58213, should land tomorrow"),
        (nil, 40, "Dmitri, are you bringing the speaker?"),
        (1, 39, "Obviously")
    ]

    private static func user(_ id: PeerId, first: String, last: String?) -> TelegramUser {
        return TelegramUser(
            id: id,
            accessHash: nil,
            firstName: first,
            lastName: last,
            username: nil,
            phone: nil,
            photo: [],
            botInfo: nil,
            restrictionInfo: nil,
            flags: [],
            emojiStatus: nil,
            usernames: [],
            storiesHidden: nil,
            nameColor: nil,
            backgroundEmojiId: nil,
            profileColor: nil,
            profileBackgroundEmojiId: nil,
            subscriberCount: nil,
            verificationIconFileId: nil
        )
    }

    private static func memberPeerId(_ member: Member) -> PeerId {
        return PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(member.id))
    }

    /// Marks the unauthorized account as logged in as the local demo user.
    public static func authorizeLocalAccount(accountManager: AccountManager<TelegramAccountManagerTypes>, account: UnauthorizedAccount) -> Signal<Never, NoError> {
        let accountPeer = self.user(self.accountPeerId, first: "Alex", last: "Morgan")
        return account.postbox.transaction { transaction -> Void in
            transaction.updatePeersInternal([accountPeer], update: { _, updated in
                return updated
            })
            initializedAppSettingsAfterLogin(transaction: transaction, appVersion: account.networkArguments.appVersion, syncContacts: false)
            transaction.setState(AuthorizedAccountState(
                isTestingEnvironment: account.testingEnvironment,
                masterDatacenterId: account.masterDatacenterId,
                peerId: self.accountPeerId,
                state: nil,
                invalidatedChannels: []
            ))
        }
        |> mapToSignal { _ -> Signal<Void, NoError> in
            return accountManager.transaction { transaction -> Void in
                switchToAuthorizedAccount(transaction: transaction, account: account, isSupportUser: false)
            }
        }
        |> ignoreValues
    }

    /// Seeds the fictional "Lisbon trip" group. Safe to call on every launch.
    public static func seed(postbox: Postbox) -> Signal<Void, NoError> {
        return postbox.transaction { transaction -> Void in
            let now = Int32(Date().timeIntervalSince1970)
            let accountPeer = self.user(self.accountPeerId, first: "Alex", last: "Morgan")
            let memberPeers = self.members.map { self.user(self.memberPeerId($0), first: $0.first, last: $0.last) }
            let group = TelegramGroup(
                id: self.groupPeerId,
                title: "Lisbon trip",
                photo: [],
                participantCount: self.members.count + 1,
                role: .member,
                membership: .Member,
                flags: [],
                defaultBannedRights: nil,
                migrationReference: nil,
                creationDate: now - 86400 * 7,
                version: 1
            )
            transaction.updatePeersInternal([accountPeer, group] + memberPeers, update: { _, updated in
                return updated
            })

            for hole in transaction.allChatListHoles(groupId: .root) {
                transaction.replaceChatListHole(groupId: .root, index: hole.index, hole: nil)
            }

            var messages: [StoreMessage] = []
            for (index, line) in self.script.enumerated() {
                let messageId = MessageId(peerId: self.groupPeerId, namespace: Namespaces.Message.Cloud, id: Int32(index + 1))
                if transaction.messageExists(id: messageId) {
                    continue
                }
                let authorId = line.0.map { self.memberPeerId(self.members[$0]) } ?? self.accountPeerId
                messages.append(StoreMessage(
                    id: messageId,
                    customStableId: nil,
                    globallyUniqueId: nil,
                    groupingKey: nil,
                    threadId: nil,
                    timestamp: now - line.1 * 60,
                    flags: line.0 == nil ? [] : [.Incoming],
                    tags: [],
                    globalTags: [],
                    localTags: [],
                    forwardInfo: nil,
                    authorId: authorId,
                    text: line.2,
                    attributes: [],
                    media: []
                ))
            }
            if !messages.isEmpty {
                let _ = transaction.addMessages(messages, location: .UpperHistoryBlock)
            }
            transaction.removeHole(peerId: self.groupPeerId, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, range: 1 ... (Int32.max - 1))
            let top = Int32(self.script.count)
            transaction.resetIncomingReadStates([self.groupPeerId: [Namespaces.Message.Cloud: .idBased(maxIncomingReadId: top, maxOutgoingReadId: top, maxKnownId: top, count: 0, markedUnread: false)]])
            transaction.updatePeerChatListInclusion(self.groupPeerId, inclusion: .ifHasMessagesOrOneOf(groupId: .root, pinningIndex: nil, minTimestamp: nil))
        }
    }
}

/// Redact: turns the finished image into a local photo that Telegram's share sheet can send,
/// save or share outside. The data stays in the account's local media cache until it is sent.
public func redactLocalImage(account: Account, jpegData: Data, pixelWidth: Int32, pixelHeight: Int32) -> TelegramMediaImage {
    let resource = LocalFileMediaResource(fileId: Int64.random(in: Int64.min ... Int64.max), size: Int64(jpegData.count))
    account.postbox.mediaBox.storeResourceData(resource.id, data: jpegData, synchronous: true)
    return TelegramMediaImage(
        imageId: MediaId(namespace: Namespaces.Media.LocalImage, id: Int64.random(in: Int64.min ... Int64.max)),
        representations: [TelegramMediaImageRepresentation(dimensions: PixelDimensions(width: pixelWidth, height: pixelHeight), resource: resource, progressiveSizes: [], immediateThumbnailData: nil, hasVideo: false, isPersonal: false)],
        immediateThumbnailData: nil,
        reference: nil,
        partialReference: nil,
        flags: []
    )
}
