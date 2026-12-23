import { assert, assertEquals } from "jsr:@std/assert@1";
import * as core from "./core.ts";

const NOW = new Date("2026-12-21T12:00:00Z");

function twDate(hoursAgo: number): string {
  const d = new Date(NOW.getTime() - hoursAgo * 3_600_000);
  const days = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
  const months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
  const p = (n: number) => String(n).padStart(2, "0");
  return `${days[d.getUTCDay()]} ${months[d.getUTCMonth()]} ${p(d.getUTCDate())} ${p(d.getUTCHours())}:${p(d.getUTCMinutes())}:${p(d.getUTCSeconds())} +0000 ${d.getUTCFullYear()}`;
}

// deno-lint-ignore no-explicit-any
function raw(id: string, o: Record<string, any> = {}) {
  return {
    id, url: `https://x.com/${o.author ?? "alice"}/status/${id}`, text: o.text ?? "hello",
    likeCount: o.likes ?? 10, retweetCount: 1, replyCount: 2, quoteCount: o.quotes ?? 0, viewCount: 1000, bookmarkCount: 0,
    createdAt: twDate(o.hoursAgo ?? 2), isReply: false,
    author: { userName: o.author ?? "alice", followers: o.followers ?? 1000 },
    quoted_tweet: o.quoted ?? null, retweeted_tweet: null,
  };
}
const row = (id: string, o = {}, source = "q") => core.normalizeTweet(raw(id, o), source)!;

Deno.test("parses X dates", () => {
  assertEquals(core.parseTwitterDate("Thu Feb 05 04:18:34 +0000 2026"), "2026-02-05T04:18:34.000Z");
  assertEquals(core.parseTwitterDate("Thu Feb 05 06:18:34 +0200 2026"), "2026-02-05T04:18:34.000Z");
  assertEquals(core.parseTwitterDate("2021-01-01T23:45:21.000000Z"), "2021-01-01T23:45:21.000Z");
  assertEquals(core.parseTwitterDate(null), null);
});

Deno.test("normalizes quote tweets, including unavailable originals", () => {
  const q = row("2", { quoted: { id: "1", text: "orig", author: { userName: "big" } } });
  assert(q.is_quote);
  assertEquals(q.quoted_id, "1");
  assertEquals(q.quoted_author, "big");
  const gone = row("3", { quoted: { id: "9", text: null, unavailable: true } });
  assert(gone.is_quote);
  assertEquals(gone.quoted_author, null);
  assertEquals(core.normalizeTweet({ text: "no id" }, "x"), null);
});

Deno.test("score favours small accounts with the same engagement", () => {
  assert(core.score(row("a", { followers: 1000, likes: 1000 })) > core.score(row("b", { followers: 1_000_000, likes: 1000 })));
});

Deno.test("report: quotes vs originals, winners and candidates", () => {
  const rows = [
    row("1", { author: "big", followers: 100_000, likes: 500, quotes: 40, hoursAgo: 3 }),
    row("2", { author: "small", followers: 500, likes: 900, quoted: { id: "1", text: "x", author: { userName: "big" } } }),
    row("3", { author: "me", likes: 5 }, "own"),
    row("4", { author: "old", hoursAgo: 30 }),
  ];
  const r = core.buildReport(rows, "me", NOW);
  assertEquals(r.counts.quotes, 1);
  assertEquals(r.top_quotes[0].author, "small");
  assertEquals(r.winners_total, 1);
  assertEquals(r.winners[0].original.author, "big");
  assertEquals(r.own.length, 1);
  assertEquals(r.candidates.map((c) => c.author), ["big"]); // not own, not a quote, not too old
});

Deno.test("candidates skip already-drafted posts and keep velocity order", () => {
  const rows = [row("1", { likes: 10, hoursAgo: 1 }), row("2", { likes: 1000, hoursAgo: 1 }), row("3", { likes: 500, hoursAgo: 1 })];
  assertEquals(core.pickCandidates(rows, "me", NOW, new Set(["2"]), 5).map((r) => r.id), ["3", "1"]);
});

