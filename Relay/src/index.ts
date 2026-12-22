#!/usr/bin/env node
import { createHash, randomBytes, timingSafeEqual } from "node:crypto";
import { readFileSync, writeFileSync, existsSync } from "node:fs";
import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import path from "node:path";
import { pipeline } from "node:stream";
import { gzipSync } from "node:zlib";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { StreamableHTTPServerTransport } from "@modelcontextprotocol/sdk/server/streamableHttp.js";
import { fileURLToPath } from "node:url";
import { isSha256, MAX_BLOB_BYTES } from "./clips/blobs.js";
import { DEFAULT_TIME_ZONE, validTimeZone } from "./clips/dates.js";
import { MAX_CLIP_BODY } from "./clips/envelope.js";
import { Clips } from "./clips/service.js";
import { agentCompletionSetting } from "./completion.js";
import { readOrigin } from "./origin.js";
import { ownerConfig, ownerNotice, type OwnerConfig } from "./owner.js";
import { publicBase, setupGuide } from "./setup.js";
import { Presence } from "./presence.js";
import { buildServer, roster, Workspace, type Agent } from "./tools.js";
import { Vault } from "./vault.js";

/**
 * relay.config.json. The owner keys (owner, ownerId, areas, areasNote, pronouns) are all optional, and so
 * is each agent's lane: one line on what that agent does, which the guide gives every agent.
 *
 * An agent with `scopes` gets only what they allow; without the key it has full access. The one scope is
 * `clip`: POST /api/clip and PUT /api/blob/<sha256>, and no MCP tools. `timeZone` (America/Chicago unless
 * set) gives clips their local dates and the trash its stamps, and `clipper.email` the email the fetcher
 * commits filled cards with.
 * `clips.fetch: false` turns the fetcher off, for a Relay beside another that fills the cards (the hosted
 * one), so two Relays never fill one card.
 * `agentCompletion` says who may close a task: "evidence" (the default) lets an agent complete or drop anyone's
 * task with evidence, and "own" only its own. Any other value means "own", with a line in the log.
 */
interface Config extends OwnerConfig {
  vault: string;
  host: string;
  port: number;
  push: boolean;
  agents: { name: string; email?: string; tokenSHA256: string; lane?: string; scopes?: string[] }[];
  timeZone?: string;
  clipper?: { email?: string };
  clips?: { fetch?: boolean };
  agentCompletion?: unknown;
}

const configPath = process.env.PERCH_RELAY_CONFIG ?? "relay.config.json";

/** The notebook's clone and what agents are told about it, from the config, with the clip store beside the config. */
async function openWorkspace(config: Config, options: { fetcher: boolean }): Promise<Workspace> {
  // On standard error, which the stdio transport leaves free.
  const notice = ownerNotice(config);
  if (notice) console.error(notice);
  const vault = new Vault(config.vault, { push: config.push, owner: config.owner });
  const workspace = new Workspace(vault, new Presence(), ownerConfig(config), roster(config.agents));
  let timeZone = DEFAULT_TIME_ZONE;
  if (config.timeZone !== undefined && !validTimeZone(config.timeZone)) {
    console.error(`relay.config.json's timeZone "${config.timeZone}" isn't a time zone this Node knows, so clips use ${DEFAULT_TIME_ZONE}.`);
  } else if (config.timeZone) timeZone = config.timeZone;
  // Trash stamps are the owner's local time, like clip dates.
  workspace.timeZone = timeZone;
  const completion = agentCompletionSetting(config.agentCompletion);
  if (completion.notice) console.error(completion.notice);
  workspace.agentCompletion = completion.mode;
  const email = typeof config.clipper?.email === "string" && config.clipper.email.trim() ? config.clipper.email.trim() : "clipper@perch.local";
  const fetcher = options.fetcher && config.clips?.fetch !== false;
  try {
    workspace.clips = await Clips.open({
      vault, dataDir: path.dirname(path.resolve(configPath)), timeZone, clipper: { name: "clipper", email }, fetcher,
    });
    console.error(workspace.clips.selfCheck());
  } catch (error: any) {
    workspace.clipsProblem = `Clips are off on this Relay: ${error?.message ?? error}`;
    console.error(`${workspace.clipsProblem} (FTS5 self-check failed or the store couldn't open.)`);
  }
  return workspace;
}

