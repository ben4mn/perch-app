# The starter notebook

`Starter/notebook` is a small, nearly empty Perch notebook for one person and one or more AI agents. Make your own copy, outside this repository:

```sh
scripts/new-notebook.sh ~/Notebook
```

That copies the files, puts today's date in them, and makes the first Git commit. Then edit the copy. [Working with agents](../Guides/working-with-agents.md) explains why each part is there.

| File | What it is for |
| --- | --- |
| `AGENTS.md` | Your rules for every agent. The Relay's `guide` tool hands the whole file to each agent as `start_here`. |
| `Personal/README.md`, `Work/README.md` | One area each. The `## For agents` section goes out with the guide too. |
| `Personal/Tasks/`, `Work/Tasks/` | One Markdown file per task. A folder with a `Tasks` folder in it is an area. |
| `Now/Status.md` | What is true at the moment, for an agent that starts with no context. |

`2026-01-05` is a stand-in here: the script writes today's date in its place. Text in `<angle brackets>` is for you to fill in.
