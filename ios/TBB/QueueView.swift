import SwiftUI

/// One draft at a time: the post it answers, big option cards to pick from, and
/// Skip / Post now at the bottom where a thumb reaches them.
struct QueueView: View {
    @EnvironmentObject var model: AppModel
    @State private var composing = false
    @State private var frontID: String?
    @State private var selected = 0
    @State private var text = ""
    @State private var editing = false
    @State private var busy = false

    private var queue: [Draft] { model.pendingQueue }
    private var front: Draft? { queue.first { $0.id == frontID } ?? queue.first }
    private var rest: [Draft] { queue.filter { $0.id != front?.id } }

    var body: some View {
        Screen(trailing: {
            CircleIcon(symbol: "square.and.pencil", label: "Write a post") { composing = true }
        }, bottom: {
            if let d = front {
                BottomBar {
                    Button("Skip") { skip(d) }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(busy)
                    Button {
                        post(d)
                    } label: {
                        if busy { ProgressView().tint(.black) } else { Text(d.isReply ? "Post reply" : "Post now") }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(busy || !XText.isValid(text) || d.status == .posting)
                }
            }
        }) {
            header
            if let d = front {
                DraftCard(draft: d, selected: $selected, text: $text, editing: $editing, busy: busy) { save(d) }
                    .id(d.id)
                if !rest.isEmpty {
                    SectionLabel(text: "After this")
                    ForEach(rest) { r in
                        QueuedRow(draft: r) { withAnimation(.easeInOut(duration: 0.2)) { frontID = r.id } }
                    }
                }
            } else {
                EmptyQueue(composing: $composing)
            }
            Notices()
        }
        .sheet(isPresented: $composing) { ComposeView() }
        .onAppear { adopt(front) }
        .onChange(of: front?.id) { _, _ in adopt(front) }
    }

    @ViewBuilder private var header: some View {
        if let s = model.state {
            VStack(alignment: .leading, spacing: 8) {
                Eyebrow(text: "\(queue.count) waiting · " + (BotSettings.isUnlimited(s.settings.maxPostsPerDay) ? "\(s.status.postsToday) posted today" : "\(s.status.postsToday) of \(s.settings.maxPostsPerDay) posted today") + (s.settings.paused ? " · paused" : ""))
            }
            .padding(.top, 6)
        } else {
            Eyebrow(text: "Loading")
        }
    }

    private func headline(_ s: AppState, now: Date) -> (String, String) {
        guard let d = front else {
            if s.settings.paused { return ("The bot is paused.", "Turn it back on in Settings.") }
            return ("All caught up.", "New drafts land here.")
        }
        if d.isReply { return ("Your call", "on this reply.") }
        if s.settings.paused { return ("Paused.", "Nothing goes out on its own.") }
        guard let slot = s.status.nextPostAllowedAt else { return ("Daily cap reached.", "More tomorrow.") }
        var at = max(slot, now)
        if s.settings.autoPost, d.status == .pending, let auto = d.autoPostAt { at = max(at, auto) }
        if d.status == .approved || !s.settings.autoPost { at = max(slot, now) }
        if at.timeIntervalSince(now) < 60 { return ("Up next", "any minute.") }
        return ("Up next", "at \(at.formatted(date: .omitted, time: .shortened))")
    }

    private func adopt(_ d: Draft?) {
        guard let d else { return }
        selected = d.chosenIndex
        text = d.effectiveText
        editing = false
    }

    private func post(_ d: Draft) {
        busy = true
        hideKeyboard()
        Task {
            await model.post(d, index: selected, text: text)
            busy = false
            editing = false
        }
    }

    private func skip(_ d: Draft) {
        frontID = nil
        Task { await model.skip(d) }
    }

    private func save(_ d: Draft) {
        Task {
            busy = true
            await model.save(d, index: selected, text: text)
            busy = false
        }
    }
}

struct DraftCard: View {
    @EnvironmentObject var model: AppModel
    let draft: Draft
    @Binding var selected: Int
    @Binding var text: String
    @Binding var editing: Bool
    var busy: Bool
    var onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            source
            if editing { editor } else { options }
            footer
        }
        .glass(highlighted: draft.status == .approved)
    }

    private var campaign: Campaign? { draft.campaignId.flatMap { id in model.campaigns.first { $0.id == id } } }

    @ViewBuilder private var source: some View {
        if draft.isManual {
            Text(draft.sourceUrl == nil ? "Your post" : "Your quote tweet")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.muted)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if draft.isOriginal {
                    Chip(text: "Your own post · based on", color: Theme.amber)
                } else if draft.campaignId != nil {
                    HStack(spacing: 8) {
                        Chip(text: draft.isReply ? "Reply" : "Quote tweet")
                        if let c = campaign { Chip(text: "“\(c.keyword)”", color: Theme.amber) }
                    }
                }
                HStack(spacing: 6) {
                    Text("@\(draft.sourceAuthor ?? "unknown")")
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(meta).font(.system(size: 15)).foregroundStyle(Theme.muted).lineLimit(1)
                    Spacer(minLength: 0)
                    if let u = draft.sourceUrl.flatMap(URL.init(string:)) {
                        Link(destination: u) {
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Theme.muted)
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel(draft.isOriginal ? "Open the post this is based on" : "Open the original post on X")
                    }
                }
                .padding(.trailing, -10)
                .frame(minHeight: 32)
                Text(draft.sourceText ?? "")
                    .font(.system(size: 16))
                    .foregroundStyle(Color.white.opacity(0.7))
                    .lineLimit(5)
            }
        }
    }

    private var meta: String {
        var parts: [String] = []
        if let c = draft.sourceMetrics?.createdAt { parts.append(Fmt.age(c)) }
        if let l = draft.sourceMetrics?.likes, l > 0 { parts.append("\(Fmt.compact(l)) likes") }
        return parts.isEmpty ? "" : "· " + parts.joined(separator: " · ")
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(draft.options.enumerated()), id: \.offset) { i, opt in
                let isChosen = i == selected
                let shown = isChosen ? text : (i == draft.chosenIndex && draft.finalText != nil ? draft.effectiveText : opt.text)
                Button {
                    selected = i
                    text = i == draft.chosenIndex ? draft.effectiveText : opt.text
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        ZStack {
                            Circle().strokeBorder(isChosen ? Color.white : Theme.faint, lineWidth: 2).frame(width: 22, height: 22)
                            if isChosen { Circle().fill(Color.white).frame(width: 10, height: 10) }
                        }
                        .padding(.top, 1)
                        Text(shown)
                            .font(.system(size: 17))
                            .foregroundStyle(isChosen ? Theme.text : Color.white.opacity(0.8))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    .background(isChosen ? Color.white.opacity(0.08) : Color.clear,
                                in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous)
                        .strokeBorder(isChosen ? Color.white : Theme.hairline, lineWidth: isChosen ? 1.5 : 1))
                    .contentShape(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Option \(i + 1): \(shown)")
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
    }

    private var editor: some View {
        VStack(alignment: .trailing, spacing: 6) {
            TextEditor(text: $text)
                .scrollContentBackground(.hidden)
                .font(.system(size: 17))
                .foregroundStyle(Theme.text)
                .frame(minHeight: 140)
                .padding(10)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous).strokeBorder(Color.white, lineWidth: 1.5))
            Text("\(XText.weightedLength(text))/\(XText.limit)")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(XText.weightedLength(text) > XText.limit ? Theme.red : Theme.muted)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            countdown
            Spacer(minLength: 8)
            Button {
                if editing { onSave() }
                withAnimation(.easeInOut(duration: 0.2)) { editing.toggle() }
            } label: {
                Text(editing ? "Done" : "Edit")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 16)
                    .frame(minWidth: 64, minHeight: 44)
                    .background(Theme.glass, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.stroke))
            }
            .buttonStyle(.plain)
            .disabled(busy || (editing && !XText.isValid(text)))
        }
    }

    @ViewBuilder private var countdown: some View {
        Group {
            if draft.status == .approved {
                Label("Approved · goes out at the next free slot", systemImage: "checkmark.circle").foregroundStyle(Theme.green)
            } else if draft.status == .posting {
                Label("Posting…", systemImage: "paperplane").foregroundStyle(Theme.text)
            } else if draft.isReply {
                Label("Replies only go out when you tap Post", systemImage: "hand.tap").foregroundStyle(Theme.muted)
            } else if model.state?.settings.autoPost == true, let at = draft.autoPostAt {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Label(at <= ctx.date ? "Auto-posting at the next free slot" : "Auto-posts in \(Fmt.countdown(to: at, now: ctx.date)) if you don't",
                          systemImage: "clock")
                        .monospacedDigit()
                        .foregroundStyle(Theme.amber)
                }
            } else {
                Label("Waiting for you", systemImage: "hand.raised").foregroundStyle(Theme.muted)
            }
        }
        .font(.system(size: 14, weight: .medium))
        .lineLimit(2)
    }
}

