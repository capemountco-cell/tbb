// tbb-api: backend for the TBB iOS app and the bot's 24/7 cycle.
//
//   POST /tbb-api/cron              pg_cron every 5 min (x-cron-secret): post due drafts; collect,
//                                   report and draft new quote tweets when the collect interval passed
//   POST /tbb-api/claim             pair the app: {token}; only works while no app is paired
//   GET  /tbb-api/state             settings, status, drafts, history         (x-tbb-token)
//   GET  /tbb-api/report            latest insights report                    (x-tbb-token)
//   POST /tbb-api/drafts/:id/save   {index, text} keep pending, change what auto-post will send
//   POST /tbb-api/drafts/:id/post   {index, text} approve and post now (cap applies, gap doesn't)
//   POST /tbb-api/drafts/:id/skip
//   POST /tbb-api/compose           {text, quote_url?, post_now?}
//   PUT  /tbb-api/settings          partial settings
//   POST /tbb-api/run               run a full cycle now
//   GET  /tbb-api/campaigns         keyword campaigns with today's counts
//   POST /tbb-api/campaigns         {keyword, url, mode, per_day, pitch}
//   PUT  /tbb-api/campaigns/:id     partial campaign; DELETE removes it
//
// Secrets (Supabase > Edge Functions > Secrets): TWITTER_GETXAPI_KEY, TWITTER_AUTH_TOKEN,
// TWITTER_OPENAI_API_KEY, optional TWITTER_CT0 and TWITTER_PROXY.
import { createClient } from "npm:@supabase/supabase-js@2";
import * as core from "./core.ts";
import { BudgetExceeded, GetXAPI, HttpError, OpenAIDrafter } from "./services.ts";

// deno-lint-ignore no-explicit-any
type Json = any;

const env = (k: string) => (Deno.env.get(k) ?? "").trim();
const db = createClient(env("SUPABASE_URL"), env("SUPABASE_SERVICE_ROLE_KEY"), { auth: { persistSession: false } });

const SECRETS = {
  getxapi: () => env("TWITTER_GETXAPI_KEY"),
  xAuth: () => env("TWITTER_AUTH_TOKEN"),
  openai: () => env("TWITTER_OPENAI_API_KEY"),
};

const SETTINGS_EDITABLE = [
  // dry_run is deliberately not editable from the app: the owner asked for real posting only.
  "account", "watch_queries", "watch_accounts", "paused", "auto_post", "approval_window_minutes",
  "max_posts_per_day", "min_gap_minutes", "collect_interval_minutes", "drafts_per_cycle", "quote_dives",
  "daily_call_budget", "voice", "openai_model", "originals_per_day",
] as const;

const json = (body: Json, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

async function must(p: PromiseLike<{ data: Json; error: Json }>): Promise<Json> {
  const { data, error } = await p;
  if (error) throw new Error(error.message ?? String(error));
  return data;
}

async function getSettings(): Promise<Json> {
  return await must(db.from("tbb_settings").select("*").eq("id", 1).single());
}

async function logRun(kind: string, summary: Json) {
  await db.from("tbb_runs").insert({ kind, summary });
}

function startOfUtcDay(now = new Date()) {
  return new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate())).toISOString();
}

async function callsToday(): Promise<number> {
  const { count } = await db.from("tbb_api_calls").select("id", { count: "exact", head: true })
    .eq("service", "getxapi").gte("ts", startOfUtcDay());
  return count ?? 0;
}

function makeClients(budget: number, used: number) {
  const pending: Json[] = [];
  let count = used;
  const log = (service: "getxapi" | "openai", path: string, status: number, tokens?: number) => {
    if (service === "getxapi") count++;
    pending.push({ service, path, status, tokens: tokens ?? null });
  };
  const flush = async () => {
    if (pending.length) await db.from("tbb_api_calls").insert(pending.splice(0));
  };
  return {
    x: new GetXAPI(SECRETS.getxapi(), log, () => count < budget),
    ai: new OpenAIDrafter(SECRETS.openai(), log),
    flush,
  };
}

// ---- tweets ----------------------------------------------------------------
async function storeTweets(raw: Json[], source: string): Promise<number> {
  const rows = new Map<string, core.TweetRow>();
  for (const t of raw) {
    if (t?.retweeted_tweet) continue; // plain reposts say nothing about what content works
    const r = core.normalizeTweet(t, source);
    if (r) rows.set(r.id, r);
  }
  if (!rows.size) return 0;
  const now = new Date().toISOString();
  const list = [...rows.values()].map((r) => ({ ...r, last_seen: now }));
  await must(db.from("tbb_tweets").upsert(list, { onConflict: "id" }));
  await must(db.from("tbb_snapshots").insert(list.map((r) => ({
    tweet_id: r.id, ts: now, likes: r.likes, retweets: r.retweets, replies: r.replies,
    quotes: r.quotes, views: r.views, bookmarks: r.bookmarks,
  }))));
  return rows.size;
}

