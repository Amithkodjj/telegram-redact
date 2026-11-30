import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
import AccountContext
import WallpaperBackgroundNode
import ChatMessageShareButton
import ChatMessageDateAndStatusNode
import ChatMessageInteractiveMediaNode
import ChatMessageItemCommon
import InvisibleInkDustNode
import Redact

/// A look for the image: a Telegram theme and its wallpaper.
struct RedactChatTheme {
    let name: String
    let emoji: String?
    let reference: PresentationThemeReference
    let theme: PresentationTheme
    let wallpaper: TelegramWallpaper
}

/// Redact's preview, drawn by Telegram's own message renderer (the one Settings uses for
/// theme previews), so the image is a real Telegram chat: bubbles, replies, buttons,
/// service messages, media and the invisible-ink spoiler over hidden details.
final class RedactChatPreview: RedactPreview {
    let view = UIView()
    var contentHeight: CGFloat = 0.0
    var contentHeightChanged: (() -> Void)?

    private let context: AccountContext
    private let presentationData: PresentationData
    private let editor: RedactEditor
    private let originals: [String: EngineMessage]
    private let order: [String]
    private let accountPeerId: EnginePeer.Id
    private var themes: [RedactChatTheme]
    private var themeIndex = 0
    private let wallpaperNode: WallpaperBackgroundNode
    /// One wallpaper per image after the first, each a phone screen in size, as a chat shows it.
    private var pageWallpapers: [WallpaperBackgroundNode] = []
    private let messagesNode = ASDisplayNode()
    private var itemNodes: [(id: String, node: ListViewItemNode)] = []
    private var headerNode: ListViewItemHeaderNode?
    private let avatarsNode = ASDisplayNode()
    /// Spoilers drawn over media Telegram has no spoiler of its own for, such as stickers.
    private let coversView = UIView()
    private var avatarNodes: [(messageId: String, personId: String?, node: ListViewItemHeaderNode)] = []
    /// Dashed lines and "Image 2 of 3" pills where the selection is split. Never part of the image.
    private let pagesView = UIView()
    /// Where each image starts and ends, in preview points, top to bottom.
    private(set) var pages: [ClosedRange<CGFloat>] = []
    private var version: Int32 = 0
    private var excludeHidden = false
    private var lastWidth: CGFloat = 0.0
    private var availableReactions: AvailableReactions?

    private static let peerColors: [PeerNameColor] = [.red, .orange, .violet, .green, .cyan, .blue, .pink]

    /// - Parameter messages: the selected messages, keyed by the ids the editor uses.
    init(context: AccountContext, presentationData: PresentationData, editor: RedactEditor, messages: [(id: String, message: EngineMessage)], themes: [RedactChatTheme]) {
        self.context = context
        self.presentationData = presentationData
        self.editor = editor
        self.originals = Dictionary(messages.map { ($0.id, $0.message) }, uniquingKeysWith: { first, _ in first })
        self.order = messages.map { $0.id }
        self.accountPeerId = context.account.peerId
        self.themes = themes
        self.wallpaperNode = createWallpaperBackgroundNode(context: context, forChatDisplay: false)
        self.view.clipsToBounds = true
        self.view.addSubnode(self.wallpaperNode)
        // Chat cells are built for Telegram's upside-down list; flip like the theme preview does.
        self.messagesNode.transform = CATransform3DMakeScale(1.0, -1.0, 1.0)
        self.view.addSubnode(self.messagesNode)
        self.avatarsNode.isUserInteractionEnabled = false
        self.view.addSubnode(self.avatarsNode)
        self.coversView.isUserInteractionEnabled = false
        self.view.addSubview(self.coversView)
        self.pagesView.isUserInteractionEnabled = false
        self.view.addSubview(self.pagesView)
        self.applyTheme()
        // Reactions are drawn from Telegram's reaction list; redraw once it is at hand.
        let _ = (context.engine.stickers.availableReactions()
        |> take(1)
        |> deliverOnMainQueue).startStandalone(next: { [weak self] reactions in
            guard let self else {
                return
            }
            self.availableReactions = reactions
            self.reload(animated: false)
        })
    }

    private var current: RedactChatTheme {
        return self.themes[min(self.themeIndex, self.themes.count - 1)]
    }

    private func applyTheme() {
        for node in [self.wallpaperNode] + self.pageWallpapers {
            node.update(wallpaper: self.current.wallpaper, animated: false)
            node.updateBubbleTheme(bubbleTheme: self.current.theme, bubbleCorners: self.presentationData.chatBubbleCorners)
        }
    }

