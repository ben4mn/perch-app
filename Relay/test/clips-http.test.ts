// End to end: the clip routes of a real Relay, over HTTP, with a Git remote. The Relay's own fetches answer
// from fixtures (stub-network.ts), and it runs in UTC, as the hosted container did, to prove clip dates
// don't depend on the machine's time zone.
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StreamableHTTPClientTransport } from "@modelcontextprotocol/sdk/client/streamableHttp.js";
import assert from "node:assert/strict";
import { execFileSync, spawn, type ChildProcess } from "node:child_process";
import { createHash } from "node:crypto";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import http from "node:http";
import { tmpdir } from "node:os";
import path from "node:path";
import { after, before, test } from "node:test";
import { decodeClip } from "../src/clips/card.js";
import { POST_IMAGE_BYTES, POST_IMAGE_URL, TEST_SHA, ARTICLE_URL, fixture } from "./net.js";

const git = (cwd: string, ...args: string[]) => execFileSync("git", ["-C", cwd, ...args], { encoding: "utf8" });
const cli = path.join(import.meta.dirname, "../src/index.js");

interface Launched {
  child: ChildProcess;
  port: number;
  base: string;
  work: string;
  remote: string;
  tokens: Record<string, string>;
  logs: () => string;
}

/**
 * A Relay over a fresh notebook with a Git remote, running in UTC with fixture fetches, and three tokens:
 * robin (full access), perch-share (clip only) and nobody (an empty scope list). `edit` changes its config.
 */
async function launch(edit: (config: any) => void = () => undefined): Promise<Launched> {
  const base = mkdtempSync(path.join(tmpdir(), "perch-clips-"));
  const remote = path.join(base, "remote.git");
  const seed = path.join(base, "seed");
  const work = path.join(base, "vault");
  execFileSync("git", ["init", "-q", "--bare", "-b", "main", remote]);
  mkdirSync(path.join(seed, "Personal"), { recursive: true });
  writeFileSync(path.join(seed, "Personal/Home.md"), "Home.\n");
  execFileSync("git", ["init", "-q", "-b", "main", seed]);
  git(seed, "add", "-A");
  git(seed, "-c", "user.name=Alex", "-c", "user.email=alex@example.com", "commit", "-qm", "Seed");
  git(seed, "push", "-q", remote, "main");
  execFileSync("git", ["clone", "-q", remote, work]);

  const config = path.join(base, "relay.config.json");
  const env = { ...process.env, PERCH_RELAY_CONFIG: config, TZ: "UTC" };
  execFileSync("node", [cli, "init", work], { env });
  const tokens: Record<string, string> = {};
  // The device token may only save clips. A token with an empty list may do nothing at all.
  for (const [name, ...flags] of [["robin"], ["perch-share", "--scope", "clip"], ["nobody"]]) {
    tokens[name] = execFileSync("node", [cli, "add-agent", name, ...flags], { env, encoding: "utf8" }).trim().split("\n").pop()!;
  }
  const json = JSON.parse(readFileSync(config, "utf8"));
  assert.deepEqual(json.agents.find((a: any) => a.name === "perch-share").scopes, ["clip"], "add-agent --scope writes the scopes");
  assert.equal("scopes" in json.agents.find((a: any) => a.name === "robin"), false, "and without it, full access as before");
  const port = 19787 + Math.floor(Math.random() * 1000);
  json.port = port;
  json.ownerId = "alex";
  json.agents.find((a: any) => a.name === "nobody").scopes = [];
  edit(json);
  writeFileSync(config, JSON.stringify(json));
  const child = spawn("node", ["--import", path.join(import.meta.dirname, "stub-network.js"), cli, "serve"], { env, stdio: "pipe" });
  let logs = "";
  child.stderr!.on("data", (d) => (logs += String(d)));
  await new Promise<void>((resolve, reject) => {
    child.stdout!.on("data", (d) => String(d).includes("Perch Relay") && resolve());
    setTimeout(() => reject(new Error(`Relay didn't start:\n${logs}`)), 10000);
  });
  return { child, port, base, work, remote, tokens, logs: () => logs };
}

