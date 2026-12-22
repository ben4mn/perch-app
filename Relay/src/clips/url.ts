/**
 * Where a shared link points, in one canonical form, so a post shared twice (from the app, from Safari,
 * from threads.net or threads.com) makes one clip. Threads, X, Bluesky, Reddit, Instagram and YouTube posts
 * have their own readers (fetch.ts, sources.ts); any other link is read as a page.
 */
export type Source = "threads" | "x" | "bluesky" | "reddit" | "instagram" | "youtube" | "web" | "text" | "image" | "file";
export const SOURCES: Source[] = ["threads", "x", "bluesky", "reddit", "instagram", "youtube", "web", "text", "image", "file"];

export interface Link {
  source: "threads" | "x" | "bluesky" | "reddit" | "instagram" | "youtube" | "web";
  /** The link without tracking parameters or fragment; for posts, the platform's own permalink form. */
  canonical_url: string;
  /** The platform's id for a post or video: the dedupe key, with source. */
  post_id?: string;
  /** "@handle", when the link names it. */
  author?: string;
}

/** Query parameters that only track who shared what. Everything else in a web link is kept. */
const TRACKING = new Set([
  "fbclid", "gclid", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "twclid", "igshid", "igsh", "mc_cid", "mc_eid",
  "_hsenc", "_hsmi", "mkt_tok", "ref_src", "ref_url", "si", "xmt", "slof", "s_cid", "spm", "share_id", "trk",
]);

const host = (url: URL) => url.hostname.toLowerCase().replace(/^(www|m|mobile)\./, "");
const segments = (url: URL) => url.pathname.split("/").filter(Boolean);
const handle = (name: string) => "@" + name.replace(/^@/, "").toLowerCase();
const ID = /^[A-Za-z0-9_-]{1,64}$/;

export function normalizeLink(raw: string): Link | undefined {
  let url: URL;
  try {
    url = new URL(raw.trim());
  } catch {
    return undefined;
  }
  if (url.protocol !== "https:" && url.protocol !== "http:") return undefined;
  const name = host(url);
  const parts = segments(url);

  if (name === "threads.net" || name === "threads.com") {
    // /@user/post/CODE (with anything after it), or the short /t/CODE.
    if (parts[0]?.startsWith("@") && parts[1] === "post" && ID.test(parts[2] ?? "")) {
      const author = handle(parts[0]);
      return { source: "threads", post_id: parts[2], author, canonical_url: `https://www.threads.com/${author}/post/${parts[2]}` };
    }
    if (parts[0] === "t" && ID.test(parts[1] ?? "")) {
      return { source: "threads", post_id: parts[1], canonical_url: `https://www.threads.com/t/${parts[1]}` };
    }
    const path = parts.map((p) => (p.startsWith("@") ? handle(p) : p)).join("/");
    return { source: "threads", canonical_url: `https://www.threads.com/${path}` };
  }

  if (name === "x.com" || name === "twitter.com") {
    const status = parts.indexOf("status");
    const id = status > 0 ? parts[status + 1] : undefined;
    if (id && /^\d{1,25}$/.test(id)) {
      const user = parts[0] !== "i" ? parts[0] : undefined;
      const author = user ? handle(user) : undefined;
      return { source: "x", post_id: id, author, canonical_url: author ? `https://x.com/${author.slice(1)}/status/${id}` : `https://x.com/i/status/${id}` };
    }
    return { source: "x", canonical_url: `https://x.com/${parts.join("/")}` };
  }

  if (name === "bsky.app") {
    // /profile/<handle or did>/post/<rkey>
    if (parts[0] === "profile" && parts[2] === "post" && /^[A-Za-z0-9.:_-]{1,253}$/.test(parts[1] ?? "") && /^[a-z0-9]{1,32}$/i.test(parts[3] ?? "")) {
      const who = parts[1].toLowerCase();
      return { source: "bluesky", post_id: parts[3], author: "@" + who, canonical_url: `https://bsky.app/profile/${who}/post/${parts[3]}` };
    }
    return { source: "bluesky", canonical_url: `https://bsky.app/${parts.join("/")}` };
  }

  if (name === "reddit.com" || name === "old.reddit.com" || name === "redd.it") {
    // /r/<sub>/comments/<id>/<slug>, or redd.it/<id>.
    const at = parts.indexOf("comments");
    const id = name === "redd.it" ? parts[0] : at >= 0 ? parts[at + 1] : undefined;
    if (id && /^[a-z0-9]{2,12}$/i.test(id)) {
      const sub = parts[0] === "r" && /^[A-Za-z0-9_]{1,30}$/.test(parts[1] ?? "") ? parts[1] : undefined;
      const canonical = sub ? `https://www.reddit.com/r/${sub}/comments/${id.toLowerCase()}/` : `https://www.reddit.com/comments/${id.toLowerCase()}/`;
      return { source: "reddit", post_id: id.toLowerCase(), canonical_url: canonical };
    }
  }

  if (name === "instagram.com") {
    const kind = parts.findIndex((p) => ["p", "reel", "reels", "tv"].includes(p));
    const code = kind >= 0 ? parts[kind + 1] : undefined;
    if (code && ID.test(code)) {
      const form = parts[kind] === "p" ? "p" : parts[kind] === "tv" ? "tv" : "reel";
      return { source: "instagram", post_id: code, canonical_url: `https://www.instagram.com/${form}/${code}/` };
    }
    return { source: "instagram", canonical_url: `https://www.instagram.com/${parts.join("/")}${parts.length ? "/" : ""}` };
  }

  if (name === "youtube.com" || name === "youtu.be" || name === "music.youtube.com") {
    let id: string | undefined;
    if (name === "youtu.be") id = parts[0];
    else if (parts[0] === "watch") id = url.searchParams.get("v") ?? undefined;
    else if (["shorts", "live", "embed", "v"].includes(parts[0] ?? "")) id = parts[1];
    if (id && /^[A-Za-z0-9_-]{6,20}$/.test(id)) {
      return { source: "youtube", post_id: id, canonical_url: `https://www.youtube.com/watch?v=${id}` };
    }
  }

  // Any other page: lower-case host, no default port, no fragment, no tracking parameters.
  url.hash = "";
  url.hostname = url.hostname.toLowerCase();
  for (const key of [...url.searchParams.keys()]) {
    if (key.toLowerCase().startsWith("utm_") || TRACKING.has(key.toLowerCase())) url.searchParams.delete(key);
  }
  if (![...url.searchParams.keys()].length) url.search = "";
  const youtube = name === "youtube.com" || name === "youtu.be" || name === "music.youtube.com";
  return { source: youtube ? "youtube" : "web", canonical_url: url.href };
}

/** The dedupe key for a post or video: "threads:ABC123xyz". Undefined for an ordinary page. */
export function postKey(link: { source: string; post_id?: string }): string | undefined {
  return link.post_id ? `${link.source}:${link.post_id}` : undefined;
}

/**
 * The one http(s) link in a piece of shared text, for shares that put the link inside the text. Undefined
 * when there is none, or more than one, since then the text is about something else.
 */
export function firstUrl(text: string): string | undefined {
  const found = text.match(/https?:\/\/[^\s<>"'()]+/g) ?? [];
  const unique = [...new Set(found.map((u) => u.replace(/[.,;:!?]+$/, "")))];
  return unique.length === 1 ? unique[0] : undefined;
}
