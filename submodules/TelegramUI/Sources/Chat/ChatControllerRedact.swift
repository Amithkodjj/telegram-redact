import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import AccountContext
import TelegramPresentationData
import TelegramUIPreferences
import LocalizedPeerData
import Redact
import ShareController
import WallpaperResources
import UndoUI
import ImageCompression
import ShareScreen

/// Lets the share callback reach the screen it belongs to without a retain cycle.
private final class RedactScreenBox {
    weak var screen: RedactScreen?
}

extension ChatControllerImpl {
    /// Opens Redact for the messages selected in the chat. The image is made on
    /// the device from message data; nothing is sent until the user shares it.
    func openRedactForSelectedMessages() {
        guard let selectedIds = self.presentationInterfaceState.interfaceState.selectionState?.selectedIds, !selectedIds.isEmpty else {
            return
        }
        self.commitPurposefulAction()
        let _ = (self.context.engine.data.get(EngineDataMap(
            selectedIds.map(TelegramEngine.EngineData.Item.Messages.Message.init)
        ))
        |> map { messages -> [EngineMessage] in
            return messages.values.compactMap { $0 }
        }
        |> deliverOnMainQueue).startStandalone(next: { [weak self] messages in
            guard let self, !messages.isEmpty else {
                return
            }
            // Telegram selects at most 100 messages; the image keeps the same limit.
            let sorted = Array(messages.sorted(by: { $0.index < $1.index }).prefix(100))
            // Telegram's chat themes (the ones in Chat Themes), from cache when possible.
            let _ = (self.context.engine.themes.getChatThemes(accountManager: self.context.sharedContext.accountManager)
            |> take(1)
            |> timeout(1.5, queue: Queue.mainQueue(), alternate: .single([]))
            |> deliverOnMainQueue).startStandalone(next: { [weak self] chatThemes in
                self?.presentRedact(sorted: sorted, chatThemes: chatThemes)
            })
        })
    }

    private func presentRedact(sorted: [EngineMessage], chatThemes: [TelegramTheme]) {
        do {
            let conversation = self.redactConversation(sorted)
            let editor = RedactEditor(conversation: conversation)
            let night = self.presentationData.theme.overallDarkAppearance
            let themes = self.redactThemes(chatThemes: chatThemes, night: night)
            let preview = RedactChatPreview(context: self.context, presentationData: self.presentationData, editor: editor, messages: zip(conversation.messages, sorted).map { ($0.0.id, $0.1) }, themes: themes)
            let box = RedactScreenBox()
            let screen = RedactScreen(editor: editor, preview: preview, chrome: self.redactChrome(self.presentationData.theme), themes: themes.map { self.redactThemeOption($0) }, share: { [weak self] count in
                guard let self, let screen = box.screen else {
                    return
                }
                self.shareRedacted(count: count, screen: screen)
            })
            box.screen = screen
            screen.isNightMode = night
            screen.nightModeChanged = { [weak self, weak screen, weak preview] night in
                guard let self, let screen, let preview else {
                    return
                }
                let themes = self.redactThemes(chatThemes: chatThemes, night: night)
                preview.updateThemes(themes)
                screen.setThemes(themes.map { self.redactThemeOption($0) })
                self.loadRedactThemeIcons(themes, screen: screen, night: night)
            }
            self.chatDisplayNode.dismissInput()
            self.present(screen, in: .window(.root))
            self.loadRedactThemeIcons(themes, screen: screen, night: night)
        }
    }

    /// The screen wears the user's own Telegram theme: list colours, accent buttons.
    private func redactChrome(_ theme: PresentationTheme) -> RedactChrome {
        let list = theme.list
        return RedactChrome(
            isDark: theme.overallDarkAppearance,
            background: list.blocksBackgroundColor,
            surface: list.itemBlocksBackgroundColor,
            text: list.itemPrimaryTextColor,
            secondary: list.itemSecondaryTextColor,
            accent: list.itemAccentColor,
            onAccent: list.itemCheckColors.foregroundColor,
            separator: list.itemBlocksSeparatorColor,
            dim: UIColor(white: 0.0, alpha: 0.4),
            switchOn: list.itemSwitchColors.positiveColor,
            sectionHeader: list.freeTextColor,
            placeholder: list.itemPlaceholderTextColor
        )
    }