let main: Launched;
let relay: ChildProcess;
let port: number;
let base: string;
let work: string;
let remote: string;
let tokens: Record<string, string>;
const logsOf = () => main?.logs() ?? "";

before(async () => {
  main = await launch();
  ({ child: relay, port, base, work, remote, tokens } = main);
});

after(() => relay?.kill());

function api(pathname: string, options: { method?: string; as?: string | null; body?: string | Buffer; type?: string } = {}) {
  const headers: Record<string, string> = {};
  if (options.as) headers.Authorization = `Bearer ${tokens[options.as]}`;
  if (options.type) headers["content-type"] = options.type;
  return fetch(`http://127.0.0.1:${port}${pathname}`, { method: options.method ?? "GET", headers, body: options.body });
}

/** Posts a clip as an agent, perch-share unless given; null sends no token. */
const postClip = (body: unknown, as: string | null = "perch-share") =>
  api("/api/clip", { method: "POST", as, type: "application/json", body: typeof body === "string" ? body : JSON.stringify(body) });

async function mcp(agent: string) {
  const client = new Client({ name: agent, version: "1" });
  await client.connect(new StreamableHTTPClientTransport(new URL(`http://127.0.0.1:${port}/mcp`), {
    requestInit: { headers: { Authorization: `Bearer ${tokens[agent]}` } },
  }));
  const call = async (name: string, args: Record<string, unknown> = {}) => {
    const result: any = await client.callTool({ name, arguments: args });
    const data = JSON.parse(result.content[0].text);
    return { error: result.isError ? data.error : undefined, ...data };
  };
  return { client, call };
}

async function until<T>(what: string, probe: () => T | undefined, ms = 10000): Promise<T> {
  const deadline = Date.now() + ms;
  for (;;) {
    const value = probe();
    if (value !== undefined) return value;
    if (Date.now() > deadline) throw new Error(`Timed out waiting for ${what}.\n${logsOf()}`);
    await new Promise((r) => setTimeout(r, 100));
  }
}

const card = (relative: string) => (existsSync(path.join(work, relative)) ? decodeClip(readFileSync(path.join(work, relative), "utf8")) : null);
const shared = () => JSON.parse(fixture("clip-envelope.json").toString("utf8"));
const sha = (bytes: Buffer) => createHash("sha256").update(bytes).digest("hex");

