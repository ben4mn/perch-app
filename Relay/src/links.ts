import path from "node:path";
import { Fields, splitDocument } from "./format.js";
import { isHidden } from "./hidden.js";

/**
 * The link rules, the Relay's twin of WikiLinks, LinkIndex and LinkRewrite in Sources/PerchKit/Links.
 * See docs/roadmap-0.3.0.md, sections 5 and 6. Both sides run every case in test/fixtures/link-rules.json.
 */

export type FileKind = "hidden" | "attachment" | "board" | "whiteboard" | "notebook" | "task" | "note" | "other";

/** Must match `VaultFile.classify` in Sources/PerchKit/Vault/VaultFile.swift. */
export function kindOf(file: string): FileKind {
  const lower = file.toLowerCase();
  const parts = file.split("/");
  if (isHidden(file)) return "hidden";
  if (parts.includes(".attachments")) return "attachment";
  if (lower.endsWith(".kanban.md")) return "board";
  if (lower.endsWith(".excalidraw.svg") || lower.endsWith(".excalidraw")) return "whiteboard";
  if (lower.endsWith(".ipynb")) return "notebook";
  if (lower.endsWith(".md")) return parts.length >= 2 && parts[parts.length - 2] === "Tasks" ? "task" : "note";
  return "other";
}

const SUFFIXES = [".kanban.md", ".excalidraw.svg", ".excalidraw", ".md"];

/** A path without its format suffix: Projects/Alpha.md is Projects/Alpha. */
export function stem(file: string): string {
  const lower = file.toLowerCase();
  for (const suffix of SUFFIXES) if (lower.endsWith(suffix)) return file.slice(0, file.length - suffix.length);
  return file;
}

/** The title NotesHub shows: the file name without its format suffix. */
export function titleOf(file: string): string {
  return stem(file.split("/").pop()!);
}

const folderOf = (file: string) => (file.includes("/") ? file.slice(0, file.lastIndexOf("/")) : "");

// ---- Parse -------------------------------------------------------------------------------------------

export interface WikiLink {
  /** Trimmed, with any #heading part. */
  target: string;
  /** Trimmed, or null when there is none. */
  label: string | null;
  /** Where the whole [[...]] starts and ends in the text. */
  start: number;
  end: number;
  /** The target as written, spaces and all. */
  rawTarget: string;
  /** "|", "\\|" (inside a Markdown table), or "" with no label. */
  separator: string;
  rawLabel: string;
}

// A target is anything but brackets, a newline or a bar; a backslash is part of it unless it starts "\|".
const WIKI = /\[\[((?:[^\[\]\n|\\]|\\(?!\|))+)(?:(\\?\|)([^\[\]\n]+))?\]\]/g;

/**
 * Stretches of code, where links don't count: fenced blocks (``` or ~~~, closed by a line of the same
 * character at least as long, or the end of the text) and inline spans (a run of backticks closed by a
 * run of the same length on the same line).
 */
