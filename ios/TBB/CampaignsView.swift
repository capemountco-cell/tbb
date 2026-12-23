import SwiftUI

/// Keyword campaigns: give a keyword and a link, and the bot finds posts that mention the
/// keyword and joins in with a post about the link.
struct CampaignsView: View {
    @EnvironmentObject var model: AppModel
    @State private var editing: EditTarget?

    enum EditTarget: Identifiable {
        case new, existing(Campaign)
        var id: String { if case .existing(let c) = self { return c.id }; return "new" }
    }

    var body: some View {
        Screen(trailing: { EmptyView() }, bottom: {
            BottomBar {
                Button {
                    editing = .new
                } label: {
                    Label("New campaign", systemImage: "plus")
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        }) {
            Eyebrow(text: "Campaigns · \(model.campaigns.count)")
                .padding(.top, 6)
            ForEach(model.campaigns) { c in
                CampaignCard(campaign: c) { editing = .existing(c) }
            }
        }
        .sheet(item: $editing) { target in
            switch target {
            case .new: CampaignEditor(campaign: nil)
            case .existing(let c): CampaignDetail(campaignID: c.id)
            }
        }
    }
}

struct CampaignCard: View {
    @EnvironmentObject var model: AppModel
    let campaign: Campaign
    var onEdit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Button(action: onEdit) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("“\(campaign.keyword)”")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(Theme.text)
                            .multilineTextAlignment(.leading)
                        Text(campaign.shortURL)
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open campaign \(campaign.keyword)")
                GlassToggle(isOn: Binding(
                    get: { campaign.enabled },
                    set: { on in Task { await model.setCampaign(campaign, enabled: on) } }
                ), label: "Campaign \(campaign.keyword) on")
            }
            HStack(spacing: 8) {
                Chip(text: campaign.mode == .quote ? "Quote tweets" : "Replies · you approve each")
                if campaign.enabled {
                    Chip(text: "\(campaign.postedToday ?? 0) of \(campaign.perDay) today", color: Theme.amber)
                } else {
                    Chip(text: "Paused", color: Theme.muted)
                }
            }
            Button(action: onEdit) {
                Text(detail)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
        }
        .glass()
    }

    private var detail: String {
        if let m = campaign.lastMatch, let t = m.text {
            let snippet = t.count > 90 ? String(t.prefix(90)) + "…" : t
            let when = m.at.map { Fmt.age($0) == "now" ? "just now" : "\(Fmt.age($0)) ago" } ?? ""
            let status: String
            switch m.status {
            case "posted": status = "Posted."
            case "pending", "approved": status = "Its draft is in your Queue."
            case "skipped": status = "Skipped as off topic."
            default: status = ""
            }
            return "Latest match: @\(m.author ?? "someone"), “\(snippet)”, \(when). \(status)"
        }
        if !campaign.enabled { return "Turn it on and the bot starts looking within 30 minutes." }
        if campaign.mode == .reply { return "Replies only go out after you tap Post, so nobody gets a link they didn't ask for." }
        return "Looking for posts about \(campaign.keyword). Matches show up in your Queue."
    }
}

struct CampaignEditor: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let campaign: Campaign?
    @State private var input: CampaignInput
    @State private var busy = false
    @State private var confirmDelete = false
    @State private var triedSave = false

    init(campaign: Campaign?) {
        self.campaign = campaign
        _input = State(initialValue: campaign.map(CampaignInput.init) ?? CampaignInput())
    }

    var body: some View {
        SheetScreen(title: campaign == nil ? "New campaign" : "Edit campaign", onClose: { dismiss() }, bottom: {
            BottomBar {
                Button {
                    save()
                } label: {
                    if busy { ProgressView().tint(.black) } else { Text(campaign == nil ? "Start campaign" : "Save campaign") }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(busy)
            }
        }) {
            FieldLabel(text: "Keyword to watch")
            GlassField(placeholder: "Flipagram", text: $input.keyword, plain: true)
            if triedSave && input.trimmedKeyword.isEmpty {
                Text("Enter a keyword.").font(.footnote).foregroundStyle(Theme.red)
            }

            FieldLabel(text: "Your link")
            GlassField(placeholder: "https://flipagram.com", text: $input.url, keyboard: .URL, plain: true)
            if triedSave && input.normalizedURL == nil {
                Text("Enter a full link, like https://example.com").font(.footnote).foregroundStyle(Theme.red)
            }

            FieldLabel(text: "How to join in")
            ModePicker(mode: $input.mode)
            Text(input.mode == .quote
                 ? "Posts on your own timeline, quoting the match. Goes out by itself after \(model.state?.settings.approvalWindowMinutes ?? 30) min, like other drafts."
                 : "Replies under the match. Always waits for your tap: unasked links in strangers' replies are what X treats as spam.")
                .font(.system(size: 14))
                .foregroundStyle(Theme.muted)
                .padding(.horizontal, 2)

            StepperRow(title: "Up to \(input.perDay) a day", subtitle: "at least 1 hour apart", value: $input.perDay, range: 1...10)
                .glass(padding: 0)
                .padding(.top, 6)

            FieldLabel(text: "What should posts say about it?", optional: true)
            GlassField(placeholder: "Free app that turns photos into music slideshows", text: $input.pitch, axis: .vertical)

            if let c = campaign {
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Text("Delete campaign")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.red)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 12)
                .confirmationDialog("Delete “\(c.keyword)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Delete campaign", role: .destructive) {
                        Task { if await model.deleteCampaign(c) { dismiss() } }
                    }
                } message: {
                    Text("Its drafts still waiting in your Queue are skipped. Posts already on X stay up.")
                }
            }
        }
    }

    private func save() {
        triedSave = true
        guard input.isValid else { return }
        busy = true
        hideKeyboard()
        Task {
            let ok = await model.saveCampaign(input, id: campaign?.id)
            busy = false
            if ok { dismiss() }
        }
    }
}