test("the clip routes need a token, and a clip-only token gets nothing else", async () => {
  const anonymous = await postClip(shared(), null);
  assert.equal(anonymous.status, 401);
  assert.equal((await api(`/api/blob/${TEST_SHA}`, { method: "PUT", body: "test" })).status, 401);
  // A token whose scopes leave out clip.
  assert.equal((await postClip(shared(), "nobody")).status, 403);
  assert.equal((await api(`/api/blob/${TEST_SHA}`, { method: "PUT", as: "nobody", body: "test" })).status, 403);
  assert.equal((await api("/api/presence", { as: "nobody" })).status, 403);
  // The device token: no MCP tools, no presence, no history, and it can't read media back.
  for (const pathname of ["/api/presence", "/api/history", `/api/blob/${TEST_SHA}`]) {
    const denied = await api(pathname, { as: "perch-share" });
    assert.equal(denied.status, 403, pathname);
    assert.match((await denied.json()).error, /clip/, "says what the token may do");
  }
  const tools = await api("/mcp", { method: "POST", as: "perch-share", type: "application/json",
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list", params: {} }) });
  assert.equal(tools.status, 403);
  await assert.rejects(mcp("perch-share"), "an MCP client can't connect with it");
  // Full-access agents are unchanged.
  assert.equal((await api("/api/presence", { as: "robin" })).status, 200);
});

test("media uploads check the hash and the size, and a repeat is not stored twice", async () => {
  const first = await api(`/api/blob/${TEST_SHA}`, { method: "PUT", as: "perch-share", type: "image/jpeg", body: "test" });
  assert.equal(first.status, 201);
  assert.deepEqual(await first.json(), { sha256: TEST_SHA, bytes: 4 });
  const again = await api(`/api/blob/${TEST_SHA}`, { method: "PUT", as: "perch-share", type: "image/jpeg", body: "test" });
  assert.equal(again.status, 200);
  assert.deepEqual(await again.json(), { sha256: TEST_SHA, bytes: 4 });

  const wrong = await api(`/api/blob/${TEST_SHA}`, { method: "PUT", as: "perch-share", type: "image/jpeg", body: "not the same bytes" });
  assert.equal(wrong.status, 400);
  assert.match((await wrong.json()).error, /hash|SHA-256/i);
  assert.equal((await api("/api/blob/ABC", { method: "PUT", as: "perch-share", body: "test" })).status, 400, "not a lowercase hex hash");
  const big = Buffer.alloc(52_428_801, 1);
  const tooBig = await api(`/api/blob/${sha(big)}`, { method: "PUT", as: "perch-share", type: "application/octet-stream", body: big });
  assert.equal(tooBig.status, 413);
  assert.ok((await tooBig.json()).error);

  // Stored beside the config, never in the notebook.
  const stored = path.join(base, "blobs/sha256", TEST_SHA.slice(0, 2), TEST_SHA);
  assert.equal(readFileSync(stored, "utf8"), "test");
  assert.equal(git(work, "status", "--porcelain"), "");
  // Agents read media back.
  const read = await api(`/api/blob/${TEST_SHA}`, { as: "robin" });
  assert.equal(read.status, 200);
  assert.equal(await read.text(), "test");
  assert.equal((await api(`/api/blob/${"0".repeat(64)}`, { as: "robin" })).status, 404);

  // Thumbnails the fetcher made live in blobs/thumbs. The device token may read those, and only those.
  const thumb = Buffer.from("thumbnail bytes");
  const thumbFile = path.join(base, "blobs/thumbs/sha256", sha(thumb).slice(0, 2), sha(thumb));
  mkdirSync(path.dirname(thumbFile), { recursive: true });
  writeFileSync(thumbFile, thumb);
  for (const who of ["perch-share", "robin"]) {
    const got = await api(`/api/thumb/${sha(thumb)}`, { as: who });
    assert.equal(got.status, 200, who);
    assert.equal(got.headers.get("content-type"), "image/jpeg");
    assert.equal(await got.text(), "thumbnail bytes");
  }
  assert.equal((await api(`/api/thumb/${TEST_SHA}`, { as: "perch-share" })).status, 404, "media from the apps is not a thumbnail");
  assert.equal((await api("/api/thumb/ABC", { as: "perch-share" })).status, 400);
  assert.equal((await api(`/api/thumb/${sha(thumb)}`, { as: "nobody" })).status, 403);
  assert.equal((await api(`/api/thumb/${sha(thumb)}`)).status, 401);
});

test("one card per envelope, filed by the local date, filled by the clipper, and searchable at once", async () => {
  const created = await postClip(shared());
  assert.equal(created.status, 201);
  const body = await created.json();
  assert.deepEqual(body, { id: "2026-11-24-threads-ABC123xyz", path: "Clips/2026/11/2026-11-24-threads-ABC123xyz.md", duplicate: false });

  // Searchable as soon as the post returns, before the fetch has filled it in.
  const robin = await mcp("robin");
  const found = await robin.call("clips_search", { query: "worth reading" });
  assert.equal(found.error, undefined);
  assert.equal(found.results[0]?.id, body.id);

  // The same envelope again (the app retrying), and the same post shared again with a new note.
  const retry = await postClip(shared());
  assert.equal(retry.status, 200);
  assert.deepEqual(await retry.json(), { ...body, duplicate: true });
  const reshare = await postClip({ ...shared(), envelope_id: "B2C3D4E5-0000-4000-8000-000000000001", url: "https://threads.net/@example/post/ABC123xyz?xmt=AQGzTEST", note: "Second thoughts", media: [] });
  assert.equal(reshare.status, 200);
  assert.deepEqual(await reshare.json(), { ...body, duplicate: true });

  // The fetcher fills it in, under its own name.
  const filled = await until("the card to be filled", () => {
    const c = card(body.path);
    return c && c.capture_status !== "pending" ? c : undefined;
  });
  assert.equal(filled.capture_status, "ok");
  assert.equal(filled.source, "threads");
  assert.equal(filled.post_id, "ABC123xyz");
  assert.equal(filled.author, "@example");
  assert.equal(filled.author_name, "Example Person");
  assert.equal(filled.extractor, "threads-og/2");
  assert.equal(filled.area, "personal");
  assert.equal(filled.saved_at, "2026-11-24T15:31:00-06:00", "saved_at keeps its offset");
  assert.match(filled.text, /^Trying a new way to keep agent memory small/);
  assert.equal(filled.note, "Worth reading later\n\nSecond thoughts", "one note each, nothing twice");
  // The app's upload is media; the post's picture is only an address on the card, and the Relay keeps no copy.
  assert.deepEqual(filled.media.map((m) => m.sha256), [TEST_SHA]);
  assert.equal(filled.preview_image, POST_IMAGE_URL);
  assert.equal(filled.site_name, "Threads");
  assert.ok(!existsSync(path.join(base, "blobs/sha256", sha(POST_IMAGE_BYTES).slice(0, 2), sha(POST_IMAGE_BYTES))));
  const authors = git(work, "log", "--format=%an <%ae>", "--", body.path).trim().split("\n");
  assert.ok(authors.includes("perch-share <perch-share@perch.local>"), "the pending card is the device's");
  assert.ok(authors.includes("clipper <clipper@perch.local>"), "the filled card is the clipper's");
  await until("the push", () => (git(remote, "log", "--format=%an", "--", body.path).includes("clipper") ? true : undefined));
  assert.equal(git(work, "status", "--porcelain"), "");
  const files = git(work, "ls-files", "Clips").trim().split("\n");
  assert.deepEqual(files, [body.path], "still one card");
  await robin.client.close();
});

test("a save late at night files under that night's date, whatever the server's time zone", async () => {
  // The Relay runs in UTC, where 23:30 in Chicago is already the next day.
  const late = await postClip({
    envelope_id: "C3D4E5F6-0000-4000-8000-000000000002", url: `${ARTICLE_URL}?utm_source=share`, note: "For the team",
    area: "work", saved_at: "2026-11-24T23:30:00-06:00", saved_from: "mac-share",
  });
  assert.equal(late.status, 201);
  const body = await late.json();
  assert.match(body.path, /^Clips\/2026\/11\/2026-11-24-web-[a-z0-9]{8}\.md$/);
  assert.equal(body.id, body.path.split("/").pop().replace(/\.md$/, ""));
  // The same page without the tracking parameter is the same clip.
  const again = await postClip({ envelope_id: "D4E5F6A7-0000-4000-8000-000000000003", url: ARTICLE_URL, area: "work",
    saved_at: "2026-11-25T09:00:00-06:00", saved_from: "iphone-share" });
  assert.equal(again.status, 200);
  assert.equal((await again.json()).path, body.path);
  const filled = await until("the article", () => {
    const c = card(body.path);
    return c && c.capture_status !== "pending" ? c : undefined;
  });
  assert.equal(filled.capture_status, "ok");
  assert.equal(filled.type, "article");
  assert.equal(filled.canonical_url, ARTICLE_URL, "no tracking parameters");
  assert.equal(filled.url, `${ARTICLE_URL}?utm_source=share`, "the link as shared");
  assert.match(filled.text, /keep short, well-kept notes/);
});

test("a clip with only text needs no fetch, and bad bodies are refused", async () => {
  const text = await postClip({ envelope_id: "E5F6A7B8-0000-4000-8000-000000000004", text: "A thought to keep: small notes win.",
    area: "personal", saved_at: "2026-11-24T08:00:00-06:00", saved_from: "mac-notch" });
  assert.equal(text.status, 201);
  const body = await text.json();
  assert.match(body.path, /^Clips\/2026\/11\/2026-11-24-text-[a-z0-9]{8}\.md$/);
  const saved = card(body.path)!;
  assert.equal(saved.capture_status, "ok");
  assert.equal(saved.type, "text");
  assert.equal(saved.text, "A thought to keep: small notes win.");

  assert.equal((await postClip("{not json")).status, 400);
  const missing = await postClip({ ...shared(), area: undefined });
  assert.equal(missing.status, 400);
  assert.match((await missing.json()).error, /area/);
  const huge = await postClip({ ...shared(), envelope_id: "F6A7B8C9-0000-4000-8000-000000000005", text: "x".repeat(4 * 1024 * 1024) });
  assert.equal(huge.status, 413);
  assert.equal((await api("/api/clip", { as: "perch-share" })).status, 405);
  assert.match(logsOf(), /FTS5/, "the start-up self-check");
});

const root = process.getuid?.() === 0;
const health = async () => (await fetch(`http://127.0.0.1:${port}/health`)).status;

test("an upload the disk refuses answers 500, and the Relay keeps running", { skip: root }, async () => {
  const folder = path.join(base, "blobs/tmp");
  mkdirSync(folder, { recursive: true });
  chmodSync(folder, 0o555);
  try {
    const bytes = Buffer.from("refused by the disk");
    const refused = await api(`/api/blob/${sha(bytes)}`, { method: "PUT", as: "perch-share", type: "text/plain", body: bytes });
    assert.equal(refused.status, 500);
    assert.doesNotMatch(JSON.stringify(await refused.json()), new RegExp(base.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")), "no server paths in the reply");
  } finally {
    chmodSync(folder, 0o755);
  }
  assert.equal(await health(), 200, "still running");
});

test("a blob that can't be read answers 500, and the Relay keeps running", { skip: root }, async () => {
  const bytes = Buffer.from("soon unreadable");
  assert.equal((await api(`/api/blob/${sha(bytes)}`, { method: "PUT", as: "perch-share", body: bytes })).status, 201);
  const file = path.join(base, "blobs/sha256", sha(bytes).slice(0, 2), sha(bytes));
  chmodSync(file, 0o000);
  try {
    assert.equal((await api(`/api/blob/${sha(bytes)}`, { as: "robin" })).status, 500);
  } finally {
    chmodSync(file, 0o644);
  }
  assert.equal(await health(), 200, "still running");
  assert.equal(await (await api(`/api/blob/${sha(bytes)}`, { as: "robin" })).text(), "soon unreadable");
});

test("a download the client drops closes its file", async (t) => {
  try {
    execFileSync("lsof", ["-v"], { stdio: "ignore" });
  } catch (error: any) {
    if (error?.code === "ENOENT") return t.skip("lsof isn't installed");
  }
  const big = Buffer.alloc(30 * 1024 * 1024, 7);
  assert.equal((await api(`/api/blob/${sha(big)}`, { method: "PUT", as: "perch-share", body: big })).status, 201);
  for (let i = 0; i < 3; i++) {
    await new Promise<void>((resolve, reject) => {
      const request = http.get({ host: "127.0.0.1", port, path: `/api/blob/${sha(big)}`, agent: false, headers: { Authorization: `Bearer ${tokens.robin}` } }, (res) => {
        res.once("data", () => {
          request.destroy();
          resolve();
        });
      });
      request.on("error", (error: any) => (error?.code === "ECONNRESET" ? resolve() : reject(error)));
    });
  }
  const open = () => {
    try {
      return execFileSync("lsof", ["-p", String(relay.pid)], { encoding: "utf8" }).split("\n").filter((l) => l.includes(sha(big))).length;
    } catch {
      return 0;
    }
  };
  await until("the files to close", () => (open() === 0 ? true : undefined), 3000);
  assert.equal(open(), 0);
  assert.equal(await health(), 200);
});

test("a Relay with clips.fetch false saves clips and leaves the fetching to another Relay", async () => {
  const second = await launch((config) => (config.clips = { fetch: false }));
  try {
    assert.match(second.logs(), /fetcher is off/);
    const saved = await fetch(`http://127.0.0.1:${second.port}/api/clip`, {
      method: "POST", headers: { Authorization: `Bearer ${second.tokens["perch-share"]}`, "content-type": "application/json" },
      body: JSON.stringify(shared()),
    });
    assert.equal(saved.status, 201);
    const relative = (await saved.json()).path;
    await new Promise((r) => setTimeout(r, 1000));
    const left = decodeClip(readFileSync(path.join(second.work, relative), "utf8"))!;
    assert.equal(left.capture_status, "pending", "no fetch on this Relay");
    assert.ok(!git(second.work, "log", "--format=%an").includes("clipper"));
  } finally {
    second.child.kill();
  }
});