    /// Swaps in the night (or day) versions of the same themes, keeping the selection.
    func updateThemes(_ themes: [RedactChatTheme]) {
        guard !themes.isEmpty else {
            return
        }
        self.themes = themes
        self.applyTheme()
        self.reload(animated: true)
    }

    func setTheme(index: Int) {
        self.themeIndex = index
        self.applyTheme()
        self.reload(animated: false)
    }

    func setPressed(messageId: String?) {
        for (id, node) in self.itemNodes {
            node.alpha = self.baseAlpha(id) * (id == messageId ? 0.8 : 1.0)
        }
    }

    private func baseAlpha(_ id: String) -> CGFloat {
        return !self.excludeHidden && self.editor.isHidden(id) ? 0.35 : 1.0
    }

    // MARK: Messages as drawn

    private func personId(_ peerId: EnginePeer.Id) -> String {
        return peerId == self.accountPeerId ? "self" : "p\(peerId.toInt64())"
    }

    /// The same person under the name chosen for them. Their photo goes with their real name:
    /// a renamed person gets Telegram's coloured initial instead.
    private func standIn(for peer: EngineRawPeer) -> EngineRawPeer {
        let id = self.personId(peer.id)
        guard let label = self.editor.label(forPerson: id) else {
            return peer
        }
        let order = self.editor.order(ofPerson: id) ?? 0
        let color: PeerColor = .preset(RedactChatPreview.peerColors[order % RedactChatPreview.peerColors.count])
        // Channels and groups that forwarded or wrote a message are drawn as a plain person too.
        return TelegramUser(id: peer.id, accessHash: nil, firstName: label, lastName: nil, username: nil, phone: nil, photo: [], botInfo: (peer as? TelegramUser)?.botInfo, restrictionInfo: nil, flags: [], emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: color, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil)
    }

    /// A private or secret chat with someone else (not Saved Messages).
    private static func isOneToOne(_ peerId: EnginePeer.Id, accountPeerId: EnginePeer.Id) -> Bool {
        return peerId != accountPeerId && (peerId.namespace == Namespaces.Peer.CloudUser || peerId.namespace == Namespaces.Peer.SecretChat)
    }

    /// The chat a one-to-one conversation is drawn in, so Telegram shows names and photos.
    private static let groupStandIn = TelegramGroup(id: EnginePeer.Id(namespace: Namespaces.Peer.CloudGroup, id: EnginePeer.Id.Id._internalFromInt64Value(1)), title: "", photo: [], participantCount: 2, role: .member, membership: .Member, flags: [], defaultBannedRights: nil, migrationReference: nil, creationDate: 0, version: 0)

    /// Photos, videos and GIFs: Telegram draws their spoiler itself.
    private static func hasNativeSpoilerMedia(_ media: [EngineRawMedia]) -> Bool {
        for item in media {
            if item is TelegramMediaImage {
                return true
            }
            if let file = item as? TelegramMediaFile, (file.isVideo || file.isAnimated) && !file.isSticker && !file.isInstantVideo {
                return true
            }
        }
        return false
    }

    /// Anything visual: the above, plus stickers and round videos, which get a spoiler drawn here.
    private static func hasVisualMedia(_ media: [EngineRawMedia]) -> Bool {
        for item in media {
            if item is TelegramMediaImage {
                return true
            }
            if let file = item as? TelegramMediaFile, file.isVideo || file.isAnimated || file.isSticker || file.isInstantVideo || file.isAnimatedSticker || file.isVideoSticker {
                return true
            }
        }
        return false
    }

