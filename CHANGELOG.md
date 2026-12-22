# Changelog

What changed in each release of Perch, newest first. Perch shows this in Settings, Updates, and each release's notes on GitHub come from its section here.

## 0.3.1 (2026-12-21)

- Agents can close tasks that aren't theirs, yours included, when they say what they saw, where and when. The note shows in the task's log as "Completed: ...". When an agent can't show a task is done, it still asks you in Ready to tick.
- Agents can drop a task that no longer matters with the Relay's new `task_drop`. The task is kept as cancelled, with "Dropped: ..." and the reason in its log. Dropped tasks show in the Done list.
- To keep the old rule, set `"agentCompletion": "own"` in `relay.config.json`. Agents then close only their own tasks.
- Ready to tick has Tick all, which accepts every proposal shown after you confirm the count. A proposal that says a task is no longer needed drops it rather than marking it done.
- You can drop a task from its panel or its row's menu. It closes without being done, shows in Done marked Dropped, and Reopen brings it back. Dropped tasks never count as done, in progress counts or in Insights.
- Completing a task now leaves a "Completed." line in its activity, so its log shows who closed it.
- For anyone building Perch from source: a starter notebook with rules for agents (`scripts/new-notebook.sh`), one command that starts the Relay on your Mac (`scripts/start-relay.sh`), a guide to working with several agents, and a script that counts what you and your agents did without printing a title or a name (`scripts/notebook-stats.py`).

## 0.3.0 (2026-12-16)

- Tasks: a Done view on the Mac and the iPhone (Option-Command-7). Finished tasks come newest first, under Today, Yesterday, Earlier this week, Last week, then a month at a time. Cancelled tasks show, marked. It has a filter, a Reopen button on each task, and it follows the area you picked.
- Today puts Overdue first, open, with its count. A task typed into quick add in Today is due today, so it stays in Today.
- Upcoming ends with a No date group: every open task with no date. Drop a task on it to take its date away. The List has two chips, No date and No labels, remembered on each device. The No date chip lists the same tasks as Upcoming's group.
- A subtask with no date of its own goes with its parent: it sits under its parent in Today, Upcoming and the List, and it isn't counted as "no date".
- The List nests subtasks under their parent in All, as it does in an area. A group's number counts every task in it, so "Overdue 30" matches "30 overdue" at the top. Today and Upcoming nest subtasks the same way.
- The number beside All and each area is now the number of tasks that view shows. Before, it counted every open task in the area, so "Personal 7" could open a Today with three tasks in it. The red dot beside it shows only when something in that list is overdue, so Done and Upcoming have none. Tasks in a Tasks folder further down an area, like `Personal/Projects/Tasks`, count under Personal.
- If a file in a Tasks folder can't be read as a task, the task views say so and list each one with what is wrong. Before, Perch skipped those files without a word.
- Quick add shows what it found as you type (date, time, repeat, area, owner, priority, labels), each as a chip. A chip's x takes those words out. This works in the window, the notch and the iPhone. A date chip says its weekday ("Fri, Dec 25"), and in the notch the chips wrap onto a second line.
- The date popover has a "Type a date" field: "next fri 3pm", "in 2 weeks", "dec 20", "tomorrow". Return sets it, and "no date" takes the date away. Quick add knows more dates too: "20 dec", "1 march 2027", "in 3 months", "this weekend", "noon".
- "Pay rent every month on the 1st" (or the 15th, or "monthly on the 31st") repeats on that day each month, and the first one is the next such day. A short month takes its last day, and the month after goes back to the 31st.
- On a phone, the task views are Today, Upcoming, List, Calendar and More, which holds Done and Ready to tick. The areas' + stays in sight, and on the Mac the bar above the tasks fits without cutting an area in half.
- New Folder, in every New menu and folder menu. An empty folder is kept and syncs to every device. The iPhone no longer deletes the file that keeps an empty folder.
- Move to... on note, board, whiteboard and folder menus, with a folder picker. On the Mac, drag notes and folders onto a folder in the sidebar or a folder list. Links to what moved are updated.
- The Trash. Deleted notes and folders go to the Trash for 30 days. Restore, Delete Forever and Empty Trash each ask first. On the Mac it is at the bottom of the sidebar; on the iPhone, in Settings.
- Moving and the Trash wait for a switch in Settings, Trash and moving. Turn it on once every Mac and the iPhone run this version. Until then, delete is permanent and moving is hidden, as before.
- A note moved on one device and edited on another ends up once, at its new place, with the edit. A note deleted on one device and edited on another keeps the edit where it was.
- Renaming a note to a different case ("plan" to "Plan") works. A title typed as "Plan.md" is saved as "Plan".
- Renaming or moving a note to a title another note already has no longer changes where other links go. A link that meant the other note is written with that note's path and still shows the same words, so it still opens that note. The warning names the other note and says so. New Note picks a name no other note has.
- A link that could mean more than one note asks which one you mean, instead of opening the first.
- `[[Title|text]]` inside a table shows as a link in its cell. Autocomplete writes `\|` inside a table row, so the table reads well everywhere.
- Link Health lists broken links, links that could mean more than one note, and notes with no links in or out. On the Mac it is in the Go menu; on the iPhone, in Settings, More.
- The words "link" and "links" are never underlined as mentions of a note, even when a note has that name.
- Links to a heading, `[[Note#Heading]]`, count as backlinks to that note.
- Creating or opening a note while a task is open closes the task panel. A link inside a task's details opens the note and keeps the task beside it. A task opened from the notch, a `perch://task` link or another app opens beside the note you were reading.
- Back and Forward on the Mac: Go, Back (Command-[) and Go, Forward (Command-]), buttons at the left of the toolbar, and the mouse's side buttons.
- Recent, at the top of Notes on the Mac and the iPhone: what you viewed on this device, and what was edited most recently on any device, agents included. It stays on each device.
- Search is fast. It used to freeze Perch for half a second to a second at every letter. Now it searches in the background a moment after you stop typing, titles first, and shows the first 100 results with a count of the rest.
- Spell check is on by default on the Mac. If you turned it off, it stays off.
- The line between a note's editor and its preview is easier to grab, keeps the right pointer, and no longer stutters while you drag. The same goes for the task panel's edge.
- Perch no longer comes in front of the app you are using after an automatic update, or when you switch apps. Each time Perch brings itself forward, it writes a line to the system log saying why.
- The notch notepad no longer leaves empty daily pages, and text typed just before midnight stays on that day's page.
- Agents: new Relay tools `edit` (change part of a note), `move` (move or rename, with links updated in the same commit, and links that meant another note kept on it), `delete` (to the Trash, never for good, and never tasks) and `links` (where each link in a note goes). `move` and `delete` wait for the same switch.
- Agents: the Relay follows the same link rules as the apps (aliases, links in tables, headings, the note in the same folder first). It refuses text that looks like a password, token or key, naming the kind and the line but never the value. `list` fetches the latest changes first. The Trash and Perch's settings folder are left out of search, lists, tasks and links.

