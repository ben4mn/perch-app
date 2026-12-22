import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { after, test } from "node:test";
import { encodeTask, newTask } from "../src/format.js";
import { Presence } from "../src/presence.js";
import { buildServer, Workspace } from "../src/tools.js";
import { Vault } from "../src/vault.js";

const git = (cwd: string, ...args: string[]) => execFileSync("git", ["-c", "core.quotepath=off", "-C", cwd, ...args], { encoding: "utf8" });
const made: string[] = [];
after(() => {
  for (const dir of made) rmSync(dir, { recursive: true, force: true });
});

const ALL_ON = '{\n  "trash": true,\n  "move": true\n}\n';

/** A notebook with a GitHub stand-in: a bare remote, a seed commit, and the Relay's clone of it. */
function notebook(files: Record<string, string>, options: { pullEverySeconds?: number } = {}) {
  const base = mkdtempSync(path.join(tmpdir(), "perch-tools-"));
  made.push(base);
  const remote = path.join(base, "remote.git");
  const seed = path.join(base, "seed");
  const dir = path.join(base, "vault");
  execFileSync("git", ["init", "-q", "--bare", "-b", "main", remote]);
  execFileSync("git", ["init", "-q", "-b", "main", seed]);
  for (const [file, text] of Object.entries(files)) {
    mkdirSync(path.dirname(path.join(seed, file)), { recursive: true });
    writeFileSync(path.join(seed, file), text);
  }
  writeFileSync(path.join(seed, ".gitkeep"), "");
  git(seed, "add", "-A");
  git(seed, "-c", "user.name=Alex", "-c", "user.email=alex@example.com", "commit", "-qm", "Seed");
  git(seed, "push", "-q", remote, "main");
  execFileSync("git", ["clone", "-q", remote, dir]);
  const vault = new Vault(dir, { push: true, pullEverySeconds: options.pullEverySeconds ?? 5 });
  const workspace = new Workspace(vault, new Presence(), { owner: "Alex", ownerId: "alex" });
  workspace.timeZone = "America/Chicago";
  return { base, remote, dir, vault, workspace };
}

/** Pushes a change to the remote from another device's clone. */
function pushFromAnotherDevice(base: string, remote: string, files: Record<string, string>) {
  const other = path.join(base, `other-${Math.random().toString(36).slice(2)}`);
  execFileSync("git", ["clone", "-q", remote, other]);
  for (const [file, text] of Object.entries(files)) {
    mkdirSync(path.dirname(path.join(other, file)), { recursive: true });
    writeFileSync(path.join(other, file), text);
  }
  git(other, "add", "-A");
  git(other, "-c", "user.name=Alex", "-c", "user.email=alex@example.com", "commit", "-qm", "From the phone");
  git(other, "push", "-q", "origin", "main");
}

async function connect(workspace: Workspace, name = "robin") {
  const server = buildServer(workspace, { name, email: `${name}@perch.local` });
  const [serverSide, clientSide] = InMemoryTransport.createLinkedPair();
  const client = new Client({ name, version: "1" });
  await server.connect(serverSide);
  await client.connect(clientSide);
  const call = async (tool: string, args: Record<string, unknown> = {}) => {
    const result: any = await client.callTool({ name: tool, arguments: args });
    const data = JSON.parse(result.content[0].text);
    return { ...data, error: result.isError ? data.error ?? result.content[0].text : undefined };
  };
  return { client, call };
}

const read = (dir: string, file: string) => readFileSync(path.join(dir, file), "utf8");
const commits = (dir: string) => Number(git(dir, "rev-list", "--count", "HEAD").trim());
const lastCommit = (dir: string) => git(dir, "log", "-1", "--format=%an|%s").trim();

