import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import path from "node:path";
import { test } from "node:test";
import { LinkIndex, parseLinks, rewriteForMoves, type LinkEntry, type Resolution } from "../src/links.js";

const fixtures = path.resolve(import.meta.dirname, "../../test/fixtures");
const rules = JSON.parse(readFileSync(path.join(fixtures, "link-rules.json"), "utf8"));
const notebook: Record<string, string> = rules.notebook;
const entries: LinkEntry[] = Object.entries(notebook).map(([p, text]) => ({ path: p, text }));

/** A resolution in the fixture's shape. */
function shape(resolution: Resolution): unknown {
  switch (resolution.kind) {
    case "note": return { note: resolution.path };
    case "folder": return { folder: resolution.target };
    case "ambiguous": return { ambiguous: resolution.candidates };
    case "missing": return "missing";
  }
}

test("link rules fixture: every parse case", () => {
  for (const c of rules.parse) {
    const links = parseLinks(c.text).map((l) => ({ target: l.target, label: l.label }));
    assert.deepEqual(links, c.links, JSON.stringify(c.text));
  }
});

test("link rules fixture: every resolve case", () => {
  const index = new LinkIndex(entries);
  for (const c of rules.resolve) {
    assert.deepEqual(shape(index.resolve(c.target, c.from)), c.expect, `${c.target} from ${c.from}`);
  }
});

test("link rules fixture: every backlinks case", () => {
  const index = new LinkIndex(entries);
  for (const c of rules.backlinks) assert.deepEqual(index.backlinks(c.path), c.expect, c.path);
});

test("link rules fixture: every move case", () => {
  for (const c of rules.move) assert.deepEqual(rewriteForMoves(entries, c.moves), c.expect, c.name);
});

test("parse keeps where each link is, its separator and its label as written", () => {
  const text = "x [[ Alpha#Goals \\| the goals ]] y";
  const [link] = parseLinks(text);
  assert.equal(text.slice(link.start, link.end), "[[ Alpha#Goals \\| the goals ]]");
  assert.equal(link.target, "Alpha#Goals");
  assert.equal(link.label, "the goals");
  assert.equal(link.separator, "\\|");
  assert.equal(link.rawLabel, " the goals ");
  // A fence of tildes, a longer backtick run, and a fence never closed all hide links.
  assert.deepEqual(parseLinks("~~~\n[[A]]\n~~~\n``a `[[B]]` b`` [[C]]\n```\n[[D]]").map((l) => l.target), ["C"]);
});

test("aliases come from the frontmatter in each YAML form, and hidden files and attachments never match", () => {
  const index = new LinkIndex([
    { path: "A.md", text: "---\naliases: [First, \"Second one\"]\n---\n" },
    { path: "B.md", text: "---\naliases: Third\n---\n" },
    { path: "Notes/.attachments/Pic.md", text: "" },
    { path: "Notes/.attachments/photo.png" },
    { path: ".perch/Settings.md", text: "" },
    { path: "Board.kanban.md", text: "" },
    { path: "Sketch.excalidraw.svg" },
  ]);
  assert.deepEqual(shape(index.resolve("first")), { note: "A.md" });
  assert.deepEqual(shape(index.resolve("Second One")), { note: "A.md" });
  assert.deepEqual(shape(index.resolve("third")), { note: "B.md" });
  assert.equal(shape(index.resolve("Pic")), "missing");
  assert.equal(shape(index.resolve("photo.png")), "missing");
  assert.equal(shape(index.resolve("Settings")), "missing");
  assert.equal(shape(index.resolve(".perch")), "missing");
  assert.deepEqual(shape(index.resolve("Board")), { note: "Board.kanban.md" });
  assert.deepEqual(shape(index.resolve("Sketch")), { note: "Sketch.excalidraw.svg" });
  assert.equal(shape(index.resolve("Notes/.attachments")), "missing", "a folder of attachments only is not a folder for links");
});

test("a moved note's Markdown links to files that stay are rewritten so they still work", () => {
  const moved = rewriteForMoves(
    [
      { path: "Notes/Trip.md", text: "![map](.attachments/map.png) and [plan](../Plan.md) and [top](/Plan.md)\n" },
      { path: "Notes/.attachments/map.png" },
      { path: "Plan.md", text: "See [the trip](Notes/Trip.md).\n" },
    ],
    { "Notes/Trip.md": "Archive/2026/Trip.md" },
  );
  assert.deepEqual(moved, {
    "Archive/2026/Trip.md": "![map](../../Notes/.attachments/map.png) and [plan](../../Plan.md) and [top](/Plan.md)\n",
    "Plan.md": "See [the trip](Archive/2026/Trip.md).\n",
  });
});

