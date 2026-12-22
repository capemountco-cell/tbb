import XCTest
@testable import TBB

final class DateParsingTests: XCTestCase {
    func testPostgresMicroseconds() {
        let d = DateParsing.parse("2026-12-21T19:27:25.123456+00:00")
        XCTAssertNotNil(d)
        XCTAssertEqual(d!.timeIntervalSince1970, 1_797_881_245.123, accuracy: 0.001)
    }

    func testJSStyleAndPlain() {
        XCTAssertNotNil(DateParsing.parse("2026-12-21T19:27:25.123Z"))
        XCTAssertNotNil(DateParsing.parse("2026-12-21T19:27:25Z"))
        XCTAssertNotNil(DateParsing.parse("2026-12-21T19:27:25+00:00"))
        XCTAssertNotNil(DateParsing.parse("2026-12-21 19:27:25.5+00"))
        XCTAssertNil(DateParsing.parse("yesterday"))
    }
}

final class XTextTests: XCTestCase {
    func testWeightedLength() {
        XCTAssertEqual(XText.weightedLength("hello"), 5)
        XCTAssertEqual(XText.weightedLength("see https://example.com/a/very/long/path ok"), 4 + 23 + 3)
        XCTAssertEqual(XText.weightedLength("日本"), 4)
        XCTAssertTrue(XText.isValid(String(repeating: "a", count: 280)))
        XCTAssertFalse(XText.isValid(String(repeating: "a", count: 281)))
        XCTAssertFalse(XText.isValid("   "))
    }

    func testQuoteURL() {
        XCTAssertEqual(XText.normalizedQuoteURL("https://twitter.com/jack/status/20?s=20"), "https://x.com/jack/status/20")
        XCTAssertEqual(XText.normalizedQuoteURL("123456"), "https://x.com/i/status/123456")
        XCTAssertNil(XText.normalizedQuoteURL("https://example.com/jack/status/20"))
        XCTAssertNil(XText.normalizedQuoteURL("https://x.com/jack"))
        XCTAssertNil(XText.normalizedQuoteURL(""))
    }
}

final class FormatTests: XCTestCase {
    func testCompact() {
        XCTAssertEqual(Fmt.compact(950), "950")
        XCTAssertEqual(Fmt.compact(1_234), "1.2K")
        XCTAssertEqual(Fmt.compact(10_000), "10K")
        XCTAssertEqual(Fmt.compact(3_400_000), "3.4M")
        XCTAssertTrue(BotSettings.isUnlimited(1000))
        XCTAssertFalse(BotSettings.isUnlimited(100))
        XCTAssertEqual(Fmt.compact(145_900), "146K")
        XCTAssertEqual(Fmt.compact(10_800), "10.8K")
    }

    func testCountdownAndAge() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(Fmt.countdown(to: now.addingTimeInterval(725), now: now), "12m 05s")
        XCTAssertEqual(Fmt.countdown(to: now.addingTimeInterval(3_780), now: now), "1h 03m")
        XCTAssertEqual(Fmt.countdown(to: now.addingTimeInterval(-5), now: now), "now")
        XCTAssertEqual(Fmt.age(now.addingTimeInterval(-7_200), now: now), "2h")
        XCTAssertEqual(Fmt.age(now.addingTimeInterval(-30), now: now), "now")
    }
}