    /// The message exactly as sent, with Telegram's spoiler laid over the chosen words and media
    /// and the chosen names on its people. Reactions and signatures are left off.
    private func prepared(_ original: EngineMessage, id: String?, replyDepth: Int) -> EngineRawMessage {
        let raw = original._asMessage()
        var peers = EngineSimpleDictionary<EnginePeer.Id, EngineRawPeer>()
        for (peerId, peer) in raw.peers {
            peers[peerId] = self.standIn(for: peer)
        }
        var entities: [MessageTextEntity] = []
        for attribute in raw.attributes {
            if let attribute = attribute as? TextEntitiesMessageAttribute {
                entities = attribute.entities
            }
        }
        if let id, let rendered = self.editor.render(messageId: id), rendered.text == raw.text {
            for range in rendered.spoilers {
                entities.append(MessageTextEntity(range: range.location ..< range.location + range.length, type: .Spoiler))
            }
        }
        var associated = EngineSimpleDictionary<EngineMessage.Id, EngineRawMessage>()
        var attributes: [EngineMessage.Attribute] = [TextEntitiesMessageAttribute(entities: entities)]
        for attribute in raw.attributes {
            if let reply = attribute as? ReplyMessageAttribute {
                attributes.append(reply)
                if replyDepth == 0, let replied = raw.associatedMessages[reply.messageId] {
                    associated[reply.messageId] = self.prepared(EngineMessage(replied), id: nil, replyDepth: 1)
                }
            } else if let reactions = attribute as? ReactionsMessageAttribute, !reactions.isTags {
                // Reactions and their counts stay; the faces of who reacted do not.
                attributes.append(ReactionsMessageAttribute(canViewList: false, isTags: false, reactions: reactions.reactions, recentPeers: [], topPeers: []))
            } else if attribute is ReplyMarkupMessageAttribute || attribute is EditedMessageAttribute || attribute is PaidStarsMessageAttribute || attribute is MediaSpoilerMessageAttribute {
                attributes.append(attribute)
            } else if let source = attribute as? SourceAuthorInfoMessageAttribute {
                var name = source.originalAuthorName
                if let original = name, let label = self.editor.label(forPerson: "s:\(original)") {
                    name = label
                }
                attributes.append(SourceAuthorInfoMessageAttribute(originalAuthor: source.originalAuthor, originalAuthorName: name, orignalDate: source.orignalDate, originalOutgoing: source.originalOutgoing))
            }
        }
        if let id, self.editor.isMediaSpoiled(id), RedactChatPreview.hasNativeSpoilerMedia(raw.media), !attributes.contains(where: { $0 is MediaSpoilerMessageAttribute }) {
            attributes.append(MediaSpoilerMessageAttribute())
        }
        var forwardInfo = raw.forwardInfo
        if let info = raw.forwardInfo {
            var signature = info.authorSignature
            if let value = signature, let label = self.editor.label(forPerson: "s:\(value)") {
                signature = label
            }
            forwardInfo = EngineMessage.ForwardInfo(author: info.author.flatMap { self.standIn(for: $0) }, source: info.source.flatMap { self.standIn(for: $0) }, sourceMessageId: nil, date: info.date, authorSignature: signature, psaType: nil, flags: [])
        }
        // A one-to-one chat is drawn the way a group is, so each message carries its sender's name and
        // photo (name on the first of a run, photo beside the last), and the image says who wrote what.
        var messageId = raw.id
        if RedactChatPreview.isOneToOne(raw.id.peerId, accountPeerId: self.accountPeerId) {
            let group = RedactChatPreview.groupStandIn
            messageId = EngineMessage.Id(peerId: group.id, namespace: raw.id.namespace, id: raw.id.id)
            peers[group.id] = group
        }
        return EngineRawMessage(stableId: raw.stableId, stableVersion: UInt32(bitPattern: self.version), id: messageId, globallyUniqueId: nil, groupingKey: nil, groupInfo: nil, threadId: raw.threadId, timestamp: raw.timestamp, flags: raw.flags, tags: [], globalTags: [], localTags: [], customTags: [], forwardInfo: forwardInfo, author: raw.author.flatMap { self.standIn(for: $0) }, text: raw.text, attributes: attributes, media: raw.media, peers: peers, associatedMessages: associated, associatedMessageIds: [], associatedMedia: [:], associatedThreadInfo: nil, associatedStories: [:])
    }

    // MARK: Layout

