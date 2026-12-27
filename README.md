# Mac File Explorer

A native macOS file manager for people who prefer the Windows 11 File Explorer layout. Browse a folder tree on the left, sort files on the right, and use Ctrl+X and Ctrl+V to move them between tabs or panes.

Built with Swift, AppKit, Spotlight and the system copy of libarchive. No extra packages to install. File Explorer runs alongside Finder and leaves the desktop, Dock, default folder handler and system file dialogs alone.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Documentation/dark.png">
  <img src="Documentation/details.png" alt="File Explorer in Details view with three tabs, clickable path, pinned folders and sortable columns">
</picture>

*The app in Details view with sample files. [Light mode](Documentation/details.png) · [Dark mode](Documentation/dark.png)*

## New in 1.3

- **Copy and move** show progress, speed and time remaining on longer transfers. Pause, resume or cancel. Completed items stay in place and can be undone. For conflicts choose Keep Both, Replace, Skip or, for two folders, Merge Folders. Apply a decision to the remaining conflicts of the same kind.
- **F2** edits one name in place. Select several items for a batch preview with numbering, find and replace, prefixes and suffixes. Press Return to finish an inline rename or Esc to cancel.
- **View** on the command bar groups by date modified, type or size. Drag Details headers to reorder them, drag their edges to resize, or right-click a header to choose columns. Explorer remembers the last 256 customised layouts, keeping searches separate.
- **File Explorer → Reopen Tabs and Panes on Launch** restores your workspace after quitting. Switch it off to clear the saved workspace. Closing a window before quitting removes it from the next session.
- **Option+Command+E** brings File Explorer forward, even with its windows closed. To launch after quitting too, enable **File Explorer → Keep Shortcut in Menu Bar After Quit**. This runs a small companion until you reopen Explorer, quit the launcher or log out.

## Two themes

Use the palette button at the top right or choose **View → Theme**. **Windows** is the default with yellow folders and the familiar command bar. **Apple Liquid Glass** uses native glass controls, a translucent sidebar and blue Mac folders. The same shortcuts and file operations work in both themes. Switch without losing your tabs, selections, searches or undo history. Your choice applies to all windows and is saved for next time.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Documentation/glass-dark.png">
  <img src="Documentation/glass.png" alt="Apple Liquid Glass theme with a floating navigation bar, grouped controls and a rounded sidebar">
</picture>

*[Light mode](Documentation/glass.png) · [Dark mode](Documentation/glass-dark.png) · [Liquid Glass with two panes](Documentation/glass-split.png)*

Native Liquid Glass requires macOS 26 or later and a build made with the macOS 26 SDK or newer. On macOS 14 and 15 the theme uses classic AppKit materials. Reduce Transparency or Increase Contrast switches to solid surfaces.

## File management features

- **Indexed search** finds names and document contents with Spotlight. Use `name:`, `ext:` or `content:` to narrow the results.
- **Archive browsing** lets you open ZIP, 7z and TAR files like folders, preview a file and extract just what you need.
- **Dual panes** put two locations side by side. Each side keeps its own tabs, selection, search, view and navigation history.
- **Undo and redo** cover up to 50 file operations per window, including copies, moves, renames, Trash, new files and folders, ZIP creation and extraction.

![A PDF selected inside a ZIP on the left, with the Design folder open on the right](Documentation/split.png)

*Select a file on the left and click the overlapping squares above it to extract it into the folder on the right.*

## Build and install

Requires macOS 14 or later and a Mac with Xcode and Swift 5.9 or newer. The script builds for the current Mac and signs the app locally.

```sh
git clone https://github.com/robinsondan87/mac-file-explorer.git
cd mac-file-explorer
swift test
./Scripts/build.sh --install
open "$HOME/Applications/File Explorer.app"
```

To try it without installing, run `./Scripts/build.sh` and open `dist/File Explorer.app`. Quit the app before rebuilding. You can also open `Package.swift` in Xcode. The bundled app includes the icon, folder handling and macOS permission descriptions.

## Finding your way around

- **Home** shows pinned folders, space on mounted drives and recent items opened here. Right-click a folder to pin it to Quick access. **This Mac** lists drives and common locations.
- **Address bar** accepts paths such as `~/Downloads`, `../Photos` and local file URLs. Click a folder name to jump back to it. Click the arrow before a folder to choose one of its neighbours.
- **Split** opens a second pane. Select a folder first to open it on the new side, or right-click a folder and choose **Open in other pane**. Tab or F6 switches sides. The blue header marks the active side, which controls the address bar, tab strip, search box and preview. Drag the divider to resize. Use the overlapping squares to copy and the arrow to move. Toggle Split off and on to restore the other side.
- **View** offers four icon sizes, Details, compact rows, a navigation pane, hidden items and a Quick Look preview pane. Click column headers to sort. Folders stay above files.
- **Files** open with their default Mac apps. Right-click for Open with, Copy as path, Properties and Compress to ZIP file. Supported archives open inside File Explorer. Choose **Open with** to use another app.
- **Drag and drop** moves items on the same volume and copies across volumes. Hold Option to copy. On the Mac, Command-click adds to a selection and Shift-click selects a range.