function loadConfig(): Config {
  if (!existsSync(configPath)) throw new Error(`No config at ${configPath}. Run: perch-relay init <vault-folder>`);
  return { host: "127.0.0.1", port: 8787, push: true, agents: [], ...JSON.parse(readFileSync(configPath, "utf8")) };
}

// Relay/bridge/bridge.mjs, from dist/src/index.js.
const bridgePath = fileURLToPath(new URL("../../bridge/bridge.mjs", import.meta.url));

const sha = (text: string) => createHash("sha256").update(text).digest("hex");

function agentFor(config: Config, header: string | undefined): Agent | null {
  const token = header?.match(/^Bearer (.+)$/)?.[1];
  if (!token) return null;
  const digest = Buffer.from(sha(token), "hex");
  for (const agent of config.agents) {
    const expected = Buffer.from(agent.tokenSHA256, "hex");
    if (expected.length === digest.length && timingSafeEqual(expected, digest)) {
      const found: Agent = { name: agent.name, email: agent.email ?? `${agent.name}@perch.local` };
      // A scopes key that isn't a list of names allows nothing, rather than everything.
      if (agent.scopes !== undefined) found.scopes = Array.isArray(agent.scopes) ? agent.scopes.filter((s) => typeof s === "string") : [];
      return found;
    }
  }
  return null;
}

/** Whether an agent may use a route: anything without scopes, and only its scopes' routes with them. */
const allows = (agent: Agent, scope: "clip" | "full") => agent.scopes === undefined || (scope !== "full" && agent.scopes.includes(scope));

const scopeError = (agent: Agent) =>
  `This token's scopes (${agent.scopes?.join(", ") || "none"}) don't allow this. Scope clip allows only POST /api/clip, PUT /api/blob/<sha256> and GET /api/thumb/<sha256>; a token without scopes has full access.`;

/**
 * Reads a request body of at most `limit` bytes. A larger one is read to its end, up to twice the limit,
 * so the client hears the 413, and never kept.
 */
function readLimited(req: IncomingMessage, limit: number): Promise<{ body: Buffer } | { tooLarge: true }> {
  return new Promise((resolve, reject) => {
    const chunks: Buffer[] = [];
    let size = 0;
    req.on("data", (chunk: Buffer) => {
      size += chunk.length;
      if (size <= limit) chunks.push(chunk);
      else if (size > limit * 2) {
        req.destroy();
        resolve({ tooLarge: true });
      }
    });
    req.on("end", () => resolve(size > limit ? { tooLarge: true } : { body: Buffer.concat(chunks) }));
    req.on("error", reject);
  });
}

