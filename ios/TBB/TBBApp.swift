import SwiftUI
import UIKit

@main
struct TBBApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .tint(.white)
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
        .background(Theme.bg.ignoresSafeArea())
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

// MARK: - Tabs

enum AppTab: String, CaseIterable, Identifiable {
    case queue = "Queue", campaigns = "Campaigns", posted = "Posted", insights = "Insights", settings = "Settings"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .queue: return "text.bubble"
        case .campaigns: return "scope"
        case .posted: return "clock"
        case .insights: return "chart.bar"
        case .settings: return "slider.horizontal.3"
        }
    }
}

struct MainTabs: View {
    @EnvironmentObject var model: AppModel
    @State private var tab: AppTab = .queue

    var body: some View {
        // A plain column, so each screen (and its pinned buttons) ends above the tab bar.
        VStack(spacing: 0) {
            ZStack {
                switch tab {
                case .queue: QueueView()
                case .campaigns: CampaignsView()
                case .posted: HistoryView()
                case .insights: InsightsView()
                case .settings: SettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            TabBar(tab: $tab, badge: model.state?.queue.count ?? 0)
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }
}

struct TabBar: View {
    @Binding var tab: AppTab
    var badge: Int

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases) { t in
                Button {
                    tab = t
                } label: {
                    // Icons only: every icon sits in the same 28 pt box so they line up,
                    // with a small dot under the one you're on.
                    VStack(spacing: 6) {
                        Image(systemName: t.symbol)
                            .font(.system(size: 22, weight: tab == t ? .semibold : .regular))
                            .frame(width: 28, height: 28)
                            .overlay(alignment: .topTrailing) {
                                if t == .queue, badge > 0 {
                                    Text("\(badge)")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 5)
                                        .frame(minWidth: 18, minHeight: 18)
                                        .background(Theme.amber, in: Capsule())
                                        .offset(x: 12, y: -6)
                                }
                            }
                        Circle().fill(tab == t ? Theme.text : Color.clear).frame(width: 4, height: 4)
                    }
                    .foregroundStyle(tab == t ? Theme.text : Theme.muted)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(t.rawValue + (t == .queue && badge > 0 ? ", \(badge) waiting" : ""))
                .accessibilityAddTraits(tab == t ? .isSelected : [])
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 8)
        .background(Theme.bg.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }
}

// MARK: - Screen scaffold

/// Every main screen: the top bar (wordmark, status line, round buttons), a scrolling
/// column of content, and an optional action pinned above the tab bar.
struct Screen<Content: View, Trailing: View, Bottom: View>: View {
    @EnvironmentObject var model: AppModel
    var refreshable = true
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var bottom: () -> Bottom
    @ViewBuilder var content: () -> Content

    var body: some View {
        NavigationStack {
            // Top bar, scrolling content, pinned actions: stacked, never overlapping.
            VStack(spacing: 0) {
                TopBar(trailing: trailing)
                scroll.frame(maxWidth: .infinity, maxHeight: .infinity)
                bottom()
            }
            .background(Theme.bg.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .keyboardDismissable()
        }
    }

    private var scroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.side)
                .padding(.top, 8)
                .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .refreshable { if refreshable { await model.refresh() } }
    }
}

extension Screen where Bottom == EmptyView {
    init(refreshable: Bool = true, @ViewBuilder trailing: @escaping () -> Trailing, @ViewBuilder content: @escaping () -> Content) {
        self.init(refreshable: refreshable, trailing: trailing, bottom: { EmptyView() }, content: content)
    }
}

/// The pinned action area above the tab bar: one or two pills on black.
struct BottomBar<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        HStack(spacing: 10) { content() }
            .padding(.horizontal, Theme.side)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .background(Theme.bg)
            .overlay(alignment: .top) {
                LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: 24).offset(y: -24).allowsHitTesting(false)
            }
    }
}

struct TopBar<Trailing: View>: View {
    @EnvironmentObject var model: AppModel
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 8) {
            Wordmark()
            Spacer(minLength: 4)
            StatusLine()
            Spacer(minLength: 4)
            HStack(spacing: 8) {
                trailing()
                RefreshButton()
            }
        }
        .padding(.horizontal, Theme.side)
        .frame(minHeight: 60)
        .background(Theme.bg.ignoresSafeArea(edges: .top))
    }
}