async function recentTweets(days: number): Promise<core.TweetRow[]> {
  const since = new Date(Date.now() - days * 86_400_000).toISOString();
  return await must(db.from("tbb_tweets").select("*").gte("created_at", since).order("created_at", { ascending: false }).limit(5000));
}

async function collect(s: Json, x: GetXAPI) {
  const stats = { tweets: 0, errors: [] as string[], budget_stopped: false };
  const run = async (label: string, fn: () => Promise<Json[]>, source: string) => {
    if (stats.budget_stopped) return;
    try {
      stats.tweets += await storeTweets(await fn(), source);
    } catch (e) {
      if (e instanceof BudgetExceeded) stats.budget_stopped = true;
      else stats.errors.push(`${label}: ${(e as Error).message}`.slice(0, 300));
    }
  };
  const jobs: Promise<void>[] = [];
  for (const q of s.watch_queries as string[]) {
    jobs.push(run(`search ${q} (quotes)`, () => x.search(`${q} filter:quote`), `query:${q}`));
    // Fresh posts to quote. Kept simple: GetXAPI kept refusing the "-filter:quote -filter:replies" form.
    jobs.push(run(`search ${q} (latest)`, () => x.search(q, "Latest"), `query:${q}`));
  }
  for (const a of s.watch_accounts as string[]) jobs.push(run(`@${a}`, () => x.userTweets(a), `account:${a}`));
  // Our own posts: views keep climbing for a day or two, so re-read further back every 3 hours.
  if (s.account) {
    const deep = new Date().getUTCHours() % 3 === 0 && new Date().getUTCMinutes() < 30;
    jobs.push(run("own timeline", () => x.userTweets(s.account, deep ? 8 : 2), "own"));
  }
  await Promise.all(jobs);

  if (s.quote_dives > 0 && !stats.budget_stopped) {
    const rows = await recentTweets(2);
    const ids = core.hottestOriginals(rows, new Date(), s.quote_dives);
    await Promise.all(ids.map((id) => run(`quotes of ${id}`, () => x.quotes(id), `quotes:${id}`)));
  }
  return stats;
}

async function makeReport(s: Json): Promise<core.Report> {
  const report = core.buildReport(await recentTweets(7), s.account, new Date());
  await must(db.from("tbb_reports").insert({ data: report }));
  await db.from("tbb_settings").update({ last_report_at: new Date().toISOString() }).eq("id", 1);
  return report;
}

async function latestReport(): Promise<core.Report | null> {
  const { data } = await db.from("tbb_reports").select("data").order("created_at", { ascending: false }).limit(1).maybeSingle();
  return (data?.data as core.Report) ?? null;
}

// ---- drafting --------------------------------------------------------------
async function draftNew(s: Json, ai: OpenAIDrafter, report: core.Report | null) {
  const out = { drafted: 0, declined: 0, errors: [] as string[] };
  if (s.drafts_per_cycle <= 0) return out;
  if (!SECRETS.openai()) {
    out.errors.push("TWITTER_OPENAI_API_KEY is not set");
    return out;
  }
  const now = new Date();
  // Posts found by keyword campaigns are theirs to answer, with the link.
  const rows = (await recentTweets(1)).filter((r) => !String(r.source ?? "").startsWith("campaign:"));
  const pool = core.pickCandidates(rows, s.account, now, new Set(), 50);
  if (!pool.length) return out;
  const existing: Json[] = await must(db.from("tbb_drafts").select("source_tweet_id").in("source_tweet_id", pool.map((r) => r.id)));
  const done = new Set(existing.map((d) => d.source_tweet_id));
  const picks = pool.filter((r) => !done.has(r.id)).slice(0, s.drafts_per_cycle);

  let model = s.openai_model as string;
  await Promise.all(picks.map(async (src) => {
    const { system, user } = core.draftPrompt(src, report, s.voice, s.account);
    try {
      const res = await ai.draft(model, system, user);
      if (res.model !== model) {
        model = res.model;
        await db.from("tbb_settings").update({ openai_model: model }).eq("id", 1);
      }
      const base = {
        kind: "quote", source_tweet_id: src.id, source_url: src.url, source_author: src.author, source_text: src.text,
        source_metrics: { likes: src.likes, retweets: src.retweets, replies: src.replies, quotes: src.quotes, views: src.views, followers: src.author_followers, created_at: src.created_at },
        options: res.options,
        topic: res.topic,
      };
      if (!res.options.length) {
        out.declined++;
        await db.from("tbb_drafts").insert({ ...base, status: "skipped", decided_by: "auto", error: "Model declined: sensitive topic or no usable option" });
        return;
      }
      const autoAt = new Date(Date.now() + s.approval_window_minutes * 60_000).toISOString();
      const { error } = await db.from("tbb_drafts").insert({ ...base, status: "pending", auto_post_at: autoAt });
      if (!error) out.drafted++;
    } catch (e) {
      out.errors.push(`draft ${src.id}: ${(e as Error).message}`.slice(0, 300));
    }
  }));
  return out;
}

