import Foundation

/// The conversation chosen in the chat's selection mode, reduced to what the
/// image needs. Built by the chat controller from real messages.
public struct RedactPerson: Equatable {
    public let id: String
    public let name: String
    public let isSelf: Bool

    public init(id: String, name: String, isSelf: Bool) {
        self.id = id
        self.name = name
        self.isSelf = isSelf
    }
}

public enum RedactKind: Equatable {
    case word
    case space
    case name
    case media
    case phone
    case email
    case link
    case mention
    case code
    case number
    case card

    /// Hidden by the "Details" switch.
    var isDetail: Bool {
        switch self {
        case .phone, .email, .link, .mention, .code, .number, .card:
            return true
        default:
            return false
        }
    }
}

/// A Telegram message entity that marks a detail. Ranges are UTF-16, like NSString.
public struct RedactEntity: Equatable {
    public let kind: RedactKind
    public let range: NSRange
    public let personId: String?

    public init(kind: RedactKind, range: NSRange, personId: String? = nil) {
        self.kind = kind
        self.range = range
        self.personId = personId
    }
}

public struct RedactMessage: Equatable {
    /// A quoted message shown at the top of a reply, redacted like everything else.
    public struct Reply: Equatable {
        public let authorId: String
        public let text: String

        public init(authorId: String, text: String) {
            self.authorId = authorId
            self.text = text
        }
    }

    public let id: String
    public let authorId: String
    public let date: Int32
    public let text: String
    public let entities: [RedactEntity]
    /// What stands in for media, e.g. "Photo" or "Voice message · 0:12".
    public let mediaLabel: String?
    /// A service message ("Maria joined the group"): drawn as a centred pill, not a bubble.
    public let isService: Bool
    public let reply: Reply?
    /// The original author of a forwarded message.
    public let forwardedFromId: String?
    /// Inline keyboard rows: button titles only.
    public let buttons: [[String]]
    public let isEdited: Bool
    /// Stars paid to send this message.
    public let paidStars: Int64?
    /// Anyone else named on the message, such as who a saved message first came from.
    public let otherPersonIds: [String]

    public init(id: String, authorId: String, date: Int32, text: String, entities: [RedactEntity], mediaLabel: String?, isService: Bool = false, reply: Reply? = nil, forwardedFromId: String? = nil, buttons: [[String]] = [], isEdited: Bool = false, paidStars: Int64? = nil, otherPersonIds: [String] = []) {
        self.id = id
        self.authorId = authorId
        self.date = date
        self.text = text
        self.entities = entities
        self.mediaLabel = mediaLabel
        self.isService = isService
        self.reply = reply
        self.forwardedFromId = forwardedFromId
        self.buttons = buttons
        self.isEdited = isEdited
        self.paidStars = paidStars
        self.otherPersonIds = otherPersonIds
    }
}

public struct RedactConversation {
    public let title: String?
    public let people: [RedactPerson]
    public let messages: [RedactMessage]

    public init(title: String?, people: [RedactPerson], messages: [RedactMessage]) {
        self.title = title
        self.people = people
        self.messages = messages
    }

    func person(_ id: String) -> RedactPerson? {
        return self.people.first(where: { $0.id == id })
    }
}

struct RedactToken {
    let id: String
    let kind: RedactKind
    let text: String
    let personId: String?
}

/// Splits text into words and recognises details. Telegram's own entities come
/// first; a pattern pass catches what entities miss (codes, long numbers, names).
public final class RedactTokenizer {
    private let nameToPerson: [String: String]
    private let pattern: NSRegularExpression?
    private var cache: [String: [RedactToken]] = [:]

    private static let groups: [(String, RedactKind)] = [
        ("email", .email), ("link", .link), ("phone", .phone), ("card", .card),
        ("mention", .mention), ("code", .code), ("number", .number), ("name", .name)
    ]