    func reload(animated: Bool) {
        let width = self.view.bounds.width
        guard width > 0.0 else {
            return
        }
        self.lastWidth = width
        self.version &+= 1
        let theme = self.current
        let pd = self.presentationData

        var shown: [(id: String, message: EngineRawMessage)] = []
        for id in self.order {
            guard let original = self.originals[id] else {
                continue
            }
            if self.excludeHidden && self.editor.isHidden(id) {
                continue
            }
            shown.append((id, self.prepared(original, id: id, replyDepth: 0)))
        }

        var snapshot: UIView?
        if animated && !UIAccessibility.isReduceMotionEnabled {
            snapshot = self.view.snapshotView(afterScreenUpdates: false)
        }

        for (_, node) in self.itemNodes {
            node.removeFromSupernode()
        }
        self.itemNodes.removeAll()
        self.headerNode?.removeFromSupernode()
        self.headerNode = nil
        for entry in self.avatarNodes {
            entry.node.removeFromSupernode()
        }
        self.avatarNodes.removeAll()

        // Newest first, as in Telegram's list.
        let reversed = Array(shown.reversed())
        let items: [ListViewItem] = reversed.map { entry in
            return self.context.sharedContext.makeChatMessagePreviewItem(context: self.context, messages: [EngineMessage(entry.message)], theme: theme.theme, strings: pd.strings, wallpaper: theme.wallpaper, fontSize: pd.chatFontSize, chatBubbleCorners: pd.chatBubbleCorners, dateTimeFormat: pd.dateTimeFormat, nameOrder: pd.nameDisplayOrder, forcedResourceStatus: nil, tapMessage: nil, clickThroughMessage: nil, backgroundNode: self.wallpaperNode, availableReactions: self.availableReactions, accountPeer: nil, isCentered: false, isPreview: false, isStandalone: false, rank: nil, rankRole: nil, isGiftMessageComposerPreview: false, activateGiftMessageInput: nil)
        }
        let params = ListViewItemLayoutParams(width: width, leftInset: 0.0, rightInset: 0.0, availableHeight: 10000.0)
        let showsPhotos = self.editor.showsPhotos
        let showsTimes = self.editor.showsTimes
        var avatarHeaders: [ListViewItemHeader?] = []
        var bottomOffset: CGFloat = 10.0
        for i in 0 ..< items.count {
            var itemNode: ListViewItemNode?
            items[i].nodeConfiguredForParams(async: { $0() }, params: params, synchronousLoads: true, neighbors: ListViewItemNeighbors(previous: i == 0 ? nil : items[i - 1].neighborDescriptor, next: i == (items.count - 1) ? nil : items[i + 1].neighborDescriptor), completion: { node, apply in
                itemNode = node
                apply().1(ListViewItemApply())
            })
            guard let node = itemNode else {
                continue
            }
            node.subnodeTransform = CATransform3DMakeScale(-1.0, 1.0, 1.0)
            node.isUserInteractionEnabled = false
            RedactChatPreview.hideChrome(in: node, hideTime: !showsTimes)
            let avatar = node.headers()?.first(where: { $0.id.space == AnyHashable(1) })
            avatarHeaders.append(avatar)
            // With photos off, the bubbles move into the column the avatars would take.
            let shift: CGFloat = avatar != nil && !showsPhotos ? -(chatMessageAvatarHeaderSize + 4.0) : 0.0
            node.frame = CGRect(origin: CGPoint(x: shift, y: bottomOffset), size: node.frame.size)
            bottomOffset += node.frame.height
            node.alpha = self.baseAlpha(reversed[i].id)
            self.messagesNode.addSubnode(node)
            // Media and widgets only load once Telegram's list says they are on screen.
            node.visibility = .visible(1.0, CGRect(origin: CGPoint(), size: node.frame.size))
            self.itemNodes.append((reversed[i].id, node))
        }

        // The date above the conversation, as Telegram shows it.
        if showsTimes, let first = shown.first {
            let headerItem = self.context.sharedContext.makeChatMessageDateHeaderItem(context: self.context, timestamp: first.message.timestamp, theme: theme.theme, strings: pd.strings, wallpaper: theme.wallpaper, fontSize: pd.chatFontSize, chatBubbleCorners: pd.chatBubbleCorners, dateTimeFormat: pd.dateTimeFormat, nameOrder: pd.nameDisplayOrder)
            let headerNode = headerItem.node(synchronousLoad: true)
            headerNode.subnodeTransform = CATransform3DMakeScale(-1.0, 1.0, 1.0)
            headerNode.frame = CGRect(origin: CGPoint(x: 0.0, y: bottomOffset), size: CGSize(width: width, height: headerItem.height))
            headerNode.updateLayout(size: CGSize(width: width, height: headerItem.height), leftInset: 0.0, rightInset: 0.0, transition: .immediate)
            self.messagesNode.addSubnode(headerNode)
            self.headerNode = headerNode
            bottomOffset += headerItem.height + 6.0
        } else {
            bottomOffset += 6.0
        }

        let height = ceil(bottomOffset)
        let heightChanged = abs(height - self.contentHeight) > 0.5
        self.contentHeight = height

        // One avatar beside the last bubble of each run by the same person, as in a group chat.
        if showsPhotos {
            var index = 0
            while index < self.itemNodes.count {
                guard index < avatarHeaders.count, let header = avatarHeaders[index] else {
                    index += 1
                    continue
                }
                // itemNodes run newest first, so the run's newest bubble is the lowest one on screen.
                var last = index
                while last + 1 < avatarHeaders.count, let next = avatarHeaders[last + 1], next.id == header.id {
                    last += 1
                }
                let lowest = self.itemNodes[index].node
                let avatarNode = header.node(synchronousLoad: true)
                avatarNode.transform = CATransform3DIdentity
                avatarNode.isUserInteractionEnabled = false
                let size = CGSize(width: width, height: chatMessageAvatarHeaderSize)
                let bubbleBottom = height - lowest.frame.minY
                avatarNode.frame = CGRect(origin: CGPoint(x: 0.0, y: bubbleBottom - chatMessageAvatarHeaderSize + 1.0), size: size)
                avatarNode.updateLayout(size: size, leftInset: 0.0, rightInset: 0.0, transition: .immediate)
                avatarNode.alpha = self.baseAlpha(self.itemNodes[index].id)
                self.avatarsNode.addSubnode(avatarNode)
                self.avatarNodes.append((self.itemNodes[index].id, RedactChatPreview.avatarPersonId(header, accountPeerId: self.accountPeerId), avatarNode))
                index = last + 1
            }
        }

        self.layoutNodes(width: width, height: height)
        self.updateCovers()
        self.updatePages(width: width, height: height)

        if let snapshot {
            snapshot.frame = self.view.bounds
            self.view.addSubview(snapshot)
            UIView.animate(withDuration: 0.22, animations: {
                snapshot.alpha = 0.0
            }, completion: { _ in
                snapshot.removeFromSuperview()
            })
        }
        if heightChanged {
            self.contentHeightChanged?()
        }
    }

