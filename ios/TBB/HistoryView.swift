import SwiftUI

struct HistoryView: View {
    @EnvironmentObject var model: AppModel
    @State private var filter: Filter = .posted

    enum Filter: String, CaseIterable, Identifiable {
        case posted = "Posted", all = "All"
        var id: String { rawValue }
    }

    private var items: [Draft] {
        let h = model.state?.history ?? []
        switch filter {
        case .posted: return h.filter { $0.status == .posted || $0.status == .dryRun }
        case .all: return h
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    Picker("Show", selection: $filter) {
                        ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(minHeight: 44)
                    if items.isEmpty {
                        Text(filter == .posted ? "Nothing posted yet." : "No history yet.")
                            .font(.subheadline)
                            .foregroundStyle(Theme.muted)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 30)
                            .card()
                    }
                    ForEach(items) { HistoryRow(draft: $0) }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .background(Theme.bg.ignoresSafeArea())
            .refreshable { await model.refresh() }
            .navigationTitle("Posted")
            .statusLine()
        }
    }
}

struct HistoryRow: View {
    let draft: Draft

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Pill(text: draft.status.label, color: draft.status.color)
                if draft.decidedBy == "auto", draft.status == .posted || draft.status == .dryRun {
                    Pill(text: "Auto", color: Theme.muted)
                }
                Spacer()
                Text(Fmt.age(draft.postedAt ?? draft.createdAt)).font(.footnote).foregroundStyle(Theme.muted)
            }
            Text(draft.effectiveText).font(.body).foregroundStyle(Theme.text)
            if let a = draft.sourceAuthor {
                Text("Quoting @\(a): \(draft.sourceText ?? "")")
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
                    .lineLimit(2)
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
                Text(e).font(.footnote).foregroundStyle(draft.status == .failed ? Theme.red : Theme.muted)
            }
            if let u = draft.postedURL {
                Link(destination: u) {
                    Label("Open on X", systemImage: "arrow.up.right.square").font(.subheadline.weight(.semibold))
                }
                .frame(minHeight: 44)
            }
        }
        .card()
    }
}
