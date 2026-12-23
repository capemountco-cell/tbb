// Pure logic for the tbb bot: normalising GetXAPI tweets, scoring, the report,
// picking quote candidates, the drafting prompt, pacing. No I/O here, so it is unit-tested.

export const METRICS = ["likes", "retweets", "replies", "quotes", "views", "bookmarks"] as const;

export interface TweetRow {
  id: string;
  url: string | null;
  author: string | null;
  author_followers: number | null;
  text: string | null;
  lang: string | null;
  created_at: string | null;
  is_quote: boolean;
  is_reply: boolean;
  has_media: boolean;
  quoted_id: string | null;
  quoted_author: string | null;
  quoted_text: string | null;
  source: string;
  likes: number | null;
  retweets: number | null;
  replies: number | null;
  quotes: number | null;
  views: number | null;
  bookmarks: number | null;
}

// deno-lint-ignore no-explicit-any
type Json = any;

const num = (v: Json): number | null => {
  if (v === null || v === undefined || v === "") return null;
  const n = Number(v);
  return Number.isFinite(n) ? Math.trunc(n) : null;
};

/** "Thu Feb 05 04:18:34 +0000 2026" or ISO 8601 -> ISO 8601 UTC. */
export function parseTwitterDate(value: string | null | undefined): string | null {
  if (!value) return null;
  const m = /^\w{3} (\w{3}) (\d{2}) (\d{2}):(\d{2}):(\d{2}) ([+-]\d{4}) (\d{4})$/.exec(value);
  if (m) {
    const months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
    const mon = months.indexOf(m[1]);
    if (mon < 0) return null;
    const sign = m[6][0] === "-" ? -1 : 1;
    const offMin = sign * (Number(m[6].slice(1, 3)) * 60 + Number(m[6].slice(3, 5)));
    const t = Date.UTC(Number(m[7]), mon, Number(m[2]), Number(m[3]), Number(m[4]), Number(m[5])) - offMin * 60000;
    return new Date(t).toISOString();
  }
  const t = Date.parse(value);
  return Number.isNaN(t) ? null : new Date(t).toISOString();
}

export function normalizeTweet(t: Json, source: string): TweetRow | null {
  if (!t || t.id === undefined || t.id === null) return null;
  const author = t.author ?? {};
  const quoted = t.quoted_tweet ?? null;
  const entities = t.entities ?? {};
  return {
    id: String(t.id),
    url: t.url ?? t.twitterUrl ?? (author.userName ? `https://x.com/${author.userName}/status/${t.id}` : null),
    author: author.userName ?? null,
    author_followers: num(author.followers),
    text: t.text ?? null,
    lang: t.lang ?? null,
    created_at: parseTwitterDate(t.createdAt),
    is_quote: quoted !== null,
    is_reply: Boolean(t.isReply),
    has_media: (Array.isArray(t.media) ? t.media.length > 0 : Boolean(t.media)) ||
      (Array.isArray(entities.media) && entities.media.length > 0),
    quoted_id: quoted?.id != null ? String(quoted.id) : null,
    quoted_author: quoted && !quoted.unavailable ? (quoted.author?.userName ?? null) : null,
    quoted_text: quoted?.text ?? null,
    source,
    likes: num(t.likeCount),
    retweets: num(t.retweetCount),
    replies: num(t.replyCount),
    quotes: num(t.quoteCount),
    views: num(t.viewCount),
    bookmarks: num(t.bookmarkCount),
  };
}

// ---- scoring ---------------------------------------------------------------
export const WEIGHTS = { likes: 1, retweets: 2, quotes: 3, replies: 1.5, bookmarks: 1.5 } as const;

type Metrics = Pick<TweetRow, "likes" | "retweets" | "quotes" | "replies" | "bookmarks">;

export function weightedEngagement(r: Metrics): number {
  return (r.likes ?? 0) * WEIGHTS.likes + (r.retweets ?? 0) * WEIGHTS.retweets + (r.quotes ?? 0) * WEIGHTS.quotes +
    (r.replies ?? 0) * WEIGHTS.replies + (r.bookmarks ?? 0) * WEIGHTS.bookmarks;
}