    init(conversation: RedactConversation) {
        var nameToPerson: [String: String] = [:]
        for person in conversation.people where !person.isSelf {
            let full = person.name.trimmingCharacters(in: .whitespaces)
            if full.contains(" ") {
                nameToPerson[full.lowercased()] = person.id
            }
            for part in person.name.split(whereSeparator: { $0.isWhitespace }) {
                let part = String(part)
                if part.count >= 2, part.rangeOfCharacter(from: .letters) != nil {
                    nameToPerson[part.lowercased()] = person.id
                }
            }
        }
        self.nameToPerson = nameToPerson

        let names = nameToPerson.keys.sorted(by: { $0.count > $1.count }).map { NSRegularExpression.escapedPattern(for: $0).replacingOccurrences(of: " ", with: "\\s+") }.joined(separator: "|")
        let linkEnd = "(?=[.,!?)]*(?:\\s|$))"
        // At the same position the first alternative wins, so leo.chen@… is an e-mail, not the name "Leo".
        let source = [
            "(?<email>[\\w.+-]+@[\\w-]+(?:\\.[\\w-]+)+)",
            "(?<link>https?://\\S+?\(linkEnd)|www\\.\\S+?\(linkEnd)|\\bt\\.me/\\S+?\(linkEnd))",
            "(?<phone>\\+?\\d[\\d ()-]{7,}\\d)",
            "(?<card>\\b(?:\\d{4}[ -]?){3}\\d{4}\\b)",
            "(?<mention>@[A-Za-z0-9_]{4,})",
            "(?<code>\\b[A-Z]{2,4}-\\d{3,}\\b)",
            "(?<number>\\b\\d{4,}\\b)",
            names.isEmpty ? "(?<name>(?!))" : "(?<name>(?<![\\p{L}\\p{N}_])(?:\(names))(?![\\p{L}\\p{N}_]))"
        ].joined(separator: "|")
        self.pattern = try? NSRegularExpression(pattern: source, options: [.caseInsensitive])
    }

    /// Tokens for text that is not a message of its own, such as a reply's quoted snippet.
    func tokens(forText text: String, id: String) -> [RedactToken] {
        return self.tokens(for: RedactMessage(id: id, authorId: "", date: 0, text: text, entities: [], mediaLabel: nil))
    }

    func tokens(for message: RedactMessage) -> [RedactToken] {
        if let cached = self.cache[message.id] {
            return cached
        }
        var tokens: [RedactToken] = []
        func push(_ kind: RedactKind, _ text: String, _ personId: String? = nil) {
            tokens.append(RedactToken(id: "\(message.id):\(tokens.count)", kind: kind, text: text, personId: personId))
        }
        func pushPlain(_ text: String) {
            var current = ""
            var currentIsSpace: Bool?
            for character in text {
                let isSpace = character.isWhitespace
                if let currentIsSpace, currentIsSpace != isSpace {
                    push(currentIsSpace ? .space : .word, current)
                    current = ""
                }
                current.append(character)
                currentIsSpace = isSpace
            }
            if let currentIsSpace, !current.isEmpty {
                push(currentIsSpace ? .space : .word, current)
            }
        }
        let scan: (String) -> Void = { text in
            let ns = text as NSString
            guard let pattern = self.pattern else {
                pushPlain(text)
                return
            }
            var last = 0
            for match in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                if match.range.location > last {
                    pushPlain(ns.substring(with: NSRange(location: last, length: match.range.location - last)))
                }
                var kind: RedactKind = .word
                for (name, groupKind) in RedactTokenizer.groups where match.range(withName: name).location != NSNotFound {
                    kind = groupKind
                    break
                }
                let value = ns.substring(with: match.range)
                let key = value.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                push(kind, value, kind == .name ? self.nameToPerson[key] : nil)
                last = match.range.location + match.range.length
            }
            if last < ns.length {
                pushPlain(ns.substring(from: last))
            }
        }

        if let mediaLabel = message.mediaLabel {
            push(.media, mediaLabel)
            if !message.text.isEmpty {
                push(.space, " ")
            }
        }

        let text = message.text as NSString
        var cursor = 0
        for entity in message.entities.sorted(by: { $0.range.location < $1.range.location }) {
            guard entity.range.location >= cursor, entity.range.location + entity.range.length <= text.length else {
                continue
            }
            scan(text.substring(with: NSRange(location: cursor, length: entity.range.location - cursor)))
            let value = text.substring(with: entity.range)
            let trimmed = value.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            push(entity.kind, trimmed, entity.kind == .name ? entity.personId : nil)
            if trimmed.count < value.count {
                push(.space, String(value.dropFirst(trimmed.count)))
            }
            cursor = entity.range.location + entity.range.length
        }
        scan(text.substring(from: cursor))

