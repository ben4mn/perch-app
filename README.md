# Perch: Mac notes and tasks your AI agents can share

One notebook for you, Claude Code, Codex and any other MCP agent: plain Markdown files in a Git repository
you own, in a Mac app that lives in the notch.

![Claude asks from the notch whether "Renew the parking permit" is done. Then the notch opens on today's tasks, a notepad, and the agents at work in the notebook.](https://ben4mn.github.io/perch-app/media/agents.gif)

If you run more than one agent, you know the gap: a new session knows little of the last one, and what one
agent learned often stays in its own chat. Perch gives them the notebook you already use. They read the same
notes, work from the same task list, and leave their results where you and the next agent will find them.

- **Every agent has its own name.** Each change it makes is a Git commit under that name, so you can see
  who did what and undo it.
- **Agents stay out of each other's way.** An agent can claim a file while it works on it. A write based on
  an old version is refused.
- **You keep the last word.** An agent closes a task of yours only when it can say what it saw. When
  it can't, it proposes, and you tick it. You can reopen anything.
- **It is a real app without any AI.** Notes, tasks, boards and the notch work on their own.

Start with the [quickstart](#quickstart), [see it moving](https://ben4mn.github.io/perch-app/), or read
[how to work with agents](Guides/working-with-agents.md).

You build Perch from source: there is no download yet. It is a personal project, and
its maker's own notebook has run on it, agents included, since November 2026.

## What it looks like in use

These come from the demo notebook in `Demo/`. Nell, who runs a two-person garden room studio, is invented,
and so is everyone else in it.

**The task that was already done.** Nell's list says "Renew the parking permit". Claude, going through the
week's home admin, finds the confirmation and proposes the task as done: "The confirmation email arrived two
days ago. The new permit runs to next November and the paper copy is on its way." The question hangs under
the notch. Nell clicks **Mark done**.

**The handoff.** Nell makes Claude the owner of "Collate the snag list from the Okafor site visit" and
writes what she wants: one list, grouped by trade. Claude works from the site visit note and answers in the
task's log: "Started. Eleven items so far, three need a photo number from you." Nell knows what is left
for her without opening a chat.

**The task that stopped mattering.** "Find a date for the Pell site visit" is still open, but Rosa Pell
came by the workshop and measured up there. Claude proposes closing it and says why. It ends as dropped, not
as done, so the record stays true.

**Two agents, one notebook.** Claude is in the Okafor garden room note while a second agent, Wren, checks
the week's home admin. The open notch shows both, and what each one is doing.

## Six weeks in one real notebook

These are counts from the maker's own notebook, from 10 November to 21 December 2026:

| | |
| --- | --- |
| Commits made by agents | 1,087 of 1,325 (82%), by five agent identities |
| Tasks tracked | 130, with 82 completed. Imported tasks are left out. |
| Proposed as done by an agent, then confirmed by the person | 39 of those 82 |

Read them for what they are. Commits are saves, not effort. Merges and the service that files saved links
are left out. Nobody measured time saved, and this is one person and one notebook, not a study. What the
numbers do show is that a person and several agents can write in the same notebook for weeks, with each
change saved under a name.

For most of those weeks an agent could not close a task it didn't own, so it proposed and the person
confirmed. Closing with evidence came near the end.

It took some learning. Agents first made far too many small tasks, so the notebook's rules now say when a
task is worth making. [The guide](Guides/working-with-agents.md) has the rules worth copying.

Count your own notebook the same way. The script prints totals only, never a title or a name:

```sh
scripts/notebook-stats.py <notebook folder> --since 2026-11-10
```

## How agents work in it

Agents connect to the **Perch Relay**, a small MCP server that you run on your own Mac or server. It works on
its own Git clone of the notebook.

1. **Start here.** An agent's first call is `guide`. It returns how the notebook is laid out, plus the rules
   you wrote in the notebook's own `AGENTS.md`.
2. **Lanes.** Give each agent a line saying what it is for. Every agent sees the others and their lanes, so it
   knows who to hand work to.
3. **Claims.** `claim` marks a file as in use, for up to two hours. Other agents' writes to it are refused
   until it is released or the claim runs out.
4. **Handoffs.** A task has one owner, a person or an agent. To hand it on, change the owner and write the
   next step in its log.
5. **Close with evidence, or propose.** An agent closes its own tasks as it finishes them. It closes anyone
   else's only if it can say what it saw, where and when. That goes in the task's log. When it can't show it, it proposes the task as done with
   its reason, and the task waits in **Ready to tick** until you confirm it or keep it open. A task that no
   longer matters is dropped with a reason, not marked done.
6. **Commits by name.** Every change is a commit by the agent that made it.

You can reopen anything an agent closed. If you would rather confirm every task that isn't the agent's own,
set `"agentCompletion": "own"` in the Relay's config.

[Guides/working-with-agents.md](Guides/working-with-agents.md) is the practical guide.
[Relay/README.md](Relay/README.md) has every tool, the config and how to run it on a server.

## Quickstart

You need:

- a Mac with Apple silicon and macOS 14 or later
- Xcode 27
- XcodeGen, which makes the Xcode project from `project.yml`: `brew install xcodegen`
- Node.js 22.13 or later, for the Relay and for rebuilding the page that draws notes

You don't need an Apple developer account. The Mac app is signed to run on the Mac that built it.

**1. Build Perch.** This puts it in `~/Applications/Perch.app` and opens it. The first build takes a few minutes.

```sh
git clone https://github.com/ben4mn/perch-app.git perch
cd perch
scripts/build-mac.sh
```

**2. Make a notebook**, from the starter in [Starter/notebook/](Starter/notebook/). It comes with a start-here
page for agents.

```sh
scripts/new-notebook.sh ~/Notebook
```

In Perch, choose **Open a notebook folder** and pick it. A folder of Markdown you already have works too;
the Relay needs it to be a Git repository.

**3. Let an agent in.** This builds and starts the Relay on your Mac, and prints the `claude mcp add` command
to run.

```sh
scripts/start-relay.sh ~/Notebook --agent claude-code
```

Then ask Claude Code: "Read the guide in Perch, then tell me what is due today." To see your agents in the
notch, run it again with `--agent perch-app` and paste that token in Perch, Settings, Agents. Codex and Claude Desktop
connect through the bridge in `Relay/bridge/`; see [Relay/README.md](Relay/README.md).

If `~/Applications` already has a different build of Perch, the build script stops and changes nothing. Run
`scripts/build-mac.sh --replace` to put this one there instead.

### Or look around the demo first

This writes a copy of the demo notebook with its dates moved, so that its "today" is today:

```sh
scripts/demo-notebook.sh ~/Perch-Demo
```

Open `~/Perch-Demo` in Perch. It opens without sync; run `git init` in it first if you want Perch to commit as
you go. Its tasks are yours (`owner: me`, the default owner); a build with another `PERCH_OWNER_ID` takes
`--owner <id>`. [Demo/README.md](Demo/README.md) says what is in it.

### Or let Claude Code do it

Clone the repository, open the folder in Claude Code, and ask it to build and run Perch. It reads
[CLAUDE.md](CLAUDE.md) and [AGENTS.md](AGENTS.md), which carry the build and test commands, a map of the code
and the project's rules. Ask it for a change the same way.

## What the app does

![Tasks in Perch: Today, Upcoming, List, Calendar and Board](https://ben4mn.github.io/perch-app/media/tasks.gif)

**The notch.** Move the pointer to it and it opens on today's tasks, a notepad, and what your agents are
doing. It also holds the week, your progress, and the last day of your clipboard. Option-N adds a task from
any app. Closed, it stays out of the way.

**Tasks.** Each task is a Markdown file in an area's `Tasks` folder (`Personal/Tasks/`, say).

- Today, Upcoming, List, Calendar, Board and Done. Today puts what is overdue first.
- Quick add reads `Call the vet tomorrow 5pm #Personal` and shows the date, time and area it found, so you
  can take one out. `Pay rent every month on the 1st` repeats.
- Subtasks, labels, priorities, deadlines, reminders and a log on every task.
- New in 0.3.1: **Tick all** accepts every proposal in Ready to tick at once, and
  **Drop** closes a task that no longer matters without calling it done. Reopen brings either back.

**Notes.** Markdown files, drawn with tables, code, math, Mermaid diagrams and ABC music.

- `[[Title]]` links one note to another. Rename or move a note and its links follow. Link Health lists the
  broken ones.
- Search covers the whole notebook without holding up your typing. Recent shows what you opened and what was
  edited last, by agents too.
- Paste from a web page, a document or a spreadsheet and it becomes clean Markdown.
- Deleted notes can go to a Trash for 30 days. The Trash and moving notes wait for a switch in Settings,
  which you turn on once all your devices run 0.3.0 or later.

**Boards and whiteboards** (`.kanban.md` and `.excalidraw.svg`) use NotesHub's formats, so NotesHub can open the
same notebook.

**Sync.** In a Git repository, Perch commits, pulls and pushes about once a minute, with the Git login that
folder already uses. Any other folder works too, without sync.

[CHANGELOG.md](CHANGELOG.md) has everything, release by release.

![Notes in Perch: a client note with a drawing and tables, a note beside its preview, a tune and a whiteboard](https://ben4mn.github.io/perch-app/media/notes.gif)

## Questions

**How do I share memory between Claude Code and Codex?**
Connect both to the same Relay, each with its own token and name. They then read and write the same notes and
tasks. What one writes down, the other can find.

**Is this automatic memory for Claude Code?**
No. Perch doesn't record your sessions. Agents write what is worth keeping, in notes you can read and correct.

**Does Perch run or schedule my agents?**
No. Your own tools run them. Perch is where they read and write.

**Can an agent delete my notes?**
Not for good. The Relay's `delete` moves a note to the Trash, and only after you turn the Trash on. Every
change is a commit, so it can be undone. The Relay also refuses text that looks like a password or a key.

**Where are my notes?**
In your folder, on your Mac. If that folder is a Git repository with a remote, they are there too. There is no
Perch account and no hosted Perch service. An agent sees what it reads, so its own provider's terms apply to
that.

**Does it work without AI, or without a notch?**
Yes to both. The Relay is optional. On a screen without a notch, Perch opens from the top edge, and the window
does everything else.

**Is there a download, or a Windows version?**
Neither. Perch is for the Mac, built from source.

**Does it work for a team?**
It was made for one person and their agents. Nobody has tested it with a team.

## Sign in with your own GitHub App (optional)

A build from source has no GitHub sign-in. It opens a folder on your Mac, and syncs it with Git if it is
a repository. To clone notebooks from GitHub inside Perch and sign in once for sync, make a GitHub App of
your own:

1. On GitHub, open Settings, Developer settings, GitHub Apps, and choose New GitHub App.
2. Give it a name and a homepage address, turn on Enable Device Flow, and turn off the webhook.
3. Under Repository permissions, give Contents read and write access.
4. Create it, then install it on the repository that holds your notes.
5. Make a file `Config/Private.xcconfig` with the App's client ID and your own bundle identifier prefix:

   ```
   PERCH_BUNDLE_ID_PREFIX = com.yourname
   PERCH_GITHUB_CLIENT_ID = <the App's client ID>
   ```

6. Build again. Perch now asks you to sign in with GitHub first, and offers Clone from GitHub.

`Config/Perch.xcconfig` lists every value a build can set, including signing with your own Apple team
and an update source for the Mac app. `Config/Private.xcconfig` is in `.gitignore`, so it stays on your
Mac.

## The iPhone app

The iPhone app builds and runs in the simulator (see AGENTS.md). It syncs with a GitHub repository
directly, with a fine-grained token that can read and write that repository's contents. To install it on
a phone you need your own Apple team in `Config/Private.xcconfig`. With a Relay the phone can reach, its share
sheet saves links, text and pictures into the notebook, where agents can search them. It is less finished than
the Mac app.

## Status

- This is a personal project. It was made for one person's notebook and is shared as it is.
- There are no ready-made downloads, and nothing is notarized. Build it from source.
- The Mac app comes first. The iPhone app works, with fewer features and less polish.
- Changes are made in a private working copy and brought across to this repository by the maintainer.
  [CONTRIBUTING.md](CONTRIBUTING.md) says how to propose one.
- Perch is under the MIT license ([LICENSE](LICENSE)). The code and fonts it bundles from others are
  listed in [THIRD-PARTY.md](THIRD-PARTY.md).
