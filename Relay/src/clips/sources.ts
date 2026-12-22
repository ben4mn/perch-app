/**
 * Readers for sources whose pages hold little for a fetcher, but which answer their own public API: X (through
 * FxTwitter), Bluesky, Reddit, YouTube (oEmbed) and Instagram (its preview tags). Each one gets the post's
 * whole text, its author, its date and its picture, and on any failure hands back to the ordinary page
 * reader with a note in the Relay's own words.
 *
 * Every request goes through fetch.ts's guarded `get`: the same address checks, size limits and a short
 * time limit. What a source says is text from the web, untrusted, and the card stores it inert as before.
 */
import { cleanLine, normalizeCaptured, type Clip } from "./card.js";
import { localTimestamp } from "./dates.js";
import {
  capturePage, CRAWLER_USER_AGENT, getJson, getPage, imageAddress, previewFields, setPicture, SOURCE_READERS, USER_AGENT,
  type CaptureDeps, type CapturePatch, type SourceReader,
} from "./fetch.js";

/** The most posts of one author's thread a card takes. */
export const MAX_THREAD_POSTS = 25;

const text = (value: unknown) => (typeof value === "string" ? value : "");
const quoteLines = (body: string) => body.split("\n").map((line) => `> ${line}`).join("\n");

/** A date the source gave, as a local timestamp with its offset, or undefined when it isn't one. */
function postedAt(value: unknown, deps: CaptureDeps): string | undefined {
  const date = typeof value === "number" ? new Date(value * 1000) : typeof value === "string" ? new Date(value) : undefined;
  if (!date || Number.isNaN(date.getTime())) return undefined;
  return localTimestamp(date, deps.timeZone);
}

/** Notes joined, with a thumbnail problem marking the capture partial. */
function finish(patch: CapturePatch, notes: (string | undefined)[], pictureProblem: string | undefined): { patch: CapturePatch } {
  if (pictureProblem) {
    patch.capture_status = "partial";
    notes.push(pictureProblem);
  }
  const note = notes.filter(Boolean).join(" ");
  if (note) patch.capture_note = note;
  return { patch };
}

// MARK: X, through FxTwitter

/** X's own pages hold nothing without JavaScript. FxTwitter's public API answers with the post and its thread. */
export const FXTWITTER = "https://api.fxtwitter.com";

/** The text of an FxTwitter status: `text`, or `raw_text.text` in the newer form. */
const tweetText = (status: any) => text(status?.text) || text(status?.raw_text?.text);

/** The first picture of an FxTwitter status: a photo, or a video's still. */
function tweetPicture(status: any): string | undefined {
  const media = status?.media ?? {};
  const candidates = [
    media.photos?.[0]?.url, media.videos?.[0]?.thumbnail_url, media.all?.[0]?.thumbnail_url,
    media.all?.[0]?.type === "photo" ? media.all[0].url : undefined, media.mosaic?.formats?.jpeg,
  ];
  for (const candidate of candidates) {
    const address = imageAddress(text(candidate), undefined);
    if (address) return address;
  }
  return undefined;
}

