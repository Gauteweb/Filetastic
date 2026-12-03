# Filetastic

A file explorer for macOS with a browser-style address bar and a single button for showing hidden
files. If you work with Claude Code, Filetastic has features you won't find in Finder: it lists your
Claude Code projects, marks every folder in them in orange, and opens a project in Claude Code or
Visual Studio Code with one click (see [Claude Code](#claude-code)).

Five colour themes (green by default) with sharp corners and thin borders, and an optional veiled
background image. The interface is in Norwegian (Bokmål) when macOS uses Norwegian, and in English
otherwise.

![Filetastic in a Claude Code project: favourites and locations on the left, orange project folders and the Open in Claude Code and Open in Visual Studio Code buttons above the file list](docs/Filetastic.jpg)

With two trees side by side (⌘3), you move or copy files by dragging them across or with the buttons
in the middle:

![Filetastic with two folder trees side by side and Move and Copy buttons between them](docs/Filetastic-two-trees.jpg)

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

- An address bar you can type a path into (⌘L), back/forward/up, and a filter for the current folder.
- Search by file name (⌘F): the filter field searches the current folder, the folder with its subfolders,
  or the whole Mac. Searches in subfolders and on the whole Mac use Spotlight, so results show up almost at
  once and stay up to date. Up to 2,000 results are shown, with a Location column; ⌘R or *Show in Enclosing
  Folder* opens the folder a result is in. On network disks, or in folders Spotlight leaves out, Filetastic
  looks through the folders itself.
- List or icon view, sorting by name, date modified, size or kind, with folders first.
- Several windows at once (⌘N opens a new window in the current folder), each with its own folder,
  history and selection.
- Two trees side by side (⌘3 or the button next to the view buttons): expand folders in each tree and
  drag files from one to the other (⌥ copies), or select files and use Move/Copy in the middle. Files
  go into the folder selected in the other tree, or to the top of that tree.
- Show or hide hidden files with one button.
- Quick Look with the space bar; the arrow keys move through the file list while the preview is open.
- A sidebar with favourites and connected disks. Right-click a folder to add it to or remove it from
  the favourites. The Trash sits at the bottom: drop files on it to move them there, and right-click
  it or press ⇧⌘⌫ to empty it (after you confirm).
- Copy, paste, duplicate, rename, new folder, drag and drop (⌥ copies), and ⌘Z to undo.
- ⌘⌫ or Delete (⌦) moves items to the Trash. ⇧⌦ deletes them permanently after you confirm.
- The status bar shows the number of items, free space and the total size of the selection
  (folders are counted with all their contents).
- Open a folder in Terminal or in [Tabby](https://tabby.sh) (when installed).
- A theme dialog with five themes, text size for the file list and an option to show the background
  image (off by default).

## Claude Code

When [Claude Code](https://claude.com/claude-code) is installed, Filetastic helps you find and open
your projects. A *project* is a folder Claude Code has been used in: Filetastic reads the list from
`~/.claude.json` and updates it each time you switch back to the app. Your home folder is not counted
as a project.

- **Projects in the sidebar.** Two tabs sit at the top of the sidebar: *Navigation* (favourites and
  disks) and *Claude Code*, which lists your projects, most recently used first. Right-click a
  project to open it in Claude Code, Terminal or Finder. With two trees side by side (⌘3), the
  projects are also in the location menu of each tree.
- **Orange folders.** Project folders and every folder below them have orange folder icons, like the
  Claude logo, so you can see at a glance what belongs to a project.
- **Buttons in the project folder.** In a project folder (not in the folders below it), buttons above
  the file list open the folder in Claude Code or in Visual Studio Code. Each button only shows when
  the app is installed.
- **Open any folder in Claude Code** from the File menu or by right-clicking a folder or the
  background of the file list. Claude Code starts in Tabby if Tabby is installed, otherwise in
  Terminal.

## Access to protected folders

macOS asks the first time Filetastic opens Desktop, Documents or Downloads. To browse the Trash and
other protected folders, give Filetastic “Full Disk Access” under
**System Settings → Privacy & Security**, then restart the app.

The app is not signed with a Developer ID certificate, so macOS treats each new version as a new
app. After `brew upgrade filetastic`, turn Full Disk Access off and on again for Filetastic.

## Licence

GPL-3.0-or-later. See [LICENSE](LICENSE).