/** Engagement relative to audience: small accounts that punch above their weight rank too. */
export function score(r: TweetRow): number {
  return weightedEngagement(r) / Math.sqrt(Math.max(r.author_followers ?? 0, 100));
}

export function engagementRate(r: TweetRow): number | null {
  return r.views ? weightedEngagement(r) / r.views : null;
}

export function hoursOld(r: Pick<TweetRow, "created_at">, now: Date): number | null {
  if (!r.created_at) return null;
  return Math.max((now.getTime() - Date.parse(r.created_at)) / 3_600_000, 0.25);
}

export function velocity(r: TweetRow, now: Date): number | null {
  const h = hoursOld(r, now);
  return h ? weightedEngagement(r) / h : null;
}

export function median(xs: number[]): number {
  if (!xs.length) return 0;
  const s = [...xs].sort((a, b) => a - b);
  const m = Math.floor(s.length / 2);
  return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2;
}

// ---- features --------------------------------------------------------------
export function lengthBucket(text: string | null): string {
  const n = [...(text ?? "")].length;
  if (n <= 50) return "0–50 chars";
  if (n <= 100) return "51–100 chars";
  if (n <= 180) return "101–180 chars";
  return "181+ chars";
}

export function features(r: TweetRow): Record<string, string> {
  const text = r.text ?? "";
  const d = r.created_at ? new Date(r.created_at) : null;
  const lines = text.split("\n").filter((l) => l.trim());
  return {
    "Length": lengthBucket(text),
    "Asks a question": text.includes("?") ? "Yes" : "No",
    "Has media": r.has_media ? "Yes" : "No",
    "Line breaks": lines.length > 1 ? "Yes" : "No",
    "Hour (UTC)": d ? `${String(d.getUTCHours()).padStart(2, "0")}:00` : "Unknown",
  };
}

export interface PatternValue { value: string; count: number; median: number }
export interface Pattern { feature: string; values: PatternValue[] }

export function patterns(rows: TweetRow[], minCount = 5): Pattern[] {
  const buckets = new Map<string, Map<string, number[]>>();
  for (const r of rows) {
    const s = score(r);
    for (const [f, v] of Object.entries(features(r))) {
      if (!buckets.has(f)) buckets.set(f, new Map());
      const m = buckets.get(f)!;
      if (!m.has(v)) m.set(v, []);
      m.get(v)!.push(s);
    }
  }
  const out: Pattern[] = [];
  for (const [feature, m] of buckets) {
    const values = [...m].filter(([, s]) => s.length >= minCount)
      .map(([value, s]) => ({ value, count: s.length, median: round(median(s), 2) }))
      .sort((a, b) => b.median - a.median);
    if (values.length >= 2) out.push({ feature, values });
  }
  return out;
}

const round = (x: number, d = 1) => Math.round(x * 10 ** d) / 10 ** d;

// ---- report ----------------------------------------------------------------
export interface TweetLite {
  id: string; url: string | null; author: string | null; text: string | null; created_at: string | null;
  likes: number; retweets: number; replies: number; quotes: number; views: number;
  score: number; quoted_author?: string | null; quoted_text?: string | null;
  per_hour?: number; age_hours?: number; kind?: string;
}

export function lite(r: TweetRow, now?: Date): TweetLite {
  const out: TweetLite = {
    id: r.id, url: r.url, author: r.author, text: r.text, created_at: r.created_at,
    likes: r.likes ?? 0, retweets: r.retweets ?? 0, replies: r.replies ?? 0, quotes: r.quotes ?? 0,
    views: r.views ?? 0, score: round(score(r), 2),
  };
  if (r.is_quote) {
    out.quoted_author = r.quoted_author;
    out.quoted_text = r.quoted_text;
  }
  if (now) {
    out.per_hour = round(velocity(r, now) ?? 0, 1);
    out.age_hours = round(hoursOld(r, now) ?? 0, 1);
  }
  out.kind = r.is_quote ? "quote" : r.is_reply ? "reply" : "post";
  return out;
}

