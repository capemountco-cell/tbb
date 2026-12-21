import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var draft: BotSettings?
    @State private var saving = false
    @State private var confirmUnpair = false
    @State private var confirmLive = false

    var body: some View {
        NavigationStack {
            Form {
                if let binding = Binding($draft) {
                    sections(binding)
                } else {
                    Text("Loading…").foregroundStyle(Theme.muted)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("Settings")
            .keyboardDismissable()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        guard let d = draft else { return }
                        saving = true
                        Task {
                            _ = await model.saveSettings(d)
                            saving = false
                        }
                    } label: {
                        if saving { ProgressView() } else { Text("Save").bold() }
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(saving || draft == nil || draft == model.state?.settings)
                }
            }
            .onAppear { if draft == nil { adopt(model.state?.settings) } }
            .onChange(of: model.state?.settings) { _, new in
                // Adopt server values unless there are unsaved edits.
                if draft == nil || draft == baseline || draft == new { adopt(new) }
            }
            .refreshable { await model.refresh(); adopt(model.state?.settings) }
        }
    }

    /// The server's settings when the form was last loaded; edits are compared against it.
    @State private var baseline: BotSettings?

    private func adopt(_ s: BotSettings?) {
        draft = s
        baseline = s
    }

    @ViewBuilder private func sections(_ s: Binding<BotSettings>) -> some View {
        Section {
            HStack {
                Text("@").foregroundStyle(Theme.muted)
                TextField("filled in after the first real post", text: s.account)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .frame(minHeight: 44)
        } header: { Text("X account to post as") } footer: {
            Text("Leave it empty and the bot fills it in from its first real post. If it doesn't match the account the auth_token secret posts as, you'll see a warning under Activity.")
        }

        Section {
            Toggle("Pause the bot", isOn: s.paused).frame(minHeight: 44)
            Toggle("Dry run (don't send to X)", isOn: Binding(
                get: { s.wrappedValue.dryRun },
                set: { newValue in
                    if !newValue { confirmLive = true } else { s.wrappedValue.dryRun = true }
                }))
                .frame(minHeight: 44)
                .confirmationDialog("Post to X for real?", isPresented: $confirmLive, titleVisibility: .visible) {
                    Button("Go live") { s.wrappedValue.dryRun = false }
                    Button("Stay in dry run", role: .cancel) {}
                } message: {
                    Text("Drafts will be posted to @\(s.wrappedValue.account) automatically. Tap Save to apply.")
                }
            Toggle("Auto-post if I don't respond", isOn: s.autoPost).frame(minHeight: 44)
            Stepper("Wait \(s.wrappedValue.approvalWindowMinutes) min for me", value: s.approvalWindowMinutes, in: 0...720, step: 5)
                .frame(minHeight: 44)
                .disabled(!s.wrappedValue.autoPost)
        } header: { Text("Posting") } footer: {
            Text("Each draft waits for you. If you don't post, edit or skip it in time, the best option is posted automatically.")
        }

        Section {
            Stepper("Up to \(s.wrappedValue.maxPostsPerDay) posts a day", value: s.maxPostsPerDay, in: 1...100).frame(minHeight: 44)
            Stepper("At least \(s.wrappedValue.minGapMinutes) min apart", value: s.minGapMinutes, in: 5...240, step: 5).frame(minHeight: 44)
            Stepper("\(s.wrappedValue.draftsPerCycle) new drafts per scan", value: s.draftsPerCycle, in: 0...10).frame(minHeight: 44)
            Stepper("Scan every \(s.wrappedValue.collectIntervalMinutes) min", value: s.collectIntervalMinutes, in: 10...240, step: 5).frame(minHeight: 44)
        } header: { Text("Volume") } footer: {
            Text("More posts means more reach but a higher chance X limits the account. Spacing posts out helps.")
        }

        Section {
            ListEditor(items: s.watchQueries, placeholder: "AI agents min_faves:200 lang:en")
        } header: { Text("Topics to watch") } footer: {
            Text("X search queries. Operators like min_faves:, lang:, from: work.")
        }

        Section {
            ListEditor(items: s.watchAccounts, placeholder: "handle", prefix: "@")
        } header: { Text("Accounts to learn from") }

        Section {
            TextField("e.g. Short, confident, a little funny. Tech and startups. Never preachy.", text: s.voice, axis: .vertical)
                .lineLimit(3...8)
                .frame(minHeight: 44)
        } header: { Text("Your voice") } footer: {
            Text("OpenAI follows this when it writes drafts, along with what's working in your niche.")
        }

        Section {
            HStack {
                Text("OpenAI model")
                Spacer()
                TextField("gpt-5-mini", text: s.openaiModel)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(Theme.muted)
            }
            .frame(minHeight: 44)
            Stepper("Dive into \(s.wrappedValue.quoteDives) hot posts' quotes", value: s.quoteDives, in: 0...10).frame(minHeight: 44)
            Stepper("Budget: \(s.wrappedValue.dailyCallBudget) API calls/day", value: s.dailyCallBudget, in: 100...20000, step: 100).frame(minHeight: 44)
        } header: { Text("Advanced") } footer: {
            Text("If the model is retired the server switches to the newest available mini model by itself. GetXAPI charges about $0.001 per read.")
        }

        if let st = model.state?.status {
            Section {
                KeyRow(name: "TWITTER_GETXAPI_KEY", ok: st.secrets.getxapi)
                KeyRow(name: "TWITTER_OPENAI_API_KEY", ok: st.secrets.openai)
                KeyRow(name: "TWITTER_AUTH_TOKEN", ok: st.secrets.xAuthToken)
            } header: { Text("Server keys") } footer: {
                Text("Keys live only in Supabase (fillsign → Edge Functions → Secrets), never on this phone.")
            }

            Section {
                LabeledContent("API calls today", value: "\(st.callsToday) / \(model.state?.settings.dailyCallBudget ?? 0)")
                    .frame(minHeight: 44)
                if let last = model.state?.settings.lastCollectAt {
                    LabeledContent("Last scan", value: "\(Fmt.age(last)) ago").frame(minHeight: 44)
                }
                ForEach(st.runs.prefix(6)) { run in
                    HStack(alignment: .top) {
                        Image(systemName: run.isError ? "exclamationmark.circle" : "checkmark.circle")
                            .foregroundStyle(run.isError ? Theme.red : Theme.green)
                        Text(run.headline).font(.footnote).lineLimit(3)
                        Spacer()
                        Text(Fmt.age(run.ts)).font(.footnote).foregroundStyle(Theme.muted)
                    }
                    .frame(minHeight: 44)
                }
            } header: { Text("Activity") }
        }

        Section {
            LabeledContent("Server", value: model.baseURL.host ?? "")
                .frame(minHeight: 44)
            LabeledContent("App version", value: AppInfo.version)
                .frame(minHeight: 44)
            Button("Unpair this iPhone", role: .destructive) { confirmUnpair = true }
                .frame(minHeight: 44)
                .confirmationDialog("Unpair this iPhone?", isPresented: $confirmUnpair, titleVisibility: .visible) {
                    Button("Unpair", role: .destructive) { model.unpair() }
                } message: {
                    Text("The bot keeps running. To pair again, the 'app' row in tbb_auth must be deleted in Supabase first.")
                }
        }
    }
}