test("Markdown links keep their form: angle brackets, percent-encoding, titles and fragments", () => {
  const moved = rewriteForMoves(
    [
      { path: "Index.md", text: "[a](<My Notes/Beta one.md>) [b](My%20Notes/Beta%20one.md#part \"Title\") [c](./My%20Notes/Beta%20one.md) [d](mailto:x@example.com) `[e](My Notes/Beta one.md)`\n" },
      { path: "My Notes/Beta one.md", text: "" },
    ],
    { "My Notes/Beta one.md": "Done Notes/Beta two.md" },
  );
  assert.deepEqual(moved, {
    "Index.md": "[a](<Done Notes/Beta two.md>) [b](Done%20Notes/Beta%20two.md#part \"Title\") [c](./Done%20Notes/Beta%20two.md) [d](mailto:x@example.com) `[e](My Notes/Beta one.md)`\n",
  });
});

test("a title link changes only when the title does; an alias link never does", () => {
  const notes: LinkEntry[] = [
    { path: "Projects/alpha.md", text: "---\naliases:\n  - The Alpha\n---\n" },
    { path: "Home.md", text: "[[alpha]] [[The Alpha]] [[Projects/alpha.md|x]] [[alpha.md]]\n" },
  ];
  assert.deepEqual(rewriteForMoves(notes, { "Projects/alpha.md": "Projects/Alpha.md" }), {
    "Home.md": "[[Alpha]] [[The Alpha]] [[Projects/Alpha.md|x]] [[Alpha.md]]\n",
  }, "a case-only rename is a new title");
  assert.deepEqual(rewriteForMoves(notes, { "Projects/alpha.md": "Archive/alpha.md" }), {
    "Home.md": "[[alpha]] [[The Alpha]] [[Archive/alpha.md|x]] [[alpha.md]]\n",
  });
});

test("a folder counts as moved as a whole only when it lands in a folder that didn't exist", () => {
  const notes: LinkEntry[] = [
    { path: "Shared/Gamma.md", text: "" },
    { path: "Archive/Index.md", text: "" },
    { path: "Home.md", text: "[[Shared]] and [[Shared#x|label]]\n" },
  ];
  assert.deepEqual(rewriteForMoves(notes, { "Shared/Gamma.md": "Archive/Gamma.md" }), {}, "Archive was already there");
  assert.deepEqual(rewriteForMoves(notes, { "Shared/Gamma.md": "Old/Shared/Gamma.md" }), {
    "Home.md": "[[Old/Shared]] and [[Old/Shared#x|label]]\n",
  });
  // An attachment left behind means the folder didn't move as a whole.
  const withPicture = [...notes, { path: "Shared/.attachments/p.png" }];
  assert.deepEqual(rewriteForMoves(withPicture, { "Shared/Gamma.md": "Old/Shared/Gamma.md" }), {});
});

test("the whole target is tried before its #heading part is dropped, as in the apps", () => {
  const notes: LinkEntry[] = [
    { path: "Code/C# notes.md", text: "" },
    { path: "Code/C.md", text: "" },
    { path: "Home.md", text: "[[C# notes]] and [[C#Intro]]\n" },
  ];
  const index = new LinkIndex(notes);
  assert.deepEqual(shape(index.resolve("C# notes")), { note: "Code/C# notes.md" });
  assert.deepEqual(shape(index.resolve("C#Intro")), { note: "Code/C.md" });
  assert.deepEqual(rewriteForMoves(notes, { "Code/C# notes.md": "Code/C# guide.md" }), { "Home.md": "[[C# guide]] and [[C#Intro]]\n" });
  assert.deepEqual(rewriteForMoves(notes, { "Code/C.md": "Code/D.md" }), { "Home.md": "[[C# notes]] and [[D#Intro]]\n" });
});

test("a folder isn't moved as a whole when other files move into its new folder too", () => {
  const notes: LinkEntry[] = [
    { path: "Shared/Gamma.md", text: "" },
    { path: "Loose.md", text: "" },
    { path: "Home.md", text: "[[Shared]]\n" },
  ];
  assert.deepEqual(rewriteForMoves(notes, { "Shared/Gamma.md": "Old/Shared/Gamma.md" }), { "Home.md": "[[Old/Shared]]\n" });
  assert.deepEqual(rewriteForMoves(notes, { "Shared/Gamma.md": "Old/Shared/Gamma.md", "Loose.md": "Old/Shared/Loose.md" }), {});
});