    /// The looks offered for the image: this chat as it is (its theme and its wallpaper),
    /// then Telegram's official themes, the same ones Settings offers.
    /// The looks offered for the image: this chat as it is, Telegram's built-in themes, then the
    /// chat themes from Chat Themes (🏠 💎 🌷 🎄 …), each in its day or night version.
    private func redactThemes(chatThemes: [TelegramTheme], night: Bool) -> [RedactChatTheme] {
        let strings = self.presentationData.strings
        var themes: [RedactChatTheme] = [RedactChatTheme(name: "This Chat", emoji: nil, reference: .builtin(self.presentationData.theme.referenceTheme), theme: self.presentationData.theme, wallpaper: self.presentationInterfaceState.chatWallpaper)]
        let builtins: [PresentationBuiltinThemeReference] = night ? [.night, .nightAccent] : [.dayClassic, .day]
        for reference in builtins {
            let theme = makeDefaultPresentationTheme(reference: reference, serviceBackgroundColor: nil)
            themes.append(RedactChatTheme(name: themeDisplayName(strings: strings, reference: .builtin(reference)), emoji: nil, reference: .builtin(reference), theme: theme, wallpaper: theme.chat.defaultWallpaper))
        }
        for chatTheme in chatThemes {
            guard let emoji = chatTheme.emoticon, let theme = makePresentationTheme(cloudTheme: chatTheme, dark: night) else {
                continue
            }
            themes.append(RedactChatTheme(name: emoji, emoji: emoji, reference: .cloud(PresentationCloudTheme(theme: chatTheme, resolvedWallpaper: nil, creatorAccountId: nil)), theme: theme, wallpaper: theme.chat.defaultWallpaper))
        }
        return themes
    }

    /// Draws each theme's icon exactly as Settings does, then hands it to the screen.
    private func loadRedactThemeIcons(_ themes: [RedactChatTheme], screen: RedactScreen, night: Bool) {
        let size = CGSize(width: 82.0, height: 108.0)
        let arguments = TransformImageArguments(corners: ImageCorners(radius: 15.0), imageSize: size, boundingSize: size, intrinsicInsets: UIEdgeInsets(), emptyColor: .clear)
        for (index, theme) in themes.enumerated() {
            let wallpaper: TelegramWallpaper? = index == 0 ? theme.wallpaper : nil
            // The same tall cards as Chat Themes.
            let _ = (themeIconImage(account: self.context.account, accountManager: self.context.sharedContext.accountManager, theme: theme.reference, color: nil, wallpaper: wallpaper, nightMode: theme.emoji != nil ? night : nil, emoticon: true)
            |> take(1)
            |> deliverOnMainQueue).startStandalone(next: { [weak screen] draw in
                if let image = draw(arguments)?.generateImage() {
                    screen?.updateThemeThumbnail(index: index, image: image)
                }
            })
        }
    }

