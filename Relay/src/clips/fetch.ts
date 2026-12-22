/**
 * Reads what a shared link points to, for a pending clip card. Threads posts come from the logged-out
 * page's OpenGraph tags; other links from OpenGraph plus Defuddle's article text. Meta's oEmbed is never
 * used: it returns only "View on Threads", and its terms limit it to display.
 *
 * Every request has a 10-second limit, sends a non-browser user agent (a browser's gets Threads' JavaScript
 * shell, with no tags), follows at most five redirects, and never goes to a private or local address: each
 * hop is checked before the request, and the connection itself takes only an address that passes the same
 * check, so a name that resolves somewhere else the second time (DNS rebinding) is refused.
 *
 * A card's capture_note is written here, in the Relay's own words with at most a status or error code.
 * Nothing a site sends (a header, a body, an address it redirects to) is ever copied into it.
 */
import dns from "node:dns";
import http from "node:http";
import https from "node:https";
import net from "node:net";
import { pipeline, Readable } from "node:stream";
import zlib from "node:zlib";
import { Defuddle } from "defuddle/node";
import { parseHTML } from "linkedom";
import { cleanLine, normalizeCaptured, type Clip, type ClipMedia } from "./card.js";
import { localTimestamp } from "./dates.js";
import { normalizeLink } from "./url.js";

export const USER_AGENT = "clip-fetcher/1.0";
/**
 * The user agent of a link-preview crawler. Threads and Instagram give it the post's own picture and follow
 * their share links to the post; the Relay's own user agent gets the author's profile picture instead.
 */
export const CRAWLER_USER_AGENT = "facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)";
export const FETCH_TIMEOUT_MS = 10_000;
const MAX_PAGE_BYTES = 5 * 1024 * 1024;
/** The most a picture fetched to make a thumbnail may be. */
const MAX_THUMB_SOURCE_BYTES = 15 * 1024 * 1024;
/** The most a source's JSON answer may be. */
const MAX_JSON_BYTES = 2 * 1024 * 1024;
/** Fewer words than this and Defuddle found a page's furniture, not an article. */
const ARTICLE_WORDS = 40;
/** The most a capture_note holds. */
export const MAX_NOTE_CHARS = 300;

export type Lookup = (host: string) => Promise<{ address: string; family: number }[]>;

export interface CaptureDeps {
  /** How requests are sent. Left out, the Relay's own transport, which checks the address it connects to. */
  fetch?: typeof fetch;
  /** Resolves a host name, for the check and for the connection. dns.lookup unless a test gives its own. */
  lookup?: Lookup;
  timeZone: string;
  now: () => Date;
  /**
   * Turns a picture into a small JPEG thumbnail and stores it, returning its SHA-256. Used only for pictures
   * whose links expire (Meta's). Left out, no thumbnail is made.
   */
  saveThumb?: (bytes: Buffer) => Promise<string>;
  timeoutMs?: number;
  /**
   * The page's HTML as Safari saw it, when the share sent it (page_html). Read with Defuddle when the site
   * won't give the Relay the page, or gives it much less than Safari showed.
   */
  safariHtml?: string;
}

/**
 * The transport a Relay uses when its deps give none. Undefined means guardedFetch. A test's preload sets
 * it to fixtures, so a Relay it starts makes no network calls.
 */
export const network: { fetch?: typeof fetch } = {};

/** What a capture changes on the card. A field left out keeps the card's value; text undefined keeps its text. */
export interface CapturePatch {
  capture_status: Clip["capture_status"];
  capture_note?: string;
  extractor: string;
  fetched_at: string;
  type?: string;
  title?: string;
  author?: string;
  author_name?: string;
  canonical_url?: string;
  text?: string;
  /** The page's preview picture (og:image or twitter:image), as an absolute http or https address. */
  preview_image?: string;
  preview_alt?: string;
  /** The SHA-256 of a small thumbnail of preview_image in the Relay's thumbnail store, for links that expire. */
  preview_thumb?: string;
  site_name?: string;
  /** When the source says the post was written, ISO 8601 (or a YYYY-MM-DD date when only that is known). */
  posted_at?: string;
  /** The post's id, when the fetch found it (a share link that led to the post). */
  post_id?: string;
  /** The author's profile picture, when that is what the page offered as its picture (Threads, Instagram). */
  author_avatar?: string;
  /** Media to add to the card's list. */
  media?: ClipMedia[];
}

