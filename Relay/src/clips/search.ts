/**
 * The clip index: SQLite FTS5 through node:sqlite, in <data>/index.sqlite beside the Relay's config, never
 * in the notebook. It is derived from the cards in Clips/ and can be deleted at any time: it rebuilds from
 * Git. After each commit or pull it reindexes only the paths `git diff --name-status` shows since the
 * commit it last indexed (`indexed_head`), and rebuilds in full when that commit is not an ancestor of
 * HEAD or the schema or time zone changed.
 */
import type { DatabaseSync, SQLInputValue } from "node:sqlite";
import { blobID } from "../format.js";
import type { Vault } from "../vault.js";
import { CLIPS_FOLDER, decodeClip, isClipPath } from "./card.js";
import { localDay } from "./dates.js";
import { postKey } from "./url.js";

const SCHEMA = "1";
/** BM25 weights, highest first: title, note, author, tags, captured text. */
const WEIGHTS = "10.0, 6.0, 4.0, 3.0, 1.0";

export interface ClipRow {
  rid: number;
  path: string;
  id: string;
  version: string;
  envelope_id: string | null;
  source: string;
  type: string;
  area: string;
  post_key: string | null;
  canonical_url: string | null;
  url: string | null;
  title: string | null;
  author: string | null;
  author_name: string | null;
  /** JSON list. */
  tags: string;
  saved_at: string;
  saved_ms: number;
  saved_day: string;
  capture_status: string;
  preview: string | null;
  weight?: number;
  snippet?: string;
}

export interface ClipFilters {
  source?: string[];
  type?: string[];
  area?: string;
  tags?: string[];
  author?: string;
  /** On or after this local date. */
  after?: string;
  /** On or before this local date. */
  before?: string;
}

/** The words of a query as FTS5 terms, so no operator or column name in it is ever read as syntax. */
export function queryTerms(query: string | undefined): string[] {
  const words = (query ?? "").toLowerCase().match(/[\p{L}\p{N}\p{M}]+/gu) ?? [];
  return [...new Set(words)].slice(0, 32);
}

const matchExpression = (terms: string[], match: "all" | "any") =>
  terms.map((t) => `"${t.replace(/"/g, '""')}"`).join(match === "all" ? " AND " : " OR ");

let sqlite: typeof import("node:sqlite") | undefined;

/** node:sqlite without the "experimental" warning it prints on load in Node 22 and 24. */
async function loadSqlite(): Promise<typeof import("node:sqlite")> {
  if (sqlite) return sqlite;
  const original = process.emitWarning;
  process.emitWarning = function (this: unknown, warning: string | Error, ...rest: any[]) {
    if (String((warning as Error)?.message ?? warning).includes("SQLite")) return;
    return (original as any).call(process, warning, ...rest);
  } as typeof process.emitWarning;
  try {
    sqlite = await import("node:sqlite");
    return sqlite;
  } finally {
    process.emitWarning = original;
  }
}

export class ClipIndex {
  private constructor(private db: DatabaseSync, private vault: Vault, public timeZone: string, public file: string, public sqliteVersion: string) {}

  /** Opens (or makes) the index. Throws with the reason when this Node's SQLite has no FTS5. */
  static async open(file: string, vault: Vault, timeZone: string): Promise<ClipIndex> {
    const { DatabaseSync } = await loadSqlite();
    const db = new DatabaseSync(file);
    try {
      const version = String((db.prepare("SELECT sqlite_version() AS v").get() as { v: string }).v);
      db.exec("CREATE VIRTUAL TABLE IF NOT EXISTS temp.fts5_check USING fts5(a); DROP TABLE temp.fts5_check;");
      const index = new ClipIndex(db, vault, timeZone, file, version);
      index.prepare();
      return index;
    } catch (error) {
      db.close();
      throw error;
    }
  }

  close() {
    this.db.close();
  }

  private prepare() {
    this.db.exec("PRAGMA journal_mode = WAL; CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);");
    const schema = `${SCHEMA}:${this.timeZone}`;
    if (this.meta("schema") === schema) return;
    this.db.exec(`
      DROP TABLE IF EXISTS clips; DROP TABLE IF EXISTS clips_fts;
      CREATE TABLE clips (
        rid INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE, id TEXT NOT NULL, version TEXT NOT NULL, envelope_id TEXT,
        source TEXT NOT NULL, type TEXT NOT NULL, area TEXT NOT NULL, post_key TEXT, canonical_url TEXT, url TEXT,
        title TEXT, author TEXT, author_name TEXT, tags TEXT NOT NULL, saved_at TEXT NOT NULL, saved_ms INTEGER NOT NULL,
        saved_day TEXT NOT NULL, capture_status TEXT NOT NULL, preview TEXT
      );
      CREATE INDEX clips_id ON clips(id);
      CREATE INDEX clips_envelope ON clips(envelope_id);
      CREATE INDEX clips_post ON clips(post_key);
      CREATE INDEX clips_canonical ON clips(canonical_url);
      CREATE INDEX clips_saved ON clips(saved_ms);
      CREATE INDEX clips_status ON clips(capture_status);
      CREATE VIRTUAL TABLE clips_fts USING fts5(title, note, author, tags, text, tokenize = 'porter unicode61 remove_diacritics 2');
    `);
    this.setMeta("schema", schema);
    this.setMeta("indexed_head", "");
  }

