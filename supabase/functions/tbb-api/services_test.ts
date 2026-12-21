import { assert, assertEquals } from "jsr:@std/assert@1";
import { GetXAPI } from "./services.ts";

Deno.test("GetXAPI spaces requests made in parallel", async () => {
  const starts: number[] = [];
  const realFetch = globalThis.fetch;
  globalThis.fetch = (() => {
    starts.push(Date.now());
    return Promise.resolve(new Response(JSON.stringify({ tweets: [{ id: "1" }], has_more: false }), { status: 200 }));
  }) as typeof fetch;
  try {
    const x = new GetXAPI("k", () => {}, () => true, 150);
    const res = await Promise.all([x.search("a"), x.search("b"), x.userTweets("c")]);
    assertEquals(res.map((r) => r.length), [1, 1, 1]);
    assertEquals(starts.length, 3);
    for (let i = 1; i < starts.length; i++) assert(starts[i] - starts[i - 1] >= 140, `gap ${starts[i] - starts[i - 1]}ms`);
  } finally {
    globalThis.fetch = realFetch;
  }
});

Deno.test("GetXAPI retries a 429 after waiting", async () => {
  let n = 0;
  const realFetch = globalThis.fetch;
  globalThis.fetch = (() => {
    n++;
    return Promise.resolve(n === 1
      ? new Response(JSON.stringify({ error: "slow down", retry_after: 0.05 }), { status: 429 })
      : new Response(JSON.stringify({ tweets: [], has_more: false }), { status: 200 }));
  }) as typeof fetch;
  try {
    const x = new GetXAPI("k", () => {}, () => true, 10);
    assertEquals(await x.search("a"), []);
    assertEquals(n, 2);
  } finally {
    globalThis.fetch = realFetch;
  }
});