    private func layoutNodes(width: CGFloat, height: CGFloat) {
        let size = CGSize(width: width, height: max(height, self.view.bounds.height))
        // Wallpapers are laid out per image in updatePages; until then the first covers everything.
        // Before the first split only; afterwards each image's wallpaper keeps its size (resizing would redraw it).
        if self.pages.isEmpty {
            let screen = self.wallpaperSize(width: width, pageHeight: size.height)
            if self.wallpaperNode.frame.size != screen {
                self.wallpaperNode.frame = CGRect(origin: .zero, size: screen)
                self.wallpaperNode.updateLayout(size: screen, displayMode: .aspectFill, transition: .immediate)
            }
        }
        // The flipped container keeps the conversation's bottom at the bottom of its frame.
        self.messagesNode.frame = CGRect(x: 0.0, y: 0.0, width: width, height: height)
        self.avatarsNode.frame = CGRect(x: 0.0, y: 0.0, width: width, height: height)
        for (_, node) in self.itemNodes {
            node.updateFrame(node.frame, within: size)
        }
    }

    /// The person an avatar stands for, read from its header id (which carries the peer id).
    private static func avatarPersonId(_ header: ListViewItemHeader, accountPeerId: EnginePeer.Id) -> String? {
        for child in Mirror(reflecting: header.id.id.base).children where child.label == "peerId" {
            if let peerId = child.value as? EnginePeer.Id {
                return peerId == accountPeerId ? "self" : "p\(peerId.toInt64())"
            }
        }
        return nil
    }

    // MARK: Pages

    var pageCount: Int {
        return max(1, self.pages.count)
    }

    /// Splits the conversation between messages so each image stays about as tall as a phone screen,
    /// readable at full size in any chat. A message taller than that keeps an image to itself.
    private func updatePages(width: CGFloat, height: CGFloat) {
        let maxHeight = max(420.0, floor(width * 1.8))
        var spans: [(top: CGFloat, bottom: CGFloat)] = self.itemNodes.map { entry in
            (height - entry.node.frame.maxY, height - entry.node.frame.minY)
        }
        spans.sort { $0.top < $1.top }
        var pages: [ClosedRange<CGFloat>] = []
        var start: CGFloat = 0.0
        for span in spans where span.bottom - start > maxHeight && span.top > start + 1.0 {
            pages.append(start ... span.top)
            start = span.top
        }
        pages.append(start ... height)
        self.pages = pages
        self.layoutWallpapers(width: width)

        self.pagesView.subviews.forEach { $0.removeFromSuperview() }
        self.pagesView.layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        self.pagesView.frame = CGRect(x: 0.0, y: 0.0, width: width, height: height)
        guard pages.count > 1 else {
            return
        }
        for (index, page) in pages.enumerated().dropFirst() {
            let y = page.lowerBound
            let line = CAShapeLayer()
            let path = UIBezierPath()
            path.move(to: CGPoint(x: 12.0, y: y))
            path.addLine(to: CGPoint(x: width - 12.0, y: y))
            line.path = path.cgPath
            line.strokeColor = UIColor.white.withAlphaComponent(0.85).cgColor
            line.lineWidth = 1.5
            line.lineDashPattern = [5, 4]
            line.shadowColor = UIColor.black.cgColor
            line.shadowOpacity = 0.25
            line.shadowRadius = 1.0
            line.shadowOffset = .zero
            self.pagesView.layer.addSublayer(line)

            let label = UILabel()
            label.text = "Image \(index + 1) of \(pages.count)"
            label.font = UIFont.systemFont(ofSize: 12.0, weight: .semibold)
            label.textColor = .white
            label.textAlignment = .center
            let size = label.sizeThatFits(CGSize(width: 200.0, height: 20.0))
            let pill = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
            pill.frame = CGRect(x: floor((width - size.width - 20.0) / 2.0), y: y - 11.0, width: size.width + 20.0, height: 22.0)
            pill.layer.cornerRadius = 11.0
            pill.clipsToBounds = true
            label.frame = pill.bounds
            pill.contentView.addSubview(label)
            self.pagesView.addSubview(pill)
        }
    }

