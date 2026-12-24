public struct Author: Sendable, Hashable {
    public var name: String
    public var isAnonymous: Bool
    public var isModerator: Bool
    public var avatar: Avatar?
}

/// 16 × 16, row by row, 0xFFRRGGBB: uploads directly as `bgra8Unorm`.
public struct Avatar: Sendable, Hashable {
    public static let side = 16
    public var pixels: [UInt32]
}

public struct Story: Sendable, Hashable, Identifiable {
    public var id: Int
    public var title: String
    public var url: String?
    public var domain: String?
    public var score: Int
    public var author: Author
    /// Unix seconds.
    public var time: Int
    public var commentCount: Int
    public var community: String?
    public var isPinned: Bool
    public var isEdited: Bool
    public var ballot = Ballot()
    public var isSaved = false
    public var canEdit = false
    public var canDelete = false
    public var canAnonymize = false
    public var report: Report?
}

/// The viewer's report of someone else's post. Nil for guests and the author.
public enum Report: Sendable, Hashable {
    /// A report must name the version it is about.
    case open(version: Int)
    case sent
}

public enum ReportReason: String, Sendable, Hashable, CaseIterable {
    case spam, scam, abuse, hate, threat, privacy, impersonation, malware, flood, offtopic, other

    public var title: String {
        switch self {
        case .spam: "Spam or advertising"
        case .scam: "Scam or phishing"
        case .abuse: "Harassment or personal attacks"
        case .hate: "Hate speech"
        case .threat: "Threats or incitement to violence"
        case .privacy: "Sharing private information"
        case .impersonation: "Impersonation"
        case .malware: "Malicious links or files"
        case .flood: "Flooding or repeated posts"
        case .offtopic: "Off-topic disruption"
        case .other: "Other"
        }
    }

    public var isFree: Bool { self == .privacy }
}

/// The viewer's side of a score, as the site's arrows show it.
public struct Ballot: Sendable, Hashable {
    public enum Mark: String, Sendable, Hashable { case up, down }
    /// `locked` is a vote past its undo window, or voting closed. `disabled` is the viewer's own post.
    public enum State: Sendable, Hashable { case guest, open, undo, locked, disabled }

    public var mark: Mark?
    public var state: State = .locked
    /// The downvote price while open, the refund while undoable.
    public var cost = 0

    public init(mark: Mark? = nil, state: State = .locked, cost: Int = 0) {
        self.mark = mark
        self.state = state
        self.cost = cost
    }
}

public enum VoteAction: Sendable, Hashable {
    case up, down(cost: Int), undo
    case react(ReactionKind)
    case save
    case report(ReportReason, version: Int)
}

public struct VoteResult: Sendable, Hashable {
    public var result: String
    public var balance: Int
    public var paid: Int
    public var score: Int
    public var ballot: Ballot
    public var reactions: [Reaction]?
    public var mine: ReactionKind?
    public var canReact = false
    /// Nil when the answer says nothing about the bookmark.
    public var isSaved: Bool?
    /// Nil when the answer says nothing about a report.
    public var report: Report?

    public init(result: String, balance: Int, paid: Int, score: Int, ballot: Ballot, reactions: [Reaction]? = nil, mine: ReactionKind? = nil, canReact: Bool = false, isSaved: Bool? = nil, report: Report? = nil) {
        self.result = result
        self.balance = balance
        self.paid = paid
        self.score = score
        self.ballot = ballot
        self.reactions = reactions
        self.mine = mine
        self.canReact = canReact
        self.isSaved = isSaved
        self.report = report
    }
}

public enum ReactionKind: String, Sendable, Hashable, CaseIterable {
    case love, fun, insightful, thanks, wtf, sad
}

public struct Reaction: Sendable, Hashable {
    public var kind: ReactionKind
    public var count: Int
}

public struct Comment: Sendable, Hashable, Identifiable {
    public enum Status: Sendable, Hashable { case live, deleted, moderated, unavailable }

    public struct Source: Sendable, Hashable {
        public var storyID: Int?
        public var title: String
    }

    public var id: Int
    public var parentID: Int?
    public var depth: Int
    public var status: Status
    public var author: Author?
    public var isOriginalPoster: Bool
    public var isEdited: Bool
    public var score: Int
    public var time: Int?
    public var markdown: String
    public var reactions: [Reaction]
    public var source: Source?
    public var ballot = Ballot()
    public var mine: ReactionKind?
    public var canReact = false
    public var isSaved = false
    public var isOwn = false
    public var isUnread = false
    public var canEdit = false
    public var canDelete = false
    public var canAnonymize = false
    public var report: Report?
    public var canReply = false
    /// The discussion a reply posts to. Nil for guests.
    public var root: Int?
    /// The story a listed comment belongs to.
    public var storyID: Int?
    /// The inbox's link to the replies it leaves out, after the last one it shows.
    public var more: String?
}

/// A post the member follows, on the inbox's manage page.
public struct Subscription: Sendable, Hashable, Identifiable {
    public var id: Int
    public var title: String
    /// Where the title leads. Nil for a story that is gone.
    public var target: Int?
}

public enum FeedItem: Sendable, Hashable {
    case story(Story)
    case comment(Comment)
    case subscription(Subscription)
}

public struct FeedPage: Sendable, Hashable {
    public var items: [FeedItem]
    public var previous: String?
    public var next: String?
    public var info: CommunityInfo?
    public var communityStories: [CommunityStory] = []
    /// What the site says when a search is refused or matches nothing.
    public var message: String?
}

