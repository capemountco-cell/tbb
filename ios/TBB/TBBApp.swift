import SwiftUI
import UIKit

@main
struct TBBApp: App {
    @StateObject private var model = AppModel()

    init() {
        let nav = UINavigationBarAppearance()
        nav.configureWithOpaqueBackground()
        nav.backgroundColor = UIColor(Theme.bg)
        nav.shadowColor = .clear
        nav.titleTextAttributes = [.foregroundColor: UIColor(Theme.text)]
        nav.largeTitleTextAttributes = [.foregroundColor: UIColor(Theme.text)]
        UINavigationBar.appearance().standardAppearance = nav
        UINavigationBar.appearance().scrollEdgeAppearance = nav
        let tab = UITabBarAppearance()
        tab.configureWithOpaqueBackground()
        tab.backgroundColor = UIColor(Theme.bg)
        UITabBar.appearance().standardAppearance = tab
        UITabBar.appearance().scrollEdgeAppearance = tab
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if model.isPaired {
                MainTabs()
            } else {
                PairingView()
            }
        }
        .overlay(alignment: .top) { if !model.isPaired { StatusLine().padding(.top, 4) } }
        .task(id: model.isPaired) {
            guard model.isPaired else { return }
            await model.refresh()
            // Keep the queue and countdowns fresh while the app is open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                if phase == .active { await model.refreshQuietly() }
            }
        }
        .onChange(of: phase) { _, p in
            if p == .active { Task { await model.refreshQuietly() } }
        }
    }
}

struct MainTabs: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        TabView {
            QueueView()
                .tabItem { Label("Queue", systemImage: "quote.bubble") }
                .badge(model.state?.queue.count ?? 0)
            HistoryView()
                .tabItem { Label("Posted", systemImage: "clock.arrow.circlepath") }
            InsightsView()
                .tabItem { Label("Insights", systemImage: "chart.bar.xaxis") }
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
    }
}

/// The one-line status at the top of every screen: a coloured dot and a short label.
/// It shows the connection ("Updating", "Live · 3:29 PM", "Offline") and, for a few
/// seconds, the result of what you just did ("Posted to X", or what went wrong).
struct StatusLine: View {
    @EnvironmentObject var model: AppModel

    private var content: (color: Color, text: String) {
        if let b = model.banner { return (b.isError ? Theme.busy : Theme.green, b.text) }
        if model.running { return (Theme.accent, "Scanning X") }
        switch model.connection {
        case .updating: return (Theme.busy, "Updating")
        case .live(let at): return (Theme.live, "Live · \(at.formatted(date: .omitted, time: .shortened))")
        case .offline: return (Theme.muted, "Offline · tap to retry")
        }
    }

    var body: some View {
        let c = content
        HStack(spacing: 8) {
            Circle().fill(c.color).frame(width: 9, height: 9)
            Text(c.text)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(c.color)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .contentTransition(.opacity)
        }
        .frame(maxWidth: 280, minHeight: 44)
        .contentShape(Rectangle())
        .animation(.easeInOut(duration: 0.25), value: c.text)
        .onTapGesture {
            if model.banner != nil { model.banner = nil }
            else if model.connection == .offline { Task { await model.refresh() } }
        }
        .task(id: model.banner?.id) {
            guard let b = model.banner else { return }
            try? await Task.sleep(for: .seconds(b.isError ? 6 : 3))
            if model.banner?.id == b.id { model.banner = nil }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(model.banner != nil || model.connection == .offline ? .isButton : [])
    }
}

extension View {
    /// Puts the status line in the centre of the navigation bar.
    func statusLine() -> some View {
        toolbar { ToolbarItem(placement: .principal) { StatusLine() } }
    }
}

struct PairingView: View {
    @EnvironmentObject var model: AppModel
    @State private var url = APIClient.defaultBaseURL.absoluteString

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Image(systemName: "quote.bubble.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(Theme.accent)
                    .padding(.top, 48)
                Text("Connect your bot")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(Theme.text)
                Text("Tweet watches X around the clock, learns which quote tweets win, drafts new ones with OpenAI and posts them for you. Your keys stay on the server — this phone only gets a private pairing token.")
                    .font(.body)
                    .foregroundStyle(Theme.muted)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Bot address").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                    TextField("https://…/functions/v1/tbb-api", text: $url, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .font(.callout.monospaced())
                        .foregroundStyle(Theme.text)
                        .padding(14)
                        .frame(minHeight: 48)
                        .background(Theme.cardRaised, in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous).strokeBorder(Theme.stroke))
                }
                .card()
                Button {
                    Task { await model.pair(baseURLString: url) }
                } label: {
                    if model.loading { ProgressView().tint(.white) } else { Text("Pair this iPhone") }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(model.loading)
                Text("Only one device can be paired. The first device to pair owns the bot.")
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
            }
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.bg.ignoresSafeArea())
    }
}
