/**
 * The body of POST /api/clip, as the Perch apps send it (the contract both sides build to). Anything not
 * listed here is ignored; anything listed with the wrong shape is refused with a reason.
 */
import { isOffsetTimestamp } from "./dates.js";
import type { ClipMedia } from "./card.js";

export const AREAS = ["personal", "work"] as const;
export const SAVED_FROM = ["iphone-share", "mac-share", "mac-notch"] as const;
export const MAX_CLIP_BODY = 4 * 1024 * 1024;
/**
 * The most Safari's copy of a page may be for the fetcher to read it, the same as a page the Relay fetches.
 * The apps send at most 2 million characters; a larger page_html is ignored, never refused.
 */
export const MAX_PAGE_HTML_BYTES = 5 * 1024 * 1024;

export interface ClipPage {
  title?: string;
  meta?: Record<string, string>;
  og?: Record<string, string>;
  selection?: string;
  text?: string;
}

export interface ClipEnvelope {
  envelope_id: string;
  url?: string;
  text?: string;
  note?: string;
  area: (typeof AREAS)[number];
  saved_at: string;
  saved_from: (typeof SAVED_FROM)[number];
  page?: ClipPage;
  media: ClipMedia[];
  /**
   * The page's HTML as Safari saw it, sent with PUT /api/blob/<sha256> like media but not listed as media:
   * it is input for the fetcher, which deletes it once the card is filled.
   */
  page_html?: ClipMedia;
}

const isObject = (v: unknown): v is Record<string, unknown> => !!v && typeof v === "object" && !Array.isArray(v);
const optionalText = (v: unknown) => v === undefined || v === null || typeof v === "string";
const textOrUndefined = (v: unknown) => (typeof v === "string" && v.trim() ? v : undefined);

function textMap(value: unknown): Record<string, string> | undefined | false {
  if (value === undefined || value === null) return undefined;
  if (!isObject(value)) return false;
  const out: Record<string, string> = {};
  for (const [key, v] of Object.entries(value)) {
    if (typeof v === "string") out[key] = v;
    else if (v !== null && v !== undefined) return false;
  }
  return out;
}

export function parseEnvelope(body: unknown): { envelope: ClipEnvelope } | { error: string } {
  if (!isObject(body)) return { error: "The body must be a JSON object." };
  const { envelope_id, url, text, note, area, saved_at, saved_from, page, media, page_html } = body;
  if (typeof envelope_id !== "string" || !envelope_id.trim() || envelope_id.length > 100) {
    return { error: "envelope_id is required: a string of up to 100 characters." };
  }
  if (typeof area !== "string" || !(AREAS as readonly string[]).includes(area)) return { error: `area must be one of: ${AREAS.join(", ")}.` };
  if (!isOffsetTimestamp(saved_at)) return { error: "saved_at must be ISO 8601 with a time and an offset, like 2026-11-24T15:31:00-06:00." };
  if (typeof saved_from !== "string" || !(SAVED_FROM as readonly string[]).includes(saved_from)) {
    return { error: `saved_from must be one of: ${SAVED_FROM.join(", ")}.` };
  }
  for (const [key, value] of [["url", url], ["text", text], ["note", note]] as const) {
    if (!optionalText(value)) return { error: `${key} must be a string.` };
  }
  let link: string | undefined;
  if (typeof url === "string" && url.trim()) {
    try {
      const parsed = new URL(url.trim());
      if (parsed.protocol !== "http:" && parsed.protocol !== "https:") throw new Error();
      if (url.length > 8192) throw new Error();
      link = url.trim();
    } catch {
      return { error: "url must be an http or https link of up to 8,192 characters." };
    }
  }

  let parsedPage: ClipPage | undefined;
  if (page !== undefined && page !== null) {
    if (!isObject(page)) return { error: "page must be an object." };
    for (const key of ["title", "selection", "text"] as const) {
      if (!optionalText(page[key])) return { error: `page.${key} must be a string.` };
    }
    const meta = textMap(page.meta);
    const og = textMap(page.og);
    if (meta === false) return { error: "page.meta must map names to strings." };
    if (og === false) return { error: "page.og must map names to strings." };
    parsedPage = {};
    for (const key of ["title", "selection", "text"] as const) {
      const value = textOrUndefined(page[key]);
      if (value) parsedPage[key] = value;
    }
    if (meta) parsedPage.meta = meta;
    if (og) parsedPage.og = og;
  }

  const items: ClipMedia[] = [];
  if (media !== undefined && media !== null) {
    if (!Array.isArray(media) || media.length > 50) return { error: "media must be a list of up to 50 items." };
    for (const item of media) {
      if (!isObject(item) || typeof item.sha256 !== "string" || !/^[0-9a-f]{64}$/.test(item.sha256)) {
        return { error: "Each media item needs sha256: the lowercase hex SHA-256 of its bytes." };
      }
      if (typeof item.mime !== "string" || !/^[A-Za-z0-9.+-]+\/[A-Za-z0-9.+-]+$/.test(item.mime)) {
        return { error: "Each media item needs mime, like image/jpeg." };
      }
      if (typeof item.bytes !== "number" || !Number.isInteger(item.bytes) || item.bytes < 0) {
        return { error: "Each media item needs bytes: its size as a whole number." };
      }
      if (!items.some((m) => m.sha256 === item.sha256)) items.push({ sha256: item.sha256, mime: item.mime.toLowerCase(), bytes: item.bytes });
    }
  }

  const envelope: ClipEnvelope = {
    envelope_id: envelope_id.trim(), area: area as ClipEnvelope["area"], saved_at, saved_from: saved_from as ClipEnvelope["saved_from"], media: items,
  };
  if (link) envelope.url = link;
  const shared = textOrUndefined(text);
  if (shared) envelope.text = shared;
  const typed = textOrUndefined(note);
  if (typed) envelope.note = typed;
  if (parsedPage && Object.keys(parsedPage).length) envelope.page = parsedPage;
  // An extra for the fetcher: one that isn't usable is left out, so the clip is never refused for it.
  if (isObject(page_html) && typeof page_html.sha256 === "string" && /^[0-9a-f]{64}$/.test(page_html.sha256) &&
    typeof page_html.mime === "string" && /^text\/html\b/i.test(page_html.mime) &&
    typeof page_html.bytes === "number" && Number.isInteger(page_html.bytes) && page_html.bytes > 0 && page_html.bytes <= MAX_PAGE_HTML_BYTES) {
    envelope.page_html = { sha256: page_html.sha256, mime: "text/html", bytes: page_html.bytes };
  }
  if (!envelope.url && !envelope.text && !envelope.media.length) return { error: "A clip needs at least one of url, text or media." };
  return { envelope };
}