    private func redactThemeOption(_ chatTheme: RedactChatTheme) -> RedactThemeOption {
        var image: UIImage?
        var colors: [UIColor] = []
        switch chatTheme.wallpaper {
        case let .color(color):
            colors = [UIColor(rgb: color)]
        case let .gradient(gradient):
            colors = gradient.colors.map { UIColor(rgb: $0) }
        case let .file(file):
            colors = file.settings.colors.map { UIColor(rgb: $0) }
        default:
            break
        }
        if chatTheme.name == "This Chat" {
            // The thumbnail of this chat is its real wallpaper.
            let backgroundView = self.chatDisplayNode.backgroundNode.view
            if backgroundView.bounds.width > 0.0 {
                image = UIGraphicsImageRenderer(bounds: backgroundView.bounds).image { _ in
                    backgroundView.drawHierarchy(in: backgroundView.bounds, afterScreenUpdates: false)
                }
            }
        }
        if colors.isEmpty {
            colors = [UIColor(rgb: 0xd5e3c4), UIColor(rgb: 0xb3cf9c)]
        }
        let message = chatTheme.theme.chat.message
        return RedactThemeOption(name: chatTheme.name, thumbnail: RedactThemeOption.thumbnail(background: image, backgroundColors: colors, incoming: message.incoming.bubble.withWallpaper.fill.first ?? .white, outgoing: message.outgoing.bubble.withWallpaper.fill.last ?? .white, size: CGSize(width: 82.0, height: 108.0)), emoji: chatTheme.emoji)
    }

