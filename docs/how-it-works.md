# How it works

Swift reads the files and owns the windows. The three views are plain web pages (no framework, no build step) drawn inside them.

```
~/.claude  ~/.codex  ~/.gemini/antigravity
     |         |            |
  one reader per tool: files become simple events
     |         |            |
     +---- Collector ------+
               |
        Store (SQLite, 4 days)
               |
           Snapshot
               |
     Threads   Rooms   Ledge   Menu bar
```

1. **Readers** turn each tool's files into the same few events: turn started, step, helper started or ended, question opened, turn ended. They remember their place in each file and read only what is new.
2. **The collector** watches the folders, runs the readers and fills the store. If one tool can't be read, the others carry on.
3. **The snapshot** is the only thing a view gets. No view knows which tool's files an event came from.

## When is an agent waiting for you?

Most pauses are just finished turns. If each one turned red, you would soon stop looking. So there are three states:

| State | When | Shown as |
|---|---|---|
| Working | A turn is running | Tight thread, character at work |
| **Needs you** | A question or plan approval is open, or the turn ended with a question | Red, loose thread, red mark |
| Your turn | The turn finished without a question | Pale thread, lights out |

- "Ended with a question" means there is a question mark in the last 300 characters of the final message, or a question in the Claude desktop app's next-step box.
- Red clears when you reply, close the session or choose **Not now**.
- "Agents have waited…" counts at most 60 minutes per question, so a night's sleep isn't a nine-hour wait.
- Scripted runs are left out, because nobody is there to answer them.

## Rules the code keeps

- **Never write to a tool's files.** Their databases are opened read-only.
- **Keep no conversation text.** Tests use made-up sessions only.
- **No network.** The pages also carry a content security policy that only allows the app's own files.
- **Session names and questions are treated as untrusted text.** They are never inserted as HTML.
- **Stay light.** The target is under 10% of one processor core while agents work. Nothing is drawn while a view is hidden, and Reduce Motion is respected.

## Where things are

| Folder | What's in it |
|---|---|
| `Sources/LooseEndsCore` | Readers, collector, store and the rules above |
| `Sources/LooseEnds` | The app: windows, strip, menu bar, shortcut |
| `Sources/loose-ends-cli` | A command line tool that lists sessions and waits |
| `Web` | The three views and the pixel art |
| `Tests` | Swift and web tests |

## Known gaps

- A Codex session that dies in the middle of a turn can show as working for up to 30 minutes.
- Sessions in a terminal bring the terminal forward, not the exact tab. Antigravity comes forward without opening the conversation.
- Claude sessions started in VS Code open the Claude desktop app.
- The strip stays on the main display.