// Private, local and reserved ranges.
const blocked = new net.BlockList();
for (const [address, prefix] of [
  ["0.0.0.0", 8], ["10.0.0.0", 8], ["100.64.0.0", 10], ["127.0.0.0", 8], ["169.254.0.0", 16], ["172.16.0.0", 12],
  [[192, 168, 0, 0].join("."), 16], ["192.0.0.0", 24], ["198.18.0.0", 15], ["224.0.0.0", 4], ["240.0.0.0", 4],
] as const) blocked.addSubnet(address, prefix, "ipv4");
// ::/96 holds :: and ::1 and the IPv4-compatible form; 64:ff9b::/96 and 64:ff9b:1::/48 are NAT64; 2002::/16 is 6to4.
for (const [address, prefix] of [
  ["::", 96], ["64:ff9b::", 96], ["64:ff9b:1::", 48], ["100::", 64], ["2002::", 16], ["fc00::", 7], ["fe80::", 10], ["ff00::", 8],
] as const) blocked.addSubnet(address, prefix, "ipv6");

function privateAddress(address: string): boolean {
  const family = net.isIP(address);
  if (family === 4) return blocked.check(address, "ipv4");
  if (family === 6) {
    const mapped = address.match(/^::ffff:(\d+\.\d+\.\d+\.\d+)$/i);
    return mapped ? blocked.check(mapped[1], "ipv4") : blocked.check(address, "ipv6");
  }
  return true;
}

const systemLookup: Lookup = (host) => dns.promises.lookup(host, { all: true });

const LOCAL = "The link points to a private or local address, which the Relay never fetches.";
const NO_ADDRESS = "The Relay couldn't find the site's address.";

/** Why the Relay won't fetch a URL, or undefined when it may. */
async function targetProblem(url: string, lookup: Lookup = systemLookup): Promise<string | undefined> {
  let parsed: URL;
  try {
    parsed = new URL(url);
  } catch {
    return "The link isn't a valid URL.";
  }
  if (parsed.protocol !== "http:" && parsed.protocol !== "https:") return "Only http and https links are fetched.";
  const host = parsed.hostname.replace(/^\[|\]$/g, "").toLowerCase();
  if (host === "localhost" || /\.(localhost|local|internal|home\.arpa)$/.test(host)) return LOCAL;
  if (net.isIP(host)) return privateAddress(host) ? LOCAL : undefined;
  let addresses: { address: string }[];
  try {
    addresses = await lookup(host);
  } catch {
    return NO_ADDRESS;
  }
  if (!addresses.length) return NO_ADDRESS;
  return addresses.some((a) => privateAddress(a.address)) ? LOCAL : undefined;
}

/** True when the Relay may fetch the URL: http or https, to a public address. */
export async function publicTarget(url: string, lookup?: Lookup): Promise<boolean> {
  return (await targetProblem(url, lookup)) === undefined;
}

/** A name lookup for the connection itself: it answers only addresses that pass the check, or fails. */
function connectLookup(lookup: Lookup) {
  return (hostname: string, options: any, callback: (...args: any[]) => void) => {
    if (typeof options === "function") {
      callback = options;
      options = {};
    }
    lookup(hostname).then((found) => {
      if (!found.length) throw Object.assign(new Error(NO_ADDRESS), { code: "ENOTFOUND" });
      if (found.some((a) => privateAddress(a.address))) throw Object.assign(new Error(LOCAL), { code: "EPRIVATE" });
      const family = options?.family === 4 || options?.family === 6 ? options.family : 0;
      const usable = family ? found.filter((a) => a.family === family) : found;
      const list = (usable.length ? usable : found).map((a) => ({ address: a.address, family: a.family === 6 ? 6 : 4 }));
      if (options?.all) callback(null, list);
      else callback(null, list[0].address, list[0].family);
    }).catch((error) => callback(error));
  };
}