    private func redactConversation(_ messages: [EngineMessage]) -> RedactConversation {
        let strings = self.presentationData.strings
        let order = self.presentationData.nameDisplayOrder
        let accountPeerId = self.context.account.peerId
        var people: [RedactPerson] = []
        func person(_ id: String, _ name: String, isSelf: Bool) {
            if !people.contains(where: { $0.id == id }) {
                people.append(RedactPerson(id: id, name: name, isSelf: isSelf))
            }
        }

        func peerName(_ peer: EnginePeer) -> String {
            return peer.displayTitle(strings: strings, displayOrder: order)
        }
        /// Registers a peer as a person in the conversation and returns its id.
        func register(_ peer: EnginePeer) -> String {
            if peer.id == accountPeerId {
                person("self", "You", isSelf: true)
                return "self"
            }
            let id = "p\(peer.id.toInt64())"
            person(id, peerName(peer), isSelf: false)
            return id
        }

        var result: [RedactMessage] = []
        for message in messages {
            // Everyone named in the message's peers is a person whose name may appear in its text.
            for (_, peer) in message.enginePeers where peer.id != accountPeerId {
                if case .user = peer {
                    _ = register(peer)
                }
            }

            let authorId: String
            if !message.flags.contains(.Incoming) || message.author?.id == accountPeerId {
                authorId = "self"
                person(authorId, "You", isSelf: true)
            } else if let author = message.author {
                authorId = register(author)
            } else {
                authorId = "unknown"
                person(authorId, "Unknown", isSelf: false)
            }

            var forwardedFromId: String?
            var otherPersonIds: [String] = []
            if let forwardInfo = message.forwardInfo {
                if let source = forwardInfo.source {
                    otherPersonIds.append(register(EnginePeer(source)))
                }
                if let author = forwardInfo.author {
                    forwardedFromId = register(EnginePeer(author))
                } else if let signature = forwardInfo.authorSignature {
                    forwardedFromId = "s:\(signature)"
                    person(forwardedFromId!, signature, isSelf: false)
                }
            }

            var entities: [RedactEntity] = []
            var reply: RedactMessage.Reply?
            var buttons: [[String]] = []
            var isEdited = false
            var paidStars: Int64?
            var richText: RichTextMessageAttribute?
            for attribute in message.attributes {
                if let attribute = attribute as? TextEntitiesMessageAttribute {
                    for entity in attribute.entities {
                        let range = NSRange(location: entity.range.lowerBound, length: entity.range.count)
                        switch entity.type {
                        case .Mention:
                            entities.append(RedactEntity(kind: .mention, range: range))
                        case .Url, .TextUrl:
                            entities.append(RedactEntity(kind: .link, range: range))
                        case .Email:
                            entities.append(RedactEntity(kind: .email, range: range))
                        case .PhoneNumber:
                            entities.append(RedactEntity(kind: .phone, range: range))
                        case .BankCard:
                            entities.append(RedactEntity(kind: .card, range: range))
                        case let .TextMention(peerId):
                            var id = "p\(peerId.toInt64())"
                            if let peer = message.enginePeers[peerId] {
                                id = register(peer)
                            }
                            entities.append(RedactEntity(kind: .name, range: range, personId: id))
                        default:
                            break
                        }
                    }
                } else if let attribute = attribute as? ReplyMessageAttribute {
                    if let replied = message.associatedMessages[attribute.messageId] {
                        let replyAuthor: String
                        if !replied.flags.contains(.Incoming) || replied.author?.id == accountPeerId {
                            replyAuthor = "self"
                            person("self", "You", isSelf: true)
                        } else if let author = replied.author {
                            replyAuthor = register(EnginePeer(author))
                        } else {
                            replyAuthor = "unknown"
                        }
                        let quoted = attribute.quote?.text ?? replied.text
                        reply = RedactMessage.Reply(authorId: replyAuthor, text: quoted.isEmpty ? (self.redactMediaLabel(EngineMessage(replied)) ?? "Message") : quoted)
                    }
                } else if let attribute = attribute as? ReplyMarkupMessageAttribute, attribute.flags.contains(.inline) {
                    buttons = attribute.rows.map { $0.buttons.map { $0.title } }
                } else if let source = attribute as? SourceAuthorInfoMessageAttribute {
                    // Saved messages remember who they came from; that person is in the image too.
                    if let originalAuthor = source.originalAuthor, let peer = message.enginePeers[originalAuthor] {
                        otherPersonIds.append(register(peer))
                    } else if let name = source.originalAuthorName {
                        otherPersonIds.append("s:\(name)")
                        person("s:\(name)", name, isSelf: false)
                    }
                } else if attribute is EditedMessageAttribute {
                    isEdited = true
                } else if let attribute = attribute as? PaidStarsMessageAttribute {
                    paidStars = attribute.stars.value
                } else if let attribute = attribute as? RichTextMessageAttribute {
                    richText = attribute
                }
            }

            let id = "\(message.id.namespace):\(message.id.id)"
            let date = message.timestamp

            // Service messages keep Telegram's own wording, with names then changed like any text.
            if message.media.contains(where: { $0 is TelegramMediaAction }) {
                // Telegram draws these itself, with the stand-in names from the peers.
                result.append(RedactMessage(id: id, authorId: authorId, date: date, text: "", entities: [], mediaLabel: nil, isService: true))
                continue
            }

            // A rich-text message keeps its text in the page; plain text is the fallback.
            var text = message.text
            if text.isEmpty, let richText {
                text = richText.instantPage.plainText
                entities = []
            }

            result.append(RedactMessage(
                id: id,
                authorId: authorId,
                date: date,
                text: text,
                entities: entities,
                mediaLabel: nil,
                reply: reply,
                forwardedFromId: forwardedFromId,
                buttons: buttons,
                isEdited: isEdited,
                paidStars: paidStars,
                otherPersonIds: otherPersonIds
            ))
        }

        var title: String?
        if let peer = self.presentationInterfaceState.renderedPeer?.peer, !(peer is TelegramUser) {
            title = EnginePeer(peer).displayTitle(strings: strings, displayOrder: order)
        }
        return RedactConversation(title: title, people: people, messages: result)
    }

