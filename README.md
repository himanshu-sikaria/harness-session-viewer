<h1 align="center">Loose Ends</h1>

<p align="center"><b>See what your coding agents are doing, and which one is waiting for you.</b><br>
A small Mac app for Claude Code, Codex and Antigravity.</p>

<p align="center"><img src="docs/images/rooms.gif" alt="Two pixel-art rooms. In one, an agent waves because it is waiting for an answer. In the other, an agent works at the machines with three helpers." width="100%"></p>

You start a few agents, switch to something else, and one of them stops to ask a question. Twenty minutes later it is still waiting. Loose Ends shows all your sessions in one place and makes the waiting ones easy to spot.

It runs entirely on your Mac. It only reads the files these tools already keep, and it makes no network connections.

## Three ways to look

### Threads: where the time went

![Threads view: one line per session. Threads are tight while an agent works and hang loose in red while it waits.](docs/images/threads.png)

One thread per session, over the last 40 minutes or the whole day. It is tight while the agent works, and hangs loose and red while the agent waits for you. Small marks show each step, and branches show helpers (subagents).

### Rooms: what is happening right now

![Rooms view: each session is a small room with a pixel-art character.](docs/images/rooms.png)

Every session gets a room. The character stands at the bookshelf when it is reading, at the machines when it is running commands, at the desk when it is changing files, and at the phone when it is using another app. When it needs you, it comes forward and waves.

### Ledge: a strip along the bottom of your screen

![Ledge: a row of characters at desks along the bottom of the screen. One has a small red mark and an open card with its question.](docs/images/ledge.png)

Up to six characters, always there and mostly still. One that needs you gets a small red mark and a tiny hop every few seconds.

- **Point** at a character to see its question.
- **Click** to go to that session, or to its app where there is no direct link.
- **Drag** a character to where you want it. It stays there.

Session names and questions stay hidden until you point at someone, so nothing private shows while you share your screen.

## Good to know

| | |
|---|---|
| **Control-Option-L** | Hides the strip and the window from anywhere. Press again to bring them back. |
| **Menu bar** | Shows how many sessions need you, and for how long. |
| **Not now** | Clears the red mark until the agent asks something new. |
| **Close** | Takes a session off every view until something new happens in it. The session itself is not touched. |

## Install

You need macOS 14 or later and Apple's command line tools (`xcode-select --install`) with a recent Swift (it was built with 6.3). There are no other dependencies.

Download or clone this repository, open a terminal in its folder, and run:

```bash
bash scripts/build.sh --run
```

The app is built at `build/Loose Ends.app`. Move it to your Applications folder if you want to keep it. To start it with your Mac, choose **Open at Login** in its menu.

You don't need all three tools. Any that aren't installed are skipped.

## Privacy

| | |
|---|---|
| **Reads** | `~/.claude/projects`, `~/.claude/sessions`, `~/.codex`, `~/.gemini/antigravity`, and the Claude desktop app's session list when you click a session. It never writes to them. |
| **Stores** | Session names, folders and event times for the last 4 days, in `~/Library/Application Support/Loose Ends`. |
| **Never stores** | Your conversations. A waiting question is held in memory only. |
| **Sends** | Nothing. |

One exception to know about: Codex names a session after your first message. If you haven't renamed it, up to 80 characters of its first line are stored as the session's name.

## What it can't see

- Claude chats, and Claude Code sessions that run in the cloud. They leave nothing on your Mac to read.
- Permission prompts in Claude Code and Antigravity. Those sessions may show as working while they wait.
- The tools' file formats are undocumented and can change in an update. If one can't be read, the app says so and the others carry on.

It decides that an agent is waiting mostly by whether it ended with a question, so it will sometimes be wrong.

## Work on it

```bash
swift build --build-tests && swift test --skip-build --disable-swift-testing
node --test Tests/web/*.test.mjs     # needs Node.js, for the tests only
python3 scripts/measure.py 30        # processor use of the running app
```

[How it works](docs/how-it-works.md) explains the design and where to find things in the code.

## Remove it

Turn off **Open at Login**, quit the app, delete it, and run:

```bash
rm -r "$HOME/Library/Application Support/Loose Ends"
defaults delete local.loose-ends
```

---

An independent project, not affiliated with Anthropic, OpenAI or Google. Product names belong to their owners. The sessions in the pictures are made up.
