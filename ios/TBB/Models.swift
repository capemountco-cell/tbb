import Foundation

// Mirrors what the tbb-api edge function returns (snake_case keys, decoded with convertFromSnakeCase).

struct BotSettings: Codable, Equatable {
    /// Stored for "no daily limit": the server allows up to 1000 posts a day.
    static let unlimitedPosts = 1000
    static func isUnlimited(_ n: Int) -> Bool { n >= unlimitedPosts }
    var account: String
    var watchQueries: [String]
    var watchAccounts: [String]
    var paused: Bool
    var dryRun: Bool?
    var autoPost: Bool
    var approvalWindowMinutes: Int
    var maxPostsPerDay: Int
    var minGapMinutes: Int
    var collectIntervalMinutes: Int
    var draftsPerCycle: Int
    var quoteDives: Int
    var originalsPerDay: Int?
    var dailyCallBudget: Int
    var voice: String
    var openaiModel: String
    var lastCollectAt: Date?
    var lastReportAt: Date?
}

struct SecretStatus: Codable, Equatable {
    var getxapi: Bool
    var xAuthToken: Bool
    var openai: Bool
}

struct RunLog: Codable, Identifiable, Equatable {
    var id: Int
    var ts: Date
    var kind: String
    var summary: JSONValue
}

struct BotStatus: Codable, Equatable {
    var secrets: SecretStatus
    var callsToday: Int
    var postsToday: Int
    var nextPostAllowedAt: Date?
    var runs: [RunLog]
    var serverTime: Date?
}

struct DraftOption: Codable, Equatable, Hashable {
    var text: String
    var angle: String
}

struct SourceMetrics: Codable, Equatable {
    var likes: Int?
    var retweets: Int?
    var replies: Int?
    var quotes: Int?
    var views: Int?
    var followers: Int?
    var createdAt: Date?
}

struct Performance: Codable, Equatable {
    var likes: Int?
    var retweets: Int?
    var replies: Int?
    var quotes: Int?
    var views: Int?
}

enum DraftStatus: String, Codable {
    case pending, approved, posting, posted, dryRun = "dry_run", skipped, failed, expired

    var label: String {
        switch self {
        case .pending: return "Waiting"
        case .approved: return "Approved"
        case .posting: return "Posting"
        case .posted: return "Posted"
        case .dryRun: return "Dry run"
        case .skipped: return "Skipped"
        case .failed: return "Failed"
        case .expired: return "Expired"
        }
    }
}

struct Draft: Codable, Identifiable, Equatable {
    var id: String
    var createdAt: Date
    var kind: String
    var sourceTweetId: String?
    var sourceUrl: String?
    var sourceAuthor: String?
    var sourceText: String?
    var sourceMetrics: SourceMetrics?
    var options: [DraftOption]
    var chosenIndex: Int
    var finalText: String?
    var status: DraftStatus
    var autoPostAt: Date?
    var decidedBy: String?
    var postedAt: Date?
    var postedTweetId: String?
    var error: String?
    var performance: Performance?
    var campaignId: String?
    var topic: String?

    /// The text that will be posted: your edit if you saved one, else the chosen option.
    var effectiveText: String {
        if let t = finalText, !t.isEmpty { return t }
        if options.indices.contains(chosenIndex) { return options[chosenIndex].text }
        return options.first?.text ?? ""
    }

    var postedURL: URL? {
        guard let id = postedTweetId else { return nil }
        return URL(string: "https://x.com/i/status/\(id)")
    }

    var isManual: Bool { kind == "manual" }
    var isReply: Bool { kind == "reply" }
    /// The bot's own post, explaining an English post for Japanese fans. Not a quote tweet.
    var isOriginal: Bool { kind == "original" }
}

struct AppState: Codable, Equatable {
    var settings: BotSettings
    var status: BotStatus
    var queue: [Draft]
    var history: [Draft]
    var campaigns: [Campaign]?
}

// MARK: - Campaigns

enum CampaignMode: String, Codable, CaseIterable, Identifiable {
    case quote, reply
    var id: String { rawValue }
    var title: String { self == .quote ? "Quote tweet" : "Reply" }
}

struct CampaignMatch: Codable, Equatable {
    var author: String?
    var text: String?
    var at: Date?
    var status: String?
}

/// Find posts that mention a keyword and join in with a post about a link.
struct Campaign: Codable, Identifiable, Equatable {
    var id: String
    var createdAt: Date?
    var keyword: String
    var url: String
    var mode: CampaignMode
    var perDay: Int
    var pitch: String
    var enabled: Bool
    var lastRunAt: Date?
    var postedToday: Int?
    var waiting: Int?
    var lastMatch: CampaignMatch?

    /// "flipagram.com/download"
    var shortURL: String {
        var u = url.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
        if u.hasPrefix("www.") { u.removeFirst(4) }
        if u.hasSuffix("/") { u.removeLast() }
        return u
    }
}

/// What the app sends to create or change a campaign.
struct CampaignInput: Codable, Equatable {
    var keyword: String = ""
    var url: String = ""
    var mode: CampaignMode = .quote
    var perDay: Int = 5
    var pitch: String = ""
    var enabled: Bool = true

    init() {}
    init(_ c: Campaign) {
        keyword = c.keyword; url = c.url; mode = c.mode; perDay = c.perDay; pitch = c.pitch; enabled = c.enabled
    }

