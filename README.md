# Mac File Explorer

A native macOS file manager for people who prefer the Windows 11 File Explorer layout. Browse a folder tree on the left, sort files on the right, and use Ctrl+X and Ctrl+V to move them between tabs.

Built with Swift and AppKit. No third-party packages. File Explorer runs alongside Finder and leaves the desktop, Dock, default folder handler and system file dialogs alone.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Documentation/dark.png">
  <img src="Documentation/details.png" alt="File Explorer in Details view with three tabs, clickable path, pinned folders and sortable columns">
</picture>

*The app in Details view with sample files. [Light mode](Documentation/details.png) · [Dark mode](Documentation/dark.png)*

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
- **Search** looks for filenames in the current folder and its subfolders. Press Return to start. Try `invoice`, `*.pdf` or `IMG_????.jpg`. Results appear progressively, up to 5,000 matches. Right-click a result to open its location. On Home and This Mac the search box names the user folder it will search.
- **View** offers four icon sizes, Details, compact rows, a navigation pane, hidden items and a Quick Look preview pane. Click column headers to sort. Folders stay above files.
- **Files** open with their default Mac apps. Right-click for Open with, Copy as path, Properties and Compress to ZIP file. Opening an archive uses the Mac's associated app.
- **Drag and drop** moves items on the same volume and copies across volumes. Hold Option to copy. On the Mac, Command-click adds to a selection and Shift-click selects a range.

## Keyboard shortcuts

Ctrl and Command both work for the common letter shortcuts below. On Mac keyboards with media controls, hold Fn to send F2 through F5.

| Action | Shortcut |
| --- | --- |
| Open the selected item | Return or double-click |
| Edit the path | Ctrl+L, Option+D or F4 |
| Cycle path completions | Tab / Shift+Tab |
| Go back / forward | Option+Left / Option+Right |
| Go up a folder | Option+Up |
| Search / cancel search | Ctrl+F or F3 / Esc |
| New tab / close tab | Ctrl+T / Ctrl+W |
| Switch tabs | Ctrl+Tab / Ctrl+Shift+Tab |
| New window / open folder | Ctrl+N / Ctrl+O |
| Create a folder | Ctrl+Shift+N |
| Cut / copy / paste | Ctrl+X / Ctrl+C / Ctrl+V |
| Select all / copy as path | Ctrl+A / Ctrl+Shift+C |
| Rename / refresh | F2 / F5 |
| Move to Trash | Forward Delete, Fn+Delete or Command+Delete |
| Go back | Backspace |
| Undo the last supported file operation | Ctrl+Z |
| Preview pane / properties | Space or Option+P / Option+Return |
| Extra large through small icons | Ctrl+Shift+1 through 4 |
| Details | Ctrl+Shift+6 or Command+2 |
| Toggle hidden items | Command+Shift+period |

## File handling and privacy

File operations apply to real files. Pasting a duplicate keeps both and adds a number to the new name. Cut marks files for moving when pasted inside File Explorer. Esc cancels a pending cut. Delete asks first and uses macOS Trash. There is no permanent-delete command.

Undo is one level per window for moves, renames and Trash operations. It checks the item's identity and refuses to overwrite an occupied path. It cannot reverse a copy, a new file, compression or an operation from a previous session.

The app stores display preferences, pinned folder paths and up to 15 recent paths locally in macOS preferences. Choose **Clear** beside Recent to clear that list. It does not send files or usage data to a server. macOS may ask for access to protected locations. Cloud storage and network shares depend on the providers and volumes available on the Mac. Previewing a cloud file can cause its provider to download it.

Search scans filenames and skips inaccessible subfolders, package contents and linked subfolders. It does not use a content index. Cloud sync controls, a network connection manager, Windows shell extensions and a system-wide Win+E shortcut are outside the app.

## Development

`swift test` runs filesystem, navigation, address completion, view switching, clipboard and drop-policy tests. Tests use temporary files, including a round trip through macOS Trash, and a private pasteboard for clipboard operations. Run `swift Scripts/Icon.swift` to regenerate the bundled icon.

This is an independent project. It is unaffiliated with Microsoft and Apple.