export interface Report {
  generated_at: string;
  window_days: number;
  counts: { tweets: number; quotes: number; originals: number };
  comparison: { type: string; count: number; median_score: number; median_rate_pct: number | null }[];
  top_quotes: TweetLite[];
  winners: { quote: TweetLite; original: TweetLite; ratio: number }[];
  winners_total: number;
  pairs_total: number;
  patterns: Pattern[];
  candidates: TweetLite[];
  own: TweetLite[];
  topics?: TopicStat[];
}

export const CANDIDATE_MAX_AGE_HOURS = 12;

export function isOwn(r: TweetRow, account: string): boolean {
  return r.source === "own" || (!!account && (r.author ?? "").toLowerCase() === account.toLowerCase());
}

export function buildReport(rows: TweetRow[], account: string, now: Date, days = 7, top = 15): Report {
  const since = now.getTime() - days * 86_400_000;
  const inWindow = rows.filter((r) => r.created_at && Date.parse(r.created_at) >= since);
  const others = inWindow.filter((r) => !isOwn(r, account));
  const quotes = others.filter((r) => r.is_quote);
  const originals = others.filter((r) => !r.is_quote && !r.is_reply);
  const byId = new Map(rows.map((r) => [r.id, r]));

  const cmp = (type: string, g: TweetRow[]) => {
    const rates = g.map(engagementRate).filter((x): x is number => x !== null);
    return {
      type, count: g.length, median_score: round(median(g.map(score)), 2),
      median_rate_pct: rates.length ? round(median(rates) * 100, 2) : null,
    };
  };

  const pairs = quotes.filter((q) => q.quoted_id && byId.has(q.quoted_id)).map((q) => ({ q, o: byId.get(q.quoted_id!)! }));
  const wins = pairs.filter(({ q, o }) => weightedEngagement(q) > weightedEngagement(o))
    .map(({ q, o }) => ({ quote: lite(q), original: lite(o), ratio: round(weightedEngagement(q) / Math.max(weightedEngagement(o), 1), 1) }))
    .sort((a, b) => b.ratio - a.ratio);

  return {
    generated_at: now.toISOString(),
    window_days: days,
    counts: { tweets: others.length, quotes: quotes.length, originals: originals.length },
    comparison: [cmp("Quote tweets", quotes), cmp("Original posts", originals)],
    top_quotes: [...quotes].sort((a, b) => score(b) - score(a)).slice(0, top).map((r) => lite(r)),
    winners: wins.slice(0, top),
    winners_total: wins.length,
    pairs_total: pairs.length,
    patterns: patterns(quotes),
    candidates: pickCandidates(rows, account, now, new Set(), 10).map((r) => lite(r, now)),
    own: inWindow.filter((r) => isOwn(r, account)).sort((a, b) => score(b) - score(a)).slice(0, top).map((r) => lite(r)),
  };
}

/** Fresh originals (not ours, not already drafted) still climbing, fastest first. */
export function pickCandidates(rows: TweetRow[], account: string, now: Date, exclude: Set<string>, limit: number): TweetRow[] {
  return rows
    .filter((r) => !r.is_quote && !r.is_reply && !isOwn(r, account) && !exclude.has(r.id))
    .filter((r) => (hoursOld(r, now) ?? 99) <= CANDIDATE_MAX_AGE_HOURS)
    .sort((a, b) => (velocity(b, now) ?? 0) - (velocity(a, now) ?? 0))
    .slice(0, limit);
}

/** The originals drawing the most quotes recently: worth pulling their top quote tweets. */
export function hottestOriginals(rows: TweetRow[], now: Date, limit: number, hours = 48): string[] {
  return rows
    .filter((r) => !r.is_quote && (r.quotes ?? 0) > 0 && (hoursOld(r, now) ?? 999) <= hours)
    .sort((a, b) => (b.quotes ?? 0) - (a.quotes ?? 0) || weightedEngagement(b) - weightedEngagement(a))
    .slice(0, limit)
    .map((r) => r.id);
}

// ---- X text length ---------------------------------------------------------
const URL_RE = /https?:\/\/\S+/g;

