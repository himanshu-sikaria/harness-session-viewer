<h1 align="center">Loose Ends</h1>

<p align="center"><b>See what your coding agents are doing, and which one is waiting for you.</b><br>
A small Mac app for Claude Code, Codex and Antigravity.</p>

<p align="center"><img src="docs/images/rooms.gif" alt="Two pixel-art rooms. In one, an agent waves because it is waiting for an answer. In the other, an agent works at the machines with three helpers." width="100%"></p>

You start a few agents, switch to something else, and one of them stops to ask a question. Twenty minutes later it is still waiting. Loose Ends shows all your sessions in one place and makes the waiting ones easy to spot.

It runs entirely on your Mac. It only reads the files these tools already keep, and it makes no network connections. The one exception is [cloud sessions](#cloud-sessions), which are off until you turn them on.

## Four ways to look

### List: who needs you, at a glance

![List view: sessions grouped under Needs you, Working and Finished. The waiting one shows its question with Answer and Not now buttons.](docs/images/list.png)

One line per session, with the ones that need you on top. Each line shows what the agent is doing, its folder, and how many steps of its plan are done if it keeps a list. Nothing here moves.

<img src="docs/images/panel.png" alt="The same list in a small dark panel under the menu bar icon." width="380" align="right">

**The same list drops down from the menu bar**, so you can jump to a question or tidy up without opening the window. You still answer in the tool itself. Click the icon to open it, and press Escape or click elsewhere to close it.

The app follows your Mac's light or dark look.

<br clear="right">

### Rooms: what is happening right now

![Rooms view: each session is a small room with a pixel-art character.](docs/images/rooms.png)

Every session gets a room. The character stands at the bookshelf when it is reading, at the machines when it is running commands, at the desk when it is changing files, and at the phone when it is using another app. When it needs you, it comes forward and waves.

### Threads: where the time went

![Threads view: one line per session. Threads are tight while an agent works and hang loose in red while it waits.](docs/images/threads.png)

One thread per session, over the last 40 minutes or the whole day. It is tight while the agent works, and hangs loose and red while the agent waits for you. Small marks show each step, and branches show helpers (subagents).

### Ledge: a strip along the bottom of your screen

![Ledge: a row of characters at desks along the bottom of the screen. One has a red laptop, a question mark by its head and an open card with its question.](docs/images/ledge.png)

Up to six characters, always there and mostly still. One that needs you has a red laptop and a small question mark by its head, and gives a tiny hop every few seconds.

- **Point** at a character to see its question.
- **Click** to go to that session, or to its app where there is no direct link.
- **Drag** a character to where you want it. It stays there.

Session names and questions stay hidden until you point at someone, so nothing private shows while you share your screen.

Point at someone and a card tells you more:

- **Now** and **Next**: the steps on the agent's own list, in Claude Code and Codex.
- **Latest**: the last thing it did or said, in its own words.
- **Helper** or **Thread**: what works under it, and for a project's threads how each is doing.
- Below that, the folder, branch, model and how long it has been at it, as far as the tool says.

## Good to know

| | |
|---|---|
| **Control-Option-L** | Hides the strip and the window from anywhere. Press again to bring them back. |
| **Control-Option-J** | Goes straight to the session that has waited longest. Press again within a minute for the next one. If nobody is waiting, it opens the list. |
| **In the list** | Arrow keys or Tab to move, Return to open, **N** for Not now, **X** for Close. |
| **Menu bar** | Shows how many sessions need you, and for how long. Click it for the list, or right-click for the settings. |
| **Notify When One Needs Me** | A silent notification with the session's name, ten seconds after it starts to wait. Off until you turn it on in the settings menu. |
| **Not now** | Clears the red until the agent asks something new. |
| **Close** | Takes a session off every view until something new happens in it. The session itself is not touched. |

### Cloud sessions

Claude Code sessions that run in the cloud can stand next to the ones on your Mac, with a small cloud to tell them apart. Choose **Show Cloud Sessions** in the settings menu. You need Claude Code installed and signed in. Its sign-in is separate from the Claude app's: `claude auth status` shows it, and `claude auth login` signs in.

- Click one to open it in the Claude app, or in your browser if you don't have the app.
- You see whether it is working, finished or waiting for you, and the latest summary Claude gives of it, but not each step.
- The list is refreshed every 5 to 30 seconds while something is going on, most often when one waits for you, and every 2 minutes otherwise.
- A session you archive or delete there leaves here too.
- Remote Control sessions are left out, because they run on a computer and not in the cloud.
- Claude projects are left out of Claude's list. Loose Ends finds them when you open them. See below.

**Claude projects.** A project shows as one character, and its threads don't get their own: point at it to see how each one is doing. A click opens the project's page in the Claude app. It works for as long as its chat or any thread known here does, and it turns red when its chat has a question for you or a thread needs your permission.

- **How it is found.** Choose **Find Claude Projects** in the settings menu. macOS asks once whether **Loose Ends Projects** may use Accessibility. From then on, opening a project in the Claude app is enough: Loose Ends takes its name from the page.
- **What that permission means.** Accessibility lets an app read and control other apps. This small helper only uses it on the Claude app. While a project is open in front of you, it reads the address, title and links to its threads. While that app runs, also in the background, it reads the word its sidebar shows beside the projects you have opened, such as "Running", and how many threads the open project lists under each heading, such as "Working". It keeps no messages and controls nothing. Its whole code is [one short file](Sources/ProjectHelper/main.swift).
- **How it is doing.** Claude's list says nothing about a project, so Loose Ends goes by what the Claude app shows. The sidebar tells whether the project's chat works or has something new, on every screen that lists your projects. Only the project's own page tells about its threads. So when the chat is done and that page isn't open, the project says **Answered, threads may still work** instead of **Finished**. Once it has been out of sight for a while, it says when it was last seen working. Where a session of the project is known, Claude's own answer about it counts too.
- **When it can't be read.** The Claude app's window may be on another desktop, but its sidebar has to list your projects. Next to an ordinary chat it doesn't. After five minutes a working project then says when it was **last seen working**.
- **After an update of the helper,** macOS may keep the old permission and ignore the new one. Remove **Loose Ends Projects** from the Accessibility list in System Settings, then choose **Find Claude Projects** again.
- **Work in a folder on this Mac.** A project with a linked folder can run its threads here. That work shows on the project too, with what it is doing right now, and gets no character of its own while cloud sessions are on.
- **Without the permission,** a project shows only once the log names one of its sessions, under the name of its first known thread.
- **Until its chat is known,** a question in any thread turns the project red.

If some of a project's sessions are known here but not all, it can say it has finished while another thread still works.

Loose Ends gets the list by asking the `claude` program on your Mac, through a feature that Anthropic marks as internal. An update can break it. If that happens, the app says it can't read cloud sessions and carries on with the rest.

## Install

You need macOS 14 or later and Apple's command line tools (`xcode-select --install`) with a recent Swift (it was built with 6.3). There are no other dependencies. If you have `zstd` (`brew install zstd`), Codex sessions whose logs were compressed show their steps as well.

Download or clone this repository, open a terminal in its folder, and run:

```bash
bash scripts/build.sh --run
```

The app is built at `build/Loose Ends.app`. Move it to your Applications folder if you want to keep it. To start it with your Mac, choose **Open at Login** in its menu.

You don't need all three tools. Any that aren't installed are skipped.

## Privacy

| | |
|---|---|
| **Reads** | `~/.claude/projects`, `~/.claude/sessions`, `~/.codex`, `~/.gemini/antigravity`, and the Claude desktop app's session list when you click a session or a Claude project works in a folder on this Mac. With cloud sessions on, also the session ids in that app's log (`~/Library/Logs/Claude/main.log`), and with **Find Claude Projects** on, the address, title, thread links and thread counts of the project you have open in that app, and the state its sidebar shows beside the projects you have opened. It never writes to them. |
| **Stores** | Session names, folders and event times for the last 4 days, in `~/Library/Application Support/Loose Ends`. |
| **Never stores** | Your conversations. A waiting question, and what a card says, are held in memory only. |
| **Sends** | Nothing, unless you turn on cloud sessions. Then it runs your own `claude` program, which asks Anthropic for the list of your cloud sessions, and for each project session it finds, with its own sign-in. Loose Ends never sees that sign-in, and sends no prompt. |

One exception to know about: Codex names a session after your first message. If you haven't renamed it, up to 80 characters of its first line are stored as the session's name.

## What it can't see

- Claude chats. They leave nothing on your Mac to read.
- Most permission prompts. They are seen in Claude Code when it runs in a terminal, and in cloud sessions. In the Claude desktop app, Codex and Antigravity, a session may show as working while it waits for one.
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
