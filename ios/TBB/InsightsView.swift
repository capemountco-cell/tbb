import Charts
import SwiftUI

struct InsightsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if let r = model.report {
                        content(r)
                    } else {
                        Text("Insights appear after the first scan.")
                            .font(.subheadline)
                            .foregroundStyle(Theme.muted)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 30)
                            .card()
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .background(Theme.bg.ignoresSafeArea())
            .refreshable { await model.refresh() }
            .navigationTitle("Insights")
            .statusLine()
        }
    }

    @ViewBuilder private func content(_ r: Report) -> some View {
        Text("Last \(r.windowDays) days · \(r.counts.tweets) posts analysed · updated \(Fmt.age(r.generatedAt)) ago")
            .font(.footnote)
            .foregroundStyle(Theme.muted)

        HStack(spacing: 12) {
            ForEach(r.comparison) { c in
                VStack(alignment: .leading, spacing: 6) {
                    Text(c.type).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.muted)
                    Text(Fmt.score(c.medianScore))
                        .font(.system(.title, design: .rounded).weight(.bold).monospacedDigit())
                        .foregroundStyle(c.type.hasPrefix("Quote") ? Theme.accent : Theme.text)
                    Text("median score · \(c.count) posts").font(.caption).foregroundStyle(Theme.muted)
                    if let rate = c.medianRatePct {
                        Text(String(format: "%.2f%% engagement", rate)).font(.caption).foregroundStyle(Theme.muted)
                    }
                }
                .card()
            }
        }
        Text("Score = engagement (likes ×1, reposts ×2, quotes ×3, replies and bookmarks ×1.5) ÷ √followers, so smaller accounts that punch above their weight show up too.")
            .font(.caption)
            .foregroundStyle(Theme.muted)

        if !r.candidates.isEmpty {
            SectionTitle(text: "Taking off right now")
            Text("Fresh posts climbing fastest. The bot drafts quote tweets for these first.")
                .font(.footnote).foregroundStyle(Theme.muted)
            ForEach(r.candidates.prefix(5)) { t in
                TweetCard(tweet: t, trailing: t.perHour.map { "\(Fmt.compact(Int($0)))/h" })
            }
        }

        if !r.patterns.isEmpty {
            SectionTitle(text: "What winning quote tweets have in common")
            ForEach(r.patterns) { p in
                VStack(alignment: .leading, spacing: 10) {
                    Text(p.feature).font(.headline).foregroundStyle(Theme.text)
                    Chart(p.values) { v in
                        BarMark(x: .value("Median score", v.median), y: .value(p.feature, v.value))
                            .foregroundStyle(v.id == p.values.first?.id ? Theme.accent : Theme.stroke)
                            .cornerRadius(6)
                            .annotation(position: .trailing) {
                                Text("\(Fmt.score(v.median)) · n=\(v.count)").font(.caption2).foregroundStyle(Theme.muted)
                            }
                    }
                    .chartXAxis(.hidden)
                    .chartYAxis {
                        AxisMarks { _ in AxisValueLabel().foregroundStyle(Theme.muted) }
                    }
                    .frame(height: CGFloat(max(p.values.count, 2)) * 34)
                }
                .card()
            }
        }

        if !r.winners.isEmpty {
            SectionTitle(text: "Quotes that beat the original")
            Text("\(r.winnersTotal) of \(r.pairsTotal) quote tweets got more engagement than the post they quoted.")
                .font(.footnote).foregroundStyle(Theme.muted)
            ForEach(r.winners.prefix(8)) { w in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("@\(w.quote.author ?? "?")").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                        Spacer()
                        Pill(text: String(format: "%.1f× the original", w.ratio), color: Theme.green)
                    }
                    Text(w.quote.text ?? "").font(.body).foregroundStyle(Theme.text)
                    Text("Quoting @\(w.original.author ?? "?"): \(w.original.text ?? "")")
                        .font(.footnote).foregroundStyle(Theme.muted).lineLimit(2)
                }
                .card()
            }
        }

        if !r.topQuotes.isEmpty {
            SectionTitle(text: "Top quote tweets")
            ForEach(r.topQuotes) { t in
                TweetCard(tweet: t, trailing: "score \(Fmt.score(t.score))")
            }
        }

        if !r.own.isEmpty {
            SectionTitle(text: "Your account")
            ForEach(r.own) { t in
                TweetCard(tweet: t, trailing: t.kind?.capitalized)
            }
        }
    }
}

struct TweetCard: View {
    let tweet: TweetLite
    var trailing: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("@\(tweet.author ?? "?")").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                if let c = tweet.createdAt { Text("· \(Fmt.age(c))").font(.subheadline).foregroundStyle(Theme.muted) }
                Spacer()
                if let trailing { Text(trailing).font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(Theme.accent) }
            }
            Text(tweet.text ?? "").font(.body).foregroundStyle(Theme.text).lineLimit(6)
            if let qa = tweet.quotedAuthor {
                Text("Quoting @\(qa): \(tweet.quotedText ?? "")").font(.footnote).foregroundStyle(Theme.muted).lineLimit(2)
            }
            HStack(spacing: 14) {
                Metric(symbol: "heart", value: tweet.likes)
                Metric(symbol: "arrow.2.squarepath", value: tweet.retweets)
                Metric(symbol: "quote.bubble", value: tweet.quotes)
                Metric(symbol: "eye", value: tweet.views)
                Spacer()
                if let u = tweet.url.flatMap(URL.init(string:)) {
                    Link(destination: u) { Image(systemName: "arrow.up.right.square") }
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel("Open on X")
                }
            }
        }
        .card()
    }
}