/** X's weighted length: most Latin text counts 1 per char, CJK/emoji 2, any URL 23. */
export function xLength(text: string): number {
  let n = 0;
  const withoutUrls = text.replace(URL_RE, () => {
    n += 23;
    return "";
  });
  for (const ch of withoutUrls) {
    const c = ch.codePointAt(0)!;
    const light = c <= 4351 || (c >= 8192 && c <= 8205) || (c >= 8208 && c <= 8223) || (c >= 8242 && c <= 8247);
    n += light ? 1 : 2;
  }
  return n;
}

export const MAX_TWEET = 280;

// ---- drafting prompt -------------------------------------------------------
export interface DraftOption { text: string; angle: string }

export function draftPrompt(source: TweetRow, report: Report | null, voice: string, account: string, options = 3) {
  const lines: string[] = [];
  lines.push(`You write quote tweets for the X account @${account || "me"}.`);
  lines.push(`Goal: a quote tweet that outperforms the post it quotes: replies, reposts, quotes and bookmarks as well as likes, and makes readers open the profile and follow. Stay credible.`);
  lines.push("");
  lines.push("Rules:");
  lines.push(`- Each option must be at most 260 characters (Japanese, Chinese or Korean: at most 130, since X counts those double). No hashtags. No links. Do not @mention anyone.`);
  lines.push("- Write in the same language as the post being quoted, unless the voice notes below name a language to always write in.");
  lines.push("- Add something: a sharp take, a useful fact you are sure of, a contrarian angle, a punchline, or a question that invites replies. Never just restate the post.");
  lines.push("- Never use dashes as punctuation (no em dash, en dash or spaced hyphen). Use a comma or a full stop instead; dashes read as AI-written.");
  lines.push("- Never invent facts, numbers, quotes or events. No insults, harassment, slurs, or claims about private individuals.");
  lines.push("- If the post is about a death, tragedy, violence, a disaster, or anything where a quote tweet would look exploitative, return an empty options list.");
  lines.push(`- Return ${options} options with different angles, best first.`);
  lines.push(`- Also set topic: the one category the quoted post belongs to.`);
  if (voice.trim()) {
    lines.push("");
    lines.push("The account's voice and style notes:");
    lines.push(voice.trim());
  }
  if (report) {
    const best = report.top_quotes.slice(0, 8);
    if (best.length) {
      lines.push("");
      lines.push("Quote tweets that performed best recently (score = engagement relative to follower count):");
      for (const q of best) lines.push(`- [score ${q.score}] ${oneLine(q.text, 220)}`);
    }
    const beat = (report.winners ?? []).slice(0, 6);
    if (beat.length) {
      lines.push("");
      lines.push("Quote tweets that got more engagement than the post they quoted (learn what made them win):");
      for (const w of beat) lines.push(`- [${w.ratio}x the original] ${oneLine(w.quote.text, 200)}  (quoting: ${oneLine(w.original.text, 80)})`);
    }
    const tips: string[] = [];
    for (const p of report.patterns) {
      const top = p.values[0], low = p.values[p.values.length - 1];
      if (top && low && top.median > low.median * 1.2) tips.push(`${p.feature}: "${top.value}" beats "${low.value}"`);
    }
    if (tips.length) {
      lines.push("");
      lines.push("Patterns in winning quote tweets: " + tips.join("; ") + ".");
    }
    const own = report.own.slice(0, 5);
    if (own.length) {
      lines.push("");
      lines.push("This account's own best recent posts (match this voice):");
      for (const o of own) lines.push(`- ${oneLine(o.text, 200)}`);
    }
  }
  const system = lines.join("\n");
  const user = [
    `Post to quote, by @${source.author} (${source.author_followers ?? "?"} followers),`,
    `${source.likes ?? 0} likes, ${source.retweets ?? 0} reposts, ${source.quotes ?? 0} quotes so far${source.lang ? `, language: ${source.lang}` : ""}:`,
    "",
    source.text ?? "",
  ].join("\n");
  return { system, user };
}