final class DecodingTests: XCTestCase {
    func testStateFromServer() throws {
        let state = try JSONDecoder.api.decode(AppState.self, from: Data(Fixtures.state.utf8))
        XCTAssertEqual(state.settings.account, "me")
        XCTAssertEqual(state.settings.originalsPerDay, 4)
        XCTAssertEqual(state.settings.watchQueries, ["AI min_faves:300 lang:en"])
        XCTAssertTrue(state.status.secrets.getxapi)
        XCTAssertFalse(state.status.secrets.xAuthToken)
        XCTAssertEqual(state.queue.count, 1)
        let d = state.queue[0]
        XCTAssertEqual(d.status, .pending)
        XCTAssertEqual(d.options.count, 2)
        XCTAssertEqual(d.effectiveText, "Option B edited")
        XCTAssertEqual(d.sourceMetrics?.likes, 5000)
        XCTAssertEqual(state.history.first?.status, .dryRun)
        XCTAssertEqual(state.history.first?.performance?.likes, 12)
        XCTAssertEqual(state.history.first?.postedURL?.absoluteString, "https://x.com/i/status/42")
        XCTAssertEqual(state.status.runs.first?.headline, "Collected 84 posts · 1 error")
        XCTAssertEqual(state.status.runs.last?.headline, "Dry run post")
    }

    func testEffectiveTextFallsBackToChosenOption() {
        var d = try! JSONDecoder.api.decode(AppState.self, from: Data(Fixtures.state.utf8)).queue[0]
        d.finalText = nil
        XCTAssertEqual(d.effectiveText, "Option B")
        d.chosenIndex = 9
        XCTAssertEqual(d.effectiveText, "Option A")
    }

    func testReport() throws {
        let r = try JSONDecoder.api.decode(Report.self, from: Data(Fixtures.report.utf8))
        XCTAssertEqual(r.comparison.count, 2)
        XCTAssertEqual(r.topQuotes.first?.quotedAuthor, "big")
        XCTAssertEqual(r.winners.first?.ratio, 2.5)
        XCTAssertEqual(r.patterns.first?.values.first?.value, "Yes")
        XCTAssertEqual(r.candidates.first?.perHour, 120.5)
    }

    func testCampaignsAndTopics() throws {
        let state = try JSONDecoder.api.decode(AppState.self, from: Data(Fixtures.state.utf8))
        let c = try XCTUnwrap(state.campaigns?.first)
        XCTAssertEqual(c.keyword, "Flipagram")
        XCTAssertEqual(c.mode, .quote)
        XCTAssertEqual(c.perDay, 5)
        XCTAssertEqual(c.postedToday, 3)
        XCTAssertEqual(c.shortURL, "flipagram.com/download")
        XCTAssertEqual(c.lastMatch?.status, "pending")
        let r = try JSONDecoder.api.decode(Report.self, from: Data(Fixtures.report.utf8))
        XCTAssertEqual(r.topics?.first?.topic, "Film & TV")
        XCTAssertEqual(r.topics?.first?.avgLikes, 41)
    }

    func testAccountStats() throws {
        let r = try JSONDecoder.api.decode(Report.self, from: Data(Fixtures.report.utf8))
        let a = try XCTUnwrap(r.account)
        XCTAssertEqual(a.views30d, 125_000)
        XCTAssertEqual(a.followers7dAgo, 1)
        XCTAssertEqual(a.followersGained, 2)
        XCTAssertEqual(a.viewsProgress, 0.25, accuracy: 0.0001)
        XCTAssertEqual(a.followersProgress, 0.06, accuracy: 0.0001)
        XCTAssertEqual(a.days.last?.views, 4200)
    }

    func testStateWithoutCampaignsStillDecodes() throws {
        var obj = try JSONSerialization.jsonObject(with: Data(Fixtures.state.utf8)) as! [String: Any]
        obj.removeValue(forKey: "campaigns")
        let data = try JSONSerialization.data(withJSONObject: obj)
        XCTAssertNil(try JSONDecoder.api.decode(AppState.self, from: data).campaigns)
    }

    func testCampaignInputValidation() {
        var c = CampaignInput()
        XCTAssertFalse(c.isValid)
        c.keyword = "  Flipagram "
        c.url = "flipagram.com"
        XCTAssertTrue(c.isValid)
        XCTAssertEqual(c.trimmedKeyword, "Flipagram")
        XCTAssertEqual(c.normalizedURL, "https://flipagram.com")
        c.url = "https://flipagram.com/x"
        XCTAssertEqual(c.normalizedURL, "https://flipagram.com/x")
        c.url = "not a link"
        XCTAssertNil(c.normalizedURL)
        c.url = "flipagram"
        XCTAssertNil(c.normalizedURL)
        c.keyword = "   "
        c.url = "flipagram.com"
        XCTAssertFalse(c.isValid)
    }

