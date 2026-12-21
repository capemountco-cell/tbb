import SwiftUI

struct QueueView: View {
    @EnvironmentObject var model: AppModel
    @State private var composing = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 14) {
                    StatusHeader()
                    if model.pendingQueue.isEmpty {
                        EmptyQueue()
                    } else {
                        ForEach(model.pendingQueue) { draft in
                            DraftCard(draft: draft)
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .background(Theme.bg.ignoresSafeArea())
            .refreshable { await model.refresh() }
            .navigationTitle("Queue")
            .keyboardDismissable()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await model.runNow() }
                    } label: {
                        if model.running { ProgressView() } else { Label("Run now", systemImage: "arrow.triangle.2.circlepath") }
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(model.running)
                    .accessibilityLabel("Run a cycle now")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { composing = true } label: { Image(systemName: "square.and.pencil") }
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel("Write a post")
                }
            }
            .sheet(isPresented: $composing) { ComposeView() }
        }
    }
}

struct StatusHeader: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let s = model.state {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    if s.settings.paused { Pill(text: "Paused", color: Theme.amber) }
                    if s.settings.dryRun { Pill(text: "Dry run", color: Theme.accent) }
                    Pill(text: s.settings.autoPost ? "Auto-post on" : "Auto-post off", color: s.settings.autoPost ? Theme.green : Theme.muted)
                    Spacer()
                }
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(s.status.postsToday)/\(s.settings.maxPostsPerDay)")
                            .font(.system(.title, design: .rounded).weight(.bold).monospacedDigit())
                            .foregroundStyle(Theme.text)
                        Text("posts, last 24h").font(.footnote).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            Text(nextPostText(s, now: ctx.date))
                                .font(.system(.title3, design: .rounded).weight(.semibold).monospacedDigit())
                                .foregroundStyle(Theme.text)
                        }
                        Text("next post slot").font(.footnote).foregroundStyle(Theme.muted)
                    }
                }
                if !s.status.secrets.getxapi || !s.status.secrets.openai || (!s.status.secrets.xAuthToken && !s.settings.dryRun) {
                    Label("Some keys are missing on the server. See Settings → Server keys.", systemImage: "key.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.amber)
                }
                if s.settings.account.isEmpty {
                    Label("Set the X account to post as in Settings.", systemImage: "person.crop.circle.badge.exclamationmark")
                        .font(.footnote)
                        .foregroundStyle(Theme.amber)
                }
            }
            .card()
        }
    }

    private func nextPostText(_ s: AppState, now: Date) -> String {
        guard let at = s.status.nextPostAllowedAt else { return "Cap reached" }
        return at <= now ? "Ready" : Fmt.countdown(to: at, now: now)
    }
}

struct EmptyQueue: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "tray").font(.system(size: 34)).foregroundStyle(Theme.muted)
            Text("No drafts waiting").font(.headline).foregroundStyle(Theme.text)
            Text(emptyText).font(.subheadline).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
        .card()
    }

    private var emptyText: String {
        guard let s = model.state else { return "Pull to refresh." }
        if let last = s.settings.lastCollectAt {
            let next = last.addingTimeInterval(TimeInterval(s.settings.collectIntervalMinutes * 60))
            return "The bot scans X every \(s.settings.collectIntervalMinutes) min and drafts quote tweets for posts that are taking off. Next scan \(next > Date() ? "in " + Fmt.countdown(to: next) : "any minute")."
        }
        return "The first scan runs within 5 minutes once the server keys are set. Tap Run now to start it straight away."
    }
}

struct DraftCard: View {
    @EnvironmentObject var model: AppModel
    let draft: Draft
    @State private var selected: Int
    @State private var editing = false
    @State private var text: String
    @State private var busy = false

    init(draft: Draft) {
        self.draft = draft
        _selected = State(initialValue: draft.chosenIndex)
        _text = State(initialValue: draft.effectiveText)
    }

    private var length: Int { XText.weightedLength(text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            source
            if editing {
                editor
            } else {
                options
            }
            footer
        }
        .card(highlighted: draft.status == .approved)
    }