    /// A phone screen's worth of wallpaper (never less than the page), so the pattern and gradient
    /// keep the scale they have in the chat instead of being stretched over a tall image.
    private func wallpaperSize(width: CGFloat, pageHeight: CGFloat) -> CGSize {
        return CGSize(width: width, height: max(pageHeight, ceil(width * 2.17)))
    }

    /// Each image gets its own wallpaper, starting at its top edge; a later page's sits above.
    private func layoutWallpapers(width: CGFloat) {
        let needed = max(0, self.pages.count - 1)
        while self.pageWallpapers.count < needed {
            let node = createWallpaperBackgroundNode(context: self.context, forChatDisplay: false)
            node.update(wallpaper: self.current.wallpaper, animated: false)
            node.updateBubbleTheme(bubbleTheme: self.current.theme, bubbleCorners: self.presentationData.chatBubbleCorners)
            node.isUserInteractionEnabled = false
            self.view.insertSubview(node.view, aboveSubview: (self.pageWallpapers.last ?? self.wallpaperNode).view)
            self.pageWallpapers.append(node)
        }
        while self.pageWallpapers.count > needed {
            self.pageWallpapers.removeLast().removeFromSupernode()
        }
        let all = [self.wallpaperNode] + self.pageWallpapers
        for (index, page) in self.pages.enumerated() where index < all.count {
            let size = self.wallpaperSize(width: width, pageHeight: page.upperBound - page.lowerBound + 24.0)
            let sizeChanged = all[index].frame.size != size
            all[index].frame = CGRect(origin: CGPoint(x: 0.0, y: page.lowerBound - 12.0), size: size)
            // Same size, same pattern: no redraw, so an export can capture it straight away.
            if sizeChanged {
                all[index].updateLayout(size: size, displayMode: .aspectFill, transition: .immediate)
            }
        }
        if self.pages.isEmpty {
            let size = self.wallpaperSize(width: width, pageHeight: self.contentHeight)
            self.wallpaperNode.frame = CGRect(origin: .zero, size: size)
            self.wallpaperNode.updateLayout(size: size, displayMode: .aspectFill, transition: .immediate)
        }
    }

    /// Blur and Telegram's media dust over stickers and round videos the user hid.
    private func updateCovers() {
        self.coversView.subviews.forEach { $0.removeFromSuperview() }
        self.coversView.frame = self.view.bounds
        for (id, node) in self.itemNodes {
            guard self.editor.isMediaSpoiled(id), let original = self.originals[id] else {
                continue
            }
            let media = original._asMessage().media
            guard !RedactChatPreview.hasNativeSpoilerMedia(media), RedactChatPreview.hasVisualMedia(media), let frame = self.mediaFrame(in: node) else {
                continue
            }
            let cover = UIVisualEffectView(effect: UIBlurEffect(style: self.current.theme.overallDarkAppearance ? .dark : .light))
            cover.frame = frame
            cover.layer.cornerRadius = min(16.0, min(frame.width, frame.height) / 2.0)
            cover.layer.cornerCurve = .continuous
            cover.clipsToBounds = true
            let dust = MediaDustNode(enableAnimations: true)
            dust.frame = cover.bounds
            dust.update(size: cover.bounds.size, color: .white, transition: .immediate)
            cover.contentView.addSubnode(dust)
            self.coversView.addSubview(cover)
        }
    }

