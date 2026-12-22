import SwiftUI

struct InsightsView: View {
    @EnvironmentObject var model: AppModel
    @State private var sheet: Detail?

    enum Detail: String, Identifiable {
        case rising = "Taking off right now", patterns = "What winners have in common", winners = "Quotes that beat the original",
             top = "Top quote tweets", own = "Your recent posts"
        var id: String { rawValue }
    }

    var body: some View {
        Screen(trailing: { EmptyView() }) {
            if let r = model.report {
                content(r)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Eyebrow(text: "Insights")
                    Text("Nothing yet. Insights appear after the first scan.")
                        .font(.system(size: 16)).foregroundStyle(Theme.muted)
                }
                .padding(.top, 6)
            }
        }
        .sheet(item: $sheet) { d in
            DetailSheet(detail: d, report: model.report)
        }
    }

    private var topics: [TopicStat] { model.report?.topics ?? [] }

    @ViewBuilder private func content(_ r: Report) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow(text: "Insights · last \(r.windowDays) days")
        }
        .padding(.top, 6)

        if let a = r.account { AccountCard(stats: a) }

        TopicsCard(topics: topics)

        HStack(spacing: 10) {
            ForEach(r.comparison.prefix(2)) { c in
                VStack(alignment: .leading, spacing: 4) {
                    Text(Fmt.score(c.medianScore))
                        .font(.system(size: 28, weight: .bold).monospacedDigit())
                        .foregroundStyle(Theme.text)
                    Text(c.type.hasPrefix("Quote") ? "quote tweet score" : "original post score")
                        .font(.system(size: 14)).foregroundStyle(Theme.muted)
                }
                .glass()
            }
        }
        Text("Score is engagement for the account's size, so smaller accounts that punch above their weight count too. \(r.counts.tweets) posts looked at.")
            .font(.system(size: 13)).foregroundStyle(Theme.faint)
            .padding(.horizontal, 2)

        VStack(spacing: 0) {
            row(.rising, count: r.candidates.count)
            RowDivider()
            row(.patterns, count: r.patterns.count)
            RowDivider()
            row(.winners, count: r.winners.count)
            RowDivider()
            row(.top, count: r.topQuotes.count)
            if !r.own.isEmpty {
                RowDivider()
                row(.own, count: r.own.count)
            }
        }
        .glass(padding: 0)
    }

    private func row(_ d: Detail, count: Int) -> some View {
        Button {
            sheet = d
        } label: {
            HStack {
                Text(d.rawValue).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer()
                Text("\(count)").font(.system(size: 15).monospacedDigit()).foregroundStyle(Theme.muted)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(count == 0)
        .opacity(count == 0 ? 0.5 : 1)
    }
}

/// "Best topics for you": the account's own posts grouped by the topic of what they
/// answered, ranked by average likes. The leader is yellow.
struct TopicsCard: View {
    let topics: [TopicStat]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Best topics for you").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                Spacer()
                Text("avg likes per post").font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
            if topics.isEmpty {
                Text("Each post the bot makes is tagged with the topic of the post it answers. Once a few have had time to collect likes, the ranking shows here.")
                    .font(.system(size: 14)).foregroundStyle(Theme.muted)
            } else {
                let top = max(topics.map(\.avgLikes).max() ?? 1, 1)
                ForEach(Array(topics.prefix(6).enumerated()), id: \.element.id) { i, t in
                    HStack(spacing: 12) {
                        Text(t.topic)
                            .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                            .lineLimit(1)
                            .frame(width: 104, alignment: .leading)
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.08))
                                Capsule().fill(i == 0 ? Theme.amber : Color.white)
                                    .frame(width: max(10, g.size.width * t.avgLikes / top))
                            }
                        }
                        .frame(height: 8)
                        Text(Fmt.score(t.avgLikes))
                            .font(.system(size: 15).monospacedDigit()).foregroundStyle(Theme.muted)
                            .frame(minWidth: 30, alignment: .trailing)
                    }
                    .frame(minHeight: 28)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(t.topic): \(Fmt.score(t.avgLikes)) likes per post, \(t.posts) posts")
                }
                let few = topics.contains { $0.posts < 5 }
                Text(few ? "Needs about 5 posts per topic before the ranking means much." : "From your last 30 days of posts.")
                    .font(.system(size: 13)).foregroundStyle(Theme.faint)
            }
        }
        .glass()
    }
}

struct DetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    let detail: InsightsView.Detail
    let report: Report?

    var body: some View {
        SheetScreen(title: detail.rawValue, onClose: { dismiss() }, bottom: { EmptyView() }) {
            if let report {
                list(report)
            } else {
                Text("Nothing here yet. Pull down on Insights to refresh.").font(.system(size: 16)).foregroundStyle(Theme.muted)
            }
        }
    }

    @ViewBuilder private func list(_ report: Report) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            switch detail {
            case .rising:
                Text("Fresh posts climbing fastest. The bot writes posts for these first.")
                    .font(.system(size: 14)).foregroundStyle(Theme.muted)
                ForEach(report.candidates.prefix(12)) { t in
                    TweetCard(tweet: t, trailing: t.perHour.map { "\(Fmt.compact(Int($0)))/h" })
                }
            case .patterns:
                ForEach(report.patterns) { p in PatternCard(pattern: p) }
            case .winners:
                Text("\(report.winnersTotal) of \(report.pairsTotal) quote tweets got more engagement than the post they quoted.")
                    .font(.system(size: 14)).foregroundStyle(Theme.muted)
                ForEach(report.winners.prefix(12)) { w in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("@\(w.quote.author ?? "?")").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text)
                            Spacer()
                            Chip(text: String(format: "%.1f× the original", w.ratio), color: Theme.green)
                        }
                        Text(w.quote.text ?? "").font(.system(size: 16)).foregroundStyle(Theme.text)
                        Text("Quoting @\(w.original.author ?? "?"): \(w.original.text ?? "")")
                            .font(.system(size: 14)).foregroundStyle(Theme.muted).lineLimit(2)
                    }
                    .glass()
                }
            case .top:
                ForEach(report.topQuotes) { t in TweetCard(tweet: t, trailing: "score \(Fmt.score(t.score))") }
            case .own:
                ForEach(report.own) { t in TweetCard(tweet: t, trailing: t.kind?.capitalized) }
            }
        }
    }
}