const readX: SourceReader = async (clip, _target, deps, fetched_at) => {
  if (!clip.post_id || !/^\d{1,25}$/.test(clip.post_id)) return { fallback: "" };
  // The thread form lists the author's own posts that continue this one; the status form is the fallback.
  let status: any;
  let thread: any[] = [];
  const threaded = await getJson(`${FXTWITTER}/2/thread/${clip.post_id}`, deps);
  if ("data" in threaded && threaded.data?.status && tweetText(threaded.data.status)) {
    status = threaded.data.status;
    thread = Array.isArray(threaded.data.thread) ? threaded.data.thread : [];
  } else {
    const single = await getJson(`${FXTWITTER}/status/${clip.post_id}`, deps);
    if ("error" in single) return { fallback: `The post couldn't be read from FxTwitter. ${single.error}` };
    status = single.data?.tweet;
  }
  const body = tweetText(status);
  if (!status || !body) return { fallback: "FxTwitter had no text for the post. It may be private or deleted." };
  const author = status.author ?? {};
  const authorId = author.id ?? author.screen_name;
  // The author's own posts from this one on, oldest first.
  const own = thread
    .filter((post) => post && (post.author?.id ?? post.author?.screen_name) === authorId && tweetText(post))
    .sort((a, b) => Number(a.created_timestamp ?? 0) - Number(b.created_timestamp ?? 0))
    .filter((post) => Number(post.created_timestamp ?? 0) >= Number(status.created_timestamp ?? 0) && String(post.id) !== String(status.id));
  const parts = [body, ...own.slice(0, MAX_THREAD_POSTS - 1).map(tweetText)];
  const quote = status.quote;
  if (quote && tweetText(quote)) {
    const by = quote.author?.screen_name ? `@${String(quote.author.screen_name).toLowerCase()}` : "another post";
    parts.splice(1, 0, `Quoting ${by}:\n${quoteLines(tweetText(quote))}`);
  }
  const patch: CapturePatch = { capture_status: "ok", extractor: "x-fxtwitter/1", fetched_at, type: "post", site_name: "X" };
  if (author.screen_name) patch.author = "@" + String(author.screen_name).toLowerCase();
  if (author.name) patch.author_name = cleanLine(String(author.name));
  if (author.name || author.screen_name) patch.title = cleanLine(`${author.name ?? ""} (@${author.screen_name ?? ""}) on X`.trim());
  const avatar = imageAddress(text(author.avatar_url), undefined);
  if (avatar) patch.author_avatar = avatar;
  const when = postedAt(status.created_timestamp ?? status.created_at, deps);
  if (when) patch.posted_at = when;
  patch.text = normalizeCaptured(parts.join("\n\n"));
  const notes: string[] = [];
  if (own.length >= MAX_THREAD_POSTS) notes.push(`The thread was cut at ${MAX_THREAD_POSTS} posts.`);
  else if (status.replying_to && !own.length) notes.push("The post is a reply; only the post itself was kept.");
  return finish(patch, notes, await setPicture(patch, tweetPicture(status), undefined, deps));
};

// MARK: Bluesky

/** Bluesky's public AppView: no account needed for public posts. */
export const BLUESKY_APPVIEW = "https://public.api.bsky.app";

/** The first picture of a Bluesky post's embed: a picture, a link card's still, a video's still. */
function blueskyPicture(embed: any): { image?: string; alt?: string } {
  if (!embed) return {};
  const type = text(embed.$type);
  if (type.startsWith("app.bsky.embed.images")) {
    const first = embed.images?.[0];
    return { image: imageAddress(text(first?.fullsize) || text(first?.thumb), undefined), alt: cleanLine(text(first?.alt)) || undefined };
  }
  if (type.startsWith("app.bsky.embed.external")) return { image: imageAddress(text(embed.external?.thumb), undefined) };
  if (type.startsWith("app.bsky.embed.video")) return { image: imageAddress(text(embed.thumbnail), undefined), alt: cleanLine(text(embed.alt)) || undefined };
  if (type.startsWith("app.bsky.embed.recordWithMedia")) return blueskyPicture(embed.media);
  return {};
}

/** A quoted post inside a Bluesky embed, as "Quoting @handle:" and its text. */
function blueskyQuote(embed: any): string | undefined {
  const record = text(embed?.$type).startsWith("app.bsky.embed.recordWithMedia") ? embed.record?.record : embed?.record;
  const quoted = text(record?.value?.text);
  if (!text(embed?.$type).startsWith("app.bsky.embed.record") || !quoted) return undefined;
  const by = record.author?.handle ? `@${record.author.handle}` : "another post";
  return `Quoting ${by}:\n${quoteLines(quoted)}`;
}