    /// Media never enters the image; a short label stands in for it.
    private func redactMediaLabel(_ message: EngineMessage) -> String? {
        for media in message.media {
            if media is TelegramMediaImage {
                return "Photo"
            } else if let file = media as? TelegramMediaFile {
                if file.isVoice {
                    for attribute in file.attributes {
                        if case let .Audio(_, duration, _, _, _) = attribute, duration > 0 {
                            return "Voice message · \(duration / 60):\(String(format: "%02d", duration % 60))"
                        }
                    }
                    return "Voice message"
                } else if file.isInstantVideo {
                    return "Video message"
                } else if file.isSticker {
                    for attribute in file.attributes {
                        if case let .Sticker(displayText, _, _) = attribute, !displayText.isEmpty {
                            return "\(displayText) Sticker"
                        }
                    }
                    return "Sticker"
                } else if file.isAnimated {
                    return "GIF"
                } else if file.isVideo {
                    return "Video"
                } else if file.isMusic {
                    return "Audio"
                } else {
                    return "File"
                }
            } else if let paid = media as? TelegramMediaPaidContent {
                return paid.extendedMedia.count > 1 ? "Paid album · ⭐ \(paid.amount)" : "Paid media · ⭐ \(paid.amount)"
            } else if media is TelegramMediaPoll {
                return "Poll"
            } else if media is TelegramMediaMap {
                return "Location"
            } else if media is TelegramMediaContact {
                return "Contact"
            } else if let dice = media as? TelegramMediaDice {
                return dice.emoji
            } else if media is TelegramMediaGame {
                return "Game"
            } else if media is TelegramMediaInvoice {
                return "Invoice"
            } else if media is TelegramMediaStory {
                return "Story"
            } else if media is TelegramMediaGiveaway || media is TelegramMediaGiveawayResults {
                return "Giveaway"
            } else if media is TelegramMediaTodo {
                return "Checklist"
            }
        }
        return nil
    }

    /// Hands the finished image to Telegram's own share sheet: send to any chat, save, or share outside.
    /// Opens Telegram's share sheet at once. The images are drawn only after a chat (or Save) is
    /// picked: then both sheets close straight away and the rest happens out of sight.
    private func shareRedacted(count: Int, screen: RedactScreen) {
        final class SheetBox {
            weak var sheet: ViewController?
        }
        let sheetBox = SheetBox()
        let noun = count == 1 ? "Image" : "\(count) Images"
        let subject: ShareControllerSubject = .fromExternal(count, { [weak self, weak screen] peerIds, threadIds, _, text, _, _ in
            Queue.mainQueue().async {
                sheetBox.sheet?.dismiss()
                guard let self, let screen else {
                    return
                }
                self.sendRedacted(screen: screen, peerIds: peerIds, threadIds: threadIds, caption: text)
            }
            return .single(.done)
        })
        let save = ShareControllerAction(title: "Save \(noun)", action: { [weak self, weak screen] in
            sheetBox.sheet?.dismiss()
            guard let self, let screen else {
                return
            }
            screen.hideForSending()
            self.endRedactSelection()
            screen.renderPages { [weak self, weak screen] images in
                for image in images {
                    UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                }
                screen?.finishImmediately()
                self?.presentRedactToast(content: .mediaSaved(text: images.count == 1 ? "Image saved to Photos" : "\(images.count) images saved to Photos"))
            }
        })
        let shareController = self.context.sharedContext.makeShareScreen(context: self.context, params: ShareControllerParams(
            subject: subject,
            preferredAction: .custom(action: save),
            externalShare: false,
            updatedPresentationData: self.updatedPresentationData
        ))
        sheetBox.sheet = shareController
        self.present(shareController, in: .window(.root))
    }

    /// Like after a forward: the chat leaves selection mode once the images are on their way.
    private func endRedactSelection() {
        self.updateChatPresentationInterfaceState(animated: true, interactive: true, { $0.updatedInterfaceState({ $0.withoutSelectionState() }) })
    }