async function serve() {
  const config = loadConfig();
  const workspace = await openWorkspace(config, { fetcher: true });
  const { vault } = workspace;
  // In Git's queue, since the clip fetcher may already be filling a card left pending at the last stop.
  await vault.exclusive(() => vault.pull(true)).catch((e) => console.error("Initial pull failed:", e.message));

  const send = (res: ServerResponse, status: number, body: unknown) => {
    res.writeHead(status, { "content-type": "application/json" });
    res.end(JSON.stringify(body));
  };

  const readBody = (req: IncomingMessage) =>
    new Promise<unknown>((resolve, reject) => {
      const chunks: Buffer[] = [];
      let size = 0;
      req.on("data", (chunk) => {
        size += chunk.length;
        if (size > 4 * 1024 * 1024) reject(new Error("Request too large"));
        chunks.push(chunk);
      });
      req.on("end", () => {
        try {
          resolve(chunks.length ? JSON.parse(Buffer.concat(chunks).toString("utf8")) : undefined);
        } catch (error) {
          reject(error);
        }
      });
    });

  const server = createServer(async (req, res) => {
    try {
      const url = new URL(req.url ?? "/", "http://relay");
      if (url.pathname === "/health") return send(res, 200, { ok: true });
      const base = publicBase(req.headers);
      const help = `${base}/setup`;
      // Public help for agents given only the address, and the bridge they may need. No secrets in either.
      if (["/", "/setup", "/llms.txt"].includes(url.pathname) && (req.method === "GET" || req.method === "HEAD")) {
        res.writeHead(200, { "content-type": "text/markdown; charset=utf-8", "cache-control": "no-cache" });
        return res.end(req.method === "HEAD" ? undefined : setupGuide(base, workspace.owner));
      }
      if (url.pathname === "/bridge.mjs" && (req.method === "GET" || req.method === "HEAD")) {
        if (!existsSync(bridgePath)) return send(res, 404, { error: "The bridge isn't installed with this Relay.", help });
        res.writeHead(200, { "content-type": "text/javascript; charset=utf-8", "content-disposition": 'attachment; filename="bridge.mjs"' });
        return res.end(req.method === "HEAD" ? undefined : readFileSync(bridgePath));
      }
      // No OAuth here: say so plainly, so clients don't read a 401 as "sign in first".
      if (url.pathname.startsWith("/.well-known/")) {
        return send(res, 404, { error: "This Relay doesn't offer OAuth. Connect with a Bearer token instead.", help });
      }
      const agent = agentFor(config, req.headers.authorization);
      if (!agent) {
        const error = req.headers.authorization ? "Unknown token." : "Missing token. Send Authorization: Bearer <token>.";
        return send(res, 401, { error, help });
      }

      // Clips from the Perch apps: media by its hash, and the card that lists it, in either order.
      if (url.pathname === "/api/clip") {
        if (req.method !== "POST") return send(res, 405, { error: "Use POST." });
        if (!allows(agent, "clip")) return send(res, 403, { error: scopeError(agent) });
        if (!workspace.clips) return send(res, 503, { error: workspace.clipsProblem ?? "Clips are off on this Relay." });
        const read = await readLimited(req, MAX_CLIP_BODY);
        if ("tooLarge" in read) return send(res, 413, { error: `A clip's JSON is limited to ${MAX_CLIP_BODY} bytes. Send media with PUT /api/blob/<sha256>.` });
        let body: unknown;
        try {
          body = JSON.parse(read.body.toString("utf8"));
        } catch {
          return send(res, 400, { error: "The body isn't JSON." });
        }
        const result = await workspace.clips.post(body, agent);
        if (result.status === 200 || result.status === 201) {
          workspace.presence.record({ agent: agent.name, kind: "write", text: result.status === 201 ? "Saved a clip" : "Added to a clip", path: String(result.body.path) });
        }
        return send(res, result.status, result.body);
      }
      // Thumbnails the fetcher made of preview pictures whose links expire. The apps' clip token may read these,
      // and only these: they are small JPEGs of public pages, addressed by their hash.
      const thumb = url.pathname.match(/^\/api\/thumb\/([^/]*)$/);
      if (thumb) {
        if (req.method !== "GET" && req.method !== "HEAD") return send(res, 405, { error: "Use GET." });
        if (!allows(agent, "clip")) return send(res, 403, { error: scopeError(agent) });
        if (!workspace.clips) return send(res, 503, { error: workspace.clipsProblem ?? "Clips are off on this Relay." });
        const hash = thumb[1];
        if (!isSha256(hash)) return send(res, 400, { error: "The address must end in a lowercase hex SHA-256." });
        let opened;
        try {
          opened = await workspace.clips.thumbs.open(hash);
        } catch (error: any) {
          console.error(`Clips: couldn't read thumbnail ${hash}: ${error?.message ?? error}`);
          return send(res, 500, { error: "The Relay couldn't read the thumbnail." });
        }
        if (!opened) return send(res, 404, { error: "No thumbnail has that hash here." });
        res.writeHead(200, {
          "content-type": "image/jpeg", "content-length": opened.size, "x-content-type-options": "nosniff",
          "cache-control": "private, max-age=31536000, immutable",
        });
        if (req.method === "HEAD") {
          opened.stream.destroy();
          return res.end();
        }
        pipeline(opened.stream, res, (error) => {
          if (error && (error as any).code !== "ERR_STREAM_PREMATURE_CLOSE") console.error(`Clips: sending thumbnail ${hash} failed: ${error.message}`);
        });
        return;
      }
      const blob = url.pathname.match(/^\/api\/blob\/([^/]*)$/);
      if (blob) {
        const hash = blob[1];
        if (req.method === "PUT") {
          if (!allows(agent, "clip")) return send(res, 403, { error: scopeError(agent) });
          if (!workspace.clips) return send(res, 503, { error: workspace.clipsProblem ?? "Clips are off on this Relay." });
          if (!isSha256(hash)) return send(res, 400, { error: "The address must end in the lowercase hex SHA-256 of the body." });
          if (Number(req.headers["content-length"] ?? 0) > MAX_BLOB_BYTES * 2) {
            send(res, 413, { error: `Media is limited to ${MAX_BLOB_BYTES} bytes.` });
            return req.destroy();
          }
          let stored;
          try {
            stored = await workspace.clips.blobs.put(req, hash);
          } catch (error: any) {
            // A full disk, too many open files, a folder it can't write: this upload fails, the Relay doesn't.
            console.error(`Clips: couldn't store media ${hash}: ${error?.message ?? error}`);
            send(res, 500, { error: "The Relay couldn't store the media. Try again later." });
            if (!req.complete) req.destroy();
            return;
          }
          if ("error" in stored) {
            send(res, stored.status, { error: stored.error });
            if (stored.destroy) req.destroy();
            return;
          }
          return send(res, stored.status, { sha256: stored.sha256, bytes: stored.bytes });
        }
        if (req.method === "GET" || req.method === "HEAD") {
          if (!allows(agent, "full")) return send(res, 403, { error: scopeError(agent) });
          if (!workspace.clips) return send(res, 503, { error: workspace.clipsProblem ?? "Clips are off on this Relay." });
          if (!isSha256(hash)) return send(res, 400, { error: "The address must end in a lowercase hex SHA-256." });
          let opened;
          try {
            opened = await workspace.clips.blobs.open(hash);
          } catch (error: any) {
            console.error(`Clips: couldn't read media ${hash}: ${error?.message ?? error}`);
            return send(res, 500, { error: "The Relay couldn't read the media." });
          }
          if (!opened) return send(res, 404, { error: "No media has that hash here." });
          res.writeHead(200, {
            "content-type": opened.mime, "content-length": opened.size, "x-content-type-options": "nosniff",
            "cache-control": "private, max-age=31536000, immutable", "content-disposition": `inline; filename="${hash}"`,
          });
          if (req.method === "HEAD") {
            opened.stream.destroy();
            return res.end();
          }
          // pipeline closes the file when the reply ends, fails, or the client goes away.
          pipeline(opened.stream, res, (error) => {
            if (error && (error as any).code !== "ERR_STREAM_PREMATURE_CLOSE") console.error(`Clips: sending media ${hash} failed: ${error.message}`);
          });
          return;
        }
        return send(res, 405, { error: "Use PUT to upload, GET to read." });
      }

      // Everything else needs full access.
      if (!allows(agent, "full")) return send(res, 403, { error: scopeError(agent) });

      if (url.pathname === "/api/presence" && req.method === "GET") {
        return send(res, 200, { ...workspace.presence.snapshot(), recent: workspace.presence.recent(30) });
      }
      if (url.pathname === "/api/history" && req.method === "GET") {
        // Each file's history, for the iPhone's created and last edited dates. It has no Git of its own.
        await vault.exclusive(() => vault.pull()).catch(() => undefined);
        const head = await vault.exclusive(() => vault.head());
        const etag = `"${head}"`;
        if (req.headers["if-none-match"] === etag) {
          res.writeHead(304, { etag });
          return res.end();
        }
        const log = Buffer.from(await vault.exclusive(() => vault.history(head)), "utf8");
        const gzip = /\bgzip\b/.test(String(req.headers["accept-encoding"] ?? ""));
        res.writeHead(200, {
          "content-type": "text/plain; charset=utf-8",
          etag,
          ...(gzip ? { "content-encoding": "gzip" } : {}),
        });
        return res.end(gzip ? gzipSync(log) : log);
      }
      if (url.pathname === "/mcp") {
        if (req.method !== "POST") return send(res, 405, { error: "This server runs without sessions; use POST." });
        // A fresh server per request keeps each agent's identity separate.
        const origin = readOrigin(req.headers["x-perch-session"]);
        workspace.presence.noteOrigin(agent.name, origin);
        const mcp = buildServer(workspace, agent, origin, base);
        const transport = new StreamableHTTPServerTransport({ sessionIdGenerator: undefined, enableJsonResponse: true });
        res.on("close", () => {
          transport.close();
          mcp.close();
        });
        await mcp.connect(transport);
        await transport.handleRequest(req, res, await readBody(req));
        return;
      }
      send(res, 404, { error: "Not found" });
    } catch (error: any) {
      if (!res.headersSent) send(res, 500, { error: error?.message ?? "Server error" });
    }
  });
  server.listen(config.port, config.host, () => console.log(`Perch Relay on http://${config.host}:${config.port} for ${config.vault}`));
}