const readBluesky: SourceReader = async (clip, _target, deps, fetched_at) => {
  const handle = clip.author?.replace(/^@/, "");
  if (!handle || !clip.post_id) return { fallback: "" };
  const uri = `at://${handle}/app.bsky.feed.post/${clip.post_id}`;
  const read = await getJson(`${BLUESKY_APPVIEW}/xrpc/app.bsky.feed.getPostThread?uri=${encodeURIComponent(uri)}&depth=${MAX_THREAD_POSTS}&parentHeight=0`, deps);
  if ("error" in read) return { fallback: `The post couldn't be read from Bluesky. ${read.error}` };
  const root = read.data?.thread;
  const post = root?.post;
  const body = text(post?.record?.text);
  if (!post || (!body && !post.embed)) return { fallback: "Bluesky had no text for the post. It may be deleted or hidden." };
  const did = post.author?.did;
  // The author's own replies that continue the post, one under the other: at each step the earliest one.
  const parts = [body];
  const quote = blueskyQuote(post.embed);
  if (quote) parts.push(quote);
  let node = root;
  let count = 1;
  while (count < MAX_THREAD_POSTS) {
    const next = (Array.isArray(node?.replies) ? node.replies : [])
      .filter((reply: any) => reply?.post?.author?.did === did && text(reply.post.record?.text))
      .sort((a: any, b: any) => String(a.post.record.createdAt ?? "").localeCompare(String(b.post.record.createdAt ?? "")))[0];
    if (!next) break;
    parts.push(text(next.post.record.text));
    node = next;
    count++;
  }
  const author = post.author ?? {};
  const patch: CapturePatch = { capture_status: "ok", extractor: "bluesky-appview/1", fetched_at, type: "post", site_name: "Bluesky" };
  if (author.handle) patch.author = "@" + String(author.handle).toLowerCase();
  if (author.displayName) patch.author_name = cleanLine(String(author.displayName));
  patch.title = cleanLine(`${author.displayName ?? ""} (@${author.handle ?? handle}) on Bluesky`.trim());
  const avatar = imageAddress(text(author.avatar), undefined);
  if (avatar) patch.author_avatar = avatar;
  const when = postedAt(post.record?.createdAt, deps);
  if (when) patch.posted_at = when;
  patch.text = normalizeCaptured(parts.filter(Boolean).join("\n\n"));
  const notes = count >= MAX_THREAD_POSTS ? [`The thread was cut at ${MAX_THREAD_POSTS} posts.`] : [];
  const picture = blueskyPicture(post.embed);
  return finish(patch, notes, await setPicture(patch, picture.image, picture.alt, deps));
};

// MARK: Reddit

const readReddit: SourceReader = async (clip, target, deps, fetched_at) => {
  if (!clip.post_id) return { fallback: "" };
  const address = new URL(target);
  address.pathname = address.pathname.replace(/\/?$/, "/") + ".json";
  address.search = "raw_json=1&limit=1";
  const read = await getJson(address.href, deps);
  if ("error" in read) return { fallback: `Reddit's JSON couldn't be read. ${read.error}` };
  const post = Array.isArray(read.data) ? read.data[0]?.data?.children?.[0]?.data : undefined;
  if (!post || !text(post.title)) return { fallback: "Reddit's JSON had no post in it." };
  const title = cleanLine(text(post.title));
  const parts = [text(post.subreddit_name_prefixed) ? `${post.subreddit_name_prefixed}: ${title}` : title];
  if (text(post.selftext).trim()) parts.push(text(post.selftext));
  const linked = !post.is_self ? imageAddress(text(post.url_overridden_by_dest) || text(post.url), "https://www.reddit.com/") : undefined;
  if (linked) parts.push(`Link: ${linked}`);
  const patch: CapturePatch = { capture_status: "ok", extractor: "reddit-json/1", fetched_at, type: "post", site_name: "Reddit", title };
  if (text(post.author) && post.author !== "[deleted]") {
    patch.author = `u/${post.author}`;
    patch.author_name = `u/${post.author}`;
  }
  const when = postedAt(post.created_utc, deps);
  if (when) patch.posted_at = when;
  patch.text = normalizeCaptured(parts.join("\n\n"));
  const picture = imageAddress(text(post.preview?.images?.[0]?.source?.url), undefined)
    ?? (/^https?:/.test(text(post.thumbnail)) ? imageAddress(text(post.thumbnail), undefined) : undefined);
  return finish(patch, [], await setPicture(patch, picture, undefined, deps));
};