    func testCacheRoundTrip() throws {
        let state = try JSONDecoder.api.decode(AppState.self, from: Data(Fixtures.state.utf8))
        let data = try JSONEncoder.api.encode(state)
        XCTAssertEqual(try JSONDecoder.api.decode(AppState.self, from: data), state)
    }
}

/// Intercepts URLSession requests so the API client can be tested without a network.
final class MockURLProtocol: URLProtocol {
    static var handler: ((URLRequest) -> (Int, Data))?
    /** When set, each request first takes one of these errors (front first) instead of a response. */
    static var failures: [URLError.Code] = []
    static var lastRequest: URLRequest?
    static var lastBody: Data?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lastRequest = request
        if let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(buf, maxLength: 4096)
                if n <= 0 { break }
                data.append(buf, count: n)
            }
            buf.deallocate()
            stream.close()
            Self.lastBody = data
        } else {
            Self.lastBody = request.httpBody
        }
        if !Self.failures.isEmpty {
            client?.urlProtocol(self, didFailWithError: URLError(Self.failures.removeFirst()))
            return
        }
        let (status, body) = Self.handler?(request) ?? (500, Data())
        let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class APIClientTests: XCTestCase {
    var session: URLSession!
    let base = URL(string: "https://example.supabase.co/functions/v1/tbb-api")!

    override func setUp() {
        MockURLProtocol.failures = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        session = URLSession(configuration: config)
    }

    func testStateSendsTokenAndDecodes() async throws {
        MockURLProtocol.handler = { _ in (200, Data(Fixtures.state.utf8)) }
        let c = APIClient(baseURL: base, token: "tok-123", session: session)
        let s = try await c.state()
        XCTAssertEqual(s.queue.count, 1)
        XCTAssertEqual(MockURLProtocol.lastRequest?.url?.path, "/functions/v1/tbb-api/state")
        XCTAssertEqual(MockURLProtocol.lastRequest?.value(forHTTPHeaderField: "x-tbb-token"), "tok-123")
        XCTAssertEqual(MockURLProtocol.lastRequest?.httpMethod, "GET")
    }

    func testPostDraftBody() async throws {
        MockURLProtocol.handler = { _ in (200, Data(#"{"ok":true,"post":{"posted":true,"dry_run":true}}"#.utf8)) }
        let c = APIClient(baseURL: base, token: "t", session: session)
        let reply = try await c.post(draftID: "abc", index: 1, text: "Hello")
        XCTAssertEqual(reply.post?.posted, true)
        XCTAssertEqual(reply.post?.dryRun, true)
        XCTAssertEqual(MockURLProtocol.lastRequest?.url?.path, "/functions/v1/tbb-api/drafts/abc/post")
        let body = try JSONSerialization.jsonObject(with: MockURLProtocol.lastBody ?? Data()) as? [String: Any]
        XCTAssertEqual(body?["index"] as? Int, 1)
        XCTAssertEqual(body?["text"] as? String, "Hello")
    }

    func testSettingsAreSentSnakeCase() async throws {
        MockURLProtocol.handler = { _ in (200, Data(Fixtures.state.utf8)) }
        let c = APIClient(baseURL: base, token: "t", session: session)
        var s = try JSONDecoder.api.decode(AppState.self, from: Data(Fixtures.state.utf8)).settings
        s.maxPostsPerDay = 40
        _ = try await c.saveSettings(s)
        XCTAssertEqual(MockURLProtocol.lastRequest?.httpMethod, "PUT")
        let body = try JSONSerialization.jsonObject(with: MockURLProtocol.lastBody ?? Data()) as? [String: Any]
        XCTAssertEqual(body?["max_posts_per_day"] as? Int, 40)
        XCTAssertNil(body?["last_collect_at"], "server-owned fields are not sent")
    }

    func testErrors() async {
        let c = APIClient(baseURL: base, token: "t", session: session)
        MockURLProtocol.handler = { _ in (401, Data(#"{"error":"unauthorized"}"#.utf8)) }
        do { _ = try await c.state(); XCTFail("expected error") } catch { XCTAssertEqual(error as? APIError, .unauthorized) }
        MockURLProtocol.handler = { _ in (409, Data(#"{"error":"Draft is already posted"}"#.utf8)) }
        do { try await c.skip(draftID: "x"); XCTFail("expected error") } catch {
            XCTAssertEqual(error as? APIError, .server(status: 409, message: "Draft is already posted"))
        }
    }

    func testCancelledRequestIsNotAnError() async {
        let c = APIClient(baseURL: base, token: "t", session: session)
        MockURLProtocol.handler = { _ in Thread.sleep(forTimeInterval: 0.5); return (200, Data(Fixtures.state.utf8)) }
        let task = Task { try await c.state() }
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        do { _ = try await task.value; XCTFail("expected cancellation") } catch {
            XCTAssertTrue(error is CancellationError, "got \(error)")
        }
    }

    func testDroppedConnectionIsRetriedOnce() async throws {
        let c = APIClient(baseURL: base, token: "t", session: session)
        MockURLProtocol.handler = { _ in (200, Data(Fixtures.state.utf8)) }
        MockURLProtocol.failures = [.networkConnectionLost]
        _ = try await c.state()
        XCTAssertTrue(MockURLProtocol.failures.isEmpty)
        MockURLProtocol.failures = [.networkConnectionLost, .networkConnectionLost]
        do { _ = try await c.state(); XCTFail("expected error") } catch {
            XCTAssertTrue(error is APIError, "got \(error)")
        }
        MockURLProtocol.failures = []
    }

    @MainActor
    func testStatusLineGoesLiveThenOfflineWithoutAMessage() async {
        let model = AppModel(session: session, loadStored: false, token: "t")
        XCTAssertEqual(model.connection, .updating)
        MockURLProtocol.handler = { req in
            (200, Data((req.url!.path.hasSuffix("/report") ? Fixtures.report : Fixtures.state).utf8))
        }
        await model.refresh()
        guard case .live = model.connection else { return XCTFail("expected live, got \(model.connection)") }
        XCTAssertNil(model.banner)

        MockURLProtocol.failures = [.notConnectedToInternet, .notConnectedToInternet]
        await model.refreshQuietly()
        XCTAssertEqual(model.connection, .offline)
        XCTAssertNil(model.banner, "no connection shows in the status line, not as a message")
    }

    func testCampaignRequests() async throws {
        MockURLProtocol.handler = { _ in (200, Data(Fixtures.state.utf8)) }
        let c = APIClient(baseURL: base, token: "t", session: session)
        var input = CampaignInput()
        input.keyword = "Flipagram"; input.url = "https://flipagram.com"; input.mode = .reply; input.perDay = 3
        let s = try await c.createCampaign(input)
        XCTAssertEqual(s.campaigns?.count, 1)
        XCTAssertEqual(MockURLProtocol.lastRequest?.httpMethod, "POST")
        XCTAssertEqual(MockURLProtocol.lastRequest?.url?.path, "/functions/v1/tbb-api/campaigns")
        var body = try JSONSerialization.jsonObject(with: MockURLProtocol.lastBody ?? Data()) as? [String: Any]
        XCTAssertEqual(body?["per_day"] as? Int, 3)
        XCTAssertEqual(body?["mode"] as? String, "reply")
        XCTAssertEqual(body?["keyword"] as? String, "Flipagram")

        _ = try await c.setCampaign(id: "abc", enabled: false)
        XCTAssertEqual(MockURLProtocol.lastRequest?.httpMethod, "PUT")
        XCTAssertEqual(MockURLProtocol.lastRequest?.url?.path, "/functions/v1/tbb-api/campaigns/abc")
        body = try JSONSerialization.jsonObject(with: MockURLProtocol.lastBody ?? Data()) as? [String: Any]
        XCTAssertEqual(body?["enabled"] as? Bool, false)

        _ = try await c.deleteCampaign(id: "abc")
        XCTAssertEqual(MockURLProtocol.lastRequest?.httpMethod, "DELETE")
    }

    @MainActor
    func testQuietPollDoesNotFlickerUpdating() async {
        let model = AppModel(session: session, loadStored: false, token: "t")
        MockURLProtocol.handler = { req in
            (200, Data((req.url!.path.hasSuffix("/report") ? Fixtures.report : Fixtures.state).utf8))
        }
        await model.refresh()
        guard case .live(let first) = model.connection else { return XCTFail("expected live") }
        await model.refreshQuietly()
        guard case .live(let second) = model.connection else { return XCTFail("expected live") }
        XCTAssertGreaterThanOrEqual(second, first)
    }

    func testPairing() async throws {
        MockURLProtocol.handler = { _ in (200, Data(#"{"ok":true}"#.utf8)) }
        try await APIClient.pair(baseURL: base, token: String(repeating: "a", count: 64), session: session)
        XCTAssertEqual(MockURLProtocol.lastRequest?.url?.path, "/functions/v1/tbb-api/claim")
        MockURLProtocol.handler = { _ in (409, Data(#"{"error":"This bot is already paired with another device."}"#.utf8)) }
        do {
            try await APIClient.pair(baseURL: base, token: "b", session: session)
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "This bot is already paired with another device.")
        }
    }

    func testDeviceTokenIsRandomHex() {
        let a = Keychain.newToken(), b = Keychain.newToken()
        XCTAssertEqual(a.count, 64)
        XCTAssertNotEqual(a, b)
        XCTAssertTrue(a.allSatisfy(\.isHexDigit))
    }
}

enum Fixtures {
    static let state = """
    {
      "settings": {"id":1,"account":"me","watch_queries":["AI min_faves:300 lang:en"],"watch_accounts":[],"paused":false,
        "dry_run":true,"auto_post":true,"approval_window_minutes":30,"max_posts_per_day":24,"min_gap_minutes":30,
        "collect_interval_minutes":30,"drafts_per_cycle":3,"quote_dives":3,"originals_per_day":4,"daily_call_budget":1500,"voice":"",
        "openai_model":"gpt-5-mini","last_collect_at":"2026-12-21T19:00:00.123456+00:00","last_report_at":null,
        "updated_at":"2026-12-21T19:00:00+00:00"},
      "status": {"secrets":{"getxapi":true,"x_auth_token":false,"openai":true},"calls_today":12,"posts_today":2,
        "next_post_allowed_at":"2026-12-21T19:30:00.000Z",
        "runs":[{"id":5,"ts":"2026-12-21T19:00:01.5+00:00","kind":"collect","summary":{"tweets":84,"errors":["x"],"budget_stopped":false}},
                {"id":4,"ts":"2026-12-21T18:55:00+00:00","kind":"post","summary":{"draft":"d1","dry_run":true}}],
        "server_time":"2026-12-21T19:05:00.000Z"},
      "queue": [{"id":"6f1c2d3e-0000-4000-8000-000000000001","created_at":"2026-12-21T19:00:02.654321+00:00","kind":"quote",
        "source_tweet_id":"1","source_url":"https://x.com/big/status/1","source_author":"big","source_text":"Big news",
        "source_metrics":{"likes":5000,"retweets":300,"replies":80,"quotes":40,"views":900000,"followers":100000,"created_at":"2026-12-21T17:00:00.000Z"},
        "options":[{"text":"Option A","angle":"contrarian"},{"text":"Option B","angle":"question"}],
        "chosen_index":1,"final_text":"Option B edited","status":"pending","auto_post_at":"2026-12-21T19:30:02+00:00",
        "decided_by":null,"posting_at":null,"posted_at":null,"posted_tweet_id":null,"error":null}],
      "history": [{"id":"6f1c2d3e-0000-4000-8000-000000000002","created_at":"2026-12-21T18:00:00+00:00","kind":"quote",
        "source_tweet_id":"2","source_url":"https://x.com/a/status/2","source_author":"a","source_text":"Earlier",
        "source_metrics":{},"options":[{"text":"Done","angle":""}],"chosen_index":0,"final_text":"Done","status":"dry_run",
        "auto_post_at":null,"decided_by":"auto","posting_at":"2026-12-21T18:30:00+00:00","posted_at":"2026-12-21T18:30:01+00:00",
        "posted_tweet_id":"42","error":null,"performance":{"id":"42","likes":12,"retweets":1,"replies":0,"quotes":0,"views":800}}],
      "campaigns": [{"id":"6f1c2d3e-0000-4000-8000-0000000000c1","created_at":"2026-12-22T10:00:00+00:00","keyword":"Flipagram",
        "url":"https://flipagram.com/download","mode":"quote","per_day":5,"pitch":"","enabled":true,"last_run_at":null,
        "posted_today":3,"waiting":1,"last_match":{"author":"fan","text":"what happened to Flipagram?","at":"2026-12-22T11:00:00.000Z","status":"pending"}}]
    }
    """

    static let report = """
    {"generated_at":"2026-12-21T19:00:00.000Z","window_days":7,"counts":{"tweets":10,"quotes":4,"originals":6},
     "comparison":[{"type":"Quote tweets","count":4,"median_score":12.5,"median_rate_pct":1.2},{"type":"Original posts","count":6,"median_score":4,"median_rate_pct":null}],
     "top_quotes":[{"id":"2","url":"https://x.com/s/status/2","author":"s","text":"Q","created_at":"2026-12-21T18:00:00.000Z","likes":900,"retweets":1,"replies":2,"quotes":0,"views":1000,"score":40.5,"quoted_author":"big","quoted_text":"orig","kind":"quote"}],
     "winners":[{"quote":{"id":"2","url":null,"author":"s","text":"Q","created_at":null,"likes":900,"retweets":1,"replies":2,"quotes":0,"views":1000,"score":40.5,"kind":"quote"},
                 "original":{"id":"1","url":null,"author":"big","text":"orig","created_at":null,"likes":300,"retweets":1,"replies":2,"quotes":0,"views":1000,"score":1,"kind":"post"},"ratio":2.5}],
     "winners_total":1,"pairs_total":2,
     "patterns":[{"feature":"Asks a question","values":[{"value":"Yes","count":6,"median":9.1},{"value":"No","count":5,"median":3.2}]}],
     "candidates":[{"id":"1","url":null,"author":"big","text":"orig","created_at":"2026-12-21T17:00:00.000Z","likes":300,"retweets":1,"replies":2,"quotes":5,"views":1000,"score":1,"per_hour":120.5,"age_hours":2,"kind":"post"}],
     "own":[],"topics":[{"topic":"Film & TV","posts":4,"avg_likes":41,"avg_engagement":50.5}],
     "account":{"views_30d":125000,"views_today":4200,"posts_30d":300,"engagements_30d":900,"followers":3,"followers_7d_ago":1,
                "goal_views":500000,"goal_followers":50,"days":[{"day":"2026-12-21","posts":40,"views":3000,"likes":12,"engagements":20},{"day":"2026-12-22","posts":46,"views":4200,"likes":9,"engagements":15}]}}
    """
}