// ---- original posts --------------------------------------------------------
async function draftOriginal(s: Json, ai: OpenAIDrafter) {
  const out = { drafted: 0, declined: 0, errors: [] as string[] };
  if (!s.originals_per_day || !SECRETS.openai()) return out;
  const since = new Date(Date.now() - 86_400_000).toISOString();
  const recent: Json[] = await must(db.from("tbb_drafts").select("created_at").eq("kind", "original").gte("created_at", since));
  const now = new Date();
  if (!core.originalDue(s.originals_per_day, recent.map((r) => r.created_at), now)) return out;
  const pool = core.pickOriginalSources(await recentTweets(1), s.account, now, new Set(), 40);
  if (!pool.length) return out;
  const used: Json[] = await must(db.from("tbb_drafts").select("source_tweet_id").in("source_tweet_id", pool.map((r) => r.id)));
  const taken = new Set(used.map((d) => d.source_tweet_id));
  const sources = pool.filter((r) => !taken.has(r.id)).slice(0, 5);
  if (!sources.length) return out;
  try {
    const { system, user } = core.originalPrompt(sources, s.voice, s.account);
    const res = await ai.draft(s.openai_model, system, user);
    const first = res.options[0];
    const src = sources[core.sourceIndexFromAngle(first?.angle || first?.text || "", sources.length)];
    const base = {
      kind: "original", source_tweet_id: src.id, source_url: src.url, source_author: src.author, source_text: src.text,
      source_metrics: { likes: src.likes, retweets: src.retweets, replies: src.replies, quotes: src.quotes, views: src.views, followers: src.author_followers, created_at: src.created_at },
      options: res.options.map((o) => ({ text: core.stripSourceNumber(o.text), angle: core.stripSourceNumber(o.angle) })),
      topic: res.topic,
    };
    if (!res.options.length) {
      out.declined++;
      await db.from("tbb_drafts").insert({ ...base, status: "skipped", decided_by: "auto", error: "Model declined: nothing safe or worth explaining" });
      return out;
    }
    const autoAt = new Date(Date.now() + s.approval_window_minutes * 60_000).toISOString();
    const { error } = await db.from("tbb_drafts").insert({ ...base, status: "pending", auto_post_at: autoAt });
    if (!error) out.drafted++;
  } catch (e) {
    out.errors.push(`original: ${(e as Error).message}`.slice(0, 300));
  }
  return out;
}

// ---- keyword campaigns -----------------------------------------------------
async function campaignDraftCounts(): Promise<Map<string, number>> {
  const since = new Date(Date.now() - 86_400_000).toISOString();
  const rows: Json[] = await must(db.from("tbb_drafts").select("campaign_id").not("campaign_id", "is", null).gte("created_at", since)
    .not("status", "in", "(skipped,expired,failed)"));
  const m = new Map<string, number>();
  for (const r of rows) m.set(r.campaign_id, (m.get(r.campaign_id) ?? 0) + 1);
  return m;
}