async function stdio(agentName: string) {
  // A stdio Relay reads clips but leaves fetching to the serving Relay.
  const server = buildServer(await openWorkspace(loadConfig(), { fetcher: false }), { name: agentName, email: `${agentName}@perch.local` });
  await server.connect(new StdioServerTransport());
}

function save(config: Config) {
  writeFileSync(configPath, JSON.stringify(config, null, 2) + "\n", { mode: 0o600 });
}

const [command, ...rest] = process.argv.slice(2);
switch (command) {
  case "serve":
    await serve();
    break;
  case "stdio":
    await stdio(rest[0] ?? "local-agent");
    break;
  case "init":
    if (!rest[0]) throw new Error("Usage: perch-relay init <vault-folder>");
    if (existsSync(configPath)) throw new Error(`${configPath} already exists.`);
    save({ vault: rest[0], host: "127.0.0.1", port: 8787, push: true, agents: [] });
    console.log(`Created ${configPath}. Add agents with: perch-relay add-agent <name>`);
    break;
  case "add-agent": {
    const name = rest[0];
    if (!name || !/^[a-z][a-z0-9-]{1,30}$/.test(name)) throw new Error("Agent names are lowercase letters, digits and dashes, like robin or claude-code.");
    // --scope clip limits the token to what its scopes allow. Without it, the agent has full access.
    const scopes: string[] = [];
    for (let i = 1; i < rest.length; i += 2) {
      if (rest[i] !== "--scope" || !rest[i + 1]) throw new Error("Usage: perch-relay add-agent <name> [--scope clip]");
      if (rest[i + 1] !== "clip") throw new Error(`Unknown scope ${rest[i + 1]}. The one scope is clip.`);
      if (!scopes.includes(rest[i + 1])) scopes.push(rest[i + 1]);
    }
    const config = loadConfig();
    if (config.agents.some((a) => a.name === name)) throw new Error(`${name} already exists. Remove it first to issue a new token.`);
    const token = "perch_" + randomBytes(24).toString("base64url");
    config.agents.push({ name, tokenSHA256: sha(token), ...(scopes.length ? { scopes } : {}) });
    save(config);
    console.log(`Token for ${name}. It's shown once; only its hash is stored:\n${token}`);
    break;
  }
  case "remove-agent": {
    const config = loadConfig();
    config.agents = config.agents.filter((a) => a.name !== rest[0]);
    save(config);
    console.log(`Removed ${rest[0]}. Its token no longer works.`);
    break;
  }
  default:
    console.log("Commands: init <vault>, add-agent <name> [--scope clip], remove-agent <name>, serve, stdio <agent-name>");
}