- On the iPhone, a note nobody edited there no longer turns into two copies. When iOS stopped a sync partway, a note that had already arrived looked like an edit made on the phone, and the next change to it from elsewhere became a conflict.
- On the iPhone, a conflict is no longer wrapped in another conflict each time an upload has to be retried.
- The closed notch no longer shows today's counts beside it. On a crowded menu bar they could almost never show, and while they were on, the notch could widen and shrink back by itself whenever the menu bar seemed to leave room for a moment. The Today card in the open notch still has the numbers.
- The notch no longer jumps when Mission Control opens, or when a three-finger swipe up starts and stops. macOS shrinks every window for Mission Control, the notch's too, and the black notch slid down and shrank with it. Now, once the notch is closed and still, Perch draws nothing there (the notch is already black), so there is nothing to move.
- The notch also no longer zooms in when it comes back after a full-screen app.
- "Show today's counts beside the notch" and "Glow gently while something is overdue" are gone from Settings, Notch. The Accessibility button stays: with access, Escape closes the open notch while another app is in front, and a running timer sits beside the notch when there is room.

## 0.2.11 (2026-11-24)

- A page shared from Safari on the iPhone keeps its article when the site won't answer the Relay. Medium, the New York Times and Serious Eats refuse servers, and the card used to hold everything Safari showed, menus and footer too. Now the share sends the page itself, and the Relay reads the article out of it: clean text, the title, who wrote it, the site and its picture.
- The same happens when the site gives the Relay a paywall or a sign-in page with much less than Safari showed.
- Safari's copy of the page is used only to fill the card, then deleted. A page over 2 million characters isn't sent, and the clip goes as before.

## 0.2.10 (2026-11-24)

- A clip card opens with a link preview: the page's picture, its title, who wrote it, the site and the link, then your note. The picture loads when you open the card and isn't kept in the notebook. If it can't load, the card shows without it.
- Only clip cards show pictures from the web this way. A note can't make the preview load a picture just by naming one in its properties.
- Threads and Instagram clips get the post's own picture, not the author's profile picture. Their picture links stop working after a few days, so the Relay keeps a small copy (at most 600 pixels wide) and Perch shows that.
- Clips from X, Bluesky, Reddit, YouTube and Instagram keep the post's whole text, its author and its date. A thread on X or Bluesky keeps the author's own posts that follow, in order. If a site won't answer, the clip keeps what the page shows and says why.