        self.cache[message.id] = tokens
        return tokens
    }
}

/// Stand-in names: "Person 1", "Person 2"… in order of appearance. Plain and
/// unmistakable, so nobody reads them as real names.
enum RedactPseudonyms {
    struct Identity {
        let order: Int
        let pseudonym: String
    }

    /// Included messages come first, so a left-out message never leaves a gap in the numbering.
    static func assign(conversation: RedactConversation, orderedPersonIds: [String]) -> [String: Identity] {
        var result: [String: Identity] = [:]
        for id in orderedPersonIds where result[id] == nil {
            guard let person = conversation.person(id), !person.isSelf else {
                continue
            }
            let order = result.count
            result[id] = Identity(order: order, pseudonym: "Person \(order + 1)")
        }
        return result
    }
}

/// What is hidden in the image. The messages themselves are never touched.
public final class RedactState {
    struct Options: Equatable {
        /// Kept for older saved settings; people are now hidden one by one.
        var names = false
        /// Put Telegram's spoiler over links, numbers, e-mails and usernames.
        var details = false
        var showTimes = true
        var showPhotos = true
    }

    var options = Options()
    private var overrides: [String: Bool] = [:]
    private var kinds: [String: RedactKind] = [:]
    private(set) var hidden = Set<String>()
    /// While true, everything is shown as it really is ("Original").
    var peek = false

    func isCovered(_ token: RedactToken) -> Bool {
        self.kinds[token.id] = token.kind
        if self.peek || token.kind == .space {
            return false
        }
        if let value = self.overrides[token.id] {
            return value
        }
        return self.options.details && token.kind.isDetail
    }

    var namesChanged: Bool {
        return self.options.names && !self.peek
    }


    func setCovered(_ ids: [String], _ covered: Bool) {
        for id in ids where self.kinds[id] != .space {
            self.overrides[id] = covered
        }
    }

    func toggleDetails() {
        self.options.details.toggle()
        // The switch speaks for its whole kind, so earlier taps on those words are dropped.
        for (id, _) in self.overrides where self.kinds[id]?.isDetail == true {
            self.overrides.removeValue(forKey: id)
        }
    }

    /// Everything an edit can change, so it can be undone.
    struct Snapshot: Equatable {
        /// Only what hides something; Show Time and Show Profile Photos are display settings, not edits.
        var details: Bool
        var overrides: [String: Bool]
        var hidden: Set<String>
    }

    var snapshot: Snapshot {
        return Snapshot(details: self.options.details, overrides: self.overrides, hidden: self.hidden)
    }

    func restore(_ snapshot: Snapshot) {
        self.options.details = snapshot.details
        self.overrides = snapshot.overrides
        self.hidden = snapshot.hidden
    }

    func toggleHidden(_ id: String) {
        if self.hidden.contains(id) {
            self.hidden.remove(id)
        } else {
            self.hidden.insert(id)
        }
    }
}


/// What the chat renderer needs to draw one message: its own text, unchanged, plus where
/// Telegram's spoiler goes.
public struct RedactRenderedText {
    public let text: String
    public let spoilers: [NSRange]
    /// Which characters belong to which words, so a tap on the drawn text can find its word.
    let pieces: [(range: NSRange, ids: [String], covered: Bool)]
}

/// The editing session behind the Redact screen. Messages are never altered: the only
/// changes are spoilers over chosen words and media, the names shown for people, and
/// which parts of the chat appear (times, photos, left-out messages).
public final class RedactEditor {
    public let conversation: RedactConversation
    let state = RedactState()
    let tokenizer: RedactTokenizer
    private(set) var spoiledMedia = Set<String>()
    /// People shown as "Person N" instead of their name and photo. Tap a person to toggle.
    private(set) var hiddenPeople = Set<String>()
    private var identityCache: [String: RedactPseudonyms.Identity]?