export function codeRanges(text: string): [number, number][] {
  const ranges: [number, number][] = [];
  let fence: { char: string; length: number; start: number } | undefined;
  let offset = 0;
  for (const line of text.split("\n")) {
    const lineEnd = offset + line.length;
    const marker = line.match(/^ {0,3}(`{3,}|~{3,})/)?.[1];
    if (fence) {
      if (marker && marker[0] === fence.char && marker.length >= fence.length && /^ {0,3}[`~]+\s*$/.test(line)) {
        ranges.push([fence.start, lineEnd]);
        fence = undefined;
      }
    } else if (marker) {
      fence = { char: marker[0], length: marker.length, start: offset };
    } else {
      const runs = [...line.matchAll(/`+/g)];
      for (let i = 0; i < runs.length; i++) {
        const close = runs.findIndex((r, j) => j > i && r[0].length === runs[i][0].length);
        if (close < 0) continue;
        ranges.push([offset + runs[i].index!, offset + runs[close].index! + runs[close][0].length]);
        i = close;
      }
    }
    offset = lineEnd + 1;
  }
  if (fence) ranges.push([fence.start, text.length]);
  return ranges;
}

const inside = (ranges: [number, number][], start: number, end: number) => ranges.some(([a, b]) => start < b && end > a);

const DELIMITER_ROW = /^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$/;

/**
 * Whether the line holding `at` is a row of a Markdown table: a run of lines with a `|` in each, with a rule
 * row (`|---|---|`) as its second line or later; the table starts just above the rule. The twin of
 * `TableLinks.isTableRow` in Sources/PerchKit/Links/NoteNaming.swift.
 */
export function isTableRow(text: string, at: number): boolean {
  const lines = text.split("\n");
  let here = 0;
  for (let offset = 0; here < lines.length - 1 && at > offset + lines[here].length; here++) offset += lines[here].length + 1;
  const isPart = (line: string) => line.includes("|") && line.trim().length > 0;
  if (!isPart(lines[here])) return false;
  let top = here;
  while (top > 0 && isPart(lines[top - 1])) top--;
  let bottom = here;
  while (bottom < lines.length - 1 && isPart(lines[bottom + 1])) bottom++;
  for (let rule = top + 1; rule <= bottom; rule++) if (DELIMITER_ROW.test(lines[rule])) return here >= rule - 1;
  return false;
}

/** Finds [[links]]: [[target]], [[target|label]] and [[target\|label]], skipping code. */
export function parseLinks(text: string, code = codeRanges(text)): WikiLink[] {
  const links: WikiLink[] = [];
  for (const match of text.matchAll(WIKI)) {
    const start = match.index!;
    const end = start + match[0].length;
    if (inside(code, start, end)) continue;
    const target = match[1].trim();
    if (!target) continue;
    links.push({
      target, label: match[3] === undefined ? null : match[3].trim(), start, end,
      rawTarget: match[1], separator: match[2] ?? "", rawLabel: match[3] ?? "",
    });
  }
  return links;
}

/** A name to look up: trimmed, case ignored, without a final .md. */
function keyOf(name: string): string {
  let key = name.trim().toLowerCase();
  if (key.endsWith(".md")) key = key.slice(0, -3);
  return key;
}

// ---- Index -------------------------------------------------------------------------------------------

/** A file in the notebook, with its text when it is a Markdown file the index reads. */
export interface LinkEntry {
  path: string;
  text?: string | null;
}

export type Resolution =
  /**
   * `via` says which name matched: the title, the path from the root, or a frontmatter alias. `heading` is
   * true when the match needed the #heading part dropped.
   */
  | { kind: "note"; path: string; via: "title" | "path" | "alias"; heading: boolean }
  /** `target` as the link wrote it; `path` the folder as the notebook spells it. */
  | { kind: "folder"; target: string; path: string; heading: boolean }
  | { kind: "ambiguous"; candidates: string[] }
  | { kind: "missing" };

export interface OutgoingLink {
  target: string;
  label: string | null;
  resolution: Resolution;
}

/** Notes, tasks, boards, whiteboards and Jupyter notebooks can be linked to. Hidden files and attachments never. */
const LINKABLE = new Set<FileKind>(["note", "task", "board", "whiteboard", "notebook"]);
/** Files whose links count. */
const SOURCES = new Set<FileKind>(["note", "task", "board"]);

/** Every title, path, alias and folder in a notebook, and the links between its files. */
export class LinkIndex {
  private byKey = new Map<string, Set<string>>();
  /** Lowercased folder path to the folder as the notebook spells it. */
  private folders = new Map<string, string>();
  private texts = new Map<string, string>();
  private aliases = new Map<string, Set<string>>();
  private incoming = new Map<string, Set<string>>();
  private folderIncoming = new Map<string, Set<string>>();
  /** Every path the index was given, hidden ones included. */
  readonly paths: string[];

  constructor(entries: LinkEntry[]) {
    this.paths = entries.map((e) => e.path);
    for (const entry of entries) {
      if (!LINKABLE.has(kindOf(entry.path))) continue;
      this.add(titleOf(entry.path), entry.path);
      this.add(stem(entry.path), entry.path);
      let folder = folderOf(entry.path);
      while (folder) {
        if (!this.folders.has(folder.toLowerCase())) this.folders.set(folder.toLowerCase(), folder);
        folder = folderOf(folder);
      }
      if (typeof entry.text === "string") {
        this.texts.set(entry.path, entry.text);
        const names = new Set<string>();
        for (const alias of Fields.parse(splitDocument(entry.text).raw).list("aliases")) {
          if (!alias.trim()) continue;
          this.add(alias.trim(), entry.path);
          names.add(alias.trim().toLowerCase());
        }
        this.aliases.set(entry.path, names);
      }
    }
    for (const [source, text] of this.texts) {
      if (!SOURCES.has(kindOf(source))) continue;
      for (const link of parseLinks(text)) {
        const resolution = this.resolve(link.target, source);
        if (resolution.kind === "note" && resolution.path !== source) this.link(this.incoming, resolution.path, source);
        if (resolution.kind === "folder") this.link(this.folderIncoming, resolution.path.toLowerCase(), source);
      }
    }
  }

  private add(key: string, file: string) {
    const lower = key.toLowerCase();
    if (!this.byKey.has(lower)) this.byKey.set(lower, new Set());
    this.byKey.get(lower)!.add(file);
  }

  private link(map: Map<string, Set<string>>, key: string, source: string) {
    if (!map.has(key)) map.set(key, new Set());
    map.get(key)!.add(source);
  }

  /** The text of a file the index read. */
  text(file: string): string | undefined {
    return this.texts.get(file);
  }

  /**
   * What a link's target names, seen from the file that holds it. The whole target is tried first, then
   * the part before a #heading, so a note titled "C# notes" still resolves. With several matches, the one
   * in the source's own folder wins when it is the only one there. A link to a heading of its own note
   * ([[#Top]]) is the source itself.
   */
  resolve(target: string, from?: string): Resolution {
    const hash = target.indexOf("#");
    const attempts: [string, boolean][] = [[keyOf(target), false]];
    if (hash >= 0) attempts.push([keyOf(target.slice(0, hash)), true]);
    for (const [key, heading] of attempts) {
      if (!key) continue;
      const matches = this.byKey.get(key);
      if (matches?.size) {
        let chosen: string | undefined;
        if (matches.size === 1) chosen = [...matches][0];
        else if (from !== undefined) {
          const nearby = [...matches].filter((m) => folderOf(m) === folderOf(from));
          if (nearby.length === 1) chosen = nearby[0];
        }
        if (!chosen) return { kind: "ambiguous", candidates: [...matches].sort() };
        const via = key.includes("/") && key === stem(chosen).toLowerCase() ? "path"
          : key === titleOf(chosen).toLowerCase() || key === stem(chosen).toLowerCase() ? "title" : "alias";
        return { kind: "note", path: chosen, via, heading };
      }
      const folder = this.folders.get(key);
      if (folder !== undefined) return { kind: "folder", target: target.trim(), path: folder, heading };
    }
    if (hash >= 0 && !keyOf(target.slice(0, hash)) && from && !isHidden(from)) return { kind: "note", path: from, via: "title", heading: true };
    return { kind: "missing" };
  }

  /** The files whose links resolve to this one, sorted. Hidden files are never sources. */
  backlinks(file: string): string[] {
    return [...(this.incoming.get(file) ?? [])].sort();
  }

  /** The files whose links resolve to this folder, sorted. Case is ignored. */
  folderBacklinks(folder: string): string[] {
    return [...(this.folderIncoming.get(folder.replace(/\/+$/, "").toLowerCase()) ?? [])].sort();
  }

  /** Whether the index knows a folder with this path, ignoring case. */
  hasFolder(folder: string): boolean {
    return this.folders.has(folder.replace(/\/+$/, "").toLowerCase());
  }

  /** A file's [[links]] in order, with what each resolves to. */
  outgoing(file: string): OutgoingLink[] {
    const text = this.texts.get(file);
    if (text === undefined || isHidden(file)) return [];
    return parseLinks(text).map((l) => ({ target: l.target, label: l.label, resolution: this.resolve(l.target, file) }));
  }
}

// ---- Move ---------------------------------------------------------------------------------------------

/**
 * Folders that moved as a whole: every file under the folder moved under one new folder, with the same
 * paths inside it, and that new folder held nothing that stays. Keyed by the old folder, lowercased.
 */
function wholeFolderMoves(paths: string[], moves: Record<string, string>): Map<string, string> {
  const result = new Map<string, string>();
  const staying = paths.filter((p) => moves[p] === undefined).map((p) => p.toLowerCase());
  const candidates = new Set<string>();
  for (const from of Object.keys(moves)) for (let f = folderOf(from); f; f = folderOf(f)) candidates.add(f);
  for (const folder of candidates) {
    const under = paths.filter((p) => p.startsWith(folder + "/"));
    let destination: string | undefined;
    let whole = under.length > 0;
    for (const file of under) {
      const to = moves[file];
      const rest = file.slice(folder.length);
      if (to === undefined || !to.endsWith(rest) || to.length === rest.length) {
        whole = false;
        break;
      }
      const here = to.slice(0, to.length - rest.length);
      if (destination !== undefined && destination !== here) {
        whole = false;
        break;
      }
      destination = here;
    }
    if (!whole || destination === undefined || destination === folder) continue;
    // The new folder must be new: nothing that stays is in it, and nothing from elsewhere moves into it.
    const prefix = destination.toLowerCase() + "/";
    if (staying.some((p) => p.startsWith(prefix))) continue;
    const others = Object.entries(moves).filter(([from]) => !from.startsWith(folder + "/"));
    if (others.some(([, to]) => to.toLowerCase().startsWith(prefix))) continue;
    result.set(folder.toLowerCase(), destination);
  }
  return result;
}

/** A target's base (what names the file) and the rest (a #heading, when the match dropped one), with the spaces around the base. */
function splitTarget(raw: string, dropsHeading: boolean) {
  const hash = dropsHeading ? raw.indexOf("#") : -1;
  const base = hash >= 0 ? raw.slice(0, hash) : raw;
  const heading = hash >= 0 ? raw.slice(hash) : "";
  const lead = base.match(/^\s*/)![0];
  const trail = base.slice(lead.length).match(/\s*$/)![0];
  const name = base.slice(lead.length, base.length - trail.length);
  const md = name.match(/\.md$/i)?.[0] ?? "";
  return { lead, trail, name, md, heading };
}

interface Replacement {
  start: number;
  end: number;
  text: string;
}

/** The new [[...]] for a wiki link, or undefined when it stays as it is. */
function rewriteWiki(link: WikiLink, resolution: Resolution, moves: Record<string, string>, folders: Map<string, string>): string | undefined {
  if (resolution.kind !== "note" && resolution.kind !== "folder") return undefined;
  const parts = splitTarget(link.rawTarget, resolution.heading);
  let name: string | undefined;
  if (resolution.kind === "note") {
    const to = moves[resolution.path];
    if (to === undefined || resolution.via === "alias") return undefined;
    if (resolution.via === "path") name = stem(to) + parts.md;
    else if (titleOf(to) !== titleOf(resolution.path)) name = titleOf(to) + parts.md;
  } else if (resolution.kind === "folder") {
    name = folders.get(resolution.path.toLowerCase());
  }
  if (name === undefined || name === parts.name) return undefined;
  return `[[${parts.lead}${name}${parts.trail}${parts.heading}${link.separator}${link.rawLabel}]]`;
}

/**
 * A link to a file that stays put, written by that file's path when the move would make it mean another
 * file, or several: `[[Alpha#Goals]]` becomes `[[Projects/Alpha#Goals|Alpha#Goals]]`. The reader sees the
 * same words: a label stays as written, and without one the target as written becomes the label, after `\|`
 * in a table row. Undefined when the link still means its file after the move, or when no path reaches it.
 */
function pinWiki(link: WikiLink, meant: string, heading: boolean, text: string, newSource: string, after: LinkIndex): string | undefined {
  const now = after.resolve(link.target, newSource);
  if (now.kind === "note" && now.path === meant) return undefined;
  const target = stem(meant) + (heading ? link.target.slice(link.target.indexOf("#")) : "");
  const pinned = after.resolve(target, newSource);
  if (pinned.kind !== "note" || pinned.path !== meant) return undefined;
  if (link.separator) return `[[${target}${link.separator}${link.rawLabel}]]`;
  return `[[${target}${isTableRow(text, link.start) ? "\\|" : "|"}${link.target}]]`;
}

// [text](destination "title") and ![alt](destination). The destination is <...> or has no spaces.
const MARKDOWN = /!?\[(?:[^\[\]\n]|\[[^\[\]\n]*\])*\]\(\s*(<[^<>\n]*>|[^\s()<>]+)((?:\s+(?:"[^"\n]*"|'[^'\n]*'))?\s*)\)/g;

/** The new destination for a Markdown link, or undefined when it stays as it is. */
function rewriteMarkdown(raw: string, source: string, newSource: string, files: Set<string>, moves: Record<string, string>): string | undefined {
  const angled = raw.startsWith("<") && raw.endsWith(">");
  const destination = angled ? raw.slice(1, -1) : raw;
  // http, https, mailto and every other scheme are never touched.
  if (/^[A-Za-z][A-Za-z0-9+.-]*:/.test(destination)) return undefined;
  const cut = destination.search(/[?#]/);
  const pathPart = cut >= 0 ? destination.slice(0, cut) : destination;
  const after = cut >= 0 ? destination.slice(cut) : "";
  if (!pathPart) return undefined;
  let decoded = pathPart;
  const encoded = /%[0-9A-Fa-f]{2}/.test(pathPart);
  if (encoded) {
    try {
      decoded = decodeURIComponent(pathPart);
    } catch {
      return undefined;
    }
  }
  const fromRoot = decoded.startsWith("/");
  const joined = path.posix.normalize(fromRoot ? decoded.replace(/^\/+/, "") : path.posix.join(folderOf(source) || ".", decoded));
  if (joined === ".." || joined.startsWith("../") || !files.has(joined)) return undefined;
  const target = moves[joined] ?? joined;
  if (moves[joined] === undefined && moves[source] === undefined) return undefined;
  // A link that still reaches the same file from the file's new folder stays as written.
  const still = fromRoot ? joined : path.posix.normalize(path.posix.join(folderOf(newSource) || ".", decoded));
  if (still === target) return undefined;
  let written = fromRoot ? "/" + target : path.posix.relative("/" + folderOf(newSource), "/" + target);
  if (!fromRoot && decoded.startsWith("./") && !written.startsWith("../")) written = "./" + written;
  if (encoded) written = written.split("/").map((s) => (s === "." || s === ".." ? s : encodeURIComponent(s))).join("/");
  let result = written + after;
  if (angled) result = `<${result}>`;
  else if (/[\s<>]/.test(result)) result = `<${result}>`;
  return result === raw ? undefined : result;
}

/**
 * How the notebook's text changes when files move: `moves` maps each old path to its new one. Returns the
 * new text of every file that changes, keyed by its path after the move. A file that doesn't change is left
 * out, and the moves themselves are not part of the result. See docs/roadmap-0.3.0.md, section 5.
 *
 * - A wiki link to a moved file changes only if it resolved to that file before the move, from its own file.
 * - Path form ([[Folder/Note]]) gets the new path; title form gets the new title, only when the title
 *   changed; an alias link is left alone. A link to a folder that moved as a whole gets its new path.
 * - A wiki link to a file that stays, which the move would make mean another file or several (a title
 *   taken, or the same-folder preference), is pinned to its file by path, keeping what the reader sees:
 *   [[Alpha]] becomes [[Projects/Alpha|Alpha]]. This holds in moved files too.
 * - The label, a #heading and the separator (| or \|) stay as written; so does a final .md.
 * - A Markdown link to a file gets the new path, relative to its file as before. One in a moved file to a
 *   file that stays is rewritten too, so it still points at that file. Links with a scheme are never touched.
 * - Hidden files are never changed.
 */
export function rewriteForMoves(entries: LinkEntry[], moves: Record<string, string>, index = new LinkIndex(entries)): Record<string, string> {
  const folders = wholeFolderMoves(index.paths.filter((p) => !isHidden(p)), moves);
  const files = new Set(index.paths);
  // The notebook as it will be, to see what each link means after the move.
  const after = new LinkIndex(index.paths.map((p) => ({ path: moves[p] ?? p, text: index.text(p) })));
  const result: Record<string, string> = {};
  for (const source of index.paths) {
    const text = index.text(source);
    if (text === undefined || !SOURCES.has(kindOf(source))) continue;
    const newSource = moves[source] ?? source;
    const code = codeRanges(text);
    const replacements: Replacement[] = [];
    for (const link of parseLinks(text, code)) {
      const resolution = index.resolve(link.target, source);
      const replaced = resolution.kind === "note" && moves[resolution.path] === undefined
        ? pinWiki(link, resolution.path, resolution.heading, text, newSource, after)
        : rewriteWiki(link, resolution, moves, folders);
      if (replaced !== undefined) replacements.push({ start: link.start, end: link.end, text: replaced });
    }
    for (const match of text.matchAll(MARKDOWN)) {
      const start = match.index!;
      if (inside(code, start, start + match[0].length)) continue;
      const replaced = rewriteMarkdown(match[1], source, newSource, files, moves);
      if (replaced === undefined) continue;
      // The destination sits just before the title (if any) and the closing parenthesis.
      const at = start + match[0].length - 1 - match[2].length - match[1].length;
      replacements.push({ start: at, end: at + match[1].length, text: replaced });
    }
    if (!replacements.length) continue;
    let updated = text;
    for (const r of replacements.sort((a, b) => b.start - a.start)) updated = updated.slice(0, r.start) + r.text + updated.slice(r.end);
    if (updated !== text) result[newSource] = updated;
  }
  return result;
}