## Search

Press Ctrl+F, enter a query and press Return. Results appear progressively, up to 5,000 matches. Esc cancels the search. Right-click a result to open its location. A search covers the current folder and subfolders. Home and This Mac search your user folder.

| Query | Matches |
| --- | --- |
| `invoice` | Filenames and indexed document contents |
| `name:invoice` | Filenames containing “invoice” |
| `ext:pdf` or `*.pdf` | PDF filenames |
| `IMG_????.jpg` | Four characters between `IMG_` and `.jpg` |
| `content:"trip budget"` | Document contents containing the phrase |

After querying Spotlight, the app checks filenames on disk for changes and unindexed locations. An explicit `content:` query also checks local UTF-8 text files up to 1 MiB, skipping cloud placeholders. Larger documents and other file types depend on Spotlight coverage. Searches skip inaccessible folders, package contents and linked subfolders.

## Working with archives

Open a ZIP, 7z, TAR, TAR.GZ, TAR.BZ2 or TAR.XZ file. Navigate with breadcrumbs, Back and Up, or type a path such as `~/Downloads/Photos.zip/July`. Search inside an archive by filename or extension. Space opens a preview using a temporary copy of the selected file, up to 64 MiB.

Choose **Extract** to unpack everything or just the selection. In split view you can also use **Extract to other pane**. Existing files keep their names and new copies get a number. Browsing is read-only. Extract files before editing them or searching their contents.

The reader rejects encrypted archives, links, special files and unsafe paths. It limits entries to 100,000 and expanded data to at most 16 GiB, with lower limits for highly compressed archives. Extracted files keep the source archive’s macOS quarantine marker when present.

## Keyboard shortcuts

Ctrl and Command both work for the common letter shortcuts below. On Mac keyboards with media controls, hold Fn to send F2 through F6.

| Action | Shortcut |
| --- | --- |
| Open the selected item | Return or double-click |
| Edit the path | Ctrl+L, Option+D or F4 |
| Cycle path completions | Tab / Shift+Tab |
| Go back / forward | Option+Left / Option+Right |
| Go up a folder | Option+Up |
| Search / cancel search | Ctrl+F, Ctrl+E or F3 / Esc |
| Toggle dual panes / switch sides | Ctrl+Shift+S / Tab or F6 |
| New tab / close tab | Ctrl+T / Ctrl+W |
| Switch tabs | Ctrl+Tab / Ctrl+Shift+Tab |
| New window / open folder | Ctrl+N / Ctrl+O |
| Create a folder | Ctrl+Shift+N |
| Cut / copy / paste | Ctrl+X / Ctrl+C / Ctrl+V |
| Select all / copy as path | Ctrl+A / Ctrl+Shift+C |
| Rename / refresh | F2 / F5 |
| Batch rename | Ctrl+Shift+R |
| Show Explorer globally | Option+Command+E |
| Move to Trash | Forward Delete, Fn+Delete or Command+Delete |
| Go back | Backspace |
| Undo / redo a file operation | Ctrl+Z / Ctrl+Y or Command+Shift+Z |
| Preview pane / properties | Space or Option+P / Option+Return |
| Extra large through small icons | Ctrl+Shift+1 through 4 |
| Details | Ctrl+Shift+6 or Command+2 |
| Toggle hidden items | Command+Shift+period |

## File handling and privacy

File operations apply to real files. Keep Both adds a number to the incoming name. Replace sends the previous item to Trash. Merge Folders keeps unrelated items in the destination. Cut marks files for moving when pasted inside File Explorer. Esc cancels a pending cut. Delete asks first and uses macOS Trash. There is no permanent-delete command.

Undo groups multiple selected items into one step. The app checks file identity and refuses to overwrite occupied paths. Before undoing a copy, creation or extraction, it checks the output for changes, including new files inside folders. Undo sends those outputs to Trash, so redo depends on them remaining there. A new operation clears redo history. Closing a window clears its history.

The app stores your theme, folder layouts, open tabs and search terms when session restore is enabled, pinned folder paths and up to 15 recent paths locally in macOS preferences. Choose **Clear** beside Recent to clear that list. It does not send files or usage data to a server. macOS may ask for access to protected locations. Cloud storage and network shares depend on the providers and volumes available on the Mac. Previewing a cloud file can cause its provider to download it.

Cloud sync controls, a network connection manager, Windows shell extensions and Windows drive letters are outside the app.

## Development

`swift test` runs filesystem, navigation, clipboard, search, archive, split-view, theme and undo/redo tests. Tests use temporary files, including a round trip through macOS Trash, and a private pasteboard for clipboard operations. Run `swift Scripts/Icon.swift` to regenerate the bundled icon.

This is an independent project. It is unaffiliated with Microsoft and Apple.