    /// Back to the chat at once; the album is drawn, encoded and sent behind the scenes.
    private func sendRedacted(screen: RedactScreen, peerIds: [EnginePeer.Id], threadIds: [EnginePeer.Id: Int64], caption: String) {
        screen.hideForSending()
        self.endRedactSelection()
        let account = self.context.account
        screen.renderPages { [weak self, weak screen] images in
            screen?.finishImmediately()
            guard !images.isEmpty else {
                return
            }
            // Every page is encoded at the same time, off the main thread.
            DispatchQueue.global(qos: .userInitiated).async {
                var encoded = [Data?](repeating: nil, count: images.count)
                let lock = NSLock()
                DispatchQueue.concurrentPerform(iterations: images.count) { index in
                    let image = images[index]
                    // Progressive, as Telegram encodes its own photos: Telegram loads a photo's first scans
                    // before the rest, and a plain (baseline) JPEG shows a grey band until it has all of it.
                    let tempPath = NSTemporaryDirectory() + "redact-\(Int64.random(in: 0 ... Int64.max)).jpg"
                    let data = compressImageToJPEG(image, quality: 0.9, tempFilePath: tempPath) ?? image.jpegData(compressionQuality: 0.9)
                    try? FileManager.default.removeItem(atPath: tempPath)
                    lock.lock()
                    encoded[index] = data
                    lock.unlock()
                }
                var medias: [TelegramMediaImage] = []
                for (index, data) in encoded.enumerated() {
                    guard let data else {
                        continue
                    }
                    let image = images[index]
                    medias.append(redactLocalImage(account: account, jpegData: data, pixelWidth: Int32(image.size.width * image.scale), pixelHeight: Int32(image.size.height * image.scale)))
                }
                Queue.mainQueue().async {
                    guard !medias.isEmpty else {
                        return
                    }
                    for peerId in peerIds {
                        // Pages go out in order, in albums of at most 10 (Telegram's album limit);
                        // the caption goes on the very first image.
                        var messages: [EnqueueMessage] = []
                        var groupingKey: Int64?
                        for (index, media) in medias.enumerated() {
                            if index % 10 == 0 {
                                let remaining = medias.count - index
                                groupingKey = remaining > 1 ? Int64.random(in: Int64.min ... Int64.max) : nil
                            }
                            messages.append(.message(text: index == 0 ? caption : "", attributes: [], inlineStickers: [:], mediaReference: .standalone(media: media), threadId: threadIds[peerId], replyToMessageId: nil, replyToStoryId: nil, localGroupingKey: groupingKey, correlationId: nil, bubbleUpEmojiOrStickersets: []))
                        }
                        let _ = enqueueMessages(account: account, peerId: peerId, messages: messages).startStandalone()
                    }
                    self?.presentRedactSentToast(peerIds: peerIds, count: medias.count)
                }
            }
        }
    }

    /// The same note Telegram shows after forwarding: where the image went.
    private func presentRedactSentToast(peerIds: [EnginePeer.Id], count: Int) {
        guard !peerIds.isEmpty else {
            return
        }
        let savedMessages = peerIds.count == 1 && peerIds[0] == self.context.account.peerId
        let noun = count == 1 ? "Image" : "\(count) images"
        if savedMessages {
            self.presentRedactToast(content: .forward(savedMessages: true, text: "\(noun) saved to **Saved Messages**."))
            return
        }
        let _ = (self.context.engine.data.get(EngineDataList(peerIds.map(TelegramEngine.EngineData.Item.Peer.Peer.init)))
        |> deliverOnMainQueue).startStandalone(next: { [weak self] peers in
            guard let self else {
                return
            }
            let names = peers.compactMap { $0?.compactDisplayTitle }
            let text: String
            if names.count == 1 {
                text = "\(noun) sent to **\(names[0])**."
            } else {
                text = "\(noun) sent to \(names.count) chats."
            }
            self.presentRedactToast(content: .forward(savedMessages: false, text: text))
        })
    }

    private func presentRedactToast(content: UndoOverlayContent) {
        let savedMessages: Bool
        if case let .forward(value, _) = content {
            savedMessages = value
        } else {
            savedMessages = false
        }
        self.present(UndoOverlayController(presentationData: self.presentationData, content: content, elevatedLayout: false, position: savedMessages ? .top : .bottom, animateInAsReplacement: false, action: { _ in
            return false
        }), in: .current)
    }
}