/// Quote tweet / Reply: a two-part control with a white thumb on the chosen side.
struct ModePicker: View {
    @Binding var mode: CampaignMode
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 4) {
            ForEach(CampaignMode.allCases) { m in
                Button {
                    withAnimation(.spring(duration: 0.25)) { mode = m }
                } label: {
                    Text(m.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(mode == m ? Color.black : Theme.text)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background {
                            if mode == m {
                                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white)
                                    .matchedGeometryEffect(id: "thumb", in: ns)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(mode == m ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Theme.glass, in: RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous).strokeBorder(Theme.hairline))
    }
}

/// Tapping a campaign: the posts it found and what it wrote for each, newest first.
/// Waiting drafts can be posted or skipped right here. Edit sits top right.
struct CampaignDetail: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let campaignID: String
    @State private var editing = false

    private var campaign: Campaign? { model.campaigns.first { $0.id == campaignID } }
    private var waiting: [Draft] {
        (model.state?.queue ?? []).filter { $0.campaignId == campaignID }.sorted { $0.createdAt > $1.createdAt }
    }
    private var done: [Draft] {
        (model.state?.history ?? []).filter { $0.campaignId == campaignID }.sorted { ($0.postedAt ?? $0.createdAt) > ($1.postedAt ?? $1.createdAt) }
    }

    var body: some View {
        SheetScreen(title: campaign.map { "“\($0.keyword)”" } ?? "Campaign", onClose: { dismiss() },
                    trailing: AnyView(
                        Button { editing = true } label: {
                            Text("Edit")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Theme.text)
                                .padding(.horizontal, 16)
                                .frame(minHeight: 44)
                                .background(Theme.glass, in: Capsule())
                                .overlay(Capsule().strokeBorder(Theme.stroke))
                        }
                        .buttonStyle(.plain)
                        .disabled(campaign == nil)
                    ),
                    bottom: { EmptyView() }) {
            if let c = campaign {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(c.shortURL).font(.system(size: 15)).foregroundStyle(Theme.muted).lineLimit(1)
                        HStack(spacing: 8) {
                            Chip(text: c.mode == .quote ? "Quote tweets" : "Replies")
                            Chip(text: c.enabled ? "\(c.postedToday ?? 0) of \(c.perDay) today" : "Paused",
                                 color: c.enabled ? Theme.amber : Theme.muted)
                        }
                    }
                    Spacer(minLength: 8)
                    GlassToggle(isOn: Binding(get: { c.enabled }, set: { on in Task { await model.setCampaign(c, enabled: on) } }),
                                label: "Campaign on")
                }
                .glass()

                if waiting.isEmpty && done.isEmpty {
                    Text(c.enabled ? "No matches yet. The bot looks for new posts about \(c.keyword) about every 30 minutes." : "Turn it on to start finding posts.")
                        .font(.system(size: 16)).foregroundStyle(Theme.muted)
                        .glass()
                }
                if !waiting.isEmpty {
                    SectionLabel(text: "Waiting · \(waiting.count)")
                    ForEach(waiting) { d in WaitingRow(draft: d) }
                }
                if !done.isEmpty {
                    SectionLabel(text: "Posted and skipped")
                    ForEach(done) { HistoryRow(draft: $0) }
                }
            } else {
                Text("This campaign was deleted.").font(.system(size: 16)).foregroundStyle(Theme.muted)
            }
        }
        .sheet(isPresented: $editing) {
            if let c = campaign { CampaignEditor(campaign: c) }
        }
        .onChange(of: campaign == nil) { _, gone in if gone { dismiss() } }
    }
}

/// A campaign draft still waiting: the post it answers, what goes out, and Skip / Post now.
struct WaitingRow: View {
    @EnvironmentObject var model: AppModel
    let draft: Draft
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("@\(draft.sourceAuthor ?? "unknown")").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Text("· \(Fmt.age(draft.createdAt))").font(.system(size: 15)).foregroundStyle(Theme.muted)
                Spacer(minLength: 0)
                if let u = draft.sourceUrl.flatMap(URL.init(string:)) {
                    Link(destination: u) {
                        Image(systemName: "arrow.up.right").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.muted)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Open the original post on X")
                }
            }
            .padding(.trailing, -10)
            Text(draft.sourceText ?? "").font(.system(size: 15)).foregroundStyle(Color.white.opacity(0.7)).lineLimit(4)
            Text(draft.effectiveText)
                .font(.system(size: 17)).foregroundStyle(Theme.text)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous).strokeBorder(Theme.stroke))
            if !draft.isReply, model.state?.settings.autoPost == true, let at = draft.autoPostAt {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Label(at <= ctx.date ? "Auto-posting at the next free slot" : "Auto-posts in \(Fmt.countdown(to: at, now: ctx.date))",
                          systemImage: "clock")
                        .monospacedDigit()
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.amber)
                }
            }
            HStack(spacing: 10) {
                Button("Skip") { Task { await model.skip(draft) } }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(busy)
                Button {
                    busy = true
                    Task {
                        await model.post(draft, index: draft.chosenIndex, text: draft.effectiveText)
                        busy = false
                    }
                } label: {
                    if busy { ProgressView().tint(.black) } else { Text(draft.isReply ? "Post reply" : "Post now") }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(busy || draft.status == .posting)
            }
        }
        .glass()
    }
}
