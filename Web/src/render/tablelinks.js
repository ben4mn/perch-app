// `[[Title|text]]` inside a Markdown table. markdown-it splits a table row into cells at every bare `|`
// before any inline rule runs, so the bar inside the link ended the cell and broke the row. Before the
// blocks are read, a bare `|` inside `[[...]]` on a table's lines is written `\|`, the form GitHub needs.
// markdown-it's cell splitter takes that backslash off again, so each cell holds the link exactly as the
// note wrote it. Only what is drawn changes: the note's text is never touched. Fenced and indented code,
// and inline code, are left exactly as they are.

const RULE = /^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$/;
const QUOTE = /^(?: {0,3}>[ \t]?)*/;
const OPEN_FENCE = /^ {0,3}(`{3,}|~{3,})/;

/** The text after a line's quote marks, and how far it is indented. */
function split(line) {
  const prefix = QUOTE.exec(line)[0];
  const content = line.slice(prefix.length);
  const indent = /^[ \t]*/.exec(content)[0];
  return { prefix, content, indented: indent.includes("\t") || indent.length >= 4, blank: !content.trim() };
}

/** A line's `[[links]]` with each bare `|` written `\|`. Code spans are copied as they are. */
export function escapeLinkBars(line) {
  if (!line.includes("[[") || !line.includes("|")) return line;
  let out = "";
  let i = 0;
  while (i < line.length) {
    const ch = line[i];
    if (ch === "\\") {
      out += line.slice(i, i + 2);
      i += 2;
    } else if (ch === "`") {
      let run = 1;
      while (line[i + run] === "`") run++;
      const ticks = "`".repeat(run);
      let close = line.indexOf(ticks, i + run);
      while (close >= 0 && line[close + run] === "`") close = line.indexOf(ticks, close + run + 1);
      const end = close < 0 ? i + run : close + run;
      out += line.slice(i, end);
      i = end;
    } else if (ch === "[" && line[i + 1] === "[") {
      const close = line.indexOf("]]", i + 2);
      const inner = close < 0 ? "" : line.slice(i + 2, close);
      if (close < 0 || /[\[\]]/.test(inner)) {
        out += ch;
        i++;
      } else {
        out += "[[";
        for (let k = 0; k < inner.length; k++) {
          if (inner[k] === "|" && inner[k - 1] !== "\\") out += "\\";
          out += inner[k];
        }
        out += "]]";
        i = close + 2;
      }
    } else {
      out += ch;
      i++;
    }
  }
  return out;
}

/** The note with every table line's link bars escaped. Returns the same string when nothing changes. */
export function escapeTableLinkBars(src) {
  if (!src.includes("[[") || !src.includes("|")) return src;
  const lines = src.split("\n");
  let fence = null;
  let changed = false;
  for (let i = 0; i < lines.length; i++) {
    const line = split(lines[i]);
    if (fence) {
      const close = new RegExp(`^ {0,3}${fence[0] === "`" ? "`" : "~"}{${fence.length},}\\s*$`);
      if (close.test(line.content)) fence = null;
      continue;
    }
    const opening = OPEN_FENCE.exec(line.content);
    if (opening) {
      fence = opening[1];
      continue;
    }
    // A table: a line with a bar, then a rule row in the same quote, then rows up to a blank line.
    if (line.blank || line.indented || !line.content.includes("|") || i + 1 >= lines.length) continue;
    const rule = split(lines[i + 1]);
    if (rule.prefix.trim() !== line.prefix.trim() || rule.indented || !RULE.test(rule.content)) continue;
    let end = i + 2;
    while (end < lines.length) {
      const row = split(lines[end]);
      if (row.blank || row.indented || row.prefix.trim() !== line.prefix.trim() || OPEN_FENCE.test(row.content)) break;
      end++;
    }
    for (let row = i; row < end; row++) {
      if (row === i + 1) continue;
      const { prefix, content } = split(lines[row]);
      const escaped = escapeLinkBars(content);
      if (escaped !== content) {
        lines[row] = prefix + escaped;
        changed = true;
      }
    }
    i = end - 1;
  }
  return changed ? lines.join("\n") : src;
}

/** The markdown-it plugin: runs on the note's text after line endings are normalized, before blocks are read. */
export function tableLinksPlugin(md) {
  md.core.ruler.after("normalize", "wiki_table_bars", (state) => {
    state.src = escapeTableLinkBars(state.src);
  });
}
