import Foundation
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    @Published var state: AppState?
    @Published var report: Report?
    @Published var loading = false
    @Published var running = false
    @Published var banner: Banner?
    @Published private(set) var token: String?
    @Published var baseURL: URL

    struct Banner: Identifiable, Equatable {
        let id = UUID()
        var text: String
        var isError: Bool
    }

    private let session: URLSession
    private static let tokenKey = "device-token"
    private static let urlKey = "tbb-base-url"

    init(session: URLSession = .shared, loadStored: Bool = true) {
        self.session = session
        let stored = loadStored ? UserDefaults.standard.string(forKey: Self.urlKey).flatMap(URL.init(string:)) : nil
        baseURL = stored ?? APIClient.defaultBaseURL
        if loadStored {
            token = Keychain.get(Self.tokenKey)
            state = StateCache.load(AppState.self, name: "state.json")
            report = StateCache.load(Report.self, name: "report.json")
        }
    }

    var isPaired: Bool { token != nil }
    var client: APIClient? { token.map { APIClient(baseURL: baseURL, token: $0, session: session) } }

    // MARK: pairing

    func pair(baseURLString: String) async {
        guard let url = URL(string: baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme == "https" else {
            show("Enter the https address of your tbb-api function.", error: true)
            return
        }
        loading = true
        defer { loading = false }
        let newToken = Keychain.newToken()
        do {
            try await APIClient.pair(baseURL: url, token: newToken, session: session)
            Keychain.set(newToken, for: Self.tokenKey)
            UserDefaults.standard.set(url.absoluteString, forKey: Self.urlKey)
            baseURL = url
            token = newToken
            await refresh()
        } catch {
            show(error.localizedDescription, error: true)
        }
    }

    func unpair() {
        Keychain.set(nil, for: Self.tokenKey)
        StateCache.clear()
        token = nil
        state = nil
        report = nil
    }

    // MARK: loading

    func refresh() async {
        guard let client else { return }
        loading = true
        defer { loading = false }
        do {
            async let s = client.state()
            async let r = client.report()
            let (newState, newReport) = try await (s, r)
            apply(newState)
            report = newReport
            StateCache.save(newReport, name: "report.json")
        } catch {
            handle(error)
        }
    }

    func refreshQuietly() async {
        guard let client, !loading else { return }
        if let s = try? await client.state() { apply(s) }
    }

    private func apply(_ s: AppState) {
        state = s
        StateCache.save(s, name: "state.json")
    }

    // MARK: actions

    func post(_ draft: Draft, index: Int, text: String) async {
        guard let client else { return }
        do {
            let reply = try await client.post(draftID: draft.id, index: index, text: text)
            if let p = reply.post {
                if p.posted { show(p.dryRun == true ? "Dry run: logged, not sent to X." : "Posted to X.", error: false) }
                else { show(p.reason ?? "Queued; it will go out when pacing allows.", error: false) }
            }
            await refreshQuietly()
        } catch { handle(error) }
    }

    func save(_ draft: Draft, index: Int, text: String) async {
        guard let client else { return }
        do {
            try await client.save(draftID: draft.id, index: index, text: text)
            show("Saved. Auto-post will use this version.", error: false)
            await refreshQuietly()
        } catch { handle(error) }
    }

    func skip(_ draft: Draft) async {
        guard let client else { return }
        // Optimistic: drop it from the queue straight away.
        state?.queue.removeAll { $0.id == draft.id }
        do {
            try await client.skip(draftID: draft.id)
            await refreshQuietly()
        } catch { handle(error); await refreshQuietly() }
    }

    func compose(text: String, quoteURL: String?, postNow: Bool) async -> Bool {
        guard let client else { return false }
        do {
            let reply = try await client.compose(text: text, quoteURL: quoteURL, postNow: postNow)
            if let p = reply.post, !p.posted { show(p.reason ?? "Queued.", error: false) }
            else if postNow { show(reply.post?.dryRun == true ? "Dry run: logged, not sent to X." : "Posted to X.", error: false) }
            else { show("Added to the queue.", error: false) }
            await refreshQuietly()
            return true
        } catch {
            handle(error)
            return false
        }
    }

    func saveSettings(_ s: BotSettings) async -> Bool {
        guard let client else { return false }
        do {
            apply(try await client.saveSettings(s))
            show("Settings saved.", error: false)
            return true
        } catch {
            handle(error)
            return false
        }
    }

    func runNow() async {
        guard let client else { return }
        running = true
        defer { running = false }
        do {
            try await client.runNow()
            show("Cycle finished.", error: false)
            await refresh()
        } catch { handle(error) }
    }

    // MARK: helpers

    func show(_ text: String, error: Bool) {
        banner = Banner(text: text, isError: error)
    }

    private func handle(_ error: Error) {
        if error is CancellationError { return }
        if case APIError.unauthorized = error { unpair() }
        show(error.localizedDescription, error: true)
    }

    var pendingQueue: [Draft] { (state?.queue ?? []).sorted { ($0.autoPostAt ?? .distantFuture) < ($1.autoPostAt ?? .distantFuture) } }
}