    var trimmedKeyword: String { keyword.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Adds https:// when it is left off; nil unless it looks like a real web address.
    var normalizedURL: String? {
        var u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if u.isEmpty || u.contains(" ") { return nil }
        if !u.lowercased().hasPrefix("http://") && !u.lowercased().hasPrefix("https://") { u = "https://" + u }
        guard let parsed = URL(string: u), let host = parsed.host, host.contains("."), !host.hasPrefix("."), !host.hasSuffix(".") else { return nil }
        return u
    }

    var isValid: Bool { !trimmedKeyword.isEmpty && normalizedURL != nil }
}

// MARK: - Report

struct TweetLite: Codable, Identifiable, Equatable {
    var id: String
    var url: String?
    var author: String?
    var text: String?
    var createdAt: Date?
    var likes: Int
    var retweets: Int
    var replies: Int
    var quotes: Int
    var views: Int
    var score: Double
    var quotedAuthor: String?
    var quotedText: String?
    var perHour: Double?
    var ageHours: Double?
    var kind: String?
}

struct Comparison: Codable, Equatable, Identifiable {
    var type: String
    var count: Int
    var medianScore: Double
    var medianRatePct: Double?
    var id: String { type }
}

struct Winner: Codable, Equatable, Identifiable {
    var quote: TweetLite
    var original: TweetLite
    var ratio: Double
    var id: String { quote.id }
}

struct PatternValue: Codable, Equatable, Identifiable {
    var value: String
    var count: Int
    var median: Double
    var id: String { value }
}

struct Pattern: Codable, Equatable, Identifiable {
    var feature: String
    var values: [PatternValue]
    var id: String { feature }
}

struct ReportCounts: Codable, Equatable {
    var tweets: Int
    var quotes: Int
    var originals: Int
}

struct Report: Codable, Equatable {
    var generatedAt: Date
    var windowDays: Int
    var counts: ReportCounts
    var comparison: [Comparison]
    var topQuotes: [TweetLite]
    var winners: [Winner]
    var winnersTotal: Int
    var pairsTotal: Int
    var patterns: [Pattern]
    var candidates: [TweetLite]
    var own: [TweetLite]
    var topics: [TopicStat]?
    var account: AccountStats?
}

/// The account's own numbers, counted by the bot (X hides analytics below 50 followers).
struct AccountStats: Codable, Equatable {
    var views30d: Int
    var viewsToday: Int
    var posts30d: Int
    var engagements30d: Int
    var followers: Int?
    var followers7dAgo: Int?
    var goalViews: Int
    var goalFollowers: Int
    var days: [DayStat]

    // The decoder converts snake_case, which turns "views_30d" into "views30D".
    enum CodingKeys: String, CodingKey {
        case views30d = "views30D", viewsToday, posts30d = "posts30D", engagements30d = "engagements30D"
        case followers, followers7dAgo = "followers7DAgo", goalViews, goalFollowers, days
    }

    var viewsProgress: Double { goalViews > 0 ? min(Double(views30d) / Double(goalViews), 1) : 0 }
    var followersProgress: Double { goalFollowers > 0 ? min(Double(followers ?? 0) / Double(goalFollowers), 1) : 0 }
    var followersGained: Int? {
        guard let f = followers, let old = followers7dAgo else { return nil }
        return f - old
    }
}

struct DayStat: Codable, Equatable, Identifiable {
    var day: String
    var posts: Int
    var views: Int
    var likes: Int
    var engagements: Int
    var id: String { day }
}

/// How the account's own posts do, grouped by the topic of what they quoted.
struct TopicStat: Codable, Equatable, Identifiable {
    var topic: String
    var posts: Int
    var avgLikes: Double
    var avgEngagement: Double
    var id: String { topic }
}

// MARK: - Loose JSON (run summaries)

enum JSONValue: Codable, Equatable {
    case string(String), number(Double), bool(Bool), object([String: JSONValue]), array([JSONValue]), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .object(let o): try c.encode(o)
        case .array(let a): try c.encode(a)
        case .null: try c.encodeNil()
        }
    }

    subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    var number: Double? { if case .number(let n) = self { return n }; return nil }
    var string: String? { if case .string(let s) = self { return s }; return nil }
    var array: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
}

extension RunLog {
    /// One readable line, e.g. "Collected 84 posts" or "Drafted 3 quote tweets".
    var headline: String {
        switch kind {
        case "collect":
            let n = Int(summary["tweets"]?.number ?? 0)
            let errs = summary["errors"]?.array?.count ?? 0
            if let e = summary["error"]?.string { return e }
            return "Collected \(n) posts" + (errs > 0 ? " · \(errs) error\(errs == 1 ? "" : "s")" : "")
        case "draft":
            let n = Int(summary["drafted"]?.number ?? 0)
            let errs = summary["errors"]?.array?.compactMap(\.string) ?? []
            if n == 0, let e = errs.first { return e }
            return "Drafted \(n) quote tweet\(n == 1 ? "" : "s")"
        case "original":
            let n = Int(summary["drafted"]?.number ?? 0)
            if n == 0, let e = summary["errors"]?.array?.compactMap(\.string).first { return e }
            return n > 0 ? "Wrote an original post" : "Skipped an original post"
        case "campaign":
            let n = Int(summary["drafted"]?.number ?? 0)
            if n == 0, let e = summary["errors"]?.array?.compactMap(\.string).first { return e }
            return "Campaigns found \(n) post\(n == 1 ? "" : "s") to join"
        case "post":
            return (summary["dry_run"] ?? summary["dryRun"]) == .bool(true) ? "Dry run post" : "Posted to X"
        case "account":
            return "Posting as @\(summary["account"]?.string ?? "?")"
        case "error":
            return summary["error"]?.string ?? "Error"
        default:
            return kind.capitalized
        }
    }

    var isError: Bool {
        if kind == "error" { return true }
        if summary["error"] != nil { return true }
        if kind == "draft", summary["drafted"]?.number == 0, !(summary["errors"]?.array ?? []).isEmpty { return true }
        return false
    }
}