  private meta(key: string): string | undefined {
    return (this.db.prepare("SELECT value FROM meta WHERE key = ?").get(key) as { value: string } | undefined)?.value;
  }

  private setMeta(key: string, value: string) {
    this.db.prepare("INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value").run(key, value);
  }

  get indexedHead(): string {
    return this.meta("indexed_head") ?? "";
  }

  count(): number {
    return Number((this.db.prepare("SELECT count(*) AS n FROM clips").get() as { n: number }).n);
  }

  /** Brings the index up to the clone's HEAD. Run it outside vault.exclusive; inside, use syncLocked. */
  sync(): Promise<void> {
    return this.vault.exclusive(() => this.syncLocked());
  }

  async syncLocked(): Promise<void> {
    const head = (await this.vault.git("rev-parse", "HEAD").catch(() => "")).trim();
    const indexed = this.indexedHead;
    if (head === indexed) return;
    let full = !indexed || !head;
    if (!full) {
      full = await this.vault.git("merge-base", "--is-ancestor", indexed, head).then(() => false, () => true);
    }
    const changes: { path: string; text: string | null }[] = [];
    if (full) {
      const listed = head ? await this.vault.git("-c", "core.quotepath=off", "ls-files", "-z", "--", `${CLIPS_FOLDER}/`) : "";
      for (const path of listed.split("\0").filter(isClipPath)) changes.push({ path, text: (await this.vault.read(path))?.text ?? null });
    } else {
      const out = await this.vault.git("-c", "core.quotepath=off", "diff", "--name-status", "--no-renames", "-z", indexed, head, "--", `${CLIPS_FOLDER}/`);
      const parts = out.split("\0").filter(Boolean);
      for (let i = 0; i + 1 < parts.length; i += 2) {
        const [status, path] = [parts[i], parts[i + 1]];
        if (status.startsWith("D") || !isClipPath(path)) changes.push({ path, text: null });
        else changes.push({ path, text: (await this.vault.read(path))?.text ?? null });
      }
    }
    this.db.exec("BEGIN");
    try {
      if (full) this.db.exec("DELETE FROM clips; DELETE FROM clips_fts;");
      for (const change of changes) {
        if (change.text === null) this.remove(change.path);
        else this.upsert(change.path, change.text);
      }
      this.setMeta("indexed_head", head);
      this.db.exec("COMMIT");
    } catch (error) {
      this.db.exec("ROLLBACK");
      throw error;
    }
  }

  remove(path: string) {
    const row = this.db.prepare("SELECT rid FROM clips WHERE path = ?").get(path) as { rid: number } | undefined;
    if (!row) return;
    this.db.prepare("DELETE FROM clips_fts WHERE rowid = ?").run(row.rid);
    this.db.prepare("DELETE FROM clips WHERE rid = ?").run(row.rid);
  }

  /** Indexes one card's text. A file that isn't a card is taken out of the index. */
  upsert(path: string, text: string) {
    const clip = decodeClip(text);
    this.remove(path);
    if (!clip || !isClipPath(path)) return;
    const savedMs = Date.parse(clip.saved_at);
    let savedDay = "";
    try {
      savedDay = localDay(clip.saved_at, this.timeZone);
    } catch {
      // A hand-edited saved_at that isn't a date: the clip is still found by words.
    }
    const body = clip.text;
    const preview = (clip.note || body).replace(/\s+/g, " ").trim().slice(0, 240) || null;
    const values: SQLInputValue[] = [
      path, clip.id, blobID(text), clip.envelope_id ?? null, clip.source, clip.type, clip.area, postKey(clip) ?? null,
      clip.canonical_url ?? null, clip.url ?? null, clip.title ?? null, clip.author ?? null, clip.author_name ?? null,
      JSON.stringify(clip.tags), clip.saved_at, Number.isNaN(savedMs) ? 0 : savedMs, savedDay, clip.capture_status, preview,
    ];
    const result = this.db.prepare(`INSERT INTO clips (path, id, version, envelope_id, source, type, area, post_key, canonical_url, url,
      title, author, author_name, tags, saved_at, saved_ms, saved_day, capture_status, preview)
      VALUES (${values.map(() => "?").join(", ")})`).run(...values);
    this.db.prepare("INSERT INTO clips_fts (rowid, title, note, author, tags, text) VALUES (?, ?, ?, ?, ?, ?)").run(
      Number(result.lastInsertRowid), clip.title ?? "", clip.note, [clip.author, clip.author_name].filter(Boolean).join(" "),
      clip.tags.join(" "), body,
    );
  }