Deno.test("hottest originals by quote count", () => {
  const rows = [row("1", { quotes: 5 }), row("2", { quotes: 50 }), row("3", { quotes: 0 })];
  assertEquals(core.hottestOriginals(rows, NOW, 5), ["2", "1"]);
});

Deno.test("X weighted length counts URLs as 23 and CJK as 2", () => {
  assertEquals(core.xLength("hello"), 5);
  assertEquals(core.xLength("see https://example.com/a/very/long/path ok"), 4 + 23 + 3);
  assertEquals(core.xLength("日本"), 4);
});

Deno.test("parseOptions keeps valid, unique, short options", () => {
  const long = "x".repeat(300);
  const out = core.parseOptions(JSON.stringify({ options: [
    { text: "\"Great point\"", angle: "agree" }, { text: "great point", angle: "dup" }, { text: long, angle: "too long" }, { text: "", angle: "" },
    { text: "Hot take", angle: "contrarian" },
  ] }));
  assertEquals(out.map((o) => o.text), ["Great point", "Hot take"]);
  assertEquals(core.parseOptions("not json"), []);
  assertEquals(core.parseOptions('Sure! {"options":[{"text":"hi","angle":"a"}]}').length, 1);
});

Deno.test("pickModel prefers the newest mini", () => {
  assertEquals(core.pickModel(["gpt-4o", "gpt-5-mini", "gpt-6.2-mini", "gpt-6.2", "whisper-1"]), "gpt-6.2-mini");
  assertEquals(core.pickModel(["gpt-5", "gpt-6.1"]), "gpt-6.1");
  assertEquals(core.pickModel(["dall-e-3"]), null);
});

Deno.test("pacing: cap and gap", () => {
  const p = { maxPerDay: 2, minGapMinutes: 30 };
  assertEquals(core.nextPostAllowedAt([], p, NOW), NOW);
  const tenMinAgo = new Date(NOW.getTime() - 10 * 60_000).toISOString();
  assertEquals(core.nextPostAllowedAt([tenMinAgo], p, NOW)?.toISOString(), "2026-12-21T12:20:00.000Z");
  assertEquals(core.nextPostAllowedAt([tenMinAgo], p, NOW, true), NOW);
  assertEquals(core.nextPostAllowedAt([tenMinAgo, tenMinAgo], p, NOW), null);
  const old = new Date(NOW.getTime() - 25 * 3_600_000).toISOString();
  assertEquals(core.nextPostAllowedAt([old, old], p, NOW), NOW);
});

Deno.test("draft prompt includes voice, winners and the source", () => {
  const rows = [row("2", { text: "Winning quote", quoted: { id: "1", text: "x", author: { userName: "big" } } })];
  const r = core.buildReport(rows, "me", NOW);
  const { system, user } = core.draftPrompt(row("9", { author: "big", text: "Big news" }), r, "Dry humour, short.", "me");
  assert(system.includes("@me"));
  assert(system.includes("Dry humour"));
  assert(system.includes("Winning quote"));
  assert(user.includes("Big news"));
});

