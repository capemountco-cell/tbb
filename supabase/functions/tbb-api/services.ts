// Outbound calls: GetXAPI (X data + posting) and OpenAI (drafting). Keys come from
// Supabase Edge Function secrets and never leave the server.
import { DRAFT_SCHEMA, type DraftOption, parseOptions, parseTopic, pickModel } from "./core.ts";

// deno-lint-ignore no-explicit-any
type Json = any;

export class HttpError extends Error {
  constructor(public status: number, public body: Json, public where: string) {
    super(`${where} -> HTTP ${status}: ${typeof body === "string" ? body : JSON.stringify(body)}`.slice(0, 600));
  }
}

export class BudgetExceeded extends Error {}

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

export interface CallLog {
  (service: "getxapi" | "openai", path: string, status: number, tokens?: number): void;
}

export class GetXAPI {
  base = "https://api.getxapi.com";
  private gate: Promise<void> = Promise.resolve();
  private lastStart = 0;
  /** minGapMs: GetXAPI's free tier allows one request every 2 seconds, so requests start at least this far apart. */
  constructor(private key: string, private log: CallLog, private budgetLeft: () => boolean, private minGapMs = 2200) {}

  /** Wait for this client's next request slot; calls made in parallel go out one by one. */
  private slot(): Promise<void> {
    const turn = this.gate.then(async () => {
      const wait = this.lastStart + this.minGapMs - Date.now();
      if (wait > 0) await sleep(wait);
      this.lastStart = Date.now();
    });
    this.gate = turn;
    return turn;
  }

  private async req(method: "GET" | "POST", path: string, params?: Record<string, string | undefined>, body?: Json): Promise<Json> {
    if (!this.key) throw new HttpError(0, "TWITTER_GETXAPI_KEY is not set", path);
    if (method === "GET" && !this.budgetLeft()) throw new BudgetExceeded(`daily call budget spent (${path})`);
    const url = new URL(this.base + path);
    for (const [k, v] of Object.entries(params ?? {})) if (v) url.searchParams.set(k, v);
    let delay = 3000;
    for (let attempt = 0; ; attempt++) {
      let res: Response;
      await this.slot();
      try {
        res = await fetch(url, {
          method,
          headers: { Authorization: `Bearer ${this.key}`, Accept: "application/json", ...(body ? { "Content-Type": "application/json" } : {}) },
          body: body ? JSON.stringify(body) : undefined,
          signal: AbortSignal.timeout(45_000),
        });
      } catch (e) {
        if (method === "GET" && attempt < 2) {
          await sleep(delay);
          delay *= 2;
          continue;
        }
        throw new HttpError(0, String(e), path);
      }
      this.log("getxapi", path, res.status);
      const text = await res.text();
      let data: Json = text;
      try {
        data = text ? JSON.parse(text) : null;
      } catch { /* keep text */ }
      if (res.ok) return data;
      // 429/503 mean "not done": safe to retry, even for a post.
      // GetXAPI throttles bursts with 429 "try again shortly": back off and try a few more times.
      if ((res.status === 429 || res.status === 503 || (res.status === 502 && method === "GET")) && attempt < 4) {
        const ra = Number(res.headers.get("Retry-After") ?? (data as Json)?.retry_after);
        await sleep(Math.max(Number.isFinite(ra) && ra > 0 ? Math.min(ra * 1000, 10_000) : 0, delay));
        delay = Math.min(delay * 2, 12_000);
        continue;
      }
      throw new HttpError(res.status, data, path);
    }
  }

  private unwrap(d: Json) {
    return d && typeof d === "object" && "data" in d && "status" in d ? d.data : d;
  }

  async page(path: string, params: Record<string, string>, maxPages = 1): Promise<Json[]> {
    const out: Json[] = [];
    let cursor: string | undefined;
    for (let i = 0; i < maxPages; i++) {
      const d = await this.req("GET", path, { ...params, cursor });
      out.push(...(d?.tweets ?? []));
      cursor = d?.next_cursor ?? undefined;
      if (!d?.has_more || !cursor) break;
    }
    return out;
  }

  search(q: string, product = "Top") {
    // v2: same params; GetXAPI documents that failed v2 calls are not billed, and v1 kept answering 429.
    return this.page("/twitter/tweet/advanced_search_v2", { q, product });
  }
  quotes(id: string, product = "Top") {
    return this.page("/twitter/tweet/quotes", { id, product });
  }
  userTweets(userName: string, maxPages = 1) {
    return this.page("/twitter/user/tweets", { userName }, maxPages);
  }

  /** One tweet by id, or null. */
  async tweet(id: string): Promise<Json> {
    const d = this.unwrap(await this.req("GET", "/twitter/tweet/detail", { id }));
    return d?.tweet ?? (Array.isArray(d?.tweets) ? d.tweets[0] : d) ?? null;
  }

  async createTweet(p: { authToken: string; text: string; quoteUrl?: string | null; replyTo?: string | null; ct0?: string; proxy?: string }) {
    const body: Json = { auth_token: p.authToken, text: p.text };
    if (p.replyTo) body.reply_to_tweet_id = p.replyTo;
    else if (p.quoteUrl) body.quote_tweet_url = p.quoteUrl;
    if (p.ct0) body.ct0 = p.ct0;
    if (p.proxy) body.proxy = p.proxy;
    return this.unwrap(await this.req("POST", "/twitter/tweet/create", undefined, body));
  }
}

export class OpenAIDrafter {
  constructor(private key: string, private log: CallLog) {}

  async listModels(): Promise<string[]> {
    const res = await fetch("https://api.openai.com/v1/models", { headers: { Authorization: `Bearer ${this.key}` } });
    this.log("openai", "/v1/models", res.status);
    if (!res.ok) throw new HttpError(res.status, await res.text(), "/v1/models");
    const d = await res.json();
    return (d?.data ?? []).map((m: Json) => String(m.id));
  }

  /** Returns options and the model actually used (it may fall back if the configured one is gone). */
  async draft(model: string, system: string, user: string): Promise<{ options: DraftOption[]; model: string; topic: string | null }> {
    if (!this.key) throw new HttpError(0, "TWITTER_OPENAI_API_KEY is not set", "openai");
    for (let attempt = 0; attempt < 2; attempt++) {
      const res = await fetch("https://api.openai.com/v1/chat/completions", {
        method: "POST",
        headers: { Authorization: `Bearer ${this.key}`, "Content-Type": "application/json" },
        body: JSON.stringify({
          model,
          messages: [{ role: "system", content: system }, { role: "user", content: user }],
          response_format: { type: "json_schema", json_schema: DRAFT_SCHEMA },
          max_completion_tokens: 4000,
        }),
        signal: AbortSignal.timeout(90_000),
      });
      const text = await res.text();
      let data: Json = null;
      try {
        data = JSON.parse(text);
      } catch { /* not JSON */ }
      this.log("openai", "/v1/chat/completions", res.status, data?.usage?.total_tokens);
      if (res.ok) {
        const content = data?.choices?.[0]?.message?.content;
        return { options: parseOptions(content), model, topic: parseTopic(content) };
      }
      const code = data?.error?.code;
      if (attempt === 0 && (res.status === 404 || code === "model_not_found")) {
        const fallback = pickModel(await this.listModels());
        if (fallback && fallback !== model) {
          model = fallback;
          continue;
        }
      }
      throw new HttpError(res.status, data ?? text, "openai");
    }
    throw new HttpError(0, "no model available", "openai");
  }
}
