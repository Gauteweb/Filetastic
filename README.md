# Filetastic

An advanced file explorer for macOS with a browser-style address bar and a single button for showing hidden
files. If you work with Claude Code, Codex, Mistral Vibe or Gemini CLI, Filetastic has features you won't find in
Finder: it lists your projects, marks every folder in them in the agent's colour, and opens a project
in the agent or in Visual Studio Code with one click (see [Coding agents](#coding-agents)).

Five colour themes (green by default) with sharp corners and thin borders, and an optional veiled
background image. The interface is in Norwegian (Bokmål) when macOS uses Norwegian, and in English
otherwise.

![Filetastic in a Claude Code project: favourites and locations in the sidebar, orange project folders, the Open in Claude Code, Instructions, Open in VS Code and Open in T3 Code buttons above the file list with a ring showing that Claude Code is waiting, git status in the file list and status bar, and the AI Monitor panel on the right with CPU and memory graphs and the running sessions](docs/Filetastic.png)

With two trees side by side (⌘3), you move or copy files by dragging them across or with the buttons
in the middle:

![Filetastic with two folder trees side by side, git status in the left tree, and Move, Copy and Path buttons between them](docs/Filetastic-two-trees.png)

## Install with Homebrew

```bash
brew install gauteweb/tap/filetastic
open "$(brew --prefix filetastic)/Filetastic.app"
```

Homebrew builds the app from source (requires the Command Line Tools). To find it in Launchpad and
Spotlight, add a link in `~/Applications`:

```bash
mkdir -p ~/Applications && ln -sf "$(brew --prefix filetastic)/Filetastic.app" ~/Applications/
```

## Build and run

Requires macOS 14 or later and only the **Command Line Tools** (not the full Xcode):

```bash
./build-app.sh             # builds Filetastic.app
open Filetastic.app
./build-app.sh --install   # builds and copies the app to ~/Applications
```

`CONFIG=debug ./build-app.sh` gives a debug build.

Builds made from a git checkout are development builds: they get their own bundle ID
(`app.feditastic.filetastic.dev`) and are named “Filetastic Dev”, so they don’t take over the
permissions or settings of the version installed with Homebrew. `FILETASTIC_DEV=0` or `1` overrides
this.

## Features

- Address bar you can type a path into (⌘L)
- One button to show or hide hidden files
- Search the folder, its subfolders or the whole Mac (⌘F)
- Two trees side by side for moving and copying files (⌘3), with keys like Total Commander:
  F5 copies and F6 moves to the other tree, and buttons show the same folder on both sides
- ⇥ and ⇧⇥ move between the address bar, the sidebar and the file list (or the two trees)
- ↩ opens the selected folder or file, ⌘↩ renames
- Open Claude Code, Codex, Mistral Vibe or Gemini CLI in any folder with ⌥⌘K
- Double-click an image to view it in Filetastic instead of Preview: ← and → step through the other
  images in the same folder, ↩ opens it in the default app and Esc closes it.
- See which folders take up the most space in a bar, and move build files and packages
  (`node_modules`, `.build`, Rust and Maven `target`, Gradle and Flutter `build` …) to the Trash from there
- Git status in git repositories: changed files are marked M (modified), A (added), U (untracked) or
  ! (conflict), files and folders git ignores (like `node_modules` and `.build`) are dimmed, folders
  with changes get a dot (updated as files change anywhere in the repository, also while another app
  is in front), and the status bar shows the branch, commits ahead ↑
  and behind ↓, and the number of changes, with the host (GitHub, GitLab, Bitbucket, Codeberg …)
- Pull with one click: when the branch is behind, a Pull button shows in the status bar. Filetastic
  fetches in the background and pulls with `git pull --ff-only`, so it never merges or rebases for you.
  When a pull needs a choice (the branches have diverged, or you have uncommitted changes in the way),
  nothing is changed, and Filetastic offers to hand it to your coding agent, a terminal or VS Code
- All keyboard shortcuts behind the ? button (⌘?)
- List or icon view, with folders first
- Several windows, each with its own folder and history
- Quick Look with the space bar
- Favourites, disks and the Trash in the sidebar, with your own names and symbols for favourites
- Total size of the selection, folders included, in the status bar
- Undo with ⌘Z, and a question before a folder inside a git repository is moved by drag and drop
- Open a folder in Terminal or [Tabby](https://tabby.sh)
- Five colour themes and adjustable text size
- Projects of your coding agent, coloured project folders and one-click buttons (see [Coding agents](#coding-agents))

## Coding agents

Filetastic helps you find and open your projects in one of four coding agents:
[Claude Code](https://claude.com/claude-code), [Codex](https://github.com/openai/codex),
[Mistral Vibe](https://github.com/mistralai/mistral-vibe) and [Gemini CLI](https://github.com/google-gemini/gemini-cli). To keep the interface tidy, it shows one
agent at a time: choose which in **Settings** (⌘,). Claude Code is the default; agents that are not
installed can't be chosen, and if the one you chose is missing, Filetastic uses the first one that is
installed.

![The Settings dialog: coding agent and Full Disk Access on the left, theme, background image and text size on the right](docs/Settings.png)

> **Note:** Codex and Gemini CLI support has not been tested with real installations yet, only with
> files in the format they are documented to use. Claude Code and Mistral Vibe have been tested.
> Gemini CLI projects are found from version 0.29 on; older versions stored them in a form
> Filetastic can't read.

A *project* is a folder the agent has been used in. Filetastic updates the list each time you switch
back to the app, and your home folder is not counted as a project:

| Agent | Where the projects come from | Folder colour |
|---|---|---|
| Claude Code | `~/.claude.json` and the sessions in `~/.claude/projects` | orange |
| Codex | the sessions in `~/.codex/sessions` and the trusted projects in `~/.codex/config.toml` | blue |
| Mistral Vibe | the sessions in `~/.vibe/logs/session` and `~/.vibe/trusted_folders.toml` | red-orange |
| Gemini CLI | `~/.gemini/projects.json`, the sessions in `~/.gemini/tmp` and `~/.gemini/trustedFolders.json` | blue |

Below, *the agent* means the one chosen in Settings.

- **Projects in the sidebar.** Two tabs sit at the top of the sidebar: *Navigation* (favourites and
  disks) and one named after the agent, which lists your projects, most recently used first. The search
  field above the list filters the projects by name. Right-click a project to open it in the agent,
  Terminal or Finder, or to give it your own name and symbol (only shown in the sidebar; the folder
  keeps its name). With two trees side by side (⌘3), the projects are also in the location menu of
  each tree.
- **Coloured folders.** Project folders and every folder below them get folder icons in the agent's
  colour, so you can see at a glance what belongs to a project.
- **Buttons in the project folder.** In a project folder (not in the folders below it), buttons above
  the file list open the folder in the agent, in Visual Studio Code or in
  [T3 Code](https://github.com/pingdotgg/t3code). Each button only shows when the app is
  installed.
- **Resume a session.** The ▾ next to the agent button in a project folder, and the project's
  right-click menu in the sidebar, list the last ten sessions in the project with their titles. Pick
  one to resume it in the agent (`claude --resume`, `codex resume`, `gemini --resume` or
  `vibe --resume`). Resuming has been tested with Claude Code and Mistral Vibe; for Codex and Gemini
  CLI the session lists are tested with files in the documented format.
- **See whether the agent is working.** When the agent runs in a project or worktree, the sidebar
  shows a pulsing dot while it works and a ring when it is waiting for you (its session has been
  quiet for 30 seconds); the bar above the file list says the same. Filetastic looks for the agent's
  processes and the folder they run in every three seconds while one of its windows is visible, also
  when another app (like the terminal the agent runs in) is in front.
- **AI Monitor panel.** The AI Monitor button at the right end of the top bar (⌥⌘I) shows a panel with
  CPU and memory for the last five minutes for Claude Code, Codex, Mistral Vibe, Gemini CLI, the
  Claude app, VS Code and T3 Code, whichever are running. Below are the running sessions by project,
  with how long they have run, their CPU and memory (including the builds, tests and MCP servers they
  start), and when the repo was last pushed, pulled and committed. Click a project to go to it. Push
  and pull times come from git's local log, so they only cover this Mac. Nothing is sent anywhere, and
  Filetastic only measures while the panel is on (also when the window is behind others).
- **Worktrees under their project.** A project with git worktrees gets a count and an arrow in the
  sidebar that shows its worktrees, named after their branch, with a dot when they have uncommitted
  changes. Worktrees the agent lists as projects of their own are moved under their project. In a
  worktree, the bar above the file list says which branch and project it belongs to, with a link back;
  in the project, a menu lists its worktrees.
- **Instructions one click away.** The Instructions menu next to the agent button (also in the
  project's right-click menu in the sidebar) lists the files that steer the agent in the project:
  the project's own (`CLAUDE.md`, `AGENTS.md`, `GEMINI.md`, `.claude/rules` …, also in the folders
  above), your personal ones, the ones for all projects, and the agent's own memory for the project
  (Claude Code and Gemini CLI). Files open in VS Code when it is installed, otherwise in the default
  app. Without an instruction file, the menu offers to let the agent create one
  with `/init`.
- **Open any folder in the agent** with ⌥⌘K, from the File menu or by right-clicking a folder or the
  background of the file list. The agent starts in Tabby if Tabby is installed, otherwise in Terminal.
- **Open any folder in Visual Studio Code** by right-clicking it, when Visual Studio Code is installed.
- **Open any folder in T3 Code** by right-clicking it, when T3 Code is installed. Filetastic
  starts T3 Code first if it is not running.

## Access to protected folders

macOS asks the first time Filetastic opens Desktop, Documents or Downloads. To browse the Trash and
other protected folders, give Filetastic “Full Disk Access” under
**System Settings → Privacy & Security**, then restart the app.

If Filetastic doesn't show up when you click **+** and search for it, drag the app into the list
instead. Spotlight doesn't index Homebrew's folder, so the search can't find the app there. To show the
app in Finder, run:

```bash
open -R "$(brew --prefix filetastic)/Filetastic.app"
```

The app is not signed with a Developer ID certificate, so macOS treats each new version as a new
app. After `brew upgrade filetastic`, turn Full Disk Access off and on again for Filetastic.

## Licence

GPL-3.0-or-later. See [LICENSE](LICENSE).
