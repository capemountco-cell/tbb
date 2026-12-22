import Foundation

enum APIError: LocalizedError, Equatable {
    case unauthorized
    case server(status: Int, message: String)
    case transport(String)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .unauthorized: return "This device isn't paired with the bot any more. Pair it again in Settings."
        case .server(_, let m): return m
        case .transport(let m): return "Can't reach the bot: \(m)"
        case .decoding(let m): return "Unexpected reply from the bot: \(m)"
        }
    }
}

enum DateParsing {
    private static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// Postgres sends up to 6 fractional digits ("…25.123456+00:00"); ISO8601DateFormatter wants at most 3.
    static func parse(_ raw: String) -> Date? {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if s.contains(" "), !s.contains("T") { s = s.replacingOccurrences(of: " ", with: "T") }
        if let dot = s.firstIndex(of: ".") {
            let afterDot = s.index(after: dot)
            var end = afterDot
            while end < s.endIndex, s[end].isNumber { end = s.index(after: end) }
            var digits = String(s[afterDot..<end])
            digits = String((digits + "000").prefix(3))
            s = String(s[..<afterDot]) + digits + String(s[end...])
        }
        if s.hasSuffix("+00") { s += ":00" }
        return withFraction.date(from: s) ?? plain.date(from: s)
    }

    static func string(_ d: Date) -> String { withFraction.string(from: d) }
}

extension JSONDecoder {
    static let api: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            let s = try c.decode(String.self)
            guard let date = DateParsing.parse(s) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "Bad date \(s)")
            }
            return date
        }
        return d
    }()
}

extension JSONEncoder {
    static let api: JSONEncoder = {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(DateParsing.string(date))
        }
        return e
    }()
}

struct PostResult: Codable, Equatable {
    var posted: Bool
    var dryRun: Bool?
    var reason: String?
    var tweetId: String?
}

struct ActionReply: Codable {
    var ok: Bool?
    var post: PostResult?
    var error: String?
}

/// Talks to the tbb-api Supabase edge function. Every call carries the device token in x-tbb-token.
struct APIClient {
    static let defaultBaseURL = URL(string: "https://qxicmbqqyedtggaowvrr.supabase.co/functions/v1/tbb-api")!

    var baseURL: URL
    var token: String
    var session: URLSession = .shared

    func makeRequest(_ method: String, _ path: String, body: Encodable? = nil) throws -> URLRequest {
        var req = URLRequest(url: baseURL.appendingPathComponent(path))
        req.httpMethod = method
        req.timeoutInterval = path == "run" ? 170 : 30
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(token, forHTTPHeaderField: "x-tbb-token")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder.api.encode(AnyEncodable(body))
        }
        return req
    }

    static let retryable: Set<URLError.Code> = [.networkConnectionLost, .timedOut, .notConnectedToInternet, .cannotConnectToHost]

    func send<T: Decodable>(_ method: String, _ path: String, body: Encodable? = nil) async throws -> T {
        let req = try makeRequest(method, path, body: body)
        let data: Data, resp: URLResponse
        do {
            do {
                (data, resp) = try await session.data(for: req)
            } catch let e as URLError where method == "GET" && APIClient.retryable.contains(e.code) {
                // Coming back from the background often drops the first connection: try a read once more.
                try await Task.sleep(nanoseconds: 700_000_000)
                (data, resp) = try await session.data(for: req)
            }
        } catch {
            // A refresh that SwiftUI cancelled (pull-to-refresh, tab switch) is not a failure.
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw APIError.transport(error.localizedDescription)
        }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw APIError.unauthorized }
        guard (200..<300).contains(status) else {
            let msg = (try? JSONDecoder().decode([String: String].self, from: data))?["error"]
            throw APIError.server(status: status, message: msg ?? "Server error \(status)")
        }
        do {
            return try JSONDecoder.api.decode(T.self, from: data)
        } catch {
            throw APIError.decoding(String(describing: error).prefix(300).description)
        }
    }

    // MARK: endpoints

    static func pair(baseURL: URL, token: String, session: URLSession = .shared) async throws {
        let client = APIClient(baseURL: baseURL, token: token, session: session)
        let _: ActionReply = try await client.send("POST", "claim", body: ["token": token])
    }

    func state() async throws -> AppState { try await send("GET", "state") }
    func report() async throws -> Report { try await send("GET", "report") }
    func saveSettings(_ s: BotSettings) async throws -> AppState { try await send("PUT", "settings", body: SettingsPatch(s)) }
    func runNow() async throws { let _: JSONValue = try await send("POST", "run") }

    func post(draftID: String, index: Int, text: String) async throws -> ActionReply {
        try await send("POST", "drafts/\(draftID)/post", body: DraftEdit(index: index, text: text))
    }
    func save(draftID: String, index: Int, text: String) async throws {
        let _: ActionReply = try await send("POST", "drafts/\(draftID)/save", body: DraftEdit(index: index, text: text))
    }
    func skip(draftID: String) async throws {
        let _: ActionReply = try await send("POST", "drafts/\(draftID)/skip", body: [String: String]())
    }
    func createCampaign(_ c: CampaignInput) async throws -> AppState { try await send("POST", "campaigns", body: c) }
    func updateCampaign(id: String, _ c: CampaignInput) async throws -> AppState { try await send("PUT", "campaigns/\(id)", body: c) }
    func setCampaign(id: String, enabled: Bool) async throws -> AppState {
        try await send("PUT", "campaigns/\(id)", body: ["enabled": enabled])
    }
    func deleteCampaign(id: String) async throws -> AppState { try await send("DELETE", "campaigns/\(id)") }

    func compose(text: String, quoteURL: String?, postNow: Bool) async throws -> ComposeReply {
        try await send("POST", "compose", body: Compose(text: text, quoteUrl: quoteURL, postNow: postNow))
    }
}

struct DraftEdit: Encodable { var index: Int; var text: String }
struct Compose: Encodable { var text: String; var quoteUrl: String?; var postNow: Bool }
struct ComposeReply: Decodable { var draft: Draft?; var post: PostResult? }

/// Only the fields the app may change.
struct SettingsPatch: Encodable {
    var account: String
    var watchQueries: [String]
    var watchAccounts: [String]
    var paused: Bool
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

    init(_ s: BotSettings) {
        account = s.account; watchQueries = s.watchQueries; watchAccounts = s.watchAccounts; paused = s.paused
        autoPost = s.autoPost; approvalWindowMinutes = s.approvalWindowMinutes
        maxPostsPerDay = s.maxPostsPerDay; minGapMinutes = s.minGapMinutes; collectIntervalMinutes = s.collectIntervalMinutes
        draftsPerCycle = s.draftsPerCycle; quoteDives = s.quoteDives; dailyCallBudget = s.dailyCallBudget
        voice = s.voice; openaiModel = s.openaiModel
    }
}

struct AnyEncodable: Encodable {
    let value: Encodable
    init(_ value: Encodable) { self.value = value }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
}