Deno.test("sha256 and constant-time compare", async () => {
  assertEquals(await core.sha256Hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
  assert(core.safeEqual("abc", "abc"));
  assert(!core.safeEqual("abc", "abd"));
});

Deno.test("accountFromOwnPost", () => {
  assertEquals(core.accountFromOwnPost("", "Alice"), { set: "Alice", mismatch: false });
  assertEquals(core.accountFromOwnPost("alice", "Alice"), { set: null, mismatch: false });
  assertEquals(core.accountFromOwnPost("@bob", "Alice"), { set: null, mismatch: true });
  assertEquals(core.accountFromOwnPost("", null), { set: null, mismatch: false });
});

Deno.test("noDashes turns dash punctuation into commas and keeps hyphenated words", () => {
  assertEquals(core.noDashes("It\u2019s fast \u2014 really fast"), "It\u2019s fast, really fast");
  assertEquals(core.noDashes("\u201ccan it generate?\u201d \u2014 it\u2019s \u201ccan it ship?\u201d"), "\u201ccan it generate?\u201d, it\u2019s \u201ccan it ship?\u201d");
  assertEquals(core.noDashes("code-to-video wins - again"), "code-to-video wins, again");
  assertEquals(core.noDashes("2020\u20132024 was wild"), "2020, 2024 was wild");
  assertEquals(core.noDashes("Line one\n\u2014 line two"), "Line one\nline two");
});

Deno.test("parseOptions keeps an inner closing quote and removes dashes", () => {
  const out = core.parseOptions(JSON.stringify({ options: [
    { text: "The moat is no longer \u201ccan it generate?\u201d \u2014 it\u2019s \u201ccan it ship?\u201d", angle: "a" },
    { text: "\u201cWrapped whole\u201d", angle: "b" },
  ] }));
  assertEquals(out[0].text, "The moat is no longer \u201ccan it generate?\u201d, it\u2019s \u201ccan it ship?\u201d");
  assertEquals(out[1].text, "Wrapped whole");
});

Deno.test("campaign helpers", () => {
  assertEquals(core.campaignQuery("Flipagram", "me"), "Flipagram lang:en -filter:retweets -from:me");
  assertEquals(core.campaignQuery("slideshow app", ""), "\"slideshow app\" lang:en -filter:retweets");
  const now = new Date("2026-12-22T12:00:00Z");
  assertEquals(core.campaignDue({ enabled: true, per_day: 5, last_run_at: null }, 0, now), true);
  assertEquals(core.campaignDue({ enabled: false, per_day: 5, last_run_at: null }, 0, now), false);
  assertEquals(core.campaignDue({ enabled: true, per_day: 5, last_run_at: null }, 5, now), false);
  assertEquals(core.campaignDue({ enabled: true, per_day: 5, last_run_at: "2026-12-22T11:30:00Z" }, 1, now), false);
  assertEquals(core.campaignDue({ enabled: true, per_day: 5, last_run_at: "2026-12-22T10:59:00Z" }, 1, now), true);
  assertEquals(core.ensureLink("Love this", "https://flipagram.com"), "Love this https://flipagram.com");
  assertEquals(core.ensureLink("Try flipagram.com today", "https://flipagram.com"), "Try flipagram.com today");
  assertEquals(core.ensureLink("At https://flipagram.com now", "https://flipagram.com"), "At https://flipagram.com now");
});

Deno.test("pickCampaignTarget wants a real mention, not ours, not drafted, freshest best", () => {
  const now = new Date("2026-12-22T12:00:00Z");
  const mk = (id: string, text: string, likes: number, author = "a", hours = 1) => ({
    ...core.normalizeTweet({ id, text, likeCount: likes, author: { userName: author }, createdAt: new Date(now.getTime() - hours * 3_600_000).toISOString() }, "campaign:x")!,
  });
  const rows = [mk("1", "flipagram was the best", 5), mk("2", "Flipagram forever", 50), mk("3", "unrelated", 500), mk("4", "flipagram", 900, "me"), mk("5", "flipagram old", 999, "b", 30), mk("6", "FLIPAGRAM yes", 70)];
  assertEquals(core.pickCampaignTarget(rows, "Flipagram", "me", new Set(["6"]), now)?.id, "2");
});

Deno.test("topicStats ranks by average likes; parseTopic maps unknown to Other", () => {
  const t = core.topicStats([
    { topic: "Sports", likes: 10, retweets: 0, replies: 0, quotes: 0 },
    { topic: "Sports", likes: 30, retweets: 0, replies: 0, quotes: 0 },
    { topic: "Film & TV", likes: 50, retweets: 1, replies: 0, quotes: 0 },
    { topic: null, likes: 1, retweets: 0, replies: 0, quotes: 0 },
  ]);
  assertEquals(t.map((x) => x.topic), ["Film & TV", "Sports", "Other"]);
  assertEquals(t[1], { topic: "Sports", posts: 2, avg_likes: 20, avg_engagement: 20 });
  assertEquals(core.parseTopic(JSON.stringify({ topic: "Sports", options: [] })), "Sports");
  assertEquals(core.parseTopic(JSON.stringify({ topic: "Knitting", options: [] })), "Other");
  assertEquals(core.parseTopic("nope"), null);
});

Deno.test("accountStats: sums views by day, tracks followers and picks the next goal", () => {
  const now = new Date("2026-12-22T12:00:00Z");
  const s = core.accountStats(
    [
      { posted_at: "2026-12-22T01:00:00Z", views: 100, likes: 2, retweets: 1, replies: 0, quotes: 0 },
      { posted_at: "2026-12-21T05:00:00Z", views: 50, likes: 1, retweets: 0, replies: 1, quotes: 1 },
      { posted_at: "2026-10-01T05:00:00Z", views: 9999, likes: 0, retweets: 0, replies: 0, quotes: 0 },
    ],
    [{ ts: "2026-12-10T00:00:00Z", followers: 1 }, { ts: "2026-12-22T11:00:00Z", followers: 3 }],
    now,
  );
  assertEquals(s.views_30d, 150);
  assertEquals(s.views_today, 100);
  assertEquals(s.posts_30d, 2);
  assertEquals(s.engagements_30d, 6);
  assertEquals(s.followers, 3);
  assertEquals(s.followers_7d_ago, 1);
  assertEquals(s.goal_followers, 50);
  assertEquals(s.days.length, 30);
  assertEquals(s.days[29].day, "2026-12-22");
});

Deno.test("originals: due spreads posts over the day, and the angle names the source", () => {
  const now = new Date("2026-12-22T12:00:00Z");
  assertEquals(core.originalDue(4, [], now), true);
  assertEquals(core.originalDue(4, ["2026-12-22T09:00:00Z"], now), false);
  assertEquals(core.originalDue(4, ["2026-12-22T05:59:00Z"], now), true);
  assertEquals(core.originalDue(0, [], now), false);
  assertEquals(core.originalDue(2, ["2026-12-21T13:00:00Z", "2026-12-22T00:00:00Z"], now), false);
  assertEquals(core.sourceIndexFromAngle("2: surprise", 3), 1);
  assertEquals(core.sourceIndexFromAngle("surprise", 3), 0);
  assertEquals(core.sourceIndexFromAngle("9: x", 3), 0);
});

Deno.test("originals: picks fresh English posts that are taking off", () => {
  const now = new Date("2026-12-22T12:00:00Z");
  const base = { url: null, author: "a", author_followers: 1000, is_quote: false, is_reply: false, has_media: false, quoted_id: null, quoted_author: null, quoted_text: null, source: "query:GTA", replies: 0, quotes: 0, views: 0, bookmarks: 0 };
  const rows = [
    { ...base, id: "1", lang: "en", text: "GTA 6 trailer three is out and the map looks huge, people are losing it", created_at: "2026-12-22T10:00:00Z", likes: 500, retweets: 50 },
    { ...base, id: "2", lang: "ja", text: "日本語の投稿です。とても長いテキストがここに入りますよ、四十文字を超えるように書いています。", created_at: "2026-12-22T10:00:00Z", likes: 900, retweets: 50 },
    { ...base, id: "3", lang: "en", text: "short", created_at: "2026-12-22T10:00:00Z", likes: 900, retweets: 50 },
    { ...base, id: "4", lang: "en", text: "An old English post about anime that is long enough to count here", created_at: "2026-12-20T10:00:00Z", likes: 900, retweets: 50 },
  ] as core.TweetRow[];
  assertEquals(core.pickOriginalSources(rows, "me", now, new Set()).map((r) => r.id), ["1"]);
  assertEquals(core.pickOriginalSources(rows, "me", now, new Set(["1"])).length, 0);
});

Deno.test("originals: a leading source number is taken off the text", () => {
  assertEquals(core.stripSourceNumber("1: 【海外で話題】GTA6"), "【海外で話題】GTA6");
  assertEquals(core.stripSourceNumber("4：原神"), "原神");
  assertEquals(core.stripSourceNumber("GTA6の服"), "GTA6の服");
  assertEquals(core.stripSourceNumber("2026年に発売"), "2026年に発売");
  assertEquals(core.stripSourceNumber("1.5倍すごい"), "1.5倍すごい");
});