async function runCampaigns(s: Json, x: GetXAPI, ai: OpenAIDrafter) {
  const out = { drafted: 0, declined: 0, errors: [] as string[] };
  const list: core.Campaign[] = await must(db.from("tbb_campaigns").select("*").eq("enabled", true));
  if (!list.length || !SECRETS.openai() || !SECRETS.getxapi()) return out;
  const counts = await campaignDraftCounts();
  const now = new Date();
  await Promise.all(list.map(async (c) => {
    if (!core.campaignDue(c, counts.get(c.id) ?? 0, now)) return;
    try {
      await db.from("tbb_campaigns").update({ last_run_at: now.toISOString() }).eq("id", c.id);
      const raw = await x.search(core.campaignQuery(c.keyword, s.account), "Latest");
      await storeTweets(raw, `campaign:${c.id}`);
      const rows = raw.filter((t: Json) => !t?.retweeted_tweet).map((t: Json) => core.normalizeTweet(t, `campaign:${c.id}`)).filter(Boolean) as core.TweetRow[];
      const ids = rows.map((r) => r.id);
      const seen: Json[] = ids.length ? await must(db.from("tbb_drafts").select("source_tweet_id").in("source_tweet_id", ids)) : [];
      const target = core.pickCampaignTarget(rows, c.keyword, s.account, new Set(seen.map((d) => d.source_tweet_id)), now);
      if (!target) return;
      const { system, user } = core.campaignPrompt(target, c, s.voice, s.account);
      const res = await ai.draft(s.openai_model, system, user);
      const options = res.options.map((o) => ({ ...o, text: core.ensureLink(o.text, c.url) })).filter((o) => core.xLength(o.text) <= core.MAX_TWEET);
      const base = {
        kind: c.mode === "reply" ? "reply" : "quote", campaign_id: c.id, topic: res.topic,
        source_tweet_id: target.id, source_url: target.url, source_author: target.author, source_text: target.text,
        source_metrics: { likes: target.likes, retweets: target.retweets, replies: target.replies, quotes: target.quotes, views: target.views, followers: target.author_followers, created_at: target.created_at },
        options,
      };
      if (!options.length) {
        out.declined++;
        await db.from("tbb_drafts").insert({ ...base, status: "skipped", decided_by: "auto", error: "Model declined: off topic or sensitive" });
        return;
      }
      // Quote tweets go out on their own like any draft. Replies wait for the owner: no auto_post_at.
      const autoAt = c.mode === "quote" ? new Date(Date.now() + s.approval_window_minutes * 60_000).toISOString() : null;
      const { error } = await db.from("tbb_drafts").insert({ ...base, status: "pending", auto_post_at: autoAt });
      if (!error) out.drafted++;
    } catch (e) {
      out.errors.push(`campaign ${c.keyword}: ${(e as Error).message}`.slice(0, 300));
    }
  }));
  return out;
}

async function campaignsWithStats(): Promise<Json[]> {
  const list: Json[] = await must(db.from("tbb_campaigns").select("*").order("created_at"));
  if (!list.length) return [];
  const since = new Date(Date.now() - 86_400_000).toISOString();
  const recent: Json[] = await must(db.from("tbb_drafts").select("campaign_id,status,created_at,source_author,source_text,posted_at")
    .in("campaign_id", list.map((c) => c.id)).gte("created_at", since).order("created_at", { ascending: false }));
  return list.map((c) => {
    const mine = recent.filter((d) => d.campaign_id === c.id);
    const last = mine[0];
    return {
      ...c,
      posted_today: mine.filter((d) => d.status === "posted").length,
      waiting: mine.filter((d) => ["pending", "approved"].includes(d.status)).length,
      last_match: last ? { author: last.source_author, text: last.source_text, at: last.created_at, status: last.status } : null,
    };
  });
}

