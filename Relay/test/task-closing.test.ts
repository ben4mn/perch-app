import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { after, test } from "node:test";
import { agentCompletionSetting, closeRule } from "../src/completion.js";
import { decodeTask, encodeTask, newTask, today, type Task } from "../src/format.js";
import { Presence } from "../src/presence.js";
import { buildServer, guide, instructions, Workspace } from "../src/tools.js";
import { Vault } from "../src/vault.js";

// Who may close a task. An agent completes or drops its own tasks freely, and anyone else's (the owner's,
// pair's, another agent's) with evidence, unless relay.config.json's agentCompletion is "own".

const git = (cwd: string, ...args: string[]) => execFileSync("git", ["-c", "core.quotepath=off", "-C", cwd, ...args], { encoding: "utf8" });
const made: string[] = [];
after(() => {
  for (const dir of made) rmSync(dir, { recursive: true, force: true });
});

type Seed = Partial<Task> & { id: string; title: string };

/** A notebook with these tasks in Personal/Tasks, committed by Alex, and a Workspace over it. */
function notebook(seeds: Seed[]) {
  const dir = mkdtempSync(path.join(tmpdir(), "perch-closing-"));
  made.push(dir);
  execFileSync("git", ["init", "-q", "-b", "main", dir]);
  mkdirSync(path.join(dir, "Personal/Tasks"), { recursive: true });
  const paths: Record<string, string> = {};
  for (const seed of seeds) {
    const file = `Personal/Tasks/${seed.title} ${seed.id}.md`;
    const task = Object.assign(newTask(file, seed.id, seed.title), seed);
    writeFileSync(path.join(dir, file), encodeTask(task));
    paths[seed.id] = file;
  }
  writeFileSync(path.join(dir, ".gitkeep"), "");
  git(dir, "add", "-A");
  git(dir, "-c", "user.name=Alex", "-c", "user.email=alex@example.com", "commit", "-qm", "Seed");
  const workspace = new Workspace(new Vault(dir, { push: false }), new Presence(), { owner: "Alex", ownerId: "alex" });
  return { dir, workspace, paths };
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

const taskIn = (dir: string, file: string) => decodeTask(file, readFileSync(path.join(dir, file), "utf8"))!;
const lastCommit = (dir: string) => git(dir, "log", "-1", "--format=%an|%s").trim();
const commits = (dir: string) => Number(git(dir, "rev-list", "--count", "HEAD").trim());
const lastEvent = (workspace: Workspace) => workspace.presence.recent(1)[0];

const PROPOSAL = {
  proposed_done_by: "claude-code", proposed_done_reason: "Looks finished.", proposed_done_at: "2026-12-16T10:00:00-06:00",
  proposed_done_from: "claude://code/continue?session=local_abc", proposed_done_while: "Reviewing tasks",
};
const EVIDENCE = "Alex's reply in Personal/Inbox.md on 17 Dec says the form went in.";

test("an agent completes its own task as before: no comment needed", async () => {
  const { dir, workspace, paths } = notebook([
    { id: "town1", title: "Draft summary", owner: "robin" },
    { id: "town2", title: "Draft outline", owner: "robin" },
  ]);
  const robin = await connect(workspace);
  const done = await robin.call("task_complete", { id: "town1" });
  assert.equal(done.error, undefined);
  assert.equal(done.completed.status, "done");
  const task = taskIn(dir, paths.town1);
  assert.equal(task.status, "done");
  assert.equal(task.completed, today());
  assert.deepEqual(task.activity.at(-1), { date: today(), author: "robin", text: "Completed." });
  assert.equal(lastCommit(dir), "robin|Complete task: Draft summary");
  assert.equal(lastEvent(workspace).text, "Completed “Draft summary”", "no owner named for the agent's own task");

  // A short comment is fine on its own task, and goes in the log as written.
  await robin.call("task_complete", { id: "town2", comment: "  Sent.  " });
  assert.equal(taskIn(dir, paths.town2).activity.at(-1)!.text, "Sent.");
  await robin.client.close();
});

test("someone else's task needs evidence, and is completed with it", async () => {
  const { dir, workspace, paths } = notebook([{ id: "tben1", title: "Send the form", owner: "alex", ...PROPOSAL }]);
  const robin = await connect(workspace);
  const before = commits(dir);

  const bare = await robin.call("task_complete", { id: "tben1" });
  assert.match(bare.error, /belongs to alex/);
  assert.match(bare.error, /evidence/);
  assert.match(bare.error, /task_propose_done/, "says what to do when the agent can't show it");
  const short = await robin.call("task_complete", { id: "tben1", comment: "   done it   " });
  assert.match(short.error, /at least 10 characters/, "9 characters after trimming is too short");
  assert.equal(commits(dir), before, "nothing saved");
  assert.equal(taskIn(dir, paths.tben1).status, "open");

  const done = await robin.call("task_complete", { id: "tben1", comment: `  ${EVIDENCE}  ` });
  assert.equal(done.error, undefined);
  const task = taskIn(dir, paths.tben1);
  assert.equal(task.status, "done");
  assert.equal(task.completed, today());
  assert.equal(task.owner, "alex", "the owner stays");
  assert.deepEqual(task.activity.at(-1), { date: today(), author: "robin", text: `Completed: ${EVIDENCE}` });
  for (const key of Object.keys(PROPOSAL)) assert.equal((task as any)[key], undefined, `${key} is cleared`);
  assert.equal(lastCommit(dir), "robin|Complete task: Send the form");
  assert.equal(lastEvent(workspace).text, "Completed “Send the form” (alex's task)");
  await robin.client.close();
});

test("pair's tasks, other agents' tasks and tasks with no owner complete with evidence too", async () => {
  const { dir, workspace, paths } = notebook([
    { id: "tpair1", title: "Plan the offsite", owner: "pair" },
    { id: "tagent", title: "Index the clips", owner: "claude-code" },
    { id: "tnone1", title: "Old chore" },
  ]);
  const robin = await connect(workspace);
  assert.match((await robin.call("task_complete", { id: "tpair1" })).error, /belongs to pair/);
  for (const id of ["tpair1", "tagent", "tnone1"]) {
    const done = await robin.call("task_complete", { id, comment: EVIDENCE });
    assert.equal(done.error, undefined, id);
    assert.equal(taskIn(dir, paths[id]).status, "done", id);
  }
  assert.equal(taskIn(dir, paths.tpair1).activity.at(-1)!.text, `Completed: ${EVIDENCE}`);
  const events = workspace.presence.recent(3).map((e) => e.text).reverse();
  assert.deepEqual(events, [
    "Completed “Plan the offsite” (pair's task)",
    "Completed “Index the clips” (claude-code's task)",
    "Completed “Old chore” (a task with no owner)",
  ]);
  await robin.client.close();
});

test("repeating tasks and tasks that aren't open are refused, by complete and by drop", async () => {
  const { dir, workspace } = notebook([
    { id: "trep01", title: "Water plants", owner: "robin", repeat: "every week", due: "2026-12-20" },
    { id: "trep02", title: "Weekly report", owner: "alex", repeat: "every week", due: "2026-12-20" },
    { id: "tdone1", title: "Finished", owner: "robin", status: "done", completed: "2026-12-01" },
    { id: "tcanc1", title: "Called off", owner: "alex", status: "cancelled", completed: "2026-12-01" },
  ]);
  const robin = await connect(workspace);
  const before = commits(dir);
  for (const tool of ["task_complete", "task_drop"]) {
    const words = tool === "task_complete" ? { comment: EVIDENCE } : { reason: EVIDENCE };
    for (const id of ["trep01", "trep02"]) {
      assert.match((await robin.call(tool, { id, ...words })).error, /Repeating tasks are completed in the Perch app/, `${tool} ${id}`);
    }
    assert.match((await robin.call(tool, { id: "tdone1", ...words })).error, /already done/, tool);
    assert.match((await robin.call(tool, { id: "tcanc1", ...words })).error, /already cancelled/, tool);
  }
  assert.equal(commits(dir), before, "nothing saved");
  await robin.client.close();
});

test("task_drop cancels a task with its reason, and clears a proposal", async () => {
  const { dir, workspace, paths } = notebook([
    { id: "tdrop1", title: "RSVP to the party", owner: "alex", due: "2026-12-10", ...PROPOSAL },
    { id: "tdrop2", title: "My old idea", owner: "robin" },
  ]);
  const robin = await connect(workspace);
  const before = commits(dir);
  assert.match((await robin.call("task_drop", { id: "tdrop1", reason: " too short " })).error, /at least 10 characters/);
  assert.match((await robin.call("task_drop", { id: "tdrop2", reason: "dup" })).error, /at least 10 characters/,
    "a reason is required even on the agent's own task");
  assert.equal(commits(dir), before, "nothing saved");

  const reason = "The party was on 10 Dec; Alex's calendar shows it passed.";
  const dropped = await robin.call("task_drop", { id: "tdrop1", reason: `  ${reason}\n` });
  assert.equal(dropped.error, undefined);
  assert.equal(dropped.dropped.status, "cancelled");
  const task = taskIn(dir, paths.tdrop1);
  assert.equal(task.status, "cancelled");
  assert.equal(task.completed, today(), "the day it was closed, which the app's Done view sorts by");
  assert.equal(task.owner, "alex");
  for (const key of Object.keys(PROPOSAL)) assert.equal((task as any)[key], undefined, `${key} is cleared`);
  assert.deepEqual(task.activity.at(-1), { date: today(), author: "robin", text: `Dropped: ${reason}` });
  assert.equal(lastCommit(dir), "robin|Drop task: RSVP to the party");
  assert.equal(lastEvent(workspace).text, "Dropped “RSVP to the party” (alex's task)");

  await robin.call("task_drop", { id: "tdrop2", reason: "A duplicate of tdrop1's plan." });
  assert.equal(taskIn(dir, paths.tdrop2).status, "cancelled");
  assert.equal(lastEvent(workspace).text, "Dropped “My old idea”");
  await robin.client.close();
});

test("tasks_list's done view lists dropped tasks too, and the open views leave both out", async () => {
  const { workspace } = notebook([
    { id: "tlist1", title: "Done one", owner: "robin" },
    { id: "tlist2", title: "Dropped one", owner: "robin" },
    { id: "tlist3", title: "Still open", owner: "robin" },
    { id: "tlist4", title: "Cancelled earlier", owner: "alex", status: "cancelled", completed: "2026-12-01" },
  ]);
  const robin = await connect(workspace);
  await robin.call("task_complete", { id: "tlist1" });
  await robin.call("task_drop", { id: "tlist2", reason: "No longer needed after the plan changed." });
  const done = await robin.call("tasks_list", { view: "done" });
  const statuses = Object.fromEntries(done.tasks.map((t: any) => [t.id, t.status]));
  assert.deepEqual(statuses, { tlist1: "done", tlist2: "cancelled", tlist4: "cancelled" });
  assert.equal(done.total, 3);
  const open = await robin.call("tasks_list", { view: "all_open" });
  assert.deepEqual(open.tasks.map((t: any) => t.id), ["tlist3"]);
  await robin.client.close();
});

test("agentCompletion \"own\" restores the old rule for task_complete and task_drop", async () => {
  const { dir, workspace, paths } = notebook([
    { id: "town01", title: "Mine", owner: "robin" },
    { id: "town02", title: "Mine too", owner: "robin" },
    { id: "tben01", title: "Alex's", owner: "alex" },
    { id: "tpair2", title: "Shared", owner: "pair" },
  ]);
  workspace.agentCompletion = "own";
  const robin = await connect(workspace);
  const before = commits(dir);
  for (const id of ["tben01", "tpair2"]) {
    const owner = id === "tben01" ? "alex" : "pair";
    const complete = await robin.call("task_complete", { id, comment: EVIDENCE });
    assert.equal(complete.error, `This task belongs to ${owner}. Use task_propose_done so Alex can confirm.`, "the old refusal, word for word");
    const drop = await robin.call("task_drop", { id, reason: EVIDENCE });
    assert.equal(drop.error, `This task belongs to ${owner}. Use task_propose_done so Alex can confirm.`);
  }
  assert.equal(commits(dir), before, "nothing saved");
  assert.equal((await robin.call("task_complete", { id: "town01" })).completed.status, "done");
  assert.equal(taskIn(dir, paths.town01).activity.at(-1)!.text, "Completed.");
  assert.equal((await robin.call("task_drop", { id: "town02", reason: "The plan changed last week." })).dropped.status, "cancelled");

  // The tools describe the rule this Relay has.
  const tools = Object.fromEntries((await robin.client.listTools()).tools.map((t) => [t.name, t.description ?? ""]));
  assert.match(tools.task_complete, /^Complete a task you own\./);
  assert.match(tools.task_drop, /you own/);
  assert.doesNotMatch(tools.task_complete, /evidence/);
  assert.equal(robin.client.getInstructions(), instructions({ owner: "Alex", ownerId: "alex" }, "own"));
  await robin.client.close();
});

test("the tools, the instructions and the guide describe the rule of each setting", async () => {
  const { workspace } = notebook([]);
  const robin = await connect(workspace);
  const tools = Object.fromEntries((await robin.client.listTools()).tools.map((t) => [t.name, t.description ?? ""]));
  assert.match(tools.task_complete, /evidence/);
  assert.match(tools.task_complete, /what you saw, where and when/);
  assert.match(tools.task_complete, /task_propose_done/);
  assert.match(tools.task_drop, /no longer matters/);
  assert.match(tools.task_drop, /task_complete/);
  assert.equal(robin.client.getInstructions(), instructions({ owner: "Alex", ownerId: "alex" }), "evidence is the default");
  await robin.client.close();

  for (const config of [{}, { owner: "Alex", ownerId: "alex" }]) {
    const said = instructions(config);
    assert.equal(said, instructions(config, "evidence"));
    assert.ok(said.length < 2000, "short enough that no client cuts it off");
    assert.doesNotMatch(said, /Complete only tasks you own/);
    assert.match(said, /`task_drop`/);
    assert.match(said, /evidence/);
    assert.match(said, /`task_propose_done`/);
    const old = instructions(config, "own");
    assert.ok(old.length < 2000);
    assert.match(old, /Complete only tasks you own\. For anyone else's, use `task_propose_done` with your evidence/);

    const text = guide(config);
    assert.deepEqual(text, guide(config, "evidence"));
    assert.match(text.tools.task_complete, /evidence/);
    assert.match(text.tools.task_drop, /no longer matters/);
    assert.match(text.workflow.at(-1)!, /task_drop/);
    assert.doesNotMatch(text.workflow.at(-1)!, /complete tasks you own/);
    assert.ok(text.rules.some((r) => /what you saw, where and when/.test(r)), "the evidence rule is a rule");
    assert.ok(text.rules.some((r) => /Repeating tasks/.test(r) && /task_drop/.test(r)));
    const strict = guide(config, "own");
    assert.match(strict.workflow.at(-1)!, /complete tasks you own with task_complete/);
    assert.match(strict.tools.task_complete, /^Mark a task you own as done/);
    assert.match(strict.tools.task_drop, /you own/);
    assert.match(strict.tools.tasks_list, /done/);
  }
});

test("relay.config.json's agentCompletion is evidence by default, and anything unknown allows less", () => {
  assert.deepEqual(agentCompletionSetting(undefined), { mode: "evidence" });
  assert.deepEqual(agentCompletionSetting(null), { mode: "evidence" });
  assert.deepEqual(agentCompletionSetting("evidence"), { mode: "evidence" });
  assert.deepEqual(agentCompletionSetting("own"), { mode: "own" });
  for (const value of ["Own", "everything", 1, true, {}]) {
    const setting = agentCompletionSetting(value);
    assert.equal(setting.mode, "own", `${JSON.stringify(value)} falls back to the stricter rule`);
    assert.match(setting.notice ?? "", /agentCompletion/);
    assert.equal(setting.notice!.split("\n").length, 1, "one line for the log");
  }
  assert.equal(closeRule("robin", "robin", "evidence"), "free");
  assert.equal(closeRule("robin", "robin", "own"), "free");
  assert.equal(closeRule("alex", "robin", "evidence"), "evidence");
  assert.equal(closeRule("pair", "robin", "evidence"), "evidence");
  assert.equal(closeRule(undefined, "robin", "evidence"), "evidence");
  assert.equal(closeRule("alex", "robin", "own"), "refused");
  assert.equal(closeRule("pair", "robin", "own"), "refused");
});