struct PatternCard: View {
    let pattern: Pattern
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(pattern.feature).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
            let top = max(pattern.values.map(\.median).max() ?? 1, 0.1)
            ForEach(Array(pattern.values.enumerated()), id: \.element.id) { i, v in
                HStack(spacing: 12) {
                    Text(v.value).font(.system(size: 15)).foregroundStyle(Theme.text).lineLimit(1)
                        .frame(width: 104, alignment: .leading)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.08))
                            Capsule().fill(i == 0 ? Theme.amber : Color.white).frame(width: max(10, g.size.width * v.median / top))
                        }
                    }
                    .frame(height: 8)
                    Text("\(Fmt.score(v.median)) · \(v.count)").font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.muted)
                }
                .frame(minHeight: 28)
            }
        }
        .glass()
    }
}

struct TweetCard: View {
    let tweet: TweetLite
    var trailing: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("@\(tweet.author ?? "?")").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                if let c = tweet.createdAt { Text("· \(Fmt.age(c))").font(.system(size: 15)).foregroundStyle(Theme.muted) }
                Spacer()
                if let trailing { Text(trailing).font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.amber) }
            }
            Text(tweet.text ?? "").font(.system(size: 16)).foregroundStyle(Theme.text).lineLimit(6)
            if let qa = tweet.quotedAuthor {
                Text("Quoting @\(qa): \(tweet.quotedText ?? "")").font(.system(size: 14)).foregroundStyle(Theme.muted).lineLimit(2)
            }
            HStack(spacing: 14) {
                Metric(symbol: "heart", value: tweet.likes)
                Metric(symbol: "arrow.2.squarepath", value: tweet.retweets)
                Metric(symbol: "quote.bubble", value: tweet.quotes)
                Metric(symbol: "eye", value: tweet.views)
                Spacer()
                if let u = tweet.url.flatMap(URL.init(string:)) {
                    Link(destination: u) {
                        Image(systemName: "arrow.up.right").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.muted)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Open on X")
                }
            }
            .padding(.bottom, -8)
        }
        .glass()
    }
}

/// Your account against the goals: views in the last 30 days, followers, and a bar per day.
struct AccountCard: View {
    let stats: AccountStats

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            GoalRow(value: Fmt.compact(stats.views30d), label: "views in 30 days",
                    goal: "goal \(Fmt.compact(stats.goalViews))", progress: stats.viewsProgress)
            GoalRow(value: stats.followers.map(String.init) ?? "–", label: "followers",
                    goal: "goal \(stats.goalFollowers)", progress: stats.followersProgress)
            HStack(spacing: 16) {
                small(Fmt.compact(stats.viewsToday), "views today")
                small(Fmt.compact(stats.engagements30d), "engagements")
                if let g = stats.followersGained { small((g >= 0 ? "+" : "") + "\(g)", "followers this week") }
            }
            DayBars(days: Array(stats.days.suffix(14)))
            Text("Counted from the bot's posts: views and engagement on what it posted each day. X shows full analytics after 50 followers.")
                .font(.system(size: 13)).foregroundStyle(Theme.faint)
        }
        .glass()
    }

    private func small(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 17, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.text)
            Text(label).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct GoalRow: View {
    let value: String
    let label: String
    let goal: String
    let progress: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value).font(.system(size: 30, weight: .bold).monospacedDigit()).foregroundStyle(Theme.text)
                Text(label).font(.system(size: 15)).foregroundStyle(Theme.muted)
                Spacer(minLength: 8)
                Text(goal).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.amber)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.hairline)
                    Capsule().fill(Theme.amber).frame(width: max(geo.size.width * progress, progress > 0 ? 6 : 0))
                }
            }
            .frame(height: 6)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue("\(Int(progress * 100)) percent of the goal")
    }
}

/// Views per day for the last two weeks; today is the last bar.
struct DayBars: View {
    let days: [DayStat]

    var body: some View {
        let top = max(days.map(\.views).max() ?? 0, 1)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(days) { d in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(d.id == days.last?.id ? Theme.amber : Color.white.opacity(0.35))
                        .frame(height: max(CGFloat(d.views) / CGFloat(top) * 56, d.views > 0 ? 3 : 1))
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("\(d.day): \(d.views) views")
                }
            }
            .frame(height: 56, alignment: .bottom)
            HStack {
                Text("14 days ago").font(.system(size: 11)).foregroundStyle(Theme.faint)
                Spacer()
                Text("today").font(.system(size: 11)).foregroundStyle(Theme.faint)
            }
        }
    }
}
