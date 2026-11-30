import Foundation
import UIKit

/// The live preview inside Redact. The chat controller supplies one that draws with
/// Telegram's own message renderer, so the image looks exactly like the chat.
public protocol RedactPreview: AnyObject {
    var view: UIView { get }
    /// Height of the drawn conversation at the view's current width.
    var contentHeight: CGFloat { get }
    var contentHeightChanged: (() -> Void)? { get set }
    /// Redraws the messages after the editor changed.
    func reload(animated: Bool)
    /// What is under a point in the view: a message, the character of its text, or its media.
    func hit(at point: CGPoint) -> RedactHit?
    /// Shows a message as held (sinking slightly) while a hold is in progress.
    func setPressed(messageId: String?)
    func setTheme(index: Int)
    /// How many images the selection is split into so every message stays readable.
    var pageCount: Int { get }
    /// One image per page, top to bottom.
    func renderPages(completion: @escaping ([UIImage]) -> Void)
}

public struct RedactHit {
    public let messageId: String
    public let characterIndex: Int?
    /// The point is on a photo or video that can take Telegram's media spoiler.
    public let isOnMedia: Bool
    /// Set when the tap was on a person's photo or name.
    public let personId: String?

    public init(messageId: String, characterIndex: Int?, isOnMedia: Bool, personId: String? = nil) {
        self.messageId = messageId
        self.characterIndex = characterIndex
        self.isOnMedia = isOnMedia
        self.personId = personId
    }
}

/// One look offered in the theme strip.
public struct RedactThemeOption {
    public let name: String
    public let thumbnail: UIImage
    /// Set for Telegram's chat themes: drawn on the card, as in Chat Themes.
    public let emoji: String?

    public init(name: String, thumbnail: UIImage, emoji: String? = nil) {
        self.emoji = emoji
        self.name = name
        self.thumbnail = thumbnail
    }

    /// A small picture of a theme: its wallpaper with an incoming and an outgoing bubble.
    public static func thumbnail(background: UIImage?, backgroundColors: [UIColor], incoming: UIColor, outgoing: UIColor, size: CGSize = CGSize(width: 58.0, height: 58.0)) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            let rect = CGRect(origin: .zero, size: size)
            if let background {
                let scale = max(size.width / max(1.0, background.size.width), size.height / max(1.0, background.size.height))
                let drawn = CGSize(width: background.size.width * scale, height: background.size.height * scale)
                background.draw(in: CGRect(x: (size.width - drawn.width) / 2.0, y: (size.height - drawn.height) / 2.0, width: drawn.width, height: drawn.height))
            } else if backgroundColors.count > 1, let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: backgroundColors.map { $0.cgColor } as CFArray, locations: nil) {
                context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            } else {
                context.setFillColor((backgroundColors.first ?? .gray).cgColor)
                context.fill(rect)
            }
            let incomingRect = CGRect(x: 7.0, y: size.height * 0.34, width: size.width * 0.58, height: 14.0)
            let outgoingRect = CGRect(x: size.width - 7.0 - size.width * 0.58, y: size.height * 0.34 + 20.0, width: size.width * 0.58, height: 14.0)
            context.setFillColor(incoming.cgColor)
            context.addPath(UIBezierPath(roundedRect: incomingRect, cornerRadius: 7.0).cgPath)
            context.fillPath()
            context.setFillColor(outgoing.cgColor)
            context.addPath(UIBezierPath(roundedRect: outgoingRect, cornerRadius: 7.0).cgPath)
            context.fillPath()
        }
    }
}

extension UIColor {
    convenience init(rgb: UInt32, alpha: CGFloat = 1.0) {
        self.init(red: CGFloat((rgb >> 16) & 0xff) / 255.0, green: CGFloat((rgb >> 8) & 0xff) / 255.0, blue: CGFloat(rgb & 0xff) / 255.0, alpha: alpha)
    }
}