test("a Markdown link in a moved file that still reaches the same file is left as written", () => {
  const moved = rewriteForMoves(
    [
      { path: "A/Note.md", text: "[x](./../B/Other.md) [y](/B/Other.md)\n" },
      { path: "B/Other.md", text: "" },
      { path: "C/Keep.md", text: "" },
    ],
    { "A/Note.md": "C/Note.md" },
  );
  assert.deepEqual(moved, {}, "both still reach B/Other.md from C/");
});

test("a pinned link keeps its label as written, and without one shows the target it had, spaces trimmed", () => {
  const notes: LinkEntry[] = [
    { path: "Projects/Alpha.md", text: "" },
    { path: "Shared/Other.md", text: "" },
    { path: "Shared/Gamma.md", text: "[[ Alpha ]] [[ Alpha | shown ]] [[alpha.md#Goals|the goals]] [[Alpha #Part]]\n\n| a | b |\n|---|---|\n| [[Alpha]] | [[Alpha|x]] |\n" },
  ];
  assert.deepEqual(rewriteForMoves(notes, { "Shared/Other.md": "Shared/Alpha.md" }), {
    "Shared/Gamma.md": "[[Projects/Alpha|Alpha]] [[Projects/Alpha| shown ]] [[Projects/Alpha#Goals|the goals]] [[Projects/Alpha#Part|Alpha #Part]]\n\n| a | b |\n|---|---|\n| [[Projects/Alpha\\|Alpha]] | [[Projects/Alpha|x]] |\n",
  });
});

test("a link no path can pin is left as it is: a note at the top of the notebook", () => {
  const notes: LinkEntry[] = [
    { path: "Inbox.md", text: "" },
    { path: "Work/Other.md", text: "" },
    { path: "Work/Index.md", text: "[[Inbox]]\n" },
    { path: "Home/Plan.md", text: "[[Inbox]]\n" },
  ];
  // From Work/ the renamed note wins, and the only path to the old one is its title: nothing better can be written.
  assert.deepEqual(rewriteForMoves(notes, { "Work/Other.md": "Work/Inbox.md" }), {});
});

test("a second rename leaves a pinned link alone", () => {
  const notes: LinkEntry[] = [
    { path: "Personal/Projects/Perch/Perch Roadmap.md", text: "# Roadmap\n" },
    { path: "Personal/Gadget.md", text: "" },
    { path: "Personal/README.md", text: "| Project | Notes |\n|---|---|\n| Perch | [[Perch Roadmap]] and more |\n" },
  ];
  const first = rewriteForMoves(notes, { "Personal/Gadget.md": "Personal/Perch Roadmap.md" });
  const pinned = "| Project | Notes |\n|---|---|\n| Perch | [[Personal/Projects/Perch/Perch Roadmap\\|Perch Roadmap]] and more |\n";
  assert.deepEqual(first, { "Personal/README.md": pinned });
  const renamed: LinkEntry[] = [notes[0], { path: "Personal/Perch Roadmap.md", text: "" }, { path: "Personal/README.md", text: pinned }];
  assert.deepEqual(rewriteForMoves(renamed, { "Personal/Perch Roadmap.md": "Personal/Search.md" }), {});
  assert.deepEqual(shape(new LinkIndex(renamed).resolve("Personal/Projects/Perch/Perch Roadmap", "Personal/README.md")), {
    note: "Personal/Projects/Perch/Perch Roadmap.md",
  });
});

test("backlinks leave out the file itself, and outgoing links say what each resolves to", () => {
  const index = new LinkIndex(entries);
  assert.deepEqual(index.outgoing("Inbox.md").map((l) => ({ target: l.target, resolves: shape(l.resolution) })), [
    { target: "Vision", resolves: { ambiguous: ["Archive/VISION.md", "Notes/Vision.md"] } },
    { target: "Projects", resolves: { folder: "Projects" } },
  ]);
  assert.deepEqual(index.folderBacklinks("projects"), ["Inbox.md"]);
  const self = new LinkIndex([{ path: "A.md", text: "[[A]] [[#Top]]" }, { path: "B.md", text: "[[A]]" }]);
  assert.deepEqual(self.backlinks("A.md"), ["B.md"]);
});
