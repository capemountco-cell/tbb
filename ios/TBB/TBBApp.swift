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
        .overlay(alignment: .top) { BannerView() }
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

struct BannerView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        if let b = model.banner {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: b.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(b.isError ? Theme.red : Theme.green)
                Text(b.text).font(.subheadline).foregroundStyle(Theme.text)
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(Theme.cardRaised, in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous).strokeBorder(Theme.stroke))
            .padding(.horizontal)
            .transition(.move(edge: .top).combined(with: .opacity))
            .onTapGesture { model.banner = nil }
            .task(id: b.id) {
                try? await Task.sleep(for: .seconds(b.isError ? 6 : 3))
                withAnimation { if model.banner?.id == b.id { model.banner = nil } }
            }
            .accessibilityAddTraits(.isButton)
        }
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