test("edit replaces each old_text once, in order, as one commit under the agent's name", async () => {
  const { dir, workspace } = notebook({ "Personal/Plan.md": "# Plan\n\nShip it in March.\nThen rest.\n" });
  const robin = await connect(workspace);
  const before = await robin.call("read", { path: "Personal/Plan.md" });
  const count = commits(dir);
  const saved = await robin.call("edit", {
    path: "Personal/Plan.md", version: before.version, message: "Move the date",
    edits: [{ old_text: "March", new_text: "April" }, { old_text: "in April.", new_text: "in April, with Pat." }],
  });
  assert.equal(saved.error, undefined);
  assert.equal(read(dir, "Personal/Plan.md"), "# Plan\n\nShip it in April, with Pat.\nThen rest.\n");
  assert.equal(commits(dir), count + 1, "one commit");
  assert.equal(lastCommit(dir), "robin|Move the date");
  assert.equal(saved.version, (await robin.call("read", { path: "Personal/Plan.md" })).version);
  await robin.client.close();
});

test("edit writes nothing when a version is stale or an old_text isn't there exactly once", async () => {
  const { dir, workspace } = notebook({ "Personal/Plan.md": "one two two\n", "Personal/Tasks/T tabc1234.md": "---\nid: tabc1234\nstatus: open\n---\n", "Personal/Home.kanban.md": "## To Do\n" });
  const robin = await connect(workspace);
  const { version } = await robin.call("read", { path: "Personal/Plan.md" });
  const count = commits(dir);
  const missing = await robin.call("edit", { path: "Personal/Plan.md", version, edits: [{ old_text: "one", new_text: "1" }, { old_text: "three", new_text: "3" }] });
  assert.match(missing.error, /Edit 2 of 2: its old_text isn't in Personal\/Plan\.md/);
  const twice = await robin.call("edit", { path: "Personal/Plan.md", version, edits: [{ old_text: "two", new_text: "2" }] });
  assert.match(twice.error, /Edit 1 of 1: its old_text is in Personal\/Plan\.md 2 times/);
  const stale = await robin.call("edit", { path: "Personal/Plan.md", version: "0".repeat(40), edits: [{ old_text: "one", new_text: "1" }] });
  assert.match(stale.error, /changed since you read it/);
  assert.equal(stale.detail.currentText, "one two two\n");
  assert.equal(read(dir, "Personal/Plan.md"), "one two two\n");
  assert.equal(commits(dir), count, "nothing was committed");
  assert.match((await robin.call("edit", { path: "Personal/Tasks/T tabc1234.md", version, edits: [{ old_text: "a", new_text: "b" }] })).error, /task tools/);
  assert.match((await robin.call("edit", { path: "Personal/Home.kanban.md", version, edits: [{ old_text: "a", new_text: "b" }] })).error, /kanban_card/);
  assert.match((await robin.call("edit", { path: "Personal/Gone.md", version, edits: [{ old_text: "a", new_text: "b" }] })).error, /doesn't exist/);
  const tooMany = Array.from({ length: 21 }, (_, i) => ({ old_text: `x${i}`, new_text: "y" }));
  const refused = await robin.call("edit", { path: "Personal/Plan.md", version, edits: tooMany }).catch((e) => ({ error: String(e) }));
  assert.ok(refused.error, "more than 20 edits are refused");
  await robin.client.close();
});

test("hidden paths: read may read one, every write refuses one, and search, list and tasks leave them out", async () => {
  const trashedTask = newTask("x", "ttrash12", "Trashed task");
  const { dir, workspace } = notebook({
    "Personal/Note.md": "A note about apples.\n",
    ".perch/features.json": "{}\n",
    ".trash/2026-12-01 120000 me/Personal/Old.md": "An old note about apples.\n",
    ".trash/2026-12-01 120000 me/Personal/Tasks/Trashed task ttrash12.md": encodeTask(trashedTask),
    ".trash/2026-12-01 120000 me/Personal/Home.kanban.md": "## To Do\n",
  });
  const robin = await connect(workspace);
  assert.equal((await robin.call("read", { path: ".perch/features.json" })).text, "{}\n");
  for (const [tool, args] of [
    ["write", { path: ".trash/x.md", text: "x" }],
    ["append", { path: ".perch/notes.md", text: "x" }],
    ["edit", { path: ".trash/2026-12-01 120000 me/Personal/Old.md", version: "x", edits: [{ old_text: "old", new_text: "new" }] }],
    ["kanban_card", { board: ".trash/2026-12-01 120000 me/Personal/Home.kanban.md", list: "To Do", title: "Card" }],
  ] as const) {
    assert.match((await robin.call(tool, args)).error, /\.trash and \.perch are Perch's own/, tool);
  }
  const found = await robin.call("search", { query: "apples" });
  assert.deepEqual(found.results.map((r: any) => r.path), ["Personal/Note.md"]);
  const top = await robin.call("list", { folder: "" });
  assert.deepEqual(top.folders, ["Personal"]);
  assert.ok(!top.files.some((f: string) => f.startsWith(".")), "no hidden files at the top");
  const trash = await robin.call("list", { folder: ".trash" });
  assert.deepEqual(trash.folders, ["2026-12-01 120000 me"], "a hidden folder asked for by name is listed");
  assert.equal((await robin.call("tasks_list", { view: "all_open" })).total, 0, "a task in the trash is not a task");
  assert.match((await robin.call("task_read", { id: "ttrash12" })).error, /No task has the id/);
  assert.deepEqual((await robin.call("guide")).areas, ["Personal"]);
  assert.equal(git(dir, "status", "--porcelain"), "");
  await robin.client.close();
});

test("list pulls first, so it sees what another device pushed", async () => {
  const { base, remote, workspace } = notebook({ "Personal/Note.md": "x\n" }, { pullEverySeconds: 0 });
  const robin = await connect(workspace);
  assert.deepEqual((await robin.call("list", { folder: "Personal" })).files, ["Note.md"]);
  pushFromAnotherDevice(base, remote, { "Personal/From phone.md": "Hi.\n" });
  assert.deepEqual((await robin.call("list", { folder: "Personal" })).files, ["From phone.md", "Note.md"]);
  await robin.client.close();
});

test("write refuses a path ending in .md.md and says which path was meant", async () => {
  const { workspace } = notebook({});
  const robin = await connect(workspace);
  const refused = await robin.call("write", { path: "Personal/Ideas.md.md", text: "x" });
  assert.match(refused.error, /ends in \.md\.md/);
  assert.match(refused.error, /"Personal\/Ideas\.md"/);
  await robin.client.close();
});

test("the secret check refuses new secrets in every tool that adds text, unless not_a_secret is set", async () => {
  const token = `ghp_${"aB3dE5gH7j".repeat(4).slice(0, 36)}`;
  const { dir, workspace } = notebook({ "Personal/Old.md": "Wifi password: hunter2\n\nNotes.\n", "Personal/Home.kanban.md": "## To Do\n- Paint  \n" });
  const robin = await connect(workspace);
  const task = (await robin.call("task_add", { title: "Clean up" })).created;
  const old = await robin.call("read", { path: "Personal/Old.md" });
  const tries: [string, Record<string, unknown>, RegExp][] = [
    ["write", { path: "Personal/New.md", text: `Line one\nkey ${token}\n` }, /a GitHub token on line 2 of Personal\/New\.md/],
    ["append", { path: "Personal/Old.md", text: "token = abc123xyz789" }, /a token on line 5 of Personal\/Old\.md/],
    ["edit", { path: "Personal/Old.md", version: old.version, edits: [{ old_text: "Notes.", new_text: "api_key: q9w8e7r6t5" }] }, /an API key on line 3/],
    ["task_add", { title: "Rotate", details: "Use\npassword: Summer2026!" }, /a password on line 2 of the details/],
    ["task_update", { id: task.id, comment: `New one: ${token}` }, /a GitHub token on line 1 of the comment/],
    ["task_update", { id: task.id, details: "secret=s3cr3tvalue", version: (await robin.call("task_read", { id: task.id })).version }, /a secret on line 1 of the details/],
    ["kanban_card", { board: "Personal/Home.kanban.md", list: "To Do", title: "Call", details: `x\n${token}` }, /a GitHub token on line 2 of the card's details/],
  ];
  const count = commits(dir);
  for (const [tool, args, pattern] of tries) {
    const refused = await robin.call(tool, args);
    assert.match(refused.error ?? "", pattern, tool);
    assert.ok(!refused.error.includes(token) && !refused.error.includes("Summer2026"), "never the value");
  }
  assert.equal(commits(dir), count, "nothing was saved");
  // The note's old password doesn't stop an edit, and not_a_secret lets a new one through.
  const edited = await robin.call("edit", { path: "Personal/Old.md", version: old.version, edits: [{ old_text: "Notes.", new_text: "More notes." }] });
  assert.equal(edited.error, undefined);
  const forced = await robin.call("append", { path: "Personal/Old.md", text: "token = abc123xyz789", not_a_secret: true });
  assert.equal(forced.error, undefined);
  await robin.client.close();
});

test("links gives a note's outgoing links, what each resolves to, and its backlinks; read uses the same index", async () => {
  const { workspace } = notebook({
    "Projects/Alpha.md": "---\naliases: [Project A]\n---\nSee [[Beta|the beta]], [[Projects]], [[Vision]] and [[Nowhere]].\n",
    "Projects/Beta.md": "Back to [[Project A]].\n",
    "Notes/Vision.md": "", "Archive/Vision.md": "",
    ".trash/2026-12-01 120000 me/Old.md": "[[Alpha]]\n",
  });
  const robin = await connect(workspace);
  const links = await robin.call("links", { path: "Projects/Alpha.md" });
  assert.deepEqual(links.outgoing, [
    { target: "Beta", label: "the beta", resolves: { note: "Projects/Beta.md" } },
    { target: "Projects", label: null, resolves: { folder: "Projects" } },
    { target: "Vision", label: null, resolves: { ambiguous: ["Archive/Vision.md", "Notes/Vision.md"] } },
    { target: "Nowhere", label: null, resolves: "missing" },
  ]);
  assert.deepEqual(links.backlinks, ["Projects/Beta.md"], "the trashed note is never a source");
  assert.deepEqual((await robin.call("read", { path: "Projects/Alpha.md" })).backlinks, ["Projects/Beta.md"]);
  assert.deepEqual((await robin.call("read", { path: "/Projects/Alpha.md" })).backlinks, ["Projects/Beta.md"], "a leading slash is the root");
  assert.deepEqual((await robin.call("links", { path: "Projects" })).backlinks, ["Projects/Alpha.md"], "a folder's backlinks");
  assert.match((await robin.call("links", { path: ".trash/2026-12-01 120000 me/Old.md" })).error, /^Hidden files have no links/);
  assert.match((await robin.call("links", { path: "Gone.md" })).error, /doesn't exist/);
  await robin.client.close();
});

test("the link index is built once per commit", async () => {
  const { workspace } = notebook({ "A.md": "[[B]]\n", "B.md": "" });
  const first = await workspace.linkIndex();
  assert.equal(await workspace.linkIndex(), first, "the same index while HEAD stays");
  const robin = await connect(workspace);
  await robin.call("write", { path: "C.md", text: "[[B]]\n" });
  const second = await workspace.linkIndex();
  assert.notEqual(second, first);
  assert.deepEqual(second.backlinks("B.md"), ["A.md", "C.md"]);
  await robin.client.close();
});

test("move is refused until the switch is on", async () => {
  const { base, remote, dir, workspace } = notebook({ "Personal/A.md": "x\n" }, { pullEverySeconds: 0 });
  const robin = await connect(workspace);
  const refused = await robin.call("move", { from: "Personal/A.md", to: "Personal/B.md" });
  assert.equal(refused.error, "Moving isn't turned on yet. Ask Alex to turn it on in Perch, Settings, once every device runs Perch 0.3.0.");
  // The switch arrives with an ordinary pull.
  pushFromAnotherDevice(base, remote, { ".perch/features.json": ALL_ON });
  assert.equal((await robin.call("move", { from: "Personal/A.md", to: "Personal/B.md" })).error, undefined);
  assert.ok(existsSync(path.join(dir, "Personal/B.md")));
  await robin.client.close();
});

test("moving a note rewrites the links to it in one commit under the agent's name", async () => {
  const { dir, remote, workspace } = notebook({
    ".perch/features.json": ALL_ON,
    "Projects/Alpha.md": "# Alpha\n\nSee [[Shared/Gamma|the gamma note]].\n",
    "Projects/Beta.md": "Back to [[alpha]].\n\n| Link | Note |\n|---|---|\n| [[Alpha\\|first]] | x |\n",
    "Shared/Gamma.md": "Links to [[Projects/Alpha.md]] and [it](../Projects/Alpha.md).\n",
    ".trash/2026-12-01 120000 me/Old.md": "[[Alpha]]\n",
  });
  const robin = await connect(workspace);
  const count = commits(dir);
  const moved = await robin.call("move", { from: "Projects/Alpha.md", to: "Archive/Alpha Prime.md" });
  assert.equal(moved.error, undefined);
  assert.deepEqual(moved.links_updated, ["Projects/Beta.md", "Shared/Gamma.md"]);
  assert.equal(read(dir, "Projects/Beta.md"), "Back to [[Alpha Prime]].\n\n| Link | Note |\n|---|---|\n| [[Alpha Prime\\|first]] | x |\n");
  assert.equal(read(dir, "Shared/Gamma.md"), "Links to [[Archive/Alpha Prime.md]] and [it](<../Archive/Alpha Prime.md>).\n");
  assert.equal(read(dir, ".trash/2026-12-01 120000 me/Old.md"), "[[Alpha]]\n", "the trash is never rewritten");
  assert.ok(!existsSync(path.join(dir, "Projects/Alpha.md")));
  assert.equal(read(dir, "Archive/Alpha Prime.md"), "# Alpha\n\nSee [[Shared/Gamma|the gamma note]].\n");
  assert.equal(commits(dir), count + 1, "one commit");
  assert.equal(lastCommit(dir), "robin|Move Projects/Alpha.md to Archive/Alpha Prime.md");
  assert.equal(git(dir, "status", "--porcelain"), "", "everything is committed");
  assert.equal(git(remote, "log", "-1", "--format=%an").trim(), "robin", "and pushed");
  assert.match(git(dir, "show", "--name-status", "-M", "--format=", "HEAD"), /R100\tProjects\/Alpha\.md\tArchive\/Alpha Prime\.md/, "git sees a rename");
  await robin.client.close();
});

test("a rename to a title another note has pins the links that meant that note, and a second rename leaves them", async () => {
  const roadmap = "Personal/Projects/Perch/Perch Roadmap.md";
  const { dir, workspace } = notebook({
    ".perch/features.json": ALL_ON,
    [roadmap]: "# Perch Roadmap\n",
    "Personal/Gadget.md": "Search.\n",
    "Personal/README.md": "| Project | Notes |\n|---|---|\n| Perch | [[Perch Roadmap]] and the Clips notes |\n",
    "Work/Plans.md": "See [[Perch Roadmap#Links]].\n",
  });
  const robin = await connect(workspace);
  const renamed = await robin.call("move", { from: "Personal/Gadget.md", to: "Personal/Perch Roadmap.md" });
  assert.equal(renamed.error, undefined);
  assert.deepEqual(renamed.links_updated, ["Personal/README.md", "Work/Plans.md"]);
  const pinned = "| Project | Notes |\n|---|---|\n| Perch | [[Personal/Projects/Perch/Perch Roadmap\\|Perch Roadmap]] and the Clips notes |\n";
  assert.equal(read(dir, "Personal/README.md"), pinned, "same folder, so it would have meant the renamed note");
  assert.equal(read(dir, "Work/Plans.md"), "See [[Personal/Projects/Perch/Perch Roadmap#Links|Perch Roadmap#Links]].\n", "it would have been ambiguous");
  const links = await robin.call("links", { path: "Personal/README.md" });
  assert.equal(links.error, undefined);
  assert.deepEqual(links.outgoing.map((l: any) => l.resolves), [{ note: roadmap }]);
  // A second rename of the same note leaves the pinned links as they are.
  const again = await robin.call("move", { from: "Personal/Perch Roadmap.md", to: "Personal/Search.md" });
  assert.equal(again.error, undefined);
  assert.deepEqual(again.links_updated, []);
  assert.equal(read(dir, "Personal/README.md"), pinned);
  await robin.client.close();
});

test("moving a folder carries everything in it and rewrites links to the folder", async () => {
  const task = newTask("x", "tmove123", "Plan the move");
  const { dir, workspace } = notebook({
    ".perch/features.json": ALL_ON,
    "Projects/Alpha.md": "![pic](.attachments/p.png)\n",
    "Projects/.attachments/p.png": "png",
    "Projects/Tasks/Plan the move tmove123.md": encodeTask(task),
    "Inbox.md": "A folder: [[Projects]]. A path: [[Projects/Alpha]].\n",
  });
  const robin = await connect(workspace);
  const moved = await robin.call("move", { from: "Projects", to: "Work/Projects" });
  assert.equal(moved.error, undefined);
  assert.equal(moved.files, 3);
  for (const file of ["Work/Projects/Alpha.md", "Work/Projects/.attachments/p.png", "Work/Projects/Tasks/Plan the move tmove123.md"]) {
    assert.ok(existsSync(path.join(dir, file)), file);
  }
  assert.ok(!existsSync(path.join(dir, "Projects")), "the old folder is gone");
  assert.equal(read(dir, "Inbox.md"), "A folder: [[Work/Projects]]. A path: [[Work/Projects/Alpha]].\n");
  assert.equal(read(dir, "Work/Projects/Alpha.md"), "![pic](.attachments/p.png)\n", "a link that moved with its file stays");
  assert.equal((await robin.call("task_read", { id: "tmove123" })).area, "Work/Projects");
  assert.equal(git(dir, "status", "--porcelain"), "");
  await robin.client.close();
});

test("a case-only rename works, for a note and for a folder", async () => {
  const { dir, workspace } = notebook({ ".perch/features.json": ALL_ON, "notes/alpha.md": "x\n", "Home.md": "[[alpha]] [[notes/alpha]]\n" });
  const robin = await connect(workspace);
  assert.equal((await robin.call("move", { from: "notes/alpha.md", to: "notes/Alpha.md" })).error, undefined);
  assert.equal((await robin.call("move", { from: "notes", to: "Notes" })).error, undefined);
  assert.deepEqual(git(dir, "ls-files").trim().split("\n").filter((f) => !f.startsWith(".")), ["Home.md", "Notes/Alpha.md"]);
  assert.equal(read(dir, "Home.md"), "[[Alpha]] [[Notes/Alpha]]\n");
  assert.equal(git(dir, "status", "--porcelain"), "");
  await robin.client.close();
});

test("move refuses tasks, hidden paths, climbing out, taken places and changes of kind", async () => {
  const task = newTask("x", "tkeep123", "Keep");
  const { dir, workspace } = notebook({
    ".perch/features.json": ALL_ON, "Personal/A.md": "a\n", "Personal/B.md": "b\n", "Personal/Home.kanban.md": "## To Do\n",
    "Personal/Tasks/Keep tkeep123.md": encodeTask(task), "Personal/Sub/C.md": "c\n",
  });
  const robin = await connect(workspace);
  const count = commits(dir);
  const refusals: [Record<string, string>, RegExp][] = [
    [{ from: "Personal/Tasks/Keep tkeep123.md", to: "Personal/Keep.md" }, /task/i],
    [{ from: "Personal/A.md", to: ".trash/A.md" }, /\.trash and \.perch/],
    [{ from: ".perch/features.json", to: "Personal/features.json" }, /\.trash and \.perch/],
    [{ from: "Personal/A.md", to: "../A.md" }, /inside the notebook/],
    [{ from: "Personal/A.md", to: "/tmp/A.md" }, /inside the notebook/],
    [{ from: "Personal/A.md", to: "Personal/B.md" }, /already exists/],
    [{ from: "Personal/A.md", to: "Personal/b.md" }, /already exists/],
    [{ from: "Personal/A.md", to: "Personal/Sub" }, /already exists/],
    [{ from: "Personal/A.md", to: "Personal/A.txt" }, /stay a note/],
    [{ from: "Personal/A.md", to: "Personal/Tasks/A.md" }, /stay a note/],
    [{ from: "Personal/Home.kanban.md", to: "Personal/Home.md" }, /stay a board/],
    [{ from: "Personal/Sub", to: "Personal/Sub/Deeper" }, /into itself/],
    [{ from: "Personal/Nothing.md", to: "Personal/Z.md" }, /doesn't exist/],
    [{ from: "Personal/A.md", to: "Personal/B.md/A.md" }, /^Personal\/B\.md is a file/],
  ];
  for (const [args, pattern] of refusals) assert.match((await robin.call("move", args)).error ?? "", pattern, JSON.stringify(args));
  assert.equal(commits(dir), count, "nothing moved");
  assert.equal(git(dir, "status", "--porcelain"), "");
  await robin.client.close();
});

test("delete moves a note to the trash under a stamp and the agent's name, and tells the owner", async () => {
  const { dir, workspace } = notebook({
    ".perch/features.json": ALL_ON,
    "Personal/Daily/2026-12-12.md": "A day.\n",
    "Personal/Links.md": "See [[2026-12-12]].\n",
  });
  workspace.now = () => new Date("2026-12-16T22:48:30Z");
  const robin = await connect(workspace, "claude-den");
  const deleted = await robin.call("delete", { path: "Personal/Daily/2026-12-12.md" });
  assert.equal(deleted.error, undefined);
  const trashed = ".trash/2026-12-16 164830 claude-den/Personal/Daily/2026-12-12.md";
  assert.equal(deleted.trashed, trashed);
  assert.equal(read(dir, trashed), "A day.\n");
  assert.ok(!existsSync(path.join(dir, "Personal/Daily/2026-12-12.md")));
  assert.equal(read(dir, "Personal/Links.md"), "See [[2026-12-12]].\n", "links to it are left to show as broken");
  assert.equal(lastCommit(dir), "claude-den|Move 2026-12-12 to the trash");
  assert.equal(git(dir, "status", "--porcelain"), "");
  const told = workspace.presence.recent(5).find((e) => e.kind === "message");
  assert.equal(told?.to, "alex");
  assert.equal(told?.text, "claude-den moved Personal/Daily/2026-12-12.md to the trash. Restore it in Perch, Trash.");
  // Not listed, not found: it is hidden now.
  assert.deepEqual((await robin.call("list", { folder: "Personal/Daily" })).files, []);
  await robin.client.close();
});

test("delete takes a folder whole, refuses tasks, and is off until the switch is on", async () => {
  const task = newTask("x", "tkeep456", "Keep");
  const { dir, workspace } = notebook({
    "Old/A.md": "a\n", "Old/Sub/B.md": "b\n", "Personal/Tasks/Keep tkeep456.md": encodeTask(task), "Personal/C.md": "c\n",
  });
  workspace.now = () => new Date("2026-12-16T22:48:30Z");
  const robin = await connect(workspace);
  assert.equal((await robin.call("delete", { path: "Old" })).error,
    "The trash isn't turned on yet. Ask Alex to turn it on in Perch, Settings, once every device runs Perch 0.3.0.");
  // Agents can't write the switch: it goes in as Alex's own change.
  mkdirSync(path.join(dir, ".perch"));
  writeFileSync(path.join(dir, ".perch/features.json"), ALL_ON);
  git(dir, "add", "-A");
  git(dir, "-c", "user.name=Alex", "-c", "user.email=alex@example.com", "commit", "-qm", "Turn on the trash");
  const deleted = await robin.call("delete", { path: "Old" });
  assert.equal(deleted.error, undefined);
  assert.equal(deleted.trashed, ".trash/2026-12-16 164830 robin/Old");
  assert.equal(read(dir, ".trash/2026-12-16 164830 robin/Old/Sub/B.md"), "b\n");
  assert.equal(lastCommit(dir), "robin|Move Old to the trash");
  assert.match((await robin.call("delete", { path: "Personal/Tasks/Keep tkeep456.md" })).error, /Tasks aren't deleted/);
  assert.match((await robin.call("delete", { path: "Personal" })).error, /holds tasks/);
  assert.match((await robin.call("delete", { path: ".trash/2026-12-16 164830 robin/Old" })).error, /\.trash and \.perch/);
  assert.match((await robin.call("delete", { path: "../x" })).error, /inside the notebook/);
  const empty = await robin.call("delete", { path: "" }).catch((e) => ({ error: String(e) }));
  assert.ok(empty.error, "an empty path is refused");
  // A second delete in the same second shares the stamp, since its place there is free.
  await robin.call("delete", { path: "Personal/C.md" });
  assert.ok(existsSync(path.join(dir, ".trash/2026-12-16 164830 robin/Personal/C.md")));
  assert.equal(git(dir, "status", "--porcelain"), "");
  await robin.client.close();
});

test("paths are taken literally: a folder named like a pattern moves alone", async () => {
  const { dir, workspace } = notebook({ ".perch/features.json": ALL_ON, "Ideas */A.md": "a\n", "Ideas d/B.md": "b\n", "Ideas r/C.md": "c\n" });
  const robin = await connect(workspace);
  assert.equal((await robin.call("move", { from: "Ideas *", to: "Ideas final" })).error, undefined);
  assert.deepEqual(git(dir, "ls-files").trim().split("\n").filter((f) => !f.startsWith(".")), ["Ideas d/B.md", "Ideas final/A.md", "Ideas r/C.md"]);
  assert.equal(git(dir, "status", "--porcelain"), "");
  await robin.client.close();
});

test("an empty folder kept by .gitkeep shows in list, and its marker moves and goes to the trash with it", async () => {
  const { dir, workspace } = notebook({
    ".perch/features.json": ALL_ON,
    "Projects/Empty/.gitkeep": "",
    "Projects/Kept/.gitkeep": "",
    "Projects/Kept/Note.md": "n\n",
    "Old/.gitkeep": "",
  });
  const robin = await connect(workspace);

  const listed = await robin.call("list", { folder: "Projects" });
  assert.deepEqual(listed.folders, ["Empty", "Kept"]);
  assert.deepEqual((await robin.call("list", { folder: "Projects/Empty" })).files, []);
  assert.deepEqual((await robin.call("list", { folder: "Projects/Kept" })).files, ["Note.md"]);

  const moved = await robin.call("move", { from: "Projects/Kept", to: "Archive/Kept" });
  assert.equal(moved.error, undefined);
  assert.ok(existsSync(path.join(dir, "Archive/Kept/.gitkeep")), "the marker moves with its folder");
  assert.ok(!existsSync(path.join(dir, "Projects/Kept")), "nothing is left behind");

  const trashed = await robin.call("delete", { path: "Old" });
  assert.equal(trashed.error, undefined);
  assert.ok(!existsSync(path.join(dir, "Old")), "the empty folder goes to the trash whole");
  const trash = git(dir, "ls-files", ".trash").trim().split("\n");
  assert.ok(trash.some((p) => p.endsWith("/Old/.gitkeep")), `trash holds the marker: ${trash.join(", ")}`);
});