struct KeyRow: View {
    let name: String
    let ok: Bool
    var body: some View {
        HStack {
            Text(name).font(.footnote.monospaced())
            Spacer()
            Label(ok ? "Set" : "Missing", systemImage: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ok ? Theme.green : Theme.red)
        }
        .frame(minHeight: 44)
    }
}

struct ListEditor: View {
    @Binding var items: [String]
    var placeholder: String
    var prefix: String
    @State private var newItem = ""

    init(items: Binding<[String]>, placeholder: String, prefix: String = "") {
        _items = items
        self.placeholder = placeholder
        self.prefix = prefix
    }

    var body: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { i, item in
            HStack {
                Text(prefix + item).font(.callout)
                Spacer()
                Button {
                    items.remove(at: i)
                } label: {
                    Image(systemName: "minus.circle.fill").foregroundStyle(Theme.red)
                }
                .buttonStyle(.plain)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("Remove \(item)")
            }
        }
        HStack {
            TextField(placeholder, text: $newItem)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit(add)
            Button(action: add) { Image(systemName: "plus.circle.fill") }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accent)
                .frame(minWidth: 44, minHeight: 44)
                .disabled(newItem.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityLabel("Add")
        }
    }

    private func add() {
        var v = newItem.trimmingCharacters(in: .whitespacesAndNewlines)
        if prefix == "@" { v = v.replacingOccurrences(of: "@", with: "") }
        guard !v.isEmpty, !items.contains(v) else { return }
        items.append(v)
        newItem = ""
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