function cleanCampaign(body: Json, partial: boolean): Json {
  const out: Json = {};
  if (!partial || "keyword" in body) out.keyword = String(body?.keyword ?? "").trim().slice(0, 100);
  if (!partial || "url" in body) {
    let u = String(body?.url ?? "").trim();
    if (u && !/^https?:\/\//i.test(u)) u = `https://${u}`;
    out.url = u;
  }
  if (!partial || "mode" in body) out.mode = body?.mode === "reply" ? "reply" : "quote";
  if (!partial || "per_day" in body) out.per_day = Math.max(1, Math.min(10, Math.trunc(Number(body?.per_day) || 5)));
  if (!partial || "pitch" in body) out.pitch = String(body?.pitch ?? "").trim().slice(0, 300);
  if ("enabled" in (body ?? {})) out.enabled = !!body.enabled;
  return out;
}

async function topicReport(): Promise<core.TopicStat[]> {
  const since = new Date(Date.now() - 30 * 86_400_000).toISOString();
  const posts: Json[] = await must(db.from("tbb_drafts").select("posted_tweet_id,topic").eq("status", "posted").gte("posted_at", since).not("posted_tweet_id", "is", null));
  if (!posts.length) return [];
  const perf: Json[] = await must(db.from("tbb_tweets").select("id,likes,retweets,replies,quotes").in("id", posts.map((p) => p.posted_tweet_id)));
  const byId = new Map(perf.map((p) => [p.id, p]));
  return core.topicStats(posts.map((p) => ({ topic: p.topic, ...(byId.get(p.posted_tweet_id) ?? { likes: 0, retweets: 0, replies: 0, quotes: 0 }) })));
}

async function accountReport(): Promise<core.AccountStats> {
  const since = new Date(Date.now() - 30 * 86_400_000).toISOString();
  const posts: Json[] = [];
  for (let from = 0; ; from += 1000) { // PostgREST returns at most 1000 rows a request
    const page: Json[] = await must(db.from("tbb_drafts").select("posted_at,posted_tweet_id").eq("status", "posted").gte("posted_at", since)
      .not("posted_tweet_id", "is", null).order("posted_at").range(from, from + 999));
    posts.push(...page);
    if (page.length < 1000) break;
  }
  const ids = posts.map((p) => p.posted_tweet_id);
  const perf: Json[] = [];
  for (let i = 0; i < ids.length; i += 200) {
    perf.push(...await must(db.from("tbb_tweets").select("id,views,likes,retweets,replies,quotes").in("id", ids.slice(i, i + 200))));
  }
  const byId = new Map(perf.map((p) => [p.id, p]));
  const runs: Json[] = await must(db.from("tbb_runs").select("ts,summary").eq("kind", "reach").gte("ts", since).order("ts"));
  const own: Json = await must(db.from("tbb_tweets").select("author_followers,last_seen").eq("source", "own").order("last_seen", { ascending: false }).limit(1).maybeSingle());
  const followers = runs.map((r) => ({ ts: r.ts, followers: r.summary?.followers ?? null }));
  if (own) followers.push({ ts: own.last_seen, followers: own.author_followers });
  return core.accountStats(
    posts.map((p) => ({ posted_at: p.posted_at, ...(byId.get(p.posted_tweet_id) ?? { views: 0, likes: 0, retweets: 0, replies: 0, quotes: 0 }) })),
    followers, new Date(),
  );
}

// ---- posting ---------------------------------------------------------------
async function postedTimes(s: Json): Promise<string[]> {
  const since = new Date(Date.now() - 86_400_000).toISOString();
  const statuses = s.dry_run ? ["dry_run"] : ["posted"];
  const rows: Json[] = await must(db.from("tbb_drafts").select("posted_at").in("status", statuses).gte("posted_at", since));
  return rows.map((r) => r.posted_at);
}

function draftText(d: Json): string {
  return (d.final_text ?? d.options?.[d.chosen_index]?.text ?? d.options?.[0]?.text ?? "").trim();
}

/** Post one draft if pacing allows. With draftId, post that approved draft (gap ignored, cap kept). */
async function postOne(s: Json, x: GetXAPI, draftId?: string): Promise<Json> {
  const now = new Date();
  const allowed = core.nextPostAllowedAt(await postedTimes(s), { maxPerDay: s.max_posts_per_day, minGapMinutes: s.min_gap_minutes }, now, !!draftId);
  if (!allowed) return { posted: false, reason: `Daily cap of ${s.max_posts_per_day} posts reached` };
  if (allowed > now) return { posted: false, reason: "Waiting for the gap between posts", next_at: allowed.toISOString() };

  let draft: Json = null;
  if (draftId) {
    draft = await must(db.from("tbb_drafts").select("*").eq("id", draftId).maybeSingle());
  } else {
    draft = await must(db.from("tbb_drafts").select("*").eq("status", "approved").order("created_at").limit(1).maybeSingle());
    if (!draft && s.auto_post) {
      draft = await must(db.from("tbb_drafts").select("*").eq("status", "pending").lte("auto_post_at", now.toISOString())
        .order("auto_post_at").limit(1).maybeSingle());
    }
  }
  if (!draft) return { posted: false, reason: "Nothing due" };
  const prev = draft.status;
  if (!["approved", "pending"].includes(prev)) return { posted: false, reason: `Draft is ${prev}` };

  // Claim it atomically so two runs never post the same draft.
  const claimed: Json[] = await must(db.from("tbb_drafts").update({ status: "posting", posting_at: now.toISOString() }).eq("id", draft.id).eq("status", prev).select("id"));
  if (!claimed.length) return { posted: false, reason: "Already being posted" };

  let text = core.noDashes(draftText(draft)); // dashes read as AI-written, even in text you edited
  if (draft.campaign_id) {
    const c = await must(db.from("tbb_campaigns").select("url").eq("id", draft.campaign_id).maybeSingle()) as Json;
    if (c?.url) text = core.ensureLink(text, c.url);
  }
  const decided = prev === "pending" ? "auto" : (draft.decided_by ?? "you");
  if (!text) {
    await db.from("tbb_drafts").update({ status: "failed", error: "Empty text", decided_by: decided }).eq("id", draft.id);
    return { posted: false, reason: "Empty text" };
  }
  if (s.dry_run) {
    await db.from("tbb_drafts").update({ status: "dry_run", final_text: text, posted_at: now.toISOString(), decided_by: decided }).eq("id", draft.id);
    await logRun("post", { draft: draft.id, dry_run: true });
    return { posted: true, dry_run: true, draft_id: draft.id };
  }
  if (!SECRETS.xAuth()) {
    await db.from("tbb_drafts").update({ status: prev }).eq("id", draft.id);
    return { posted: false, reason: "TWITTER_AUTH_TOKEN is not set" };
  }
  try {
    const res = await x.createTweet({
      authToken: SECRETS.xAuth(), text,
      quoteUrl: draft.kind === "reply" || draft.kind === "original" ? null : draft.source_url,
      replyTo: draft.kind === "reply" ? draft.source_tweet_id : null,
      ct0: env("TWITTER_CT0") || undefined, proxy: env("TWITTER_PROXY") || undefined,
    });
    const tweetId = res?.id ? String(res.id) : null;
    await db.from("tbb_drafts").update({ status: "posted", final_text: text, posted_at: new Date().toISOString(), posted_tweet_id: tweetId, decided_by: decided, error: null }).eq("id", draft.id);
    await logRun("post", { draft: draft.id, tweet: tweetId });
    if (tweetId) await learnAccount(s, x, tweetId);
    return { posted: true, draft_id: draft.id, tweet_id: tweetId };
  } catch (e) {
    const status = e instanceof HttpError ? e.status : 0;
    if (status === 402) {
      // Out of GetXAPI credits: nothing was posted. Keep the draft and stop drafting until credits are back.
      await db.from("tbb_drafts").update({ status: prev, error: "GetXAPI is out of credits, waiting" }).eq("id", draft.id);
      await logRun("error", { stage: "credits", error: "GetXAPI is out of credits, so nothing can be posted. Add credits at getxapi.com; the bot carries on by itself." });
      return { posted: false, reason: "GetXAPI is out of credits", out_of_credits: true };
    }
    if (status === 429 || status === 503 || status === 0) {
      await db.from("tbb_drafts").update({ status: prev, error: `Throttled, will retry: ${(e as Error).message}`.slice(0, 500) }).eq("id", draft.id);
      return { posted: false, reason: "X is throttling posts; will retry" };
    }
    await db.from("tbb_drafts").update({ status: "failed", error: (e as Error).message.slice(0, 500), decided_by: decided }).eq("id", draft.id);
    await logRun("error", { stage: "post", draft: draft.id, error: (e as Error).message.slice(0, 500) });
    return { posted: false, reason: (e as Error).message };
  }
}

/** The auth_token can't be asked whose it is, so read the author off our own new post. */
async function learnAccount(s: Json, x: GetXAPI, tweetId: string) {
  try {
    const t = await x.tweet(tweetId);
    const { set, mismatch } = core.accountFromOwnPost(s.account, t?.author?.userName);
    if (set) {
      await db.from("tbb_settings").update({ account: set, updated_at: new Date().toISOString() }).eq("id", 1);
      s.account = set;
      await logRun("account", { account: set, learned_from: tweetId });
    } else if (mismatch) {
      await logRun("error", { stage: "account", error: `Posts go out as @${t.author.userName}, but Settings says @${s.account}. Fix the handle in Settings or the TWITTER_AUTH_TOKEN secret.` });
    }
    if (t) await storeTweets([t], "own");
  } catch (e) {
    console.error("learnAccount", e);
  }
}

async function expireStale() {
  // Without auto-post, undecided drafts go stale once the post they quote is old news.
  const cutoff = new Date(Date.now() - core.CANDIDATE_MAX_AGE_HOURS * 3_600_000).toISOString();
  await db.from("tbb_drafts").update({ status: "expired" }).eq("status", "pending").lt("created_at", cutoff);
  // A run that died mid-post leaves "posting": hand it back after 10 minutes.
  const stuck = new Date(Date.now() - 10 * 60_000).toISOString();
  await db.from("tbb_drafts").update({ status: "approved" }).eq("status", "posting").lt("posting_at", stuck);
}

// ---- the cycle -------------------------------------------------------------
async function cycle(force: boolean): Promise<Json> {
  const s = await getSettings();
  if (s.paused && !force) return { paused: true };
  const { x, ai, flush } = makeClients(s.daily_call_budget, await callsToday());
  const out: Json = {};
  try {
    await expireStale();
    out.post = await postOne(s, x);

    const cutoff = new Date(Date.now() - (s.collect_interval_minutes * 60_000 - 30_000)).toISOString();
    let q = db.from("tbb_settings").update({ last_collect_at: new Date().toISOString() }).eq("id", 1);
    if (!force) q = q.or(`last_collect_at.is.null,last_collect_at.lte.${cutoff}`);
    const claimed: Json[] = await must(q.select("id"));
    if (!claimed.length) return out;

    if (!SECRETS.getxapi()) {
      out.collect = { error: "TWITTER_GETXAPI_KEY is not set" };
    } else {
      out.collect = await collect(s, x);
      await logRun("collect", out.collect);
    }
    const report = await makeReport(s);
    // Don't spend OpenAI credits on drafts that can't be posted.
    if (out.post?.out_of_credits) return out;
    out.draft = await draftNew(s, ai, report);
    await logRun("draft", out.draft);
    out.original = await draftOriginal(s, ai);
    if (out.original.drafted || out.original.declined || out.original.errors.length) await logRun("original", out.original);
    out.campaigns = await runCampaigns(s, x, ai);
    if (out.campaigns.drafted || out.campaigns.errors.length) await logRun("campaign", out.campaigns);
    // A fresh draft with a zero approval window can go straight out.
    if (!out.post?.posted) out.post = await postOne(s, x);
    return out;
  } catch (e) {
    await logRun("error", { stage: "cycle", error: (e as Error).message.slice(0, 500) });
    throw e;
  } finally {
    await flush();
  }
}

// ---- app endpoints ---------------------------------------------------------
async function authed(req: Request, kind: "app" | "cron"): Promise<boolean> {
  const token = req.headers.get(kind === "cron" ? "x-cron-secret" : "x-tbb-token") ?? "";
  if (token.length < 16) return false;
  const row = await must(db.from("tbb_auth").select("token_hash").eq("kind", kind).maybeSingle()) as Json;
  if (!row) return false;
  return core.safeEqual(await core.sha256Hex(token), row.token_hash);
}

async function state(): Promise<Json> {
  const s = await getSettings();
  const [pending, history, runs, calls, times] = await Promise.all([
    must(db.from("tbb_drafts").select("*").in("status", ["pending", "approved", "posting"]).order("created_at", { ascending: false }).limit(100)),
    must(db.from("tbb_drafts").select("*").not("status", "in", "(pending,approved,posting)").order("created_at", { ascending: false }).limit(100)),
    must(db.from("tbb_runs").select("*").order("ts", { ascending: false }).limit(10)),
    callsToday(),
    postedTimes(s),
  ]);
  const ownIds = (history as Json[]).map((d) => d.posted_tweet_id).filter(Boolean);
  const perf: Json[] = ownIds.length
    ? await must(db.from("tbb_tweets").select("id,likes,retweets,replies,quotes,views").in("id", ownIds))
    : [];
  const perfById = new Map(perf.map((p) => [p.id, p]));
  const next = core.nextPostAllowedAt(times, { maxPerDay: s.max_posts_per_day, minGapMinutes: s.min_gap_minutes }, new Date());
  return {
    settings: s,
    status: {
      secrets: { getxapi: !!SECRETS.getxapi(), x_auth_token: !!SECRETS.xAuth(), openai: !!SECRETS.openai() },
      calls_today: calls,
      posts_today: times.length,
      next_post_allowed_at: next?.toISOString() ?? null,
      runs,
      server_time: new Date().toISOString(),
    },
    queue: pending,
    campaigns: await campaignsWithStats(),
    history: (history as Json[]).map((d) => ({ ...d, performance: perfById.get(d.posted_tweet_id) ?? null })),
  };
}

function cleanSettings(body: Json): Json {
  const out: Json = {};
  for (const k of SETTINGS_EDITABLE) if (k in (body ?? {})) out[k] = body[k];
  if ("account" in out) out.account = String(out.account ?? "").trim().replace(/^@/, "");
  for (const k of ["watch_queries", "watch_accounts"]) {
    if (k in out) {
      out[k] = (Array.isArray(out[k]) ? out[k] : []).map((v: Json) => String(v).trim().replace(k === "watch_accounts" ? /^@/ : /^$/, "")).filter(Boolean).slice(0, 20);
    }
  }
  out.updated_at = new Date().toISOString();
  return out;
}

async function handle(req: Request): Promise<Response> {
  const url = new URL(req.url);
  const path = url.pathname.replace(/^.*?\/tbb-api/, "") || "/";
  const m = req.method;
  const body = m === "GET" ? null : await req.json().catch(() => ({}));

  if (path === "/cron" && m === "POST") {
    if (!(await authed(req, "cron"))) return json({ error: "unauthorized" }, 401);
    return json(await cycle(false));
  }

  if (path === "/claim" && m === "POST") {
    const token = String(body?.token ?? "");
    if (token.length < 32) return json({ error: "token too short" }, 400);
    const hash = await core.sha256Hex(token);
    const existing = await must(db.from("tbb_auth").select("token_hash").eq("kind", "app").maybeSingle()) as Json;
    if (existing) {
      return core.safeEqual(existing.token_hash, hash)
        ? json({ ok: true })
        : json({ error: "This bot is already paired with another device. Delete the 'app' row in tbb_auth to pair again." }, 409);
    }
    const { error } = await db.from("tbb_auth").insert({ kind: "app", token_hash: hash });
    if (error) return json({ error: "Pairing raced with another device; try again." }, 409);
    return json({ ok: true });
  }

  if (!(await authed(req, "app"))) {
    await new Promise((r) => setTimeout(r, 400));
    return json({ error: "unauthorized" }, 401);
  }

  if (path === "/state" && m === "GET") return json(await state());

  if (path === "/report" && m === "GET") {
    const r = await latestReport() ?? core.buildReport(await recentTweets(7), (await getSettings()).account, new Date());
    return json({ ...r, topics: await topicReport(), account: await accountReport() });
  }

  if (path === "/settings" && m === "PUT") {
    await must(db.from("tbb_settings").update(cleanSettings(body)).eq("id", 1));
    return json(await state());
  }

  if (path === "/run" && m === "POST") return json(await cycle(true));

  if (path === "/compose" && m === "POST") {
    const text = String(body?.text ?? "").trim();
    if (!text) return json({ error: "Text is empty" }, 400);
    if (core.xLength(text) > core.MAX_TWEET) return json({ error: `Too long for X (${core.xLength(text)}/${core.MAX_TWEET})` }, 400);
    let quote: string | null = body?.quote_url ? String(body.quote_url).trim() : null;
    if (quote && /^\d+$/.test(quote)) quote = `https://x.com/i/status/${quote}`;
    if (quote && !/^https:\/\/(x|twitter)\.com\/\w+\/status\/\d+/.test(quote)) return json({ error: "Quote must be an x.com post link" }, 400);
    const d = await must(db.from("tbb_drafts").insert({
      kind: "manual", source_url: quote, final_text: text, options: [{ text, angle: "Written by you" }],
      status: "approved", decided_by: "you",
    }).select("*").single()) as Json;
    let post: Json = null;
    if (body?.post_now) {
      const s = await getSettings();
      const { x, flush } = makeClients(s.daily_call_budget, await callsToday());
      post = await postOne(s, x, d.id);
      await flush();
    }
    return json({ draft: d, post });
  }

  if (path === "/campaigns" && m === "GET") return json(await campaignsWithStats());
  if (path === "/campaigns" && m === "POST") {
    const c = cleanCampaign(body, false);
    if (!c.keyword) return json({ error: "Enter a keyword" }, 400);
    if (!/^https?:\/\/[^\s.]+\.[^\s]+$/i.test(c.url)) return json({ error: "Enter a full link, like https://example.com" }, 400);
    await must(db.from("tbb_campaigns").insert(c));
    return json(await state());
  }
  const cm = /^\/campaigns\/([0-9a-f-]{36})$/.exec(path);
  if (cm && m === "PUT") {
    const c = cleanCampaign(body, true);
    if ("keyword" in c && !c.keyword) return json({ error: "Enter a keyword" }, 400);
    if ("url" in c && !/^https?:\/\/[^\s.]+\.[^\s]+$/i.test(c.url)) return json({ error: "Enter a full link, like https://example.com" }, 400);
    await must(db.from("tbb_campaigns").update(c).eq("id", cm[1]));
    return json(await state());
  }
  if (cm && m === "DELETE") {
    await db.from("tbb_drafts").update({ status: "skipped", decided_by: "you" }).eq("campaign_id", cm[1]).in("status", ["pending", "approved"]);
    await must(db.from("tbb_campaigns").delete().eq("id", cm[1]));
    return json(await state());
  }

  const dm = /^\/drafts\/([0-9a-f-]{36})\/(save|post|skip)$/.exec(path);
  if (dm && m === "POST") {
    const [, id, action] = dm;
    const d = await must(db.from("tbb_drafts").select("*").eq("id", id).maybeSingle()) as Json;
    if (!d) return json({ error: "Draft not found" }, 404);
    if (!["pending", "approved"].includes(d.status)) return json({ error: `Draft is already ${d.status}` }, 409);
    if (action === "skip") {
      await db.from("tbb_drafts").update({ status: "skipped", decided_by: "you" }).eq("id", id);
      return json({ ok: true });
    }
    const idx = Number.isInteger(body?.index) ? Math.max(0, Math.min(body.index, (d.options?.length ?? 1) - 1)) : d.chosen_index;
    const text = String(body?.text ?? d.options?.[idx]?.text ?? "").trim();
    if (!text) return json({ error: "Text is empty" }, 400);
    if (core.xLength(text) > core.MAX_TWEET) return json({ error: `Too long for X (${core.xLength(text)}/${core.MAX_TWEET})` }, 400);
    const patch: Json = { chosen_index: idx, final_text: text };
    if (action === "post") Object.assign(patch, { status: "approved", decided_by: "you" });
    await must(db.from("tbb_drafts").update(patch).eq("id", id));
    if (action === "save") return json({ ok: true });
    const s = await getSettings();
    const { x, flush } = makeClients(s.daily_call_budget, await callsToday());
    const post = await postOne(s, x, id);
    await flush();
    return json({ ok: true, post });
  }

  return json({ error: "not found" }, 404);
}

Deno.serve(async (req) => {
  try {
    return await handle(req);
  } catch (e) {
    console.error(e);
    return json({ error: (e as Error).message ?? "server error" }, 500);
  }
});