/// A draft further down the queue. Tap it to bring it to the front.
struct QueuedRow: View {
    let draft: Draft
    var onTap: () -> Void
    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(draft.isManual ? "Your post" : "@\(draft.sourceAuthor ?? "unknown")" + (draft.isReply ? " · reply" : draft.isOriginal ? " · your own post" : ""))
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.muted)
                    Text(draft.effectiveText)
                        .font(.system(size: 16)).foregroundStyle(Theme.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.faint)
            }
            .frame(minHeight: 44)
            .glass()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows this draft first")
    }
}

/// Keys or account missing: said once, plainly, under the queue.
struct Notices: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        if let s = model.state {
            if !s.status.secrets.getxapi || !s.status.secrets.openai || !s.status.secrets.xAuthToken {
                Label("Some keys are missing on the server. See Settings, Server keys.", systemImage: "key")
                    .font(.system(size: 14)).foregroundStyle(Theme.amber)
            }
        }
    }
}

struct EmptyQueue: View {
    @EnvironmentObject var model: AppModel
    @Binding var composing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(emptyText).font(.system(size: 16)).foregroundStyle(Theme.muted)
            Button {
                Task { await model.runNow() }
            } label: {
                if model.running { ProgressView().tint(.black) } else { Text("Scan X now") }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(model.running)
            Button("Write a post yourself") { composing = true }
                .buttonStyle(SecondaryButtonStyle(fill: true))
        }
        .glass()
    }

    private var emptyText: String {
        guard let s = model.state else { return "Pull down to refresh." }
        if let last = s.settings.lastCollectAt {
            let next = last.addingTimeInterval(TimeInterval(s.settings.collectIntervalMinutes * 60))
            return "The bot scans X every \(s.settings.collectIntervalMinutes) min and writes posts for what's taking off. Next scan \(next > Date() ? "in " + Fmt.countdown(to: next) : "any minute")."
        }
        return "The first scan runs within 5 minutes once the server keys are set."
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
        SheetScreen(title: "New post", onClose: { dismiss() }, bottom: {
            BottomBar {
                Button("Add to queue") { submit(postNow: false) }
                    .buttonStyle(SecondaryButtonStyle())
                Button {
                    submit(postNow: true)
                } label: {
                    if busy { ProgressView().tint(.black) } else { Text("Post now") }
                }
                .buttonStyle(PrimaryButtonStyle())
            }
            .disabled(busy || !XText.isValid(text) || !quoteValid)
        }) {
            FieldLabel(text: "What do you want to say?")
            VStack(alignment: .trailing, spacing: 6) {
                TextEditor(text: $text)
                    .scrollContentBackground(.hidden)
                    .font(.system(size: 17))
                    .foregroundStyle(Theme.text)
                    .frame(minHeight: 160)
                    .padding(10)
                    .background(Theme.glass, in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous).strokeBorder(Theme.hairline))
                Text("\(XText.weightedLength(text))/\(XText.limit)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(XText.weightedLength(text) > XText.limit ? Theme.red : Theme.muted)
            }
            FieldLabel(text: "Quote a post", optional: true)
            GlassField(placeholder: "https://x.com/user/status/…", text: $quote, keyboard: .URL, plain: true)
            if !quoteValid { Text("Paste an x.com post link.").font(.footnote).foregroundStyle(Theme.red) }
        }
    }

    private func submit(postNow: Bool) {
        busy = true
        hideKeyboard()
        Task {
            let ok = await model.compose(text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                                         quoteURL: XText.normalizedQuoteURL(quote), postNow: postNow)
            busy = false
            if ok { dismiss() }
        }
    }
}