## 0.2.9 (2026-11-24)

- Clips, first part: save a post, page, photo or file to Perch from the iPhone's share sheet, or from the notch on the Mac with Save to Perch. Clips go to the Relay, which keeps them as cards agents can search.
- Typing a new name in a note's title and then clicking into the text, the sidebar or another note didn't rename the note. The title showed the new name; the file kept the old one. Now it renames, and a name that can't be used (taken, or with a slash) goes back to the real name with a message.
- Typing straight after renaming a note was lost. Rename… from the sidebar, a folder or the note's menu left the keyboard with the note's old editor, which no longer saved, and then with nothing. Now the keyboard goes back to the note under its new name.
- Other apps can open a task in Perch on the Mac with a `perch://task/<id>` link, and today's tasks with `perch://today`, as the iPhone's widgets already do. The link brings back Perch's window, or opens it from the notch. A link to a task that isn't in the notebook does nothing.

## 0.2.8 (2026-11-16)

- Pasting from Chrome, Edge, Slack, Teams, Google Docs, VS Code and other apps built on Chrome put nothing in the note. Their copies start with a tag Perch read as the start of something to remove, and it removed the rest.
- A new note now always has the keyboard. Sometimes it didn't: the note was built twice as editing started, or its editor asked for the keyboard a moment before it was on screen. Typing or Cmd+V right after making the note then went nowhere.
- Paste anything into a note. A web page, Google Docs, Word, Outlook, Apple Notes, Gmail, Slack or Confluence becomes clean Markdown: headings, bold and italic, links, nested and numbered lists, task boxes, quotes and code blocks.
- Tables from Excel, Numbers, Google Sheets, Confluence and web pages paste as Markdown tables, lined up and with their columns' alignment, instead of loose text. A copy that carries both the cells and a picture of them pastes the cells.
- Markdown you copy (from a code editor, or a chat app's Copy button) pastes exactly as it was written.
- Paste a screenshot, a copied image or a picture file from Finder and it is saved beside the note and shown in it. Other files from Finder are attached as links. Photos lose their GPS location, and HEIC photos become JPEG, so every app can show them. Files over 50 MB are not added.
- Paste a web address over selected words to make them a link. Edit, Paste and Match Style (Option-Shift-Command-V) pastes plain text with no conversion.
- Tables, lists and headings pasted in the middle of a line start on a line of their own.
- Task details and a board card's details paste the same way as notes. Task details also take pictures.
- Copy, Cut, Paste, Select All and Undo work in the notch while another app is in front. Before, the keys did nothing there or typed the letter.
- Undo stays in the note you are in. Every note's editor shared the window's undo history, and in testing Undo after a Cut crashed Perch, reaching an editor that had closed.
- The note's title while editing is as wide as its name, with no empty box around it. Hover shows a pencil, typing shows an outline, and Return renames the note and puts you back in the text.
- The selected item in the Tasks and Notes switch and in the Today, Upcoming and List bar is a raised button with no outline. Secondary buttons, such as Keep open and Done, are soft filled buttons instead of outlined boxes.
- Hovering over the notch could do nothing until you switched apps. It now recovers by itself.
- Clips keeps nothing longer than 24 hours. Its pane groups clips by time, filters them by kind, and shows pictures of screenshots and files.
- Perch asks for the Keychain once at most, and only when it needs a secret. The first launch of this version may ask twice, to move what earlier versions saved. Choose Always Allow.
- A quieter app icon.

## 0.2.7 (2026-11-11)

- Rename a note from the sidebar or a folder: right-click it and choose Rename. Links to it update, the same as before.
- While editing a note, its title in the title bar is a text field. Click it, type the new name and press Return (or click away). Esc puts the old name back.
- Renaming a note that is open keeps anything typed in the last moment, and the note stays in the editor under its new name.

## 0.2.6 (2026-11-11)

- Tabs and split view, to try out. Turn on Tabs and split view in Settings, Experimental on the Mac (Settings, Features on the iPhone). The main pane gets a strip of tabs, each with its own back and forward, and can show two places side by side or one above the other. Command-T opens a tab, Command-click opens something in a new tab and Option-Command-click opens it in the other pane. With the setting off, Perch works as before.
- On an open folding iPhone the same tabs and panes sit above the content; folding it shows the tab you were in.
- A note you close no longer stays in memory, and a note's page that has been out of sight for half a minute lets go of what it drew and draws it again when you come back.
- A picture that can't be loaded and stands as a block of its own (an HTML image, or a picture with a caption) keeps its "Missing image" note while you edit elsewhere in the note. Before, the next keystroke turned it back into a broken picture.

## 0.2.5 (2026-11-11)

- Tidy Table, in the editor's table menu and Format, Table (Control-Command-T): pads every cell so a table's columns line up in the editor, keeping each column's alignment. Short rows get empty cells, nothing is dropped, and the caret stays in its cell.
- A task's panel scrolls with the pointer anywhere over it. Over the details it didn't, so the subtasks and activity below were out of reach.
- Perch updates itself on the Mac: it looks every few hours as well as at launch, downloads a new version in the background, and moves to it when you haven't used it for a minute or when you quit it. Settings, Updates turns this off. (From this version on; 0.2.4 and earlier still ask once.)
- Releases can go to TestFlight for the iPhone by themselves, with a GitHub workflow and an App Store Connect key (see TESTING.md, Releasing).

## 0.2.4 (2026-11-11)

- A task's panel on the Mac no longer closes by itself. It is now Perch's own column beside the list or note, shown exactly while a task is selected; drag its left edge to change its width.
- The preview keeps up while you type: it redraws about eight times a second instead of waiting for you to stop, and less often in a very long note so it never falls behind.
- Typing in a long note no longer stutters. Each keystroke used to compare the whole note three times and count its lines one character at a time; in a very long note a keystroke went from about 120 ms to under 30.
- Bold, strike-through and highlight that end in punctuation right before a word now show as intended, as in `**Label:**Text`, including in tables. Underscores keep the strict rule, so `snake_case_names` stay as they are.

## 0.2.3 (2026-11-11)

- Esc, or the X, on a task's panel closes only the panel. Before, it could close the whole main window.
- Cmd+W closes an open task panel first. With no panel open it closes the window, as before.
- The top of the window and the edges around the sidebar take the theme's background instead of the system's grey (macOS 15 and later).
- Notes show when each was created and last edited, from the notebook's Git history, and folders sort and filter by those dates.
- The iPhone no longer hangs on Notes, the task filters or Ready to tick on iOS 27.1: those screens always use their stacked layout there.

## 0.2.2 (2026-11-10)

- Settings, Agents shows whether Perch is connected to the Relay: Connected with how many agents are working, or why not (token refused, Relay not answering, or an error code). The button says Reconnect once connected.
- A pasted app token loses the line break copied from its file. The Relay refused a token with one, and Connect seemed to do nothing.

## 0.2.1 (2026-11-10)

- A calmer Notes bar: folder chips without grey fills, a count only on the folder you're in, and the folders inside it as plain tabs with a line under the current one.
- A bar with more folders than fit fades at its edge instead of cutting a name in half.
- A top-level folder no longer repeats its name in a path above the title.
- Ready to tick says who asked and how long ago, whether they think the task is done or no longer needed, and why. The buttons say what they do: Mark done or Close task, and Keep open.
- The notch explains Ready to tick in one line (agents ask you before closing a task) and shows one proposal at a time, with a link to the rest.
- Click the agent on a proposal, or an agent working in the notch, to open the Claude or Codex session it was in. A task's page also says what the agent was doing when it asked.
- The Relay records when each proposal was made, from which session, and the agent's status at the time. Proposals made before this release have no link.

## 0.2.0 (2026-11-10)

- Sign in with GitHub on the Mac, then clone a notebook from GitHub or open a Git repository already on the Mac.
- A notebook cloned in Perch syncs as your GitHub account and commits with your GitHub noreply address.
- The notch's Agents card shows what Claude and your other agents did last when nobody is working, each with its own mark.
- Hovering the notch is steadier: the same target over every app, the panel closes when you move away, clicks beside it reach the app underneath, and it doesn't reopen right after you close it.
- Mission Control works again. The notch steps aside while Mission Control is showing, instead of leaving an empty desktop.
- Clicking Perch in the Dock brings back one window, never two.
- Editing with the preview beside: lines sit level on both sides, and scrolling either side moves the other.
- New task in every New menu, and File, New Task (Shift-Command-N), adds to the area of the folder you're in.
- Settings, Updates: Perch checks GitHub for a newer release when it opens, installs it for you, and shows this changelog.
- Agents learn how Perch works from the Relay's guide tool, and the Relay's bridge can read its token from a private file.

## 0.1.0 (2026-11-09)

- The first build: notes and tasks over a private notebook repository in NotesHub's formats, with a Todoist import.
- The Mac app with the notch (today's tasks, notepad, week, focus timer, clips, reminders and agents) and themes.
- The iPhone app with GitHub sync, widgets, a Live Activity, share capture and the wide layout for the Duo.
- The Perch Relay, an MCP server that lets AI agents work in the notebook beside you.