    public init(conversation: RedactConversation) {
        self.conversation = conversation
        self.tokenizer = RedactTokenizer(conversation: conversation)
        if let data = UserDefaults.standard.dictionary(forKey: "redact.options.v3") {
            self.state.options.details = data["details"] as? Bool ?? false
            self.state.options.showTimes = data["showTimes"] as? Bool ?? true
            self.state.options.showPhotos = data["showPhotos"] as? Bool ?? true
        }
    }

    func saveOptions() {
        let options = self.state.options
        UserDefaults.standard.set(["details": options.details, "showTimes": options.showTimes, "showPhotos": options.showPhotos], forKey: "redact.options.v3")
        self.identityCache = nil
    }

    func changed() {
        self.identityCache = nil
    }

    /// The whole edit at one moment: spoilers, left-out messages, hidden people and options.
    struct Snapshot: Equatable {
        let state: RedactState.Snapshot
        let spoiledMedia: Set<String>
        let hiddenPeople: Set<String>
    }

    var snapshot: Snapshot {
        return Snapshot(state: self.state.snapshot, spoiledMedia: self.spoiledMedia, hiddenPeople: self.hiddenPeople)
    }

    func restore(_ snapshot: Snapshot) {
        self.state.restore(snapshot.state)
        self.spoiledMedia = snapshot.spoiledMedia
        self.hiddenPeople = snapshot.hiddenPeople
        self.saveOptions()
    }

    /// Everyone named in the selection, in the order they first appear (left-out messages last).
    private var appearanceOrder: [String] {
        let all = self.conversation.messages
        var order: [String] = []
        for message in all.filter({ !self.state.hidden.contains($0.id) }) + all.filter({ self.state.hidden.contains($0.id) }) {
            order.append(message.authorId)
            if let forwarded = message.forwardedFromId {
                order.append(forwarded)
            }
            order.append(contentsOf: message.otherPersonIds)
            if let replyAuthor = message.reply?.authorId {
                order.append(replyAuthor)
            }
        }
        var seen = Set<String>()
        return order.filter { seen.insert($0).inserted }
    }

    /// "Person 1", "Person 2"… numbered among the hidden people only, so the image reads naturally.
    private var identities: [String: RedactPseudonyms.Identity] {
        if let identityCache = self.identityCache {
            return identityCache
        }
        let result = RedactPseudonyms.assign(conversation: self.conversation, orderedPersonIds: self.appearanceOrder.filter { self.hiddenPeople.contains($0) })
        self.identityCache = result
        return result
    }

    // MARK: Options

    public var namesChanged: Bool {
        return !self.state.peek && !self.hiddenPeople.isEmpty
    }

    public var showsTimes: Bool {
        return self.state.options.showTimes || self.state.peek
    }

    public var showsPhotos: Bool {
        return self.state.options.showPhotos || self.state.peek
    }

    public var isPeeking: Bool {
        return self.state.peek
    }

    public func isHidden(_ messageId: String) -> Bool {
        return self.state.hidden.contains(messageId)
    }

    public func isMediaSpoiled(_ messageId: String) -> Bool {
        return !self.state.peek && self.spoiledMedia.contains(messageId)
    }

    func toggleMediaSpoiler(_ messageId: String) {
        if self.spoiledMedia.contains(messageId) {
            self.spoiledMedia.remove(messageId)
        } else {
            self.spoiledMedia.insert(messageId)
        }
    }

    // MARK: Names

    /// The people whose names appear in the image, in order of appearance.
    var people: [RedactPerson] {
        return self.appearanceOrder.compactMap { self.conversation.person($0) }.filter { !$0.isSelf }
    }

    func defaultName(forPerson personId: String) -> String {
        return self.identities[personId]?.pseudonym ?? "Person"
    }

    /// The name drawn for a person, or nil to show their real profile.
    public func label(forPerson personId: String) -> String? {
        if self.state.peek || !self.hiddenPeople.contains(personId) {
            return nil
        }
        return self.identities[personId]?.pseudonym ?? "Person"
    }

    public func isPersonHidden(_ personId: String) -> Bool {
        return self.hiddenPeople.contains(personId)
    }

    func togglePerson(_ personId: String) {
        guard self.conversation.person(personId)?.isSelf == false else {
            return
        }
        if self.hiddenPeople.contains(personId) {
            self.hiddenPeople.remove(personId)
        } else {
            self.hiddenPeople.insert(personId)
        }
        self.identityCache = nil
    }

