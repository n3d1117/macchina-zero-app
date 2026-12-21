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

    public init(result: String, balance: Int, paid: Int, score: Int, ballot: Ballot, reactions: [Reaction]? = nil, mine: ReactionKind? = nil, canReact: Bool = false) {
        self.result = result
        self.balance = balance
        self.paid = paid
        self.score = score
        self.ballot = ballot
        self.reactions = reactions
        self.mine = mine
        self.canReact = canReact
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
}

public enum FeedItem: Sendable, Hashable {
    case story(Story)
    case comment(Comment)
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
    /// The community banner's details, for a story in a community.
    public var info: CommunityInfo?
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
}

public enum Viewer: Sendable, Hashable {
    case guest
    case member(Account)
}

public enum ParseError: Error, Hashable, Sendable {
    case missing(String, offset: Int)
}
