import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var draft: BotSettings?
    /// The server's settings when the form was last loaded; edits are compared against it.
    @State private var baseline: BotSettings?
    @State private var saving = false
    @State private var confirmUnpair = false
    @State private var newQuery = ""
    @State private var newAccount = ""

    private var dirty: Bool { draft != nil && draft != baseline }

    var body: some View {
        Screen(trailing: { EmptyView() }, bottom: {
            if dirty {
                BottomBar {
                    Button("Undo") { draft = baseline }
                        .buttonStyle(SecondaryButtonStyle())
                    Button {
                        guard let d = draft else { return }
                        saving = true
                        hideKeyboard()
                        Task {
                            if await model.saveSettings(d) { adopt(model.state?.settings) }
                            saving = false
                        }
                    } label: {
                        if saving { ProgressView().tint(.black) } else { Text("Save changes") }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(saving)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }) {
            VStack(alignment: .leading, spacing: 8) {
                Eyebrow(text: account.isEmpty ? "Account fills in after the first post" : "Posting as @\(account)")
            }
            .padding(.top, 6)
            if let binding = Binding($draft) {
                sections(binding)
            } else {
                Text("Loading…").foregroundStyle(Theme.muted)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: dirty)
        .onAppear { if draft == nil { adopt(model.state?.settings) } }
        .onChange(of: model.state?.settings) { _, new in
            // Adopt server values unless there are unsaved edits.
            if draft == nil || draft == baseline || draft == new { adopt(new) }
        }
    }

    private var account: String { model.state?.settings.account ?? "" }

    private func adopt(_ s: BotSettings?) {
        draft = s
        baseline = s
    }

    @ViewBuilder private func sections(_ s: Binding<BotSettings>) -> some View {
        SectionLabel(text: "Posting")
        VStack(spacing: 0) {
            ToggleRow(title: "Pause the bot", subtitle: s.wrappedValue.paused ? "Nothing goes out until you turn this off" : nil, isOn: s.paused)
            RowDivider()
            ToggleRow(title: "Auto-post if I don't act", isOn: s.autoPost)
            RowDivider()
            StepperRow(title: "Wait \(s.wrappedValue.approvalWindowMinutes) min for me", subtitle: "then the top option goes out",
                       value: s.approvalWindowMinutes, range: 0...720, step: 5)
                .disabled(!s.wrappedValue.autoPost)
                .opacity(s.wrappedValue.autoPost ? 1 : 0.4)
            RowDivider()
            // One step past 100 is "no daily limit" (stored as 1000, the server's ceiling).
            StepperRow(title: BotSettings.isUnlimited(s.wrappedValue.maxPostsPerDay) ? "No daily limit" : "Up to \(s.wrappedValue.maxPostsPerDay) posts a day",
                       subtitle: BotSettings.isUnlimited(s.wrappedValue.maxPostsPerDay) ? "posts as fast as drafts come in" : nil,
                       value: Binding(get: { BotSettings.isUnlimited(s.wrappedValue.maxPostsPerDay) ? 101 : s.wrappedValue.maxPostsPerDay },
                                      set: { s.wrappedValue.maxPostsPerDay = $0 > 100 ? BotSettings.unlimitedPosts : $0 }),
                       range: 1...101)
            RowDivider()
            StepperRow(title: "At least \(s.wrappedValue.minGapMinutes) min apart", subtitle: "spacing helps avoid X limits",
                       value: s.minGapMinutes, range: 5...240, step: 5)
        }
        .glass(padding: 0)

        SectionLabel(text: "What to watch")
        VStack(alignment: .leading, spacing: 12) {
            ChipList(items: s.watchQueries)
            AddRow(placeholder: "Add a search, like min_faves:2000 lang:en", text: $newQuery) {
                add(&s.wrappedValue.watchQueries, newQuery); newQuery = ""
            }
            Text("X searches. min_faves:, lang:, from: and -filter:links all work.")
                .font(.system(size: 13)).foregroundStyle(Theme.faint)
        }
        .glass()

        SectionLabel(text: "Accounts to learn from")
        VStack(alignment: .leading, spacing: 12) {
            ChipList(items: s.watchAccounts, prefix: "@")
            AddRow(placeholder: "Add a handle", text: $newAccount) {
                add(&s.wrappedValue.watchAccounts, newAccount.replacingOccurrences(of: "@", with: "")); newAccount = ""
            }
        }
        .glass()

        SectionLabel(text: "Your voice")
        GlassField(placeholder: "e.g. Short, confident, a little funny. Never preachy.", text: s.voice, axis: .vertical)
        Text("The writer follows this, along with what's working right now.")
            .font(.system(size: 13)).foregroundStyle(Theme.faint).padding(.horizontal, 2)

        SectionLabel(text: "Scanning")
        VStack(spacing: 0) {
            StepperRow(title: "Scan every \(s.wrappedValue.collectIntervalMinutes) min", subtitle: nil,
                       value: s.collectIntervalMinutes, range: 10...240, step: 5)
            RowDivider()
            StepperRow(title: "\(s.wrappedValue.draftsPerCycle) new drafts per scan", subtitle: nil, value: s.draftsPerCycle, range: 0...10)
            RowDivider()
            StepperRow(title: (s.wrappedValue.originalsPerDay ?? 0) == 0 ? "No own posts" : "\(s.wrappedValue.originalsPerDay ?? 0) own posts a day",
                       subtitle: "overseas news explained for Japanese fans",
                       value: Binding(get: { s.wrappedValue.originalsPerDay ?? 0 }, set: { s.wrappedValue.originalsPerDay = $0 }), range: 0...24)
            RowDivider()
            StepperRow(title: "Look inside \(s.wrappedValue.quoteDives) hot posts", subtitle: "reads their quote tweets", value: s.quoteDives, range: 0...10)
            RowDivider()
            StepperRow(title: "\(s.wrappedValue.dailyCallBudget) API calls a day", subtitle: "about $0.001 each",
                       value: s.dailyCallBudget, range: 100...20000, step: 100)
        }
        .glass(padding: 0)

        if let st = model.state?.status {
            SectionLabel(text: "Server keys")
            VStack(spacing: 0) {
                KeyRow(name: "TWITTER_GETXAPI_KEY", ok: st.secrets.getxapi)
                RowDivider()
                KeyRow(name: "TWITTER_OPENAI_API_KEY", ok: st.secrets.openai)
                RowDivider()
                KeyRow(name: "TWITTER_AUTH_TOKEN", ok: st.secrets.xAuthToken)
            }
            .glass(padding: 0)
            Text("Keys live only in Supabase, never on this phone.")
                .font(.system(size: 13)).foregroundStyle(Theme.faint).padding(.horizontal, 2)

            SectionLabel(text: "Activity")
            VStack(spacing: 0) {
                InfoRow(title: "API calls today", value: "\(st.callsToday) of \(model.state?.settings.dailyCallBudget ?? 0)")
                if let last = model.state?.settings.lastCollectAt {
                    RowDivider()
                    InfoRow(title: "Last scan", value: "\(Fmt.age(last)) ago")
                }
                ForEach(st.runs.prefix(6)) { run in
                    RowDivider()
                    HStack(alignment: .top, spacing: 10) {
                        Circle().fill(run.isError ? Theme.red : Theme.green).frame(width: 8, height: 8).padding(.top, 6)
                        Text(run.headline).font(.system(size: 15)).foregroundStyle(Theme.text).lineLimit(3)
                        Spacer()
                        Text(Fmt.age(run.ts)).font(.system(size: 14)).foregroundStyle(Theme.muted)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(minHeight: 48)
                }
            }
            .glass(padding: 0)
            Button {
                Task { await model.runNow() }
            } label: {
                if model.running { ProgressView().tint(.white) } else { Text("Scan X now") }
            }
            .buttonStyle(SecondaryButtonStyle(fill: true))
            .disabled(model.running)
        }

        SectionLabel(text: "This iPhone")
        VStack(spacing: 0) {
            InfoRow(title: "App version", value: AppInfo.version)
            RowDivider()
            InfoRow(title: "Server", value: model.baseURL.host ?? "")
            RowDivider()
            Button {
                confirmUnpair = true
            } label: {
                Text("Unpair this iPhone")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.red)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                    .padding(.horizontal, 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .confirmationDialog("Unpair this iPhone?", isPresented: $confirmUnpair, titleVisibility: .visible) {
                Button("Unpair", role: .destructive) { model.unpair() }
            } message: {
                Text("The bot keeps running. To pair again, the 'app' row in tbb_auth must be deleted in Supabase first.")
            }
        }
        .glass(padding: 0)
    }

    private func add(_ list: inout [String], _ raw: String) {
        let v = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !v.isEmpty, !list.contains(v) else { return }
        list.append(v)
    }
}

/// Wrapping chips, each with a 44 pt remove button.
struct ChipList: View {
    @Binding var items: [String]
    var prefix = ""

    var body: some View {
        if items.isEmpty {
            Text("Nothing yet.").font(.system(size: 15)).foregroundStyle(Theme.muted)
        } else {
            FlowLayout(spacing: 8) {
                ForEach(items, id: \.self) { item in
                    HStack(spacing: 2) {
                        Text(prefix + item).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                            .padding(.leading, 14)
                        Button {
                            items.removeAll { $0 == item }
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.muted)
                                .frame(width: 36, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(item)")
                    }
                    .frame(minHeight: 44)
                    .background(Theme.glass, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.stroke))
                }
            }
        }
    }
}

struct AddRow: View {
    var placeholder: String
    @Binding var text: String
    var onAdd: () -> Void
    private var empty: Bool { text.trimmingCharacters(in: .whitespaces).isEmpty }
    var body: some View {
        HStack(spacing: 8) {
            TextField("", text: $text, prompt: Text(placeholder).foregroundColor(Theme.faint))
                .font(.system(size: 15))
                .foregroundStyle(Theme.text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit { if !empty { onAdd() } }
                .padding(.horizontal, 14)
                .frame(minHeight: 48)
                .background(Theme.glass, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.hairline))
            Button(action: onAdd) {
                Image(systemName: "plus").font(.system(size: 17, weight: .bold)).foregroundStyle(.black)
                    .frame(width: 48, height: 48)
                    .background(Color.white.opacity(empty ? 0.35 : 1), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(empty)
            .accessibilityLabel("Add")
        }
    }
}

struct InfoRow: View {
    var title: String
    var value: String
    var body: some View {
        HStack {
            Text(title).font(.system(size: 16)).foregroundStyle(Theme.text)
            Spacer()
            Text(value).font(.system(size: 15)).foregroundStyle(Theme.muted).lineLimit(1)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
    }
}

struct KeyRow: View {
    let name: String
    let ok: Bool
    var body: some View {
        HStack {
            Text(name).font(.system(size: 13).monospaced()).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.8)
            Spacer()
            HStack(spacing: 6) {
                Circle().fill(ok ? Theme.green : Theme.red).frame(width: 8, height: 8)
                Text(ok ? "Set" : "Missing")
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(ok ? Theme.green : Theme.red)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
    }
}

/// Lays children out left to right, wrapping onto new lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.indices {
                let size = subviews[i].sizeThatFits(.init(width: bounds.width, height: nil))
                let w = min(size.width, bounds.width)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: .init(width: w, height: size.height))
                x += w + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for (i, v) in subviews.enumerated() {
            let s = v.sizeThatFits(.init(width: width, height: nil))
            let w = min(s.width, width)
            if !current.indices.isEmpty && current.width + spacing + w > width {
                rows.append(current)
                current = Row()
            }
            current.width += (current.indices.isEmpty ? 0 : spacing) + w
            current.height = max(current.height, s.height)
            current.indices.append(i)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

enum AppInfo {
    /// "1.0.42 (42)": marketing version and build number, both set from the CI run number.
    static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}
