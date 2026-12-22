import SwiftUI

struct HistoryView: View {
    @EnvironmentObject var model: AppModel
    @State private var filter: Filter = .posted

    enum Filter: String, CaseIterable, Identifiable {
        case posted = "Posted", all = "Everything"
        var id: String { rawValue }
    }

    private var items: [Draft] {
        let h = model.state?.history ?? []
        switch filter {
        case .posted: return h.filter { $0.status == .posted }
        case .all: return h
        }
    }

    private var postedToday: Int { model.state?.status.postsToday ?? 0 }

    var body: some View {
        Screen(trailing: { EmptyView() }) {
            VStack(alignment: .leading, spacing: 8) {
                Eyebrow(text: "Posted · \(postedToday) in the last 24 hours")
            }
            .padding(.top, 6)
            FilterPicker(filter: $filter)
            if items.isEmpty {
                Text(filter == .posted ? "Nothing posted yet." : "No history yet.")
                    .font(.system(size: 16)).foregroundStyle(Theme.muted)
                    .glass()
            }
            ForEach(items) { HistoryRow(draft: $0) }
        }
    }
}

struct FilterPicker: View {
    @Binding var filter: HistoryView.Filter
    var body: some View {
        HStack(spacing: 8) {
            ForEach(HistoryView.Filter.allCases) { f in
                Button {
                    filter = f
                } label: {
                    Text(f.rawValue)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(filter == f ? Color.black : Theme.text)
                        .padding(.horizontal, 18)
                        .frame(minHeight: 44)
                        .background(filter == f ? Color.white : Theme.glass, in: Capsule())
                        .overlay(Capsule().strokeBorder(filter == f ? Color.clear : Theme.stroke))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(filter == f ? .isSelected : [])
            }
            Spacer()
        }
    }
}

struct HistoryRow: View {
    let draft: Draft

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Chip(text: draft.status.label, color: draft.status.color)
                if draft.decidedBy == "auto", draft.status == .posted { Chip(text: "Auto", color: Theme.muted) }
                if draft.isReply { Chip(text: "Reply", color: Theme.muted) }
                if draft.isOriginal { Chip(text: "Own post", color: Theme.amber) }
                Spacer()
                Text(Fmt.age(draft.postedAt ?? draft.createdAt)).font(.system(size: 14)).foregroundStyle(Theme.muted)
            }
            Text(draft.effectiveText).font(.system(size: 17)).foregroundStyle(Theme.text)
            if let a = draft.sourceAuthor {
                Text("\(draft.isReply ? "Replying to" : draft.isOriginal ? "Based on" : "Quoting") @\(a): \(draft.sourceText ?? "")")
                    .font(.system(size: 14)).foregroundStyle(Theme.muted).lineLimit(2)
            }
            if let p = draft.performance {
                HStack(spacing: 14) {
                    Metric(symbol: "heart", value: p.likes ?? 0)
                    Metric(symbol: "arrow.2.squarepath", value: p.retweets ?? 0)
                    Metric(symbol: "bubble.left", value: p.replies ?? 0)
                    Metric(symbol: "eye", value: p.views ?? 0)
                }
            }
            if let e = draft.error, draft.status == .failed || draft.status == .skipped {
                Text(e).font(.system(size: 14)).foregroundStyle(draft.status == .failed ? Theme.red : Theme.muted)
            }
            if let u = draft.postedURL {
                Link(destination: u) {
                    HStack(spacing: 6) {
                        Text("Open on X")
                        Image(systemName: "arrow.up.right")
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .background(Theme.glass, in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.stroke))
                }
            }
        }
        .glass()
    }
}
