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

1. **Readers** turn each tool's files into the same few events: turn started, step, helper started or ended, question opened, turn ended. They remember their place in each file and read only what is new. The cloud has no files, so its reader compares the list of sessions now with the one before.
2. **The collector** watches the folders, runs the readers and fills the store. If one tool can't be read, the others carry on.
3. **The snapshot** is the only thing a view gets. No view knows which tool's files an event came from.

## When is an agent waiting for you?

Most pauses are just finished turns. If each one turned red, you would soon stop looking. So there are three states:

| State | When | Shown as |
|---|---|---|
| Working | A turn is running, or helpers it started still are | Tight thread, character at work |
| **Needs you** | A question, plan approval or permission prompt is open, or the turn ended with a question | Red, loose thread, red mark |
| Your turn | The turn finished without a question | Pale thread, lights out |

- "Ended with a question" means a sentence in the last 300 characters of the final message ends with a question mark (one inside a link, code or quotation marks doesn't count), or a question in the Claude desktop app's next-step box.
- A permission prompt in a terminal is read from the status file Claude Code keeps for each running session.
- For a cloud session, Claude's own list says how the last turn ended: `need_input`, `blocked` and `waiting` count as a question. It also says when a run failed or is ready for review.
- Red clears when you reply, close the session or choose **Not now**.
- "Agents have waited…" counts at most 60 minutes per question, so a night's sleep isn't a nine-hour wait.
- Scripted runs are left out, because nobody is there to answer them.

## Rules the code keeps

- **Never write to a tool's files.** Their databases are opened read-only.
- **Keep no conversation text.** Tests use made-up sessions only.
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

- A command left running in the background doesn't count as work, because a development server would then never look finished.
- A session that dies in the middle of a turn can show as working for a while: up to 30 minutes for Codex, 2 hours for Antigravity.
- Sessions in a terminal bring the terminal forward, not the exact tab. Antigravity comes forward without opening the conversation.
- A permission prompt in the Claude desktop app, Codex or Antigravity may not be noticed.
- Claude sessions started in VS Code open the Claude desktop app.
- The strip stays on the main display.
- If macOS doesn't report a change in a project folder that was quiet until then, it takes up to a minute to show.
- A turn in the cloud shorter than the time between two looks shows only its end.
- The cloud list is an internal feature of Claude Code and can change without notice.
