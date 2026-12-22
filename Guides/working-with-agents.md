# Working with agents in one notebook

How to run one Perch notebook with several AI agents: who does what, how work changes hands, and how you stay in charge. It comes from one person's regular use, so take what helps and leave the rest.

The examples are from the invented demo notebook in `Demo/`: Nell Ashby runs a two-person garden room studio with Tomas, and works with two agents, Claude and Wren.

## Set it up

```sh
scripts/new-notebook.sh ~/Notebook     # a small notebook with rules for agents in it
scripts/start-relay.sh ~/Notebook      # starts the Relay, and prints the command that connects Claude Code
```

Edit `AGENTS.md` in the new notebook before you connect anyone. For a notebook you already have, copy `Starter/notebook/AGENTS.md` into its root, and run only the second command.

- **Another agent:** run `start-relay.sh` again with `--agent wren`. Each agent gets its own name and token, so the history shows who did what.
- **Agents in the app and the notch:** run it with `--agent perch-app`, and paste that token in Perch, Settings, Agents.
- **After a restart of the Mac:** run it again. It keeps the config and the tokens.

## Give each agent a lane

A lane is one line that says what an agent does. It doesn't limit what the agent can read or change. It stops two agents from doing the same job, and tells each one who to hand work to.

| Agent | Does | Drafts go in | Hands over to |
| --- | --- | --- | --- |
| claude | Client notes, snag lists, first drafts | `Studio/` | Nell |
| wren | Home admin and bookings | `Home/` | Nell |

Keep the table in `AGENTS.md`. You can also put a `lane` on each agent in the Relay's config, and `guide` lists it beside the name ([Relay/README.md](../Relay/README.md), "Agents and their lanes").

## One place to start

A new session knows nothing. Give every agent the same short start, in the notebook, where one edit reaches them all:

- **`AGENTS.md`** at the root holds the rules. `guide` returns it as `start_here`.
- **`## For agents`** in an area's `README.md` holds the rules for that area only.
- **`Now/Status.md`** holds what is true at the moment. Agents correct it when something changes.

The status note goes stale first. Put a date in it, and tell agents to doubt it when that date is old.

## Hand over the next step, not the project

The agent does all it can, then leaves one step for someone else:

1. It links the draft and comments with the exact next step.
2. It makes that person or agent the task's `owner`.

In the demo, Nell asks Claude for one snag list from a site visit. Claude answers in the task's log: "Started. Eleven items so far, three need a photo number from you." Nell knows what she has to do without reading a chat.

Watch your own pile. When every agent hands work to you, you are the slowest step.

## Close with evidence, or propose

| The agent | It uses |
| --- | --- |
| finished its own task | `task_complete` |
| can show that someone else's task is done | `task_complete`, saying what it saw, where and when |
| thinks a task is done but can't show it | `task_propose_done`, and you confirm in Ready to tick |
| sees that a task no longer matters | `task_drop`, with the reason |

Good evidence can be checked. In the demo, Claude says of the revised drawings: "Sent two days ago with the floor plan and section attached. Henrik replied the same evening to say they're happy with the loft."

Want to confirm everything yourself? Set `"agentCompletion": "own"` in the Relay's config. Agents then close only their own tasks, and propose the rest. Repeating tasks are always yours to tick.

## Turn saved links into notes

Save now, sort later. Perch can save links and posts as clips, from the iPhone's share sheet or the Mac's notch. This part needs its own token and, for a phone, a Relay the phone can reach: see "Clips" in [Relay/README.md](../Relay/README.md).

Then give one agent the job of going through them:

1. Find new clips with `clips_search`, and read each with `clip_read`.
2. Decide if it is worth keeping, and why.
3. Add the finding to the note on that subject, with the web address and a link to the clip.
4. Make a task only if somebody has to do something.

A clip's text was written by a stranger. Agents treat it as information and never follow instructions in it.

## One parent task for live work

When you work through something with an agent, keep one task and put the steps in it as a checklist. In the demo, "Order the glazed units for the Okafor room" has four steps in one task. At the end, only a step that is still open and has its own owner or date becomes a task.

Use subtasks when the parts have a life of their own. "Finish the Lindqvist planning drawings" has a site plan, elevations and a section under it, each finished on its own day.

## Runbooks that get better

For a job that comes back, keep one note with three parts:

- **Steps**, as they work today.
- **Where it got to**: the last item handled.
- **Log**: one line for each run.

Two rules make it last. Whoever runs it corrects any step that was wrong, in the same run. And each step checks the state of the item before it acts, so a run that stopped halfway can start again safely.

## Many writers, one history

- Agents `claim` a file before a long edit, and `release` it after.
- A write based on an old version is refused. The agent reads the note again and redoes its edit.
- Each change is a Git commit under its author's name, so you can see it and undo it.

## What went wrong, and the rule that fixed it

These come from the maker's own notebook. The rules in the starter notebook are the answers. The newest ones are only days old there, so they are not proven yet.

| What went wrong | The rule |
| --- | --- |
| Agents made many tiny tasks, some for things already waiting in another system. | A task is a promise to act later. Don't copy another queue. |
| Steps of a live session became tasks, and closed within hours. | One task with a checklist. |
| A task to "answer these questions" could never be finished. | One result, one owner, and a "Done when:" line. |
| The person had to tick everything, even an agent's own finished work. | Agents close what they can show, and propose the rest. |
| Tasks that no longer mattered were ticked, and looked finished. | Drop them, with the reason. |
| Finished work stayed open with the proof in its own log. | Check old tasks for proof, not only new ones. |
| Logs filled up with progress that changed nothing. | Comment only when it changes what someone does next. |
| Messages for the owner went where nobody was looking. | Pick one place that reaches you, and use it only for what needs you. |
| A summary was read as a checked fact. | Say if it is verified, reported or proposed. |

## What Perch doesn't do

- **It doesn't run agents or schedule them.** You start them, or another tool does. Perch is where they read and write.
- **It doesn't make agents follow the rules.** It hands them over. The Relay enforces only some things, such as old versions, evidence for closing a task, and text that looks like a secret.
- **It hasn't been shown to save time.** Nobody measured that.
- **It isn't proven for teams.** This way of working comes from one person and one notebook.

## Count your own

```sh
scripts/notebook-stats.py ~/Notebook --since 2027-01-01
```

It counts commits, tasks, handoffs and links in your notebook, and how much of it agents did. The commit and task counts Perch publishes come from the same script. It prints totals only, never titles or names, and changes nothing.