    /// Where a message's picture is drawn, in the preview's coordinates: its largest image or animation.
    private func mediaFrame(in node: ASDisplayNode) -> CGRect? {
        var best: CGRect?
        func visit(_ current: ASDisplayNode) {
            if current.isHidden {
                return
            }
            let name = String(describing: type(of: current))
            if name.contains("TransformImageNode") || name.contains("AnimationNode") || name.contains("StickerNode") || name.contains("VideoNode") {
                let rect = current.view.convert(current.bounds, to: self.view)
                if rect.width >= 24.0 && rect.height >= 24.0 && rect.width * rect.height > (best.map { $0.width * $0.height } ?? 0.0) {
                    best = rect
                }
            }
            for subnode in current.subnodes ?? [] {
                visit(subnode)
            }
        }
        visit(node)
        return best
    }

    /// Controls beside bubbles (share, go to message) are not content; nor is the time when it is turned off.
    private static func hideChrome(in node: ASDisplayNode, hideTime: Bool) {
        if node is ChatMessageShareButton {
            node.isHidden = true
            return
        }
        if hideTime && node is ChatMessageDateAndStatusNode {
            node.isHidden = true
            return
        }
        for subnode in node.subnodes ?? [] {
            self.hideChrome(in: subnode, hideTime: hideTime)
        }
    }

    // MARK: Hit testing

    func hit(at point: CGPoint) -> RedactHit? {
        // A person's photo beside their messages.
        for entry in self.avatarNodes where entry.node.frame.insetBy(dx: -4.0, dy: -4.0).contains(point) {
            let local = entry.node.view.convert(point, from: self.view)
            if local.x <= chatMessageAvatarHeaderInset + chatMessageAvatarHeaderSize + 6.0 {
                let people = self.editor.personIds(onMessage: entry.messageId)
                if let personId = entry.personId.flatMap({ people.contains($0) ? $0 : nil }) ?? people.last {
                    return RedactHit(messageId: entry.messageId, characterIndex: nil, isOnMedia: false, personId: personId)
                }
            }
        }
        // Newest messages are drawn lowest; search them all and take the bubble actually under the finger.
        for (id, node) in self.itemNodes {
            let local = node.view.convert(point, from: self.view)
            guard node.bounds.contains(local) else {
                continue
            }
            guard let original = self.originals[id] else {
                return RedactHit(messageId: id, characterIndex: nil, isOnMedia: false)
            }
            let text = original.text
            // The text node under the point that draws this message's own text (not a reply's quote).
            var best: (node: TextNodeProtocol, offset: Int)?
            var media = false
            var namedPerson: String?
            let people = self.editor.personIds(onMessage: id)
            func search(_ current: ASDisplayNode) {
                if best != nil {
                    return
                }
                if current.isHidden {
                    return
                }
                if current is ChatMessageInteractiveMediaNode {
                    let mediaPoint = current.view.convert(point, from: self.view)
                    if current.bounds.contains(mediaPoint) {
                        media = true
                    }
                }
                if namedPerson == nil, let textNode = current as? TextNodeProtocol, let string = textNode.currentText?.string, string != text, textNode.bounds.insetBy(dx: -6.0, dy: -4.0).contains(textNode.view.convert(point, from: self.view)) {
                    // A name line: the author above the bubble or "Forwarded from" someone.
                    var bestLength = 0
                    for personId in people {
                        if let name = self.editor.displayedName(forPerson: personId), !name.isEmpty, string.contains(name), name.count > bestLength {
                            namedPerson = personId
                            bestLength = name.count
                        }
                    }
                }
                if let textNode = current as? TextNodeProtocol, !text.isEmpty, let string = textNode.currentText?.string {
                    let textPoint = textNode.view.convert(point, from: self.view)
                    if textNode.bounds.insetBy(dx: -6.0, dy: -4.0).contains(textPoint) {
                        let range = (string as NSString).range(of: text)
                        if range.location != NSNotFound {
                            best = (textNode, range.location)
                            return
                        }
                    }
                }
                for subnode in current.subnodes ?? [] {
                    search(subnode)
                }
            }
            search(node)
            if let namedPerson {
                return RedactHit(messageId: id, characterIndex: nil, isOnMedia: false, personId: namedPerson)
            }
            if let (textNode, offset) = best {
                let textPoint = textNode.view.convert(point, from: self.view)
                if let (index, _) = textNode.attributesAtPoint(textPoint, orNearest: true) {
                    let local = index - offset
                    if local >= 0 && local < (text as NSString).length {
                        return RedactHit(messageId: id, characterIndex: local, isOnMedia: false)
                    }
                }
            }
            let visual = RedactChatPreview.hasVisualMedia(original._asMessage().media)
            if !media, visual, let frame = self.mediaFrame(in: node), frame.insetBy(dx: -8.0, dy: -8.0).contains(point) {
                media = true
            }
            return RedactHit(messageId: id, characterIndex: nil, isOnMedia: media && visual)
        }
        return nil
    }