public struct CommunityStory: Sendable, Hashable, Identifiable {
    public var id: Int
    public var community: String
    public var title: String
    public var time: Int
    public var commentCount: Int
}

public struct CommunityInfo: Sendable, Hashable {
    public struct Founder: Sendable, Hashable {
        /// `[deleted]` for a closed account.
        public var name: String
        public var avatar: Avatar?
        public var isCreator: Bool
    }

    public var name: String
    public var description: String?
    public var opened: String
    public var founders: [Founder]
}

public struct ThreadHeader: Sendable, Hashable {
    public var id: Int
    public var story: Story?
    public var markdown: String
    public var commentCount: Int
    public var isClosed: Bool
    /// Nil when the viewer can't subscribe: guests, the author, or a closed discussion.
    public var isSubscribed: Bool?
    /// Whether the member has earned all they can today.
    public var isLimited = false
    public var duplicate: Duplicate?
    /// The community banner's details, for a story in a community.
    public var info: CommunityInfo?
}

/// A submission the site answered with this existing discussion.
public struct Duplicate: Sendable, Hashable {
    public var suggestsUpvote: Bool
    public var title: String
    public var url: String
    public var text: String
    public var isAnonymous: Bool
    public var price: Int
    /// What the site needs back to publish a separate story. Nil when it can't be.
    public var confirmation: String?
    public var reviewed: String
}

/// What `/edit` or `/delete` offers for a post.
public struct EditForm: Sendable, Hashable {
    public var id: Int
    public var version: Int
    public var isStory: Bool
    public var title: String
    public var url: String?
    public var text: String
    /// The story price already paid, which longer edits only top up.
    public var paid: Int
    public var isPinned: Bool
}

public struct ThreadPage: Sendable, Hashable {
    public var header: ThreadHeader
    public var comments: [Comment]
}

public struct Profile: Sendable, Hashable {
    public var author: Author
    public var joined: Int
    public var storyCount: Int
    public var commentCount: Int
    public var spent: Int
    public var spentIsMinimum: Bool
    public var bio: String?
    public var website: String?
    /// An empty string is Home.
    public var moderates: [String]
    /// Whether the viewer can edit it.
    public var isOwn = false
}

public struct ProfilePage: Sendable, Hashable {
    public var profile: Profile
    public var feed: FeedPage
}

public struct Community: Sendable, Hashable {
    public var name: String
    public var postCount: Int
}

public struct Proposal: Sendable, Hashable {
    public var name: String
    public var creator: String
    public var votes: Int
    public var votesRequired: Int
    public var expires: Int
}

public struct CommunitiesPage: Sendable, Hashable {
    public var communities: [Community]
    public var proposals: [Proposal]
    /// From the founding rules, which the site shows even with no open proposals.
    public var votesRequired: Int?
    public var next: String?
}

public struct Account: Sendable, Hashable {
    public var name: String
    public var avatar: Avatar?
    public var balance: Int
    /// Set aside for community proposals. Counts toward the mining limit.
    public var held: Int
    public var csrf: String
    /// The communities in the header menu, in the site's order.
    public var followed: [String]
    public var unread = 0
}

/// The member's `/account` page.
public struct AccountPage: Sendable, Hashable {
    public enum Telegram: Sendable, Hashable { case unavailable, available, linked }

    public struct Link: Sendable, Hashable {
        public var title: String
        public var path: String
    }

    public var name: String
    public var avatar: Avatar?
    public var balance: Int
    public var csrf: String
    /// Nominations and privacy requests.
    public var notices: [Link] = []
    public var moderation: [Link] = []
    /// Nil once a moderator has disabled avatar editing.
    public var drawing: Drawing?
    /// Nil once a moderator has disabled profile editing.
    public var profile: ProfileForm?
    public var ledger: Ledger
    public var held = 0
    public var hasWelcomeGift = false
    public var isFounder = false
    public var telegram: Telegram

    public struct Drawing: Sendable, Hashable {
        /// What the site stores, which a save must name. Empty for the default.
        public var stored: String
        public var original: Artwork
    }

    public struct ProfileForm: Sendable, Hashable {
        public var version: String
        public var bio: String
        public var website: String
    }
}

public struct Ledger: Sendable, Hashable {
    public struct Entry: Sendable, Hashable {
        /// Unix seconds.
        public var time: Int
        public var isDayOnly: Bool
        public var reason: String
        public var link: AccountPage.Link?
        public var amount: Int
        public var balance: Int
    }

    public var earned: Int
    public var limit: Int
    public var isLimited: Bool
    public var entries: [Entry]
}

public struct LedgerPage: Sendable, Hashable {
    public var ledger: Ledger
    public var balance: Int
    public var held: Int
    public var previous: String?
    public var next: String?
}

/// A new access key, which counts once the member confirms having saved it.
public struct KeyOffer: Sendable, Hashable {
    public var key: String
    let confirmation: String
}

/// What links a Telegram chat, for ten minutes.
public struct TelegramLink: Sendable, Hashable {
    public var bot: String
    public var secret: String
}

public enum Viewer: Sendable, Hashable {
    case guest
    case member(Account)
}

public enum ParseError: Error, Hashable, Sendable {
    case missing(String, offset: Int)
    /// The site shows this in place of every page until the member accepts it.
    case rules(RulesUpdate)
}

public struct RulesUpdate: Hashable, Sendable {
    public struct Run: Hashable, Sendable {
        public var text: String
        public var isBold = false
        public var link: String?
    }

    public var title: String
    public var paragraphs: [[Run]]
    public var button: String
    let csrf: String
    let version: String
}