/// A full-height sheet: a back / close button, a centred title, a scrolling form and pinned actions.
struct SheetScreen<Content: View, Bottom: View>: View {
    var title: String
    var onClose: () -> Void
    var trailing: AnyView? = nil
    @ViewBuilder var bottom: () -> Bottom
    @ViewBuilder var content: () -> Content

    var body: some View {
        NavigationStack {
            // A plain column: header, scrolling content, pinned actions. Each part gets its own space.
            VStack(spacing: 0) {
                header
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) { content() }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Theme.side)
                        .padding(.top, 8)
                        .padding(.bottom, 24)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                bottom()
            }
            .background(Theme.bg.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .keyboardDismissable()
        }
        .presentationBackground(Theme.bg)
    }

    private var header: some View {
        ZStack {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .padding(.horizontal, 56)
            HStack {
                Button(action: onClose) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back")
                Spacer()
                if let trailing { trailing }
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 56)
    }
}

struct FieldLabel: View {
    var text: String
    var optional = false
    var body: some View {
        (Text(text).foregroundColor(Color.white.opacity(0.7)) + Text(optional ? "  optional" : "").foregroundColor(Theme.faint))
            .font(.system(size: 14, weight: .medium))
            .padding(.top, 10)
            .padding(.horizontal, 2)
    }
}
