import assert from "node:assert/strict";
import test from "node:test";

async function render() {
  const workerUrl = new URL("../dist/server/index.js", import.meta.url);
  workerUrl.searchParams.set("test", `${process.pid}-${Date.now()}`);
  const { default: worker } = await import(workerUrl.href);

  return worker.fetch(
    new Request("http://localhost/", { headers: { accept: "text/html" } }),
    { ASSETS: { fetch: async () => new Response("Not found", { status: 404 }) } },
    { waitUntil() {}, passThroughOnException() {} },
  );
}

test("server-renders the H3 Local Studio", async () => {
  const response = await render();
  assert.equal(response.status, 200);
  assert.match(response.headers.get("content-type") ?? "", /^text\/html\b/i);

  const html = await response.text();
  assert.match(html, /<title>H3 Local Studio<\/title>/i);
  assert.match(html, /把想像交給你的/);
  assert.match(html, /一鍵部署/);
  assert.match(html, /開始生成/);
  assert.match(html, /圖片動畫/);
  assert.match(html, /影片時長/);
  assert.match(html, /清除 H3 資料/);
  assert.doesNotMatch(html, /codex-preview|react-loading-skeleton/i);
});