    // MARK: Export

    func renderPages(completion: @escaping ([UIImage]) -> Void) {
        let originalFrame = self.view.frame
        // The preview on screen is already the image when nothing is left out: no rebuild, and
        // Telegram has long finished drawing it. Only a rebuild needs time to settle.
        let needsRebuild = self.order.contains(where: { self.editor.isHidden($0) })
        self.excludeHidden = true
        if needsRebuild {
            self.reload(animated: false)
        }
        let width = originalFrame.width
        let fullHeight = self.contentHeight
        self.view.frame = CGRect(origin: originalFrame.origin, size: CGSize(width: width, height: fullHeight))
        self.layoutNodes(width: width, height: fullHeight)
        self.updatePages(width: width, height: fullHeight)
        let settle: Double = needsRebuild ? 0.6 : 0.05
        DispatchQueue.main.asyncAfter(deadline: .now() + settle) { [weak self] in
            guard let self else {
                completion([])
                return
            }
            let pages = self.pages.isEmpty ? [0.0 ... fullHeight] : self.pages
            let padding: CGFloat = pages.count > 1 ? 10.0 : 0.0
            self.pagesView.isHidden = true
            // iOS snapshots only what lies within the screen; anything below it comes out grey.
            // Each page is drawn while parked on screen, behind everything, then put back.
            let host = self.view.superview
            let hostIndex = host?.subviews.firstIndex(of: self.view) ?? 0
            let savedFrame = self.view.frame
            let window = self.view.window
            if let window {
                window.insertSubview(self.view, at: 0)
            }
            var images: [UIImage] = []
            for (index, page) in pages.enumerated() {
                // Only this page's messages, with a little room above and below.
                let top = page.lowerBound - (index == 0 ? 0.0 : padding)
                let bottom = page.upperBound + (index == pages.count - 1 ? 0.0 : padding)
                for (_, node) in self.itemNodes {
                    let spanTop = fullHeight - node.frame.maxY
                    node.isHidden = spanTop < page.lowerBound - 0.5 || spanTop >= page.upperBound - 0.5
                }
                for entry in self.avatarNodes {
                    entry.node.isHidden = entry.node.frame.midY < page.lowerBound || entry.node.frame.midY > page.upperBound
                }
                self.headerNode?.isHidden = index != 0
                for cover in self.coversView.subviews {
                    cover.isHidden = cover.frame.midY < page.lowerBound || cover.frame.midY > page.upperBound
                }
                let pageSize = CGSize(width: width, height: bottom - top)
                // The view becomes exactly this page: page-sized, its bounds scrolled to the page, on screen.
                self.view.frame = CGRect(x: 0.0, y: 0.0, width: width, height: pageSize.height)
                self.view.bounds = CGRect(x: 0.0, y: top, width: width, height: pageSize.height)
                // This page's own wallpaper, at chat scale, covering its padding too.
                let wallpapers = [self.wallpaperNode] + self.pageWallpapers
                if index < wallpapers.count {
                    // Only moved, never resized: a resize makes Telegram redraw the pattern in the
                    // background, and the capture would get a stretched, blurry copy.
                    let node = wallpapers[index]
                    self.view.insertSubview(node.view, belowSubview: self.messagesNode.view)
                    node.frame = CGRect(origin: CGPoint(x: 0.0, y: top), size: node.frame.size)
                }
                let format = UIGraphicsImageRendererFormat()
                // Keep the long side within what Telegram sends at full quality.
                format.scale = min(3.0, 2560.0 / max(pageSize.width, pageSize.height))
                format.opaque = true
                let image = UIGraphicsImageRenderer(size: pageSize, format: format).image { _ in
                    self.view.drawHierarchy(in: CGRect(origin: CGPoint(), size: pageSize), afterScreenUpdates: true)
                }
                images.append(image)
            }
            if let host {
                host.insertSubview(self.view, at: min(hostIndex, host.subviews.count))
            }
            self.view.bounds = CGRect(origin: CGPoint(), size: savedFrame.size)
            self.view.frame = savedFrame
            for (_, node) in self.itemNodes {
                node.isHidden = false
            }
            self.avatarNodes.forEach { $0.node.isHidden = false }
            self.headerNode?.isHidden = false
            self.coversView.subviews.forEach { $0.isHidden = false }
            self.pagesView.isHidden = false
            self.excludeHidden = false
            if needsRebuild {
                self.reload(animated: false)
            }
            completion(images)
        }
    }
}