struct Wordmark: View {
    var body: some View {
        Text("TWEET")
            .font(.system(size: 14, weight: .heavy))
            .tracking(1)
            .foregroundStyle(.black)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 3))
            .accessibilityLabel("Tweet")
    }
}

struct RefreshButton: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Button {
            Task { await model.refresh() }
        } label: {
            Group {
                if model.loading { ProgressView().tint(.white) }
                else { Image(systemName: "arrow.clockwise").font(.system(size: 17, weight: .semibold)) }
            }
            .foregroundStyle(Theme.text)
            .frame(width: 44, height: 44)
            .background(Theme.glass, in: Circle())
            .overlay(Circle().strokeBorder(Theme.hairline))
        }
        .buttonStyle(.plain)
        .disabled(model.loading)
        .accessibilityLabel("Refresh")
    }
}

/// The one-line status at the top: a coloured dot and a short label.
/// "Updating" while it loads, "Live · 3:29 PM" for one second once it has loaded,
/// then nothing. "Offline" stays until it reconnects. After an action, its result
/// ("Posted to X", or what went wrong) shows for a few seconds.
struct StatusLine: View {
    @EnvironmentObject var model: AppModel
    @State private var flash: UUID?

    private var content: (color: Color, text: String)? {
        if let b = model.banner { return (b.isError ? Theme.busy : Theme.green, b.text) }
        if model.running { return (Theme.text, "Scanning X") }
        switch model.connection {
        case .updating: return (Theme.busy, "Updating")
        case .live(let at): return flash == nil ? nil : (Theme.live, "Live · \(at.formatted(date: .omitted, time: .shortened))")
        case .offline: return (Theme.muted, "Offline · tap to retry")
        }
    }

    var body: some View {
        Group {
            if let c = content {
                HStack(spacing: 8) {
                    Circle().fill(c.color).frame(width: 8, height: 8)
                    Text(c.text)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(c.color)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                        .multilineTextAlignment(.leading)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .onTapGesture {
                    if model.banner != nil { model.banner = nil }
                    else if model.connection == .offline { Task { await model.refresh() } }
                }
                .transition(.opacity)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(model.banner != nil || model.connection == .offline ? .isButton : [])
            } else {
                Color.clear.frame(width: 1, height: 44).accessibilityHidden(true)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: content?.text)
        .onChange(of: model.connection) { old, new in
            if case .live = new, !old.isLive { flash = UUID() }
        }
        .task(id: flash) {
            guard flash != nil else { return }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { flash = nil }
        }
        .task(id: model.banner?.id) {
            guard let b = model.banner else { return }
            try? await Task.sleep(for: .seconds(b.isError ? 6 : 3))
            if model.banner?.id == b.id { model.banner = nil }
        }
    }
}

extension AppModel.Connection {
    var isLive: Bool { if case .live = self { return true }; return false }
}

// MARK: - Pairing

struct PairingView: View {
    @EnvironmentObject var model: AppModel
    @State private var url = APIClient.defaultBaseURL.absoluteString

    var body: some View {
        NavigationStack {
            form.toolbar(.hidden, for: .navigationBar)
        }
    }

    private var form: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack { Wordmark(); Spacer(); StatusLine() }
                    .frame(minHeight: 60)
                Spacer(minLength: 40)
                Eyebrow(text: "Your X account, on autopilot")
                Headline(lead: "Post what works.", tail: "Even while you sleep.")
                Text("Tweet watches X around the clock, learns which posts win, writes new ones and posts them for you. Your keys stay on the server. This phone only gets a private pairing token.")
                    .font(.system(size: 16))
                    .foregroundStyle(Theme.muted)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Bot address").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.muted)
                    GlassField(placeholder: "https://…/functions/v1/tbb-api", text: $url, keyboard: .URL, plain: true, axis: .vertical)
                        .font(.callout.monospaced())
                }
                .padding(.top, 8)
                Button {
                    Task { await model.pair(baseURLString: url) }
                } label: {
                    if model.loading { ProgressView().tint(.black) } else { Text("Pair this iPhone") }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(model.loading)
                Text("Only one device can be paired. The first device to pair owns the bot.")
                    .font(.footnote)
                    .foregroundStyle(Theme.faint)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, Theme.side)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .keyboardDismissable()
        .background(Theme.bg.ignoresSafeArea())
    }
}
