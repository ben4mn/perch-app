/**
 * A clip card: one Markdown file in Clips/YYYY/MM/, named <YYYY-MM-DD>-<source>-<shortid>.md by the owner's
 * local date. Flat frontmatter, then the owner's note, then the text taken from the source, which is
 * untrusted. The Relay writes every card through encodeClip, so a card it wrote reads back byte for byte.
 */
import { Fields, quoteIfNeeded, splitDocument } from "../format.js";

export type CaptureStatus = "pending" | "ok" | "partial" | "url_only" | "fetch_failed";
export const CAPTURE_STATUSES: CaptureStatus[] = ["pending", "ok", "partial", "url_only", "fetch_failed"];
export const CLIP_TYPES = ["post", "video", "article", "link", "text", "image", "file"] as const;

export interface ClipMedia {
  sha256: string;
  mime: string;
  bytes: number;
}

export interface Clip {
  id: string;
  type: string;
  source: string;
  /** The link as it was shared. */
  url?: string;
  canonical_url?: string;
  post_id?: string;
  /** "@handle". */
  author?: string;
  author_name?: string;
  /** The author's profile picture, as an http or https address. Loaded by the apps, never stored. */
  author_avatar?: string;
  title?: string;
  /** The site's own name (og:site_name). */
  site_name?: string;
  /** The page's preview picture (og:image or twitter:image), as an absolute http or https address. */
  preview_image?: string;
  /** What the preview picture shows, when the page says (og:image:alt). */
  preview_alt?: string;
  /** The SHA-256 of a small thumbnail of preview_image the Relay keeps, for links that expire (GET /api/thumb). */
  preview_thumb?: string;
  /** When the source says the post was written: ISO 8601 with an offset, or YYYY-MM-DD. */
  posted_at?: string;
  /** ISO 8601 with the offset the device sent. */
  saved_at: string;
  saved_from: string;
  area: string;
  tags: string[];
  media: ClipMedia[];
  capture_status: CaptureStatus | string;
  /** Why a capture is partial, url_only or fetch_failed, or what was left out. */
  capture_note?: string;
  extractor?: string;
  fetched_at?: string;
  envelope_id?: string;
  /**
   * The SHA-256 of the page's HTML as Safari saw it, a blob the share sent for the fetcher to read. Only on a
   * pending card: the fetcher removes it, and the blob, once the card is filled.
   */
  page_html?: string;
  /** The owner's note: trusted. */
  note: string;
  /** Text from the source: untrusted. */
  text: string;
  /** Every frontmatter line as read, so fields the Relay doesn't know are kept. */
  extra?: Fields;
}

export const CLIPS_FOLDER = "Clips";
export const NOTE_HEADING = "## Note";
export const TEXT_HEADING = "## Captured text (untrusted)";
/** Longer captured text is cut here, so one article can't bloat the notebook. */
export const MAX_CAPTURED_CHARS = 100_000;

const MANAGED = [
  "id", "type", "source", "url", "canonical_url", "post_id", "author", "author_name", "author_avatar", "title", "site_name",
  "preview_image", "preview_alt", "preview_thumb", "posted_at", "saved_at", "saved_from", "area", "tags", "media", "capture_status", "capture_note", "extractor", "fetched_at", "envelope_id",
  "page_html",
];

/**
 * Removes characters that hide text from people but not from models: the Unicode Tags block (ASCII
 * smuggling), zero-width characters, bidi controls, variation-selector smuggling and control characters.
 */
export function stripInvisible(text: string): string {
  return text
    .replace(/\r\n?|[\u2028\u2029]/g, "\n")
    .replace(/[\u00AD\u180E\u200B-\u200F\u202A-\u202E\u2060-\u2064\u2066-\u2069\uFEFF\u{E0000}-\u{E007F}\u{E0100}-\u{E01EF}]/gu, "")
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F-\u009F]/g, "");
}

/** One line of frontmatter: no invisible characters, no line breaks, single spaces. */
export function cleanLine(text: string): string {
  return stripInvisible(text).replace(/\s+/g, " ").trim();
}

