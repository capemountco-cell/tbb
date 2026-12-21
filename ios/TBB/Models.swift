import Foundation

// Mirrors what the tbb-api edge function returns (snake_case keys, decoded with convertFromSnakeCase).

struct BotSettings: Codable, Equatable {
    var account: String
    var watchQueries: [String]
    var watchAccounts: [String]
    var paused: Bool
    var dryRun: Bool
    var autoPost: Bool
    var approvalWindowMinutes: Int
    var maxPostsPerDay: Int
    var minGapMinutes: Int
    var collectIntervalMinutes: Int
    var draftsPerCycle: Int
    var quoteDives: Int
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
}

struct AppState: Codable, Equatable {
    var settings: BotSettings
    var status: BotStatus
    var queue: [Draft]
    var history: [Draft]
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