/**
 * A fetch over node:http and node:https that connects only to an address `lookup` gives and the check
 * passes, so the address checked is the address used. GET only, no redirects followed, no pooling;
 * gzip, deflate and brotli bodies are decoded.
 */
export function guardedFetch(lookup: Lookup = systemLookup): typeof fetch {
  const resolve = connectLookup(lookup);
  return (async (input: string | URL | Request, init: RequestInit = {}) => {
    const url = new URL(typeof input === "string" ? input : input instanceof URL ? input.href : input.url);
    if (url.protocol !== "http:" && url.protocol !== "https:") throw new TypeError("Only http and https.");
    const headers: Record<string, string> = {};
    new Headers(init.headers).forEach((value, key) => (headers[key] = value));
    headers["accept-encoding"] = "gzip, deflate, br";
    const client = url.protocol === "https:" ? https : http;
    return new Promise<Response>((settle, reject) => {
      const request = client.request(url, { method: "GET", headers, agent: false, lookup: resolve as any, signal: init.signal ?? undefined }, (res) => {
        const status = res.statusCode ?? 502;
        const out = new Headers();
        for (const [key, value] of Object.entries(res.headers)) {
          if (value === undefined || key === "set-cookie") continue;
          try {
            out.set(key, Array.isArray(value) ? value.join(", ") : value);
          } catch {
            // A header Headers won't hold: the fetcher never needs it.
          }
        }
        const encoding = String(res.headers["content-encoding"] ?? "").trim().toLowerCase();
        const decoder = encoding === "gzip" || encoding === "x-gzip" ? zlib.createGunzip()
          : encoding === "deflate" ? zlib.createInflate() : encoding === "br" ? zlib.createBrotliDecompress() : undefined;
        let body: Readable = res;
        if (decoder) {
          pipeline(res, decoder, () => undefined);
          body = decoder;
          out.delete("content-encoding");
          out.delete("content-length");
        }
        const empty = status === 204 || status === 205 || status === 304 || (status >= 300 && status < 400);
        if (empty) res.resume();
        settle(new Response(empty ? null : (Readable.toWeb(body) as any), { status: status >= 200 && status <= 599 ? status : 502, headers: out }));
      });
      request.on("error", reject);
      request.end();
    });
  }) as typeof fetch;
}

const TOO_LARGE = (limit: number) => `It is larger than ${Math.round(limit / 1024 / 1024)} MB.`;

async function readLimited(response: Response, limit: number): Promise<Buffer | string> {
  const declared = Number(response.headers.get("content-length") ?? "");
  if (declared > limit) {
    await response.body?.cancel().catch(() => undefined);
    return TOO_LARGE(limit);
  }
  if (!response.body) return Buffer.alloc(0);
  const reader = response.body.getReader();
  const chunks: Buffer[] = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > limit) {
      await reader.cancel().catch(() => undefined);
      return TOO_LARGE(limit);
    }
    chunks.push(Buffer.from(value));
  }
  return Buffer.concat(chunks);
}

/** A failed request in the Relay's own words, with Node's error code when it has one. */
function failure(error: any, timeout: number): string {
  if (error?.name === "TimeoutError" || error?.name === "AbortError") return `The site took longer than ${timeout / 1000} seconds.`;
  const code = [error?.code, error?.cause?.code].find((c) => typeof c === "string" && /^[A-Z][A-Z0-9_]{1,40}$/.test(c));
  if (code === "EPRIVATE") return LOCAL;
  if (code === "ENOTFOUND" || code === "EAI_AGAIN" || code === "EAI_NONAME") return NO_ADDRESS;
  if (code && /CERT|ISSUER|SELF_SIGNED|TLS|SSL/.test(code)) return `The site's certificate wasn't trusted (${code}).`;
  return code ? `The fetch failed (${code}).` : "The fetch failed.";
}