    @ViewBuilder private var source: some View {
        if draft.isManual {
            Label(draft.sourceUrl == nil ? "Your post" : "Your quote tweet", systemImage: "person.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.muted)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("@\(draft.sourceAuthor ?? "unknown")").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                    if let c = draft.sourceMetrics?.createdAt { Text("· \(Fmt.age(c))").font(.subheadline).foregroundStyle(Theme.muted) }
                    Spacer()
                    if let u = draft.sourceUrl.flatMap(URL.init(string:)) {
                        Link(destination: u) { Image(systemName: "arrow.up.right.square").font(.body) }
                            .frame(minWidth: 44, minHeight: 44)
                            .accessibilityLabel("Open the original post on X")
                    }
                }
                Text(draft.sourceText ?? "")
                    .font(.subheadline)
                    .foregroundStyle(Theme.muted)
                    .lineLimit(4)
                if let m = draft.sourceMetrics {
                    HStack(spacing: 14) {
                        Metric(symbol: "heart", value: m.likes ?? 0)
                        Metric(symbol: "arrow.2.squarepath", value: m.retweets ?? 0)
                        Metric(symbol: "quote.bubble", value: m.quotes ?? 0)
                        Metric(symbol: "eye", value: m.views ?? 0)
                    }
                }
            }
            .padding(12)
            .background(Theme.bg.opacity(0.6), in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(draft.options.enumerated()), id: \.offset) { i, opt in
                let isChosen = i == selected
                let shown = isChosen && draft.finalText != nil && i == draft.chosenIndex ? draft.effectiveText : opt.text
                Button {
                    selected = i
                    text = shown
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: isChosen ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(isChosen ? Theme.accent : Theme.muted)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(shown).font(.body).foregroundStyle(Theme.text).multilineTextAlignment(.leading)
                            if !opt.angle.isEmpty {
                                Text(opt.angle).font(.caption).foregroundStyle(Theme.muted)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                    .frame(minHeight: 44)
                    .background(isChosen ? Theme.accent.opacity(0.10) : Theme.cardRaised,
                                in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous)
                        .strokeBorder(isChosen ? Theme.accent : Theme.stroke))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
    }

    private var editor: some View {
        VStack(alignment: .trailing, spacing: 6) {
            TextEditor(text: $text)
                .scrollContentBackground(.hidden)
                .font(.body)
                .foregroundStyle(Theme.text)
                .frame(minHeight: 120)
                .padding(8)
                .background(Theme.cardRaised, in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous).strokeBorder(Theme.accent))
            Text("\(length)/\(XText.limit)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(length > XText.limit ? Theme.red : Theme.muted)
        }
    }

    private var footer: some View {
        VStack(spacing: 10) {
            HStack {
                countdown
                Spacer()
                Button(editing ? "Done" : "Edit") {
                    if editing {
                        Task {
                            busy = true
                            await model.save(draft, index: selected, text: text)
                            busy = false
                        }
                    }
                    editing.toggle()
                }
                .font(.subheadline.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
                .disabled(editing && !XText.isValid(text))
            }
            HStack(spacing: 10) {
                Button("Skip") {
                    Task { await model.skip(draft) }
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(busy)
                Button {
                    Task {
                        busy = true
                        await model.post(draft, index: selected, text: text)
                        busy = false
                        editing = false
                    }
                } label: {
                    if busy { ProgressView().tint(.white) } else { Text(model.state?.settings.dryRun == true ? "Post (dry run)" : "Post now") }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(busy || !XText.isValid(text) || draft.status == .posting)
            }
        }
    }

    @ViewBuilder private var countdown: some View {
        if draft.status == .approved {
            Label("Approved · posts at the next free slot", systemImage: "checkmark.seal").font(.footnote).foregroundStyle(Theme.green)
        } else if draft.status == .posting {
            Label("Posting…", systemImage: "paperplane").font(.footnote).foregroundStyle(Theme.accent)
        } else if model.state?.settings.autoPost == true, let at = draft.autoPostAt {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Label(at <= ctx.date ? "Auto-posting at the next free slot" : "Auto-posts in \(Fmt.countdown(to: at, now: ctx.date))",
                      systemImage: "timer")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Theme.amber)
            }
        } else {
            Label("Waiting for you", systemImage: "hand.raised").font(.footnote).foregroundStyle(Theme.muted)
        }
    }
}

struct ComposeView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var quote = ""
    @State private var busy = false

    private var quoteValid: Bool { quote.trimmingCharacters(in: .whitespaces).isEmpty || XText.normalizedQuoteURL(quote) != nil }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .trailing, spacing: 6) {
                        TextEditor(text: $text)
                            .scrollContentBackground(.hidden)
                            .font(.body)
                            .frame(minHeight: 160)
                            .padding(8)
                            .background(Theme.cardRaised, in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous).strokeBorder(Theme.stroke))
                        Text("\(XText.weightedLength(text))/\(XText.limit)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(XText.weightedLength(text) > XText.limit ? Theme.red : Theme.muted)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Quote a post (optional)").font(.subheadline.weight(.semibold))
                        TextField("https://x.com/user/status/…", text: $quote)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .padding(14)
                            .frame(minHeight: 48)
                            .background(Theme.cardRaised, in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous).strokeBorder(quoteValid ? Theme.stroke : Theme.red))
                        if !quoteValid { Text("Paste an x.com post link.").font(.caption).foregroundStyle(Theme.red) }
                    }
                    HStack(spacing: 10) {
                        Button("Add to queue") { submit(postNow: false) }
                            .buttonStyle(SecondaryButtonStyle())
                        Button("Post now") { submit(postNow: true) }
                            .buttonStyle(PrimaryButtonStyle())
                    }
                    .disabled(busy || !XText.isValid(text) || !quoteValid)
                }
                .padding()
            }
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("New post")
            .keyboardDismissable()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private func submit(postNow: Bool) {
        busy = true
        Task {
            let ok = await model.compose(text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                                         quoteURL: XText.normalizedQuoteURL(quote), postNow: postNow)
            busy = false
            if ok { dismiss() }
        }
    }
}