  private one(where: string, value: string): ClipRow | undefined {
    return this.db.prepare(`SELECT * FROM clips WHERE ${where} = ? ORDER BY saved_ms LIMIT 1`).get(value) as ClipRow | undefined;
  }

  byId = (id: string) => this.one("id", id);
  byPath = (path: string) => this.one("path", path);
  byEnvelope = (envelope: string) => this.one("envelope_id", envelope);
  byPost = (key: string) => this.one("post_key", key);
  byCanonical = (url: string) => this.one("canonical_url", url);

  pendingPaths(): string[] {
    return (this.db.prepare("SELECT path FROM clips WHERE capture_status = 'pending' ORDER BY saved_ms").all() as { path: string }[]).map((r) => r.path);
  }

  private where(filters: ClipFilters): { sql: string; values: SQLInputValue[] } {
    const parts: string[] = [];
    const values: SQLInputValue[] = [];
    const list = (column: string, items?: string[]) => {
      if (!items?.length) return;
      parts.push(`c.${column} IN (${items.map(() => "?").join(", ")})`);
      values.push(...items);
    };
    list("source", filters.source);
    list("type", filters.type);
    if (filters.area) {
      parts.push("c.area = ?");
      values.push(filters.area);
    }
    for (const tag of filters.tags ?? []) {
      parts.push("EXISTS (SELECT 1 FROM json_each(c.tags) WHERE lower(json_each.value) = lower(?))");
      values.push(tag);
    }
    if (filters.author?.trim()) {
      const name = filters.author.trim().replace(/^@/, "").toLowerCase();
      parts.push("(lower(coalesce(c.author, '')) = ? OR instr(lower(coalesce(c.author_name, '')), ?) > 0)");
      values.push("@" + name, name);
    }
    if (filters.after) {
      parts.push("c.saved_day >= ?");
      values.push(filters.after);
    }
    if (filters.before) {
      parts.push("c.saved_day <= ?");
      values.push(filters.before);
    }
    return { sql: parts.length ? parts.join(" AND ") : "1", values };
  }

  /** How many clips match the words (all or any of them) and the filters. */
  matching(terms: string[], match: "all" | "any", filters: ClipFilters): number {
    const where = this.where(filters);
    return Number((this.db.prepare(`SELECT count(*) AS n FROM clips_fts JOIN clips c ON c.rid = clips_fts.rowid
      WHERE clips_fts MATCH ? AND ${where.sql}`).get(matchExpression(terms, match), ...where.values) as { n: number }).n);
  }

  /** Clips matching the words, best first. */
  search(terms: string[], match: "all" | "any", filters: ClipFilters, limit: number, offset: number): { rows: ClipRow[]; total: number } {
    const where = this.where(filters);
    const expression = matchExpression(terms, match);
    const rows = this.db.prepare(`SELECT c.*, bm25(clips_fts, ${WEIGHTS}) AS weight,
        snippet(clips_fts, -1, '**', '**', '...', 24) AS snippet
      FROM clips_fts JOIN clips c ON c.rid = clips_fts.rowid
      WHERE clips_fts MATCH ? AND ${where.sql}
      ORDER BY weight, c.saved_ms DESC LIMIT ? OFFSET ?`).all(expression, ...where.values, limit, offset) as unknown as ClipRow[];
    return { rows, total: this.matching(terms, match, filters) };
  }

  /** Clips matching the filters, newest first. */
  list(filters: ClipFilters, limit: number, offset: number): { rows: ClipRow[]; total: number } {
    const where = this.where(filters);
    const rows = this.db.prepare(`SELECT c.* FROM clips c WHERE ${where.sql} ORDER BY c.saved_ms DESC, c.rid DESC LIMIT ? OFFSET ?`)
      .all(...where.values, limit, offset) as unknown as ClipRow[];
    const total = Number((this.db.prepare(`SELECT count(*) AS n FROM clips c WHERE ${where.sql}`).get(...where.values) as { n: number }).n);
    return { rows, total };
  }
}