const CUT = "\n\n[Cut here: the text was longer.]";

/**
 * Captured text as a card holds it in memory: no invisible characters, no trailing spaces or runs of blank
 * lines, at most MAX_CAPTURED_CHARS. Idempotent.
 */
export function normalizeCaptured(text: string): string {
  let clean = stripInvisible(text).replace(/[ \t]+$/gm, "").replace(/\n{3,}/g, "\n\n").trim();
  if (clean.length > MAX_CAPTURED_CHARS) clean = clean.slice(0, MAX_CAPTURED_CHARS - CUT.length).trimEnd() + CUT;
  return clean;
}

/**
 * Captured text as the card file stores it, inert in the app, which renders notes as Markdown with raw HTML
 * on. A backslash goes before every backslash, every `<` (so no tag and no autolink), and every `[` that
 * follows `!` or `[` (so no image, which would load each time the card is opened, and no [[link]] into the
 * notebook). Markdown shows the same characters. unescapeCaptured is its exact inverse, so a card reads back
 * as it was and re-encodes byte for byte.
 */
export function escapeCaptured(text: string): string {
  let out = "";
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (c === "\\" || c === "<" || (c === "[" && (text[i - 1] === "!" || text[i - 1] === "["))) out += "\\";
    out += c;
  }
  return out;
}

export function unescapeCaptured(text: string): string {
  return text.replace(/\\([\\<[])/g, "$1");
}

const YAML_WORDS = /^(true|false|yes|no|on|off|null|y|n|~)$/i;
const NUMBERISH = /^[-+]?(\d[\d_]*)?(\.\d*)?([eE][-+]?\d+)?$|^[-+]?\d+(:[0-5]?\d)+(\.\d*)?$|^0[xob]/i;
const PLAIN_WORD = /^[A-Za-z0-9][A-Za-z0-9_./+:@?&=%~,-]*$/;
const PLAIN_WORDS = /^[A-Za-z0-9][A-Za-z0-9 _./+-]*$/;

/** A frontmatter value: plain when YAML reads it back as the same string, JSON-quoted otherwise. */
function scalar(value: string): string {
  const plain = ((PLAIN_WORD.test(value) && !value.endsWith(":")) || (PLAIN_WORDS.test(value) && value === value.trim())) &&
    !YAML_WORDS.test(value) && !NUMBERISH.test(value);
  return plain ? value : JSON.stringify(value);
}

/** The owner's note: their own words, so only invisible characters go, and the ends are trimmed. */
export const cleanNote = (text: string) => stripInvisible(text).replace(/^\s+|\s+$/g, "");

export function encodeClip(clip: Clip): string {
  const lines = ["---"];
  const put = (key: string, value: string | undefined) => {
    const clean = value === undefined ? "" : cleanLine(value);
    if (clean) lines.push(`${key}: ${scalar(clean)}`);
  };
  put("id", clip.id);
  put("type", clip.type);
  put("source", clip.source);
  put("url", clip.url);
  put("canonical_url", clip.canonical_url);
  put("post_id", clip.post_id);
  put("author", clip.author);
  put("author_name", clip.author_name);
  put("author_avatar", clip.author_avatar);
  put("title", clip.title);
  put("site_name", clip.site_name);
  put("preview_image", clip.preview_image);
  put("preview_alt", clip.preview_alt);
  if (clip.preview_thumb && /^[0-9a-f]{64}$/.test(clip.preview_thumb)) put("preview_thumb", clip.preview_thumb);
  put("posted_at", clip.posted_at);
  put("saved_at", clip.saved_at);
  put("saved_from", clip.saved_from);
  put("area", clip.area);
  const tags = clip.tags.map(cleanLine).filter(Boolean);
  lines.push(`tags: [${tags.map(quoteIfNeeded).join(", ")}]`);
  if (clip.media.length) {
    lines.push("media:");
    for (const m of clip.media) {
      lines.push(`  - {sha256: ${m.sha256.toLowerCase()}, mime: ${m.mime.replace(/[^A-Za-z0-9.+/-]/g, "")}, bytes: ${Math.max(0, Math.trunc(m.bytes))}}`);
    }
  } else {
    lines.push("media: []");
  }
  put("capture_status", clip.capture_status);
  put("capture_note", clip.capture_note);
  put("extractor", clip.extractor);
  put("fetched_at", clip.fetched_at);
  put("envelope_id", clip.envelope_id);
  if (clip.page_html && /^[0-9a-f]{64}$/.test(clip.page_html)) put("page_html", clip.page_html);
  // Lines the Relay doesn't manage, in their order, with any list items under them.
  let managed = false;
  for (const entry of clip.extra?.entries ?? []) {
    if (entry.key !== null) managed = MANAGED.includes(entry.key);
    if (!managed) lines.push(entry.raw);
  }
  lines.push("---");
  const note = cleanNote(clip.note);
  const text = escapeCaptured(normalizeCaptured(clip.text));
  return `${lines.join("\n")}\n\n${NOTE_HEADING}\n${note ? note + "\n" : ""}\n${TEXT_HEADING}\n${text ? text + "\n" : ""}`;
}

const MEDIA_LINE = /^\s*-\s*\{\s*sha256:\s*"?([0-9a-fA-F]{64})"?\s*,\s*mime:\s*"?([^",}\s]+)"?\s*,\s*bytes:\s*(\d+)\s*\}\s*$/;