/** GETs a URL with the Relay's rules. Each hop of a redirect is checked again. */
export async function get(url: string, deps: CaptureDeps, accept: string, limit: number, userAgent = USER_AGENT, timeoutMs?: number):
  Promise<{ body: Buffer; type: string; finalUrl: string } | { error: string }> {
  const timeout = timeoutMs ?? deps.timeoutMs ?? FETCH_TIMEOUT_MS;
  const send = deps.fetch ?? network.fetch ?? guardedFetch(deps.lookup);
  let current = url;
  try {
    for (let hop = 0; hop <= 5; hop++) {
      const problem = await targetProblem(current, deps.lookup);
      if (problem) return { error: problem };
      const response = await send(current, {
        headers: { "user-agent": userAgent, accept, "accept-language": "en" },
        redirect: "manual",
        signal: AbortSignal.timeout(timeout),
      });
      if ([301, 302, 303, 307, 308].includes(response.status)) {
        const location = response.headers.get("location");
        await response.body?.cancel().catch(() => undefined);
        if (!location) return { error: `The site answered HTTP ${response.status} with nowhere to go.` };
        try {
          current = new URL(location, current).href;
        } catch {
          return { error: `The site answered HTTP ${response.status} with an address that isn't valid.` };
        }
        continue;
      }
      if (!response.ok) {
        await response.body?.cancel().catch(() => undefined);
        return { error: `The site answered HTTP ${response.status}.` };
      }
      const body = await readLimited(response, limit);
      if (typeof body === "string") return { error: body };
      return { body, type: (response.headers.get("content-type") ?? "").toLowerCase(), finalUrl: current };
    }
    return { error: "The link redirected more than five times." };
  } catch (error: any) {
    return { error: failure(error, timeout) };
  }
}