export const TOPICS = [
  "Film & TV", "Music", "Sports", "Gaming", "Tech & AI", "Business & Money", "Politics & News",
  "Celebrity", "Memes & Humor", "Lifestyle", "Science", "Other",
] as const;

export const DRAFT_SCHEMA = {
  name: "quote_tweet_options",
  strict: true,
  schema: {
    type: "object",
    additionalProperties: false,
    required: ["topic", "options"],
    properties: {
      topic: { type: "string", enum: [...TOPICS] },
      options: {
        type: "array",
        items: {
          type: "object",
          additionalProperties: false,
          required: ["text", "angle"],
          properties: { text: { type: "string" }, angle: { type: "string" } },
        },
      },
    },
  },
};

/** Em/en dashes and spaced hyphens read as AI-written: turn them into commas. Hyphenated words stay. */
export function noDashes(text: string): string {
  return text
    .replace(/[ \t]*[\u2014\u2013\u2012\u2015][ \t]*/g, ", ")
    .replace(/[ \t]+-{1,2}[ \t]+/g, ", ")
    .replace(/^,\s*/gm, "")
    .replace(/([,.!?:;])\s*,\s/g, "$1 ")
    .replace(/,\s*$/gm, "")
    .replace(/[ \t]{2,}/g, " ")
    .trim();
}