// MARK: YouTube

const readYouTube: SourceReader = async (clip, target, deps, fetched_at) => {
  const oembed = await getJson(`https://www.youtube.com/oembed?format=json&url=${encodeURIComponent(target)}`, deps);
  const page = await capturePage(clip, target, deps, fetched_at);
  if ("error" in oembed) {
    page.capture_note = [`YouTube's oEmbed couldn't be read. ${oembed.error}`, page.capture_note].filter(Boolean).join(" ");
    return { patch: page };
  }
  const info = oembed.data ?? {};
  page.extractor = "youtube-oembed/1";
  page.site_name = "YouTube";
  if (text(info.title)) page.title = cleanLine(text(info.title));
  if (text(info.author_name)) page.author_name = cleanLine(text(info.author_name));
  const channel = text(info.author_url).match(/youtube\.com\/(@[A-Za-z0-9._-]{1,100})$/);
  if (channel) page.author = channel[1].toLowerCase();
  // The page's description is the video's text. Without one, the title is all there is.
  if (!page.text && page.title) {
    page.text = normalizeCaptured(page.title);
    page.capture_status = clip.text ? page.capture_status : "partial";
    page.capture_note = "Only the video's title could be read.";
  }
  if (!page.preview_image) {
    const thumb = imageAddress(text(info.thumbnail_url), undefined);
    if (thumb) page.preview_image = thumb;
  }
  return { patch: page };
};

// MARK: Instagram

/** "60M likes, 4M comments - user on January 4, 2019: "caption"." as its parts. */
export function instagramCaption(description: string): { handle?: string; date?: string; caption?: string } | undefined {
  const match = description.match(/^[^-]*?\s-\s([A-Za-z0-9._]{1,30}) on ([A-Z][a-z]+ \d{1,2}, \d{4})\s*:\s*([\s\S]*)$/);
  if (!match) return undefined;
  let caption = match[3].trim();
  if (/^["“][\s\S]*["”]\.?$/.test(caption)) caption = caption.replace(/^["“]/, "").replace(/["”]\.?$/, "");
  const parsed = new Date(`${match[2]} 12:00:00 UTC`);
  const date = Number.isNaN(parsed.getTime()) ? undefined : parsed.toISOString().slice(0, 10);
  return { handle: "@" + match[1].toLowerCase(), date, caption: caption.trim() || undefined };
}

const readInstagram: SourceReader = async (clip, target, deps, fetched_at) => {
  let page = await getPage(target, deps, CRAWLER_USER_AGENT);
  if ("error" in page) page = await getPage(target, deps, USER_AGENT);
  if ("error" in page) return { fallback: "" };
  const description = page.og["og:description"] ?? "";
  const parts = instagramCaption(description);
  if (!parts?.caption) return { fallback: "Instagram's preview had no caption." };
  const patch: CapturePatch = { capture_status: "ok", extractor: "instagram-og/1", fetched_at, type: "post", site_name: "Instagram" };
  if (parts.handle) patch.author = parts.handle;
  const name = (page.og["og:title"] ?? "").match(/^(.*?) on Instagram\b/)?.[1];
  if (name) patch.author_name = cleanLine(name);
  if (patch.author_name || patch.author) patch.title = cleanLine(`${patch.author_name ?? ""} (${patch.author ?? ""}) on Instagram`.trim());
  if (parts.date) patch.posted_at = parts.date;
  patch.text = normalizeCaptured(parts.caption);
  const notes = ["Instagram's link preview has the caption and one picture; comments and other pictures stay on Instagram."];
  const { image, alt } = previewFields(page.og, page.finalUrl);
  return finish(patch, notes, await setPicture(patch, image, alt, deps));
};

Object.assign(SOURCE_READERS, { x: readX, bluesky: readBluesky, reddit: readReddit, youtube: readYouTube, instagram: readInstagram });

/** capture, with every reader above in place. Import it from here, not from fetch.ts. */
export { capture } from "./fetch.js";