function decode(body: Buffer, type: string): string {
  const charset = type.match(/charset=([^;\s]+)/)?.[1]?.replace(/"/g, "");
  try {
    return new TextDecoder(charset || "utf-8").decode(body);
  } catch {
    return new TextDecoder("utf-8").decode(body);
  }
}

export type Page = { og: Record<string, string>; document: any; finalUrl: string };

/** A source's JSON answer, read with the same rules as any other request: at most 2 MB, and a short limit. */
export async function getJson(url: string, deps: CaptureDeps, timeoutMs = API_TIMEOUT_MS): Promise<{ data: any } | { error: string }> {
  const result = await get(url, deps, "application/json", MAX_JSON_BYTES, USER_AGENT, Math.min(timeoutMs, deps.timeoutMs ?? timeoutMs));
  if ("error" in result) return result;
  if (result.type && !/json/.test(result.type)) return { error: "The source didn't answer with JSON." };
  try {
    return { data: JSON.parse(result.body.toString("utf8")) };
  } catch {
    return { error: "The source's answer wasn't valid JSON." };
  }
}

/** How long a source's API gets: shorter than a page, since the page is the fallback. */
export const API_TIMEOUT_MS = 6_000;

/**
 * A page's meta tags by property or name (og:title, twitter:image, description, author), first one wins,
 * plus page:title (its <title>) and page:canonical (its canonical link). Entities are decoded.
 */
export function parseOpenGraph(html: string): Record<string, string> {
  return readTags(parseHTML(html).document);
}

function readTags(document: any): Record<string, string> {
  const tags: Record<string, string> = {};
  for (const meta of document.querySelectorAll("meta")) {
    const key = String(meta.getAttribute("property") || meta.getAttribute("name") || "").trim().toLowerCase();
    const content = meta.getAttribute("content");
    if (key && typeof content === "string" && content.trim() && !(key in tags)) tags[key] = content.trim();
  }
  const title = document.querySelector("title")?.textContent?.trim();
  if (title) tags["page:title"] = title;
  const canonical = document.querySelector('link[rel="canonical"]')?.getAttribute("href");
  if (canonical) tags["page:canonical"] = canonical.trim();
  return tags;
}

export async function getPage(url: string, deps: CaptureDeps, userAgent = USER_AGENT): Promise<Page | { error: string }> {
  const result = await get(url, deps, "text/html,application/xhtml+xml;q=0.9,*/*;q=0.5", MAX_PAGE_BYTES, userAgent);
  if ("error" in result) return result;
  if (result.type && !/html|xml/.test(result.type)) {
    return { error: "The link isn't a web page." };
  }
  return pageFromHtml(decode(result.body, result.type), result.finalUrl);
}

/** A page from its HTML, read as Defuddle expects; `url` is its address, for links and pictures made absolute. */
export function pageFromHtml(html: string, url: string): Page {
  const { document } = parseHTML(html);
  // What Defuddle expects of a DOM that linkedom leaves out (as defuddle's own linkedom helper does).
  const doc = document as any;
  if (!doc.styleSheets) doc.styleSheets = [];
  if (doc.defaultView && !doc.defaultView.getComputedStyle) doc.defaultView.getComputedStyle = () => ({ display: "" });
  doc.URL = url;
  return { og: readTags(document), document, finalUrl: url };
}

/**
 * True when a Threads or Instagram image URL is a profile picture: the "-19" kind in its path, or a
 * vencode_tag of profile_pic in its efg parameter. A non-browser user agent gets the author's picture
 * as og:image, not the post's.
 */
export function isProfilePicture(url: string): boolean {
  let parsed: URL;
  try {
    parsed = new URL(url);
  } catch {
    return false;
  }
  if (/\/t51\.\d+-19\//.test(parsed.pathname)) return true;
  const efg = parsed.searchParams.get("efg");
  if (efg) {
    try {
      if (/profile_pic/i.test(Buffer.from(efg, "base64").toString("utf8"))) return true;
    } catch {
      // Not base64: no tag to read.
    }
  }
  return false;
}

/** "Example Person (@example) on Threads" as { name, handle }. */
export function threadsAuthor(title: string): { name?: string; handle: string } | undefined {
  const match = title.match(/^(.*?)\s*\(@([A-Za-z0-9._]+)\)\s+on Threads$/);
  if (!match) return undefined;
  const name = cleanLine(match[1]);
  return { ...(name ? { name } : {}), handle: "@" + match[2].toLowerCase() };
}

/** The longest picture address a card keeps. Longer ones are left out rather than cut. */
export const MAX_IMAGE_URL_CHARS = 2048;

/**
 * A picture address from a page, made absolute against the page's own address. Only http and https, with no
 * user name or password in it, and no longer than MAX_IMAGE_URL_CHARS; anything else is undefined.
 */
export function imageAddress(value: string | undefined, base: string | undefined): string | undefined {
  const raw = value?.trim();
  if (!raw) return undefined;
  let parsed: URL;
  try {
    parsed = base ? new URL(raw, base) : new URL(raw);
  } catch {
    return undefined;
  }
  if (parsed.protocol !== "http:" && parsed.protocol !== "https:") return undefined;
  if (parsed.username || parsed.password) return undefined;
  const href = parsed.href;
  if (href.length > MAX_IMAGE_URL_CHARS || /[\s<>"]/.test(href)) return undefined;
  return href;
}

/**
 * A page's preview picture, its description and the site's name, from OpenGraph and Twitter card tags. The
 * first usable picture wins: og:image:secure_url, og:image, og:image:url, twitter:image, twitter:image:src.
 */
export function previewFields(tags: Record<string, string> | undefined, base: string | undefined):
  { image?: string; alt?: string; site?: string } {
  if (!tags) return {};
  const out: { image?: string; alt?: string; site?: string } = {};
  for (const key of ["og:image:secure_url", "og:image", "og:image:url", "twitter:image", "twitter:image:src"]) {
    const image = imageAddress(tags[key], base);
    if (image) {
      out.image = image;
      break;
    }
  }
  const alt = cleanLine(tags["og:image:alt"] ?? tags["twitter:image:alt"] ?? "").slice(0, 300);
  if (out.image && alt) out.alt = alt;
  const site = cleanLine(tags["og:site_name"] ?? "").slice(0, 100);
  if (site) out.site = site;
  return out;
}

/** True for picture links that stop working after some days: Meta's signed CDN links (Threads, Instagram, Facebook). */
export function expiringImage(url: string): boolean {
  try {
    const host = new URL(url).hostname.toLowerCase();
    return /(^|\.)(fbcdn\.net|cdninstagram\.com)$/.test(host);
  } catch {
    return false;
  }
}

/**
 * Puts a picture on the patch as its preview: an author's profile picture becomes author_avatar instead. A
 * picture whose link expires also gets a small thumbnail in the Relay's store. Returns a note when that
 * thumbnail couldn't be made; the address is kept either way.
 */
export async function setPicture(patch: CapturePatch, image: string | undefined, alt: string | undefined, deps: CaptureDeps): Promise<string | undefined> {
  if (!image) return undefined;
  if (isProfilePicture(image)) {
    patch.author_avatar ??= image;
    return undefined;
  }
  patch.preview_image = image;
  if (alt) patch.preview_alt = alt;
  if (!expiringImage(image) || !deps.saveThumb) return undefined;
  const result = await get(image, deps, "image/*", MAX_THUMB_SOURCE_BYTES);
  if ("error" in result) return `The picture's thumbnail couldn't be made. ${result.error}`;
  if (!/^image\//.test(result.type)) return "The picture's thumbnail couldn't be made. It wasn't a picture.";
  try {
    patch.preview_thumb = await deps.saveThumb(result.body);
  } catch {
    return "The picture's thumbnail couldn't be made.";
  }
  return undefined;
}

/** A page's picture and site name on the patch. */
async function addPicture(patch: CapturePatch, page: Page, deps: CaptureDeps): Promise<string | undefined> {
  const { image, alt, site } = previewFields(page.og, page.finalUrl);
  if (site) patch.site_name ??= site;
  return setPicture(patch, image, alt, deps);
}

/** The longer of two texts when one is the start of the other: a page title can hold more of a post. */
export function fuller(first?: string, second?: string): string | undefined {
  const a = first?.trim();
  const b = second?.trim();
  if (!a || !b) return a || undefined;
  const stem = (s: string) => s.replace(/(\.\.\.|\u2026)$/, "");
  if (b.length > a.length && b.startsWith(stem(a))) return b;
  return a;
}

/** Markdown's backslash escapes undone, as in Defuddle's output: the card stores text, and escapes it itself. */
function fromMarkdown(text: string): string {
  return text.replace(/\\([!-\/:-@[-`{-~])/g, "$1");
}

export async function capture(clip: Clip, deps: CaptureDeps): Promise<CapturePatch> {
  const fetched_at = localTimestamp(deps.now(), deps.timeZone);
  const target = clip.canonical_url ?? clip.url;
  if (!target) return { capture_status: "ok", extractor: clip.extractor ?? "share/1", fetched_at };
  const reader = SOURCE_READERS[clip.source];
  let patch: CapturePatch | undefined;
  let fallbackNote: string | undefined;
  if (reader) {
    const read = await reader(clip, target, deps, fetched_at);
    if ("patch" in read) patch = read.patch;
    else fallbackNote = read.fallback;
  }
  if (!patch) {
    patch = clip.source === "threads" ? await captureThreads(clip, target, deps, fetched_at) : await capturePage(clip, target, deps, fetched_at);
    if (fallbackNote) patch.capture_note = [fallbackNote, patch.capture_note].filter(Boolean).join(" ");
  }
  if (patch.capture_note && patch.capture_note.length > MAX_NOTE_CHARS) patch.capture_note = patch.capture_note.slice(0, MAX_NOTE_CHARS - 3).trimEnd() + "...";
  return patch;
}

/**
 * A reader for one source's own API: the post's whole text, its author, date and picture. It answers a patch,
 * or a fallback note in the Relay's own words, and then the page is read as any other link.
 */
export type SourceReader = (clip: Clip, target: string, deps: CaptureDeps, fetched_at: string) =>
  Promise<{ patch: CapturePatch } | { fallback: string }>;

/** Filled in by sources.ts, which imports this module. */
export const SOURCE_READERS: Record<string, SourceReader> = {};

/** Threads link previews carry the first post and one picture. Said on every Threads card that has text. */
export const THREADS_LIMIT = "Threads' link preview has the first post and one picture only; replies in a thread and other pictures stay on Threads.";

async function captureThreads(clip: Clip, target: string, deps: CaptureDeps, fetched_at: string): Promise<CapturePatch> {
  const extractor = "threads-og/2";
  // A link-preview crawler gets the post's own picture and the post from a share link; the Relay's own user
  // agent is the fallback.
  let page = await getPage(target, deps, CRAWLER_USER_AGENT);
  if ("error" in page || !threadsAuthor(page.og["og:title"] ?? "")) {
    const plain = await getPage(target, deps);
    if (!("error" in plain) || "error" in page) page = plain;
  }
  if ("error" in page) {
    return clip.text
      ? { capture_status: "partial", capture_note: `${page.error} The text is what the share carried.`, extractor, fetched_at }
      : { capture_status: "fetch_failed", capture_note: page.error, extractor, fetched_at };
  }
  const { og } = page;
  const patch: CapturePatch = { capture_status: "ok", extractor, fetched_at };
  if (og["og:title"]) patch.title = og["og:title"];
  const who = threadsAuthor(og["og:title"] ?? "");
  if (who) {
    patch.author = who.handle;
    if (who.name) patch.author_name = who.name;
  }
  // The short /t/ form and share links gain the post's permalink from the page.
  const permalink = og["og:url"] ? normalizeLink(og["og:url"]) : undefined;
  if (permalink?.source === "threads" && permalink.post_id && permalink.author && (!clip.post_id || permalink.post_id === clip.post_id)) {
    patch.canonical_url = permalink.canonical_url;
    if (!clip.post_id) patch.post_id = permalink.post_id;
    patch.author ??= permalink.author;
  }
  const text = fuller(og["og:description"], og["page:title"]);
  if (!text || !who) {
    patch.capture_status = clip.text ? "partial" : "url_only";
    patch.capture_note = "Threads sent no post text. The post may be private, deleted or behind a login.";
    return patch;
  }
  patch.text = normalizeCaptured(text);
  const notes = [THREADS_LIMIT];
  const problem = await addPicture(patch, page, deps);
  if (problem) {
    patch.capture_status = "partial";
    notes.push(problem);
  }
  patch.capture_note = notes.join(" ");
  return patch;
}

const refuseFetch = (async () => {
  throw new Error("The Relay doesn't let Defuddle make its own requests.");
}) as typeof fetch;

/** An article as Defuddle reads it from a page, or undefined when it couldn't. */
type Article = { text: string; words: number; title?: string; author?: string };

async function readArticle(page: Page): Promise<Article | undefined> {
  try {
    const result = await Defuddle(page.document, page.finalUrl, { markdown: true, removeImages: true, useAsync: false, fetch: refuseFetch });
    return { text: result.content ?? "", words: result.wordCount ?? 0, title: result.title, author: result.author };
  } catch {
    return undefined;
  }
}

const isArticle = (article: Article | undefined): article is Article => !!article && article.words >= ARTICLE_WORDS && !!article.text.trim();

/** A byline from a page's tags or its article, never an address. */
const bylineOf = (tags: Record<string, string>, article?: Article) =>
  [tags["author"], tags["article:author"], article?.author].find((a) => a && !/^https?:/i.test(a));

/** Said when the text comes from Safari's copy of the page because the site wouldn't give it to the Relay. */
export const SAFARI_REFUSED = "The site didn't give the Relay the page, so the text is from the page as Safari saw it.";
/** Said when the site gave the Relay much less than Safari showed, as a paywall or a login page does. */
export const SAFARI_FULLER = "The site gave the Relay much less than Safari showed, so the text is from the page as Safari saw it.";

/**
 * Whether Safari's article should win over the one the Relay fetched: it is a real article, and the Relay's
 * is not, or has less than half its words (a paywall or a login stub).
 */
export function safariIsFuller(safari: Article | undefined, fetched: Article | undefined): boolean {
  if (!isArticle(safari)) return false;
  if (!isArticle(fetched)) return true;
  return fetched.words * 2 < safari.words;
}

/** The text, title, author and picture of Safari's copy of the page, on the patch. */
async function fromSafariArticle(patch: CapturePatch, page: Page, article: Article, deps: CaptureDeps, notes: string[]) {
  patch.extractor = "safari-defuddle/1";
  patch.type = "article";
  patch.text = normalizeCaptured(fromMarkdown(article.text));
  const title = page.og["og:title"] || page.og["twitter:title"] || article.title || page.og["page:title"];
  if (title && !patch.title) patch.title = cleanLine(title);
  const byline = bylineOf(page.og, article);
  if (byline && !patch.author_name) patch.author_name = cleanLine(byline);
  if (!patch.preview_image && !patch.author_avatar) {
    const problem = await addPicture(patch, page, deps);
    if (problem) notes.push(problem);
  } else {
    const site = previewFields(page.og, page.finalUrl).site;
    if (site) patch.site_name ??= site;
  }
}

export async function capturePage(clip: Clip, target: string, deps: CaptureDeps, fetched_at: string): Promise<CapturePatch> {
  // Safari's own page text, when the share had it: it is what the owner saw, even behind a login.
  const fromSafari = clip.extractor === "safari-page/1" && !!clip.text.trim();
  // Safari's copy of the page itself, read with Defuddle like a fetched page. Web pages only: the other
  // sources have readers of their own.
  const safariPage = clip.source === "web" && deps.safariHtml ? pageFromHtml(deps.safariHtml, target) : undefined;
  const safariArticle = safariPage ? await readArticle(safariPage) : undefined;
  const page = await getPage(target, deps);
  if ("error" in page) {
    if (safariPage && isArticle(safariArticle)) {
      const patch: CapturePatch = { capture_status: "ok", extractor: "safari-defuddle/1", fetched_at };
      const notes = [page.error, SAFARI_REFUSED];
      await fromSafariArticle(patch, safariPage, safariArticle, deps, notes);
      patch.capture_note = notes.join(" ");
      return patch;
    }
    if (fromSafari) return { capture_status: "ok", capture_note: `${page.error} The text is what Safari saw.`, extractor: "safari-page/1", fetched_at };
    return clip.text
      ? { capture_status: "partial", capture_note: `${page.error} The text is what the share carried.`, extractor: clip.extractor ?? "share/1", fetched_at }
      : { capture_status: "fetch_failed", capture_note: page.error, extractor: "web-og/1", fetched_at };
  }
  const { og } = page;
  const notes: string[] = [];
  let article: Article | undefined;
  if (clip.source === "web" && (!fromSafari || safariPage)) {
    article = await readArticle(page);
    if (!article) notes.push("The article text couldn't be read.");
  }
  const title = og["og:title"] || og["twitter:title"] || article?.title || og["page:title"];
  const description = og["og:description"] || og["twitter:description"] || og["description"];
  const byline = bylineOf(og, article);
  const patch: CapturePatch = { capture_status: "ok", extractor: "web-og/1", fetched_at };
  if (title) patch.title = cleanLine(title);
  if (byline) patch.author_name = cleanLine(byline);
  const problem = await addPicture(patch, page, deps);
  if (problem) notes.push(problem);
  const kind = clip.source === "youtube" ? "video" : clip.source === "web" ? "link" : "post";

  if (safariPage && safariIsFuller(safariArticle, article)) {
    notes.push(SAFARI_FULLER);
    await fromSafariArticle(patch, safariPage, safariArticle!, deps, notes);
  } else if (fromSafari && !isArticle(article)) {
    patch.extractor = "safari-page/1";
    patch.type = clip.source === "web" ? "article" : kind;
  } else if (isArticle(article)) {
    patch.extractor = "web-defuddle/1";
    patch.type = clip.source === "web" ? "article" : kind;
    patch.text = normalizeCaptured(fromMarkdown(article.text));
  } else if (description) {
    patch.type = kind;
    patch.text = normalizeCaptured(description);
    // A post's or video's description is its text; for an article it is only the summary.
    if (clip.source === "web") {
      patch.capture_status = "partial";
      notes.push("Only the page's summary could be read.");
    }
  } else if (clip.text) {
    patch.capture_status = "partial";
    patch.extractor = clip.extractor ?? "share/1";
    notes.push("The page had no readable text. The text is what the share carried.");
  } else {
    patch.capture_status = "url_only";
    notes.push("The page had no readable text. It may need a login or JavaScript.");
  }
  if (notes.length) patch.capture_note = notes.join(" ");
  return patch;
}