/** Parse the model's JSON and keep only options that are postable. */
export function parseOptions(content: string | null | undefined): DraftOption[] {
  if (!content) return [];
  let data: Json;
  try {
    data = JSON.parse(content);
  } catch {
    const m = /\{[\s\S]*\}/.exec(content);
    if (!m) return [];
    try {
      data = JSON.parse(m[0]);
    } catch {
      return [];
    }
  }
  const raw = Array.isArray(data?.options) ? data.options : [];
  const seen = new Set<string>();
  const out: DraftOption[] = [];
  for (const o of raw) {
    let text = typeof o?.text === "string" ? o.text.trim() : "";
    // Strip quotes only when they wrap the whole option, so a closing quote inside the text survives.
    if (/^["“][\s\S]*["”]$/.test(text) && !/["“”]/.test(text.slice(1, -1))) text = text.slice(1, -1).trim();
    text = noDashes(text);
    if (!text || xLength(text) > MAX_TWEET || seen.has(text.toLowerCase())) continue;
    seen.add(text.toLowerCase());
    out.push({ text, angle: typeof o?.angle === "string" ? o.angle.trim() : "" });
  }
  return out;
}

/** Pick a fallback model id from OpenAI's model list: newest "gpt-N-mini", else newest "gpt-N". */
export function pickModel(ids: string[]): string | null {
  const ver = (id: string) => (/^gpt-(\d+(?:\.\d+)?)/.exec(id)?.[1] ?? "0").split(".").map(Number);
  const cmp = (a: string, b: string) => {
    const [x, y] = [ver(a), ver(b)];
    return (y[0] - x[0]) || ((y[1] ?? 0) - (x[1] ?? 0));
  };
  const minis = ids.filter((i) => /^gpt-\d+(\.\d+)?-mini$/.test(i)).sort(cmp);
  if (minis.length) return minis[0];
  const base = ids.filter((i) => /^gpt-\d+(\.\d+)?$/.test(i)).sort(cmp);
  return base[0] ?? null;
}

// ---- pacing ----------------------------------------------------------------
export interface Pacing { maxPerDay: number; minGapMinutes: number }

/** When the next post may go out, or null if the 24h cap is reached. */
export function nextPostAllowedAt(postedTimes: string[], pacing: Pacing, now: Date, ignoreGap = false): Date | null {
  const dayAgo = now.getTime() - 86_400_000;
  const recent = postedTimes.map((t) => Date.parse(t)).filter((t) => t >= dayAgo).sort((a, b) => a - b);
  if (recent.length >= pacing.maxPerDay) return null;
  if (ignoreGap || !recent.length) return now;
  const next = recent[recent.length - 1] + pacing.minGapMinutes * 60_000;
  return new Date(Math.max(next, now.getTime()));
}

function oneLine(text: string | null, n: number): string {
  const t = (text ?? "").replace(/\s+/g, " ").trim();
  return t.length <= n ? t : t.slice(0, n - 1) + "…";
}

export async function sha256Hex(s: string): Promise<string> {
  const buf = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export function safeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}

/** After a real post: which handle to save as the account, and whether it disagrees with the saved one. */
export function accountFromOwnPost(saved: string, author: string | null | undefined): { set: string | null; mismatch: boolean } {
  const a = (author ?? "").trim().replace(/^@/, "");
  if (!a) return { set: null, mismatch: false };
  const s = (saved ?? "").trim().replace(/^@/, "");
  if (!s) return { set: a, mismatch: false };
  return { set: null, mismatch: s.toLowerCase() !== a.toLowerCase() };
}

/** Read the topic the model picked; anything unknown becomes "Other". */
export function parseTopic(content: string | null | undefined): string | null {
  if (!content) return null;
  try {
    const t = JSON.parse(content)?.topic;
    if (typeof t !== "string") return null;
    return (TOPICS as readonly string[]).includes(t) ? t : "Other";
  } catch {
    return null;
  }
}

// ---- topics: which subjects do best for this account ------------------------
export interface TopicStat { topic: string; posts: number; avg_likes: number; avg_engagement: number }

/** Own posts grouped by the topic of what they quoted, best average likes first. */
export function topicStats(rows: { topic: string | null; likes: number | null; retweets: number | null; replies: number | null; quotes: number | null }[]): TopicStat[] {
  const by = new Map<string, { n: number; likes: number; eng: number }>();
  for (const r of rows) {
    const k = r.topic || "Other";
    const b = by.get(k) ?? { n: 0, likes: 0, eng: 0 };
    b.n++;
    b.likes += r.likes ?? 0;
    b.eng += weightedEngagement({ likes: r.likes, retweets: r.retweets, replies: r.replies, quotes: r.quotes, bookmarks: 0 });
    by.set(k, b);
  }
  return [...by].map(([topic, b]) => ({ topic, posts: b.n, avg_likes: round(b.likes / b.n, 1), avg_engagement: round(b.eng / b.n, 1) }))
    .sort((a, b) => b.avg_likes - a.avg_likes || b.posts - a.posts);
}

// ---- keyword campaigns ------------------------------------------------------
export interface Campaign { id: string; keyword: string; url: string; mode: "quote" | "reply"; per_day: number; pitch: string; enabled: boolean; last_run_at: string | null }

export const CAMPAIGN_GAP_MINUTES = 60;

/** Search for fresh posts that mention the keyword, leaving out our own and plain reposts. */
export function campaignQuery(keyword: string, account: string): string {
  const k = keyword.trim().replace(/"/g, "");
  const q = /\s/.test(k) ? `"${k}"` : k;
  return `${q} lang:en -filter:retweets${account ? ` -from:${account}` : ""}`;
}

/** Whether a campaign may draft again: under its daily count and an hour since its last draft. */
export function campaignDue(c: Pick<Campaign, "enabled" | "per_day" | "last_run_at">, draftedLast24h: number, now: Date): boolean {
  if (!c.enabled || draftedLast24h >= c.per_day) return false;
  if (!c.last_run_at) return true;
  return now.getTime() - Date.parse(c.last_run_at) >= CAMPAIGN_GAP_MINUTES * 60_000 - 60_000;
}

/** The freshest, most-liked post that really mentions the keyword and that nobody has drafted for. */
export function pickCampaignTarget(rows: TweetRow[], keyword: string, account: string, drafted: Set<string>, now: Date): TweetRow | null {
  const k = keyword.trim().toLowerCase();
  return rows
    .filter((r) => (r.text ?? "").toLowerCase().includes(k) && !isOwn(r, account) && !drafted.has(r.id))
    .filter((r) => (hoursOld(r, now) ?? 99) <= 24)
    .sort((a, b) => weightedEngagement(b) - weightedEngagement(a))[0] ?? null;
}

/** Make sure a campaign post carries the link exactly once. */
export function ensureLink(text: string, url: string): string {
  const t = text.trim();
  if (!url || t.includes(url)) return t;
  const bare = url.replace(/^https?:\/\//, "").replace(/\/$/, "");
  if (bare && t.includes(bare)) return t;
  return `${t} ${url}`;
}

export function campaignPrompt(source: TweetRow, c: Pick<Campaign, "keyword" | "url" | "mode" | "pitch">, voice: string, account: string, options = 3) {
  const reply = c.mode === "reply";
  const lines: string[] = [];
  lines.push(`You write ${reply ? "replies" : "quote tweets"} for the X account @${account || "me"}, joining conversations about "${c.keyword}".`);
  lines.push(`The account wants to point people to ${c.url}${c.pitch.trim() ? ` (${c.pitch.trim()})` : ""}.`);
  lines.push("");
  lines.push("Rules:");
  lines.push(`- Each option must respond to what the post actually says first, then mention the link naturally. End with the link exactly as given: ${c.url}`);
  lines.push("- At most 230 characters before the link. No hashtags. Do not @mention anyone.");
  lines.push("- Sound like a real person who uses it, not an ad. No hype words, no \"check out\", no all caps.");
  lines.push("- Never use dashes as punctuation (no em dash, en dash or spaced hyphen). Use a comma or a full stop instead.");
  lines.push("- Never invent facts, numbers, quotes or features you are not sure of.");
  lines.push(`- If the post is not really about ${c.keyword}, is sad, angry, about a death, tragedy or anything where a link would look tone deaf, return an empty options list.`);
  lines.push(`- Return ${options} options with different angles, best first, and set topic: the one category the post belongs to.`);
  if (voice.trim()) {
    lines.push("");
    lines.push("The account's voice and style notes:");
    lines.push(voice.trim());
  }
  const user = [
    `Post by @${source.author} (${source.author_followers ?? "?"} followers), ${source.likes ?? 0} likes:`,
    "",
    source.text ?? "",
  ].join("\n");
  return { system: lines.join("\n"), user };
}

// ---- account analytics: X hides them below 50 followers, so count our own ----------
export interface DayStat { day: string; posts: number; views: number; likes: number; engagements: number }
export interface AccountStats {
  views_30d: number; views_today: number; posts_30d: number; engagements_30d: number;
  followers: number | null; followers_7d_ago: number | null;
  goal_views: number; goal_followers: number;
  days: DayStat[];
}

/** Views and engagement on our own posts, by UTC day, plus the follower trend and the next goals. */
export function accountStats(
  posts: { posted_at: string; views: number | null; likes: number | null; retweets: number | null; replies: number | null; quotes: number | null }[],
  followers: { ts: string; followers: number | null }[],
  now: Date,
  days = 30,
): AccountStats {
  const dayKey = (t: string | Date) => new Date(t).toISOString().slice(0, 10);
  const since = now.getTime() - days * 86_400_000;
  const byDay = new Map<string, DayStat>();
  for (let i = days - 1; i >= 0; i--) {
    const k = dayKey(new Date(now.getTime() - i * 86_400_000));
    byDay.set(k, { day: k, posts: 0, views: 0, likes: 0, engagements: 0 });
  }
  for (const p of posts) {
    if (Date.parse(p.posted_at) < since) continue;
    const d = byDay.get(dayKey(p.posted_at));
    if (!d) continue;
    d.posts++;
    d.views += p.views ?? 0;
    d.likes += p.likes ?? 0;
    d.engagements += (p.likes ?? 0) + (p.retweets ?? 0) + (p.replies ?? 0) + (p.quotes ?? 0);
  }
  const list = [...byDay.values()];
  const sum = (f: (d: DayStat) => number) => list.reduce((a, d) => a + f(d), 0);
  const series = followers.filter((f) => f.followers !== null).sort((a, b) => Date.parse(a.ts) - Date.parse(b.ts));
  const latest = series.length ? series[series.length - 1].followers : null;
  const weekAgo = now.getTime() - 7 * 86_400_000;
  const old = series.filter((f) => Date.parse(f.ts) <= weekAgo).pop() ?? series[0];
  return {
    views_30d: sum((d) => d.views),
    views_today: byDay.get(dayKey(now))?.views ?? 0,
    posts_30d: sum((d) => d.posts),
    engagements_30d: sum((d) => d.engagements),
    followers: latest,
    followers_7d_ago: old ? old.followers : null,
    goal_views: 500_000,
    goal_followers: (latest ?? 0) < 50 ? 50 : 500,
    days: list,
  };
}

// ---- original posts: explain what English-speaking fans are talking about, in Japanese -------
/** Fresh English originals that are taking off, fastest first: material for an "overseas" post. */
export function pickOriginalSources(rows: TweetRow[], account: string, now: Date, exclude: Set<string>, limit = 5): TweetRow[] {
  return rows
    .filter((r) => r.lang === "en" && !r.is_quote && !r.is_reply && !isOwn(r, account) && !exclude.has(r.id))
    .filter((r) => !String(r.source ?? "").startsWith("campaign:") && [...(r.text ?? "")].length >= 40)
    .filter((r) => (hoursOld(r, now) ?? 99) <= 24 && weightedEngagement(r) >= 50)
    .sort((a, b) => (velocity(b, now) ?? 0) - (velocity(a, now) ?? 0))
    .slice(0, limit);
}

/** Whether an original post is due: under the daily count and spread evenly across the day. */
export function originalDue(perDay: number, last24h: string[], now: Date): boolean {
  if (perDay <= 0 || last24h.length >= perDay) return false;
  if (!last24h.length) return true;
  const latest = Math.max(...last24h.map((t) => Date.parse(t)));
  return now.getTime() - latest >= (24 / perDay) * 3_600_000 - 5 * 60_000;
}

export function originalPrompt(sources: TweetRow[], voice: string, account: string, options = 3) {
  const lines: string[] = [];
  lines.push(`You write original posts for the X account @${account || "me"}, which tells Japanese fans what English speaking fans are talking about in games, anime and cosplay.`);
  lines.push("Goal: a post Japanese fans reply to, repost and bookmark, and that makes them follow the account to hear overseas news first.");
  lines.push("");
  lines.push("Rules:");
  lines.push("- Write in natural, casual Japanese, like a fan, not a news site. At most 130 characters (X counts Japanese double). No links. No hashtags. Do not @mention anyone.");
  lines.push("- Pick the one post below Japanese fans would care about most and explain it. You may open with 【海外で話題】 or a similar short tag, but vary it.");
  lines.push("- Only state what the post itself says. Never invent facts, dates, prices, numbers or quotes. If it is a rumor or an opinion, say so (噂, ファンの声).");
  lines.push("- Add a short reaction or a question that invites replies.");
  lines.push("- Never use dashes as punctuation. Use a comma or a full stop instead.");
  lines.push("- Nothing sexual or explicit, nothing involving minors, no leaks, no insults. If none of the posts is safe and worth it, return an empty options list.");
  lines.push(`- Return ${options} options with different angles, best first, and set topic.`);
  if (voice.trim()) {
    lines.push("");
    lines.push("The account's voice and style notes:");
    lines.push(voice.trim());
  }
  const user = ["English posts taking off right now:", ""];
  sources.forEach((s, i) => user.push(`${i + 1}. @${s.author} (${s.likes ?? 0} likes, ${s.retweets ?? 0} reposts): ${oneLine(s.text, 400)}`));
  user.push("", "Start each option's angle with the number of the post it is about, like \"1: ...\".");
  return { system: lines.join("\n"), user: user.join("\n") };
}

/** The model sometimes starts the text with the source number ("1: ..."): take it off. */
export function stripSourceNumber(text: string): string {
  return (text ?? "").replace(/^\s*\d+\s*[:：.．、](?!\d)\s*/, "").trim();
}

/** Which source an option is about, from an angle like "2: surprise". Defaults to the first. */
export function sourceIndexFromAngle(angle: string, count: number): number {
  const n = Number(/^\s*(\d+)/.exec(angle ?? "")?.[1]);
  return Number.isInteger(n) && n >= 1 && n <= count ? n - 1 : 0;
}