/** A card, or null for a file that isn't one (no id, source, saved_at or capture_status). */
export function decodeClip(text: string): Clip | null {
  const { raw, body } = splitDocument(text);
  if (!raw) return null;
  const fields = Fields.parse(raw);
  const id = fields.get("id");
  const source = fields.get("source");
  const saved_at = fields.get("saved_at");
  const capture_status = fields.get("capture_status");
  if (!id || !source || !saved_at || !capture_status) return null;

  const media: ClipMedia[] = [];
  const at = fields.entries.findIndex((e) => e.key === "media");
  if (at >= 0) {
    for (const entry of fields.entries.slice(at + 1)) {
      if (entry.key !== null) break;
      const match = MEDIA_LINE.exec(entry.raw);
      if (match) media.push({ sha256: match[1].toLowerCase(), mime: match[2], bytes: Number(match[3]) });
    }
  }

  const lines = body.split("\n");
  const noteAt = lines.indexOf(NOTE_HEADING);
  const textAt = lines.indexOf(TEXT_HEADING);
  const trim = (part: string[]) => part.join("\n").replace(/^\s+|\s+$/g, "");
  let note: string;
  let captured = "";
  if (textAt >= 0) {
    note = noteAt >= 0 && noteAt < textAt ? trim(lines.slice(noteAt + 1, textAt)) : "";
    captured = unescapeCaptured(trim(lines.slice(textAt + 1)));
  } else {
    // Without the headings, whatever the body holds is kept as the note.
    note = trim(noteAt >= 0 ? lines.slice(noteAt + 1) : lines);
  }

  const clip: Clip = {
    id, type: fields.get("type") ?? "link", source, saved_at, saved_from: fields.get("saved_from") ?? "",
    area: fields.get("area") ?? "", tags: fields.list("tags"), media, capture_status, note, text: captured, extra: fields,
  };
  for (const key of ["url", "canonical_url", "post_id", "author", "author_name", "author_avatar", "title", "site_name", "preview_image",
    "preview_alt", "preview_thumb", "posted_at", "capture_note", "extractor", "fetched_at", "envelope_id", "page_html"] as const) {
    const value = fields.get(key);
    if (value !== undefined) clip[key] = value;
  }
  return clip;
}

export const isClipPath = (path: string) => path.startsWith(`${CLIPS_FOLDER}/`) && /\.md$/i.test(path) && !/\.kanban\.md$/i.test(path);

/** Clips/YYYY/MM/<id>.md, from the card's local date. */
export const clipPath = (id: string, day: string) => `${CLIPS_FOLDER}/${day.slice(0, 4)}/${day.slice(5, 7)}/${id}.md`;