    /// Everyone but you, hidden or shown at once.
    var allPeopleHidden: Bool {
        let others = self.people.filter { !$0.isSelf }
        return !others.isEmpty && others.allSatisfy { self.hiddenPeople.contains($0.id) }
    }

    func setAllPeopleHidden(_ hidden: Bool) {
        let others = self.people.filter { !$0.isSelf }.map { $0.id }
        if hidden {
            self.hiddenPeople.formUnion(others)
        } else {
            self.hiddenPeople.subtract(others)
        }
        self.identityCache = nil
    }

    /// The people named on a message: who wrote it and who it came from.
    public func personIds(onMessage messageId: String) -> [String] {
        guard let message = self.conversation.messages.first(where: { $0.id == messageId }) else {
            return []
        }
        var result = [message.authorId]
        if let forwarded = message.forwardedFromId {
            result.append(forwarded)
        }
        result.append(contentsOf: message.otherPersonIds)
        return result.filter { self.conversation.person($0)?.isSelf == false }
    }

    /// What the image shows for a person right now.
    public func displayedName(forPerson personId: String) -> String? {
        return self.label(forPerson: personId) ?? self.conversation.person(personId)?.name
    }

    /// The order a person first appears in, for picking their colour.
    public func order(ofPerson personId: String) -> Int? {
        return self.identities[personId]?.order
    }

    // MARK: Text

    public var includedCount: Int {
        return self.conversation.messages.filter { !self.state.hidden.contains($0.id) }.count
    }

    public var coveredCount: Int {
        var count = 0
        for message in self.conversation.messages where !self.state.hidden.contains(message.id) && !message.isService {
            count += self.render(message).spoilers.count
            if self.isMediaSpoiled(message.id) {
                count += 1
            }
        }
        return count
    }

    public func render(messageId: String) -> RedactRenderedText? {
        guard let message = self.conversation.messages.first(where: { $0.id == messageId }) else {
            return nil
        }
        return self.render(message)
    }

    func render(_ message: RedactMessage) -> RedactRenderedText {
        var tokens = self.tokenizer.tokens(for: message)
        // A media label is not part of the text; drop it and the space after it so offsets match.
        if tokens.first?.kind == .media {
            tokens.removeFirst()
            if tokens.first?.kind == .space && tokens.first?.text == " " {
                tokens.removeFirst()
            }
        }
        var spoilers: [NSRange] = []
        var pieces: [(NSRange, [String], Bool)] = []
        var location = 0
        var open: NSRange?
        for token in tokens {
            let length = (token.text as NSString).length
            let range = NSRange(location: location, length: length)
            location += length
            if token.kind == .space {
                // A covered run continues across single-line spaces, so one spoiler covers it.
                if var current = open, !token.text.contains("\n") {
                    current.length += length
                    open = current
                } else if let current = open {
                    spoilers.append(current)
                    open = nil
                }
                continue
            }
            let covered = self.state.isCovered(token)
            pieces.append((range, [token.id], covered))
            if covered {
                if let current = open {
                    open = NSRange(location: current.location, length: range.location + range.length - current.location)
                } else {
                    open = range
                }
            } else if let current = open {
                // Trailing spaces stay outside the spoiler.
                let trimmed = (message.text as NSString).substring(with: current).replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
                spoilers.append(NSRange(location: current.location, length: (trimmed as NSString).length))
                open = nil
            }
        }
        if let current = open {
            let trimmed = (message.text as NSString).substring(with: current).replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            spoilers.append(NSRange(location: current.location, length: (trimmed as NSString).length))
        }
        return RedactRenderedText(text: message.text, spoilers: spoilers.filter { $0.length > 0 }, pieces: pieces.map { (range: $0.0, ids: $0.1, covered: $0.2) })
    }

    /// The word at a character of a message's text.
    func piece(messageId: String, at index: Int) -> (ids: [String], covered: Bool)? {
        guard let rendered = self.render(messageId: messageId) else {
            return nil
        }
        for piece in rendered.pieces where NSLocationInRange(index, piece.range) {
            return (piece.ids, piece.covered)
        }
        return nil
    }
}
