# How it works

Swift reads the files and owns the windows. The views are plain web pages (no framework, no build step) drawn inside them.

```
~/.claude  ~/.codex  ~/.gemini/antigravity   claude program (cloud, off by default)
     |         |            |                       |
  one reader per tool: files and lists become simple events
     |         |            |                       |
     +---- Collector ------+-----------------------+
               |
        Store (SQLite, 4 days)
               |
           Snapshot
               |
     List   Rooms   Threads   Ledge   Menu bar
```

1. **Readers** turn each tool's files into the same few events: turn started, step, helper or background command started or ended, question opened, turn ended. They remember their place in each file and read only what is new. The cloud has no files, so its reader compares the list of sessions now with the one before.
2. **The collector** watches the folders, runs the readers and fills the store. If one tool can't be read, the others carry on.
3. **The snapshot** is the only thing a view gets. No view knows which tool's files an event came from.

## When is an agent waiting for you?

Most pauses are just finished turns. If each one turned red, you would soon stop looking. So there are three states:

| State | When | Shown as |
|---|---|---|
| Working | A turn is running, or helpers or commands it started still are | Tight thread, character at work |
| **Needs you** | A question, plan approval or permission prompt is open, or the turn ended with a question | Red, loose thread, red laptop with a question mark |
| Your turn | The turn finished without a question | Pale thread, lights out |

- "Ended with a question" means a sentence in the last 300 characters of the final message ends with a question mark (one inside a link, code or quotation marks doesn't count), or a question in the Claude desktop app's next-step box.
- A permission prompt in a terminal is read from the status file Claude Code keeps for each running session.
- For a cloud session, Claude's own list says how the last turn ended: `need_input`, `blocked` and `waiting` count as a question. It also says when a run failed or is ready for review.
- Red clears when you reply, close the session or choose **Not now**.
- "Agents have waited…" counts at most 60 minutes per question, so a night's sleep isn't a nine-hour wait.
- Scripted runs are left out, because nobody is there to answer them.

## Rules the code keeps

- **Never write to a tool's files.** Their databases are opened read-only.
- **Keep no conversation text.** Questions and the words on a card (`Details`) stay in memory. A command itself is never shown, only the description the agent gave it, because a command can hold a password. Tests use made-up sessions only.
- **No network, unless cloud sessions are on.** Even then the app opens no connection itself. It keeps one `claude` process running and asks it for the list (`ClaudeProgram.swift`). It sends no prompt, and that process saves no session. Turning the switch off stops it.
- **Pages load nothing from outside.** They carry a content security policy that only allows the app's own files.
- **Session names and questions are treated as untrusted text.** They are never inserted as HTML.
- **Stay light.** The target is under 10% of one processor core while agents work. With one agent working, List takes about 1%, Rooms 4% and Threads 6%. Nothing is drawn while a view is hidden, and Reduce Motion is respected.

## Where things are

| Folder | What's in it |
|---|---|
| `Sources/LooseEndsCore` | Readers, collector, store and the rules above |
| `Sources/LooseEnds` | The app: windows, strip, menu bar panel, shortcuts, notifications |
| `Sources/loose-ends-cli` | A command line tool that lists sessions and waits |
| `Web` | The views and the pixel art |
| `Tests` | Swift and web tests |

## Known gaps

- A command that Claude Code left running in the background counts as work until it ends, for two hours at most. One that looks like a server or a watcher (`npm run dev`, `http.server`, `--watch`) doesn't, because the session would then never look finished. This is only known for work on this Mac, not in the cloud.
- Antigravity's list says which conversations are idle, but a few seconds late. It is believed once it has counted every step and your last message has an answer, or after a minute without a new step (`AntigravityReader.swift`).
- A session that dies in the middle of a turn can show as working for a while: up to 30 minutes for Codex, 2 hours for Antigravity.
- Sessions in a terminal bring the terminal forward, not the exact tab. Antigravity comes forward without opening the conversation.
- A permission prompt in the Claude desktop app, Codex or Antigravity may not be noticed.
- Claude sessions started in VS Code open the Claude desktop app.
- The strip stays on the main display.
- If macOS doesn't report a change in a project folder that was quiet until then, it takes up to a minute to show.
- A turn in the cloud shorter than the time between two looks shows only its end.
- Claude's summary of a cloud session is written at certain moments, so **Latest** can be older than what it is doing now.
- The cloud list is an internal feature of Claude Code and can change without notice.
- Claude's list leaves out the sessions of a Claude project (seen with 2.1.355). The Claude app's log names some of them, for example when a thread opens a page beside it, but by no means all (`ClaudeAppLog.swift`). The log is checked every ten seconds. Each id found there that isn't in Claude's list is looked up once with `get_cloud_session`, and followed if it belongs to a project. The rest come from the project's page in the Claude app: a helper app (`Sources/ProjectHelper`) reads its address, title and thread links through Accessibility while the Claude app is in front, and writes them to `project.json` (`ProjectPage.swift`). The page doesn't always link to its sessions, so a project can be known by name alone (`unknown` in `CloudReader.swift`). How it is doing then comes from what the Claude app shows, which the helper writes to `projects.json` every six seconds if it changed and once a minute if not (`ProjectSign.swift`). The sidebar has a word beside a project while its chat runs or has something new, also while the app is in the background, but none for threads at work: it goes blank while they go on. It does say when one is waiting on you. The page lists the threads under headings with a count (seen: Working, Waiting on you, Idle). A thread under Waiting on you may just be unread, so it doesn't turn the project red. The sidebar lists other things in some parts of the app, so a project that is missing there is out of sight, not idle. The words for a question in the sidebar haven't been seen yet and are a guess. It is an app of its own, and `scripts/build.sh` rebuilds it only when its code changes, because macOS ties the permission to the exact build. A followed session is looked up every two minutes at most once it has been quiet for ten, and every half hour once it is too old to show. A project is one row: its chat, which also counts as working while a known thread does, or its first known thread until the chat is known (`shown` in `CloudReader.swift`). It goes by the project's own id from the start, so finding another of its sessions never swaps its character. A thread that works in a linked folder on this Mac is a session in both places. `Collector.snapshot` shows it on the project, matched by the cloud id in `~/.claude/sessions` or in the Claude app's record of the session. If no project claims it within three minutes, it shows by itself. The address of its page is worked out from a tag on its sessions (`projectID` in `Words.swift`).
