# Mac File Explorer

A native macOS file manager for people who prefer the Windows 11 File Explorer layout. Browse a folder tree on the left, sort files on the right, and use Ctrl+X and Ctrl+V to move them between tabs or panes.

Built with Swift, AppKit, Spotlight and the system copy of libarchive. No extra packages to install. File Explorer runs alongside Finder and leaves the desktop, Dock, default folder handler and system file dialogs alone.

**[Illustrated user guide](Documentation/Guide.md)** · [Build and install](#build-and-install) · [Keyboard shortcuts](#keyboard-shortcuts) · [Download for Mac](https://github.com/robinsondan87/mac-file-explorer/releases/latest) · [1.6 smoke test](Documentation/Smoke-1.6.md)

In the installed app, choose **Help → File Explorer Guide** to browse or search the same guide offline.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Documentation/dark.png">
  <img src="Documentation/details.png" alt="File Explorer in Details view with three tabs, clickable path, pinned folders and sortable columns">
</picture>

*The app in Details view with sample files. [Light mode](Documentation/details.png) · [Dark mode](Documentation/dark.png)*

## What’s new in 1.6

| Feature | Try it |
| --- | --- |
| Cloud status | Check [iCloud and OneDrive availability](Documentation/Guide.md#cloud-files) and request a local copy. |
| Details pane | Press **Option+Shift+P** for photo metadata, PDF pages, media duration, tags and comments. |
| Named workspaces | [Save and reopen](Documentation/Guide.md#named-workspaces) a window or your entire set of tabs and panes. |
| Gallery | Browse photos from several folders on a [month timeline](Documentation/Guide.md#home-and-gallery). |
| Home | Star individual files, revisit frequent folders and choose your startup folder. |
| File Shelf | Use **Ctrl+Shift+B** to [collect items](Documentation/Guide.md#collect-files-on-the-shelf) and **Ctrl+B** to bring the shelf back. |
| SFTP | Use **File → SFTP Browser…** to [connect with OpenSSH](Documentation/Guide.md#sftp-connections) and transfer individual files. |
| macOS integration | Use [Services and Terminal](Documentation/Guide.md#mac-integration), edit Finder tags or opt in to compatible Show in Finder requests. |

![Gallery with a timeline and sample collection](Documentation/gallery16.png)

## Added in 1.5

[Read the 1.5 test report](Documentation/Smoke-1.5.md).

- Discover a server’s SMB shares, reconnect remembered open drives after sleep, and eject volumes. See [Network drives](Documentation/Guide.md#network-drives) for access prompts and testing limits.
- Drop files on tabs or breadcrumbs, hover over folders and use Windows drag modifiers.
- Browse multi-item [Properties](Documentation/Guide.md#properties) with recursive counts, metadata and permissions.
- Use Ctrl+1–9, Ctrl-click and Ctrl-scroll. Open several selected files or folders together.
- Reopen closed tabs, tear tabs into new windows and duplicate searches.
- Queue copies and moves in [Transfer Manager](Documentation/Guide.md#queue-several-transfers), pause jobs and retry failed items.
- Toggle checkboxes and extensions, collapse groups and fit columns in [View](Documentation/Guide.md#select-and-resize).
- Save searches, choose their scope and filter by kind or Finder tag.

## Added in 1.4

| Feature | Where to find it |
| --- | --- |
| Saved SMB and WebDAV connections | **Network** or **File → Map Network Drive…**. Enter `\\nas\Photos` or `smb://nas/Photos`. |
| Advanced search | **Ctrl+F**. Combine filters such as `ext:pdf size:>1MB datemodified:this week`. |
| Trash recovery | **Go → Trash**. Restore to a verified original location or choose another folder. |
| Eight layouts | **View** adds [List, Tiles](Documentation/tiles.png) and [Content](Documentation/glass-content.png) alongside Details and four icon sizes. |
| Movable tabs | Drag to another position, pane or Explorer window. |
| Folder comparison | **File → Compare Folders…**. Review differences and synchronise only checked items. |
| Shortcut editor | **File Explorer → Keyboard Shortcuts…**. Adjust commands and the global launch key. |
| Archive tools | Browse and extract RAR4 and RAR5. Create ZIP, 7z, TAR, TAR.GZ, TAR.BZ2 and TAR.XZ from **Compress to**. |

### A safe first sync

Open two folders with **Split**. Choose **File → Compare Folders…** and keep **Missing items both ways** selected. Review the checked items and their destinations before clicking **Synchronise**. The existing versions of a file with different contents stay untouched by default. [See the worked example](Documentation/Guide.md#compare-and-synchronise).

![Liquid Glass split view showing a selected PDF in a ZIP file and its destination](Documentation/glass-split.png)

## Added in 1.3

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

## Build and install

Download the universal disk image and its checksum from [GitHub Releases](https://github.com/robinsondan87/mac-file-explorer/releases). Read [the installation and upgrade guide](Documentation/Install.md) for signing information, or build locally.

Requires macOS 14 or later and a Mac with Xcode and Swift 5.9 or newer. The script builds for the current Mac and signs the app locally.

```sh
git clone https://github.com/robinsondan87/mac-file-explorer.git
cd mac-file-explorer
swift test
./Scripts/build.sh --install
open "$HOME/Applications/File Explorer.app"
```

To try it without installing, run `./Scripts/build.sh` and open `dist/File Explorer.app`. Quit the app before rebuilding. You can also open `Package.swift` in Xcode. The bundled app includes the icon, folder handling and macOS permission descriptions.

## Everyday tasks

- [Manage tabs and panes](Documentation/Guide.md#tabs-and-panes) and [customise folder views](Documentation/Guide.md#views-and-grouping).
- [Copy and move files](Documentation/Guide.md#copy-move-and-undo), [rename a batch](Documentation/Guide.md#rename-files) and [restore items](Documentation/Guide.md#trash-and-recovery).
- [Find files with Spotlight](Documentation/Guide.md#search-by-name-size-or-date), [open a NAS](Documentation/Guide.md#network-drives) and [browse archives](Documentation/Guide.md#archives-and-previews).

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
| Switch tabs | Ctrl+Tab / Ctrl+Shift+Tab / Ctrl+1–9 |
| Reopen closed tab | Ctrl+Shift+T |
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
| File Shelf / add to shelf | Ctrl+B / Ctrl+Shift+B |
| Details pane | Option+Shift+P |
| Preview pane / properties | Space or Option+P / Option+Return |
| Extra large through small icons | Ctrl+Shift+1 through 4 |
| List / Details / Tiles / Content | Ctrl+Shift+5 / 6 / 7 / 8 |
| Shortcut editor | Command+, |
| Offline guide | Command+/ |
| Toggle hidden items | Command+Shift+period |

## File handling and privacy

File operations apply to real files. Keep Both adds a number to the incoming name. Replace sends the previous item to Trash. Merge Folders keeps unrelated items in the destination. Cut marks files for moving when pasted inside File Explorer. Esc cancels a pending cut. Delete asks first and uses macOS Trash. There is no permanent-delete command.

Undo groups multiple selected items into one step. The app checks file identity and refuses to overwrite occupied paths. Before undoing a copy, creation or extraction, it checks the output for changes, including new files inside folders. Undo sends those outputs to Trash, so redo depends on them remaining there. A new operation clears redo history. Closing a window clears its history.

Preferences on this Mac hold themes, shortcuts, folder views, pins, saved server addresses, recent Trash recovery records and up to 15 recent paths. The app also stores saved layouts, favourite files, up to 200 folder visits, startup and Gallery folders and saved SFTP addresses. Workspace restore saves open tabs, selected paths and searches. Choose **Clear** beside Recent to clear that list. The app has no analytics. Connecting to a share uses macOS network services and sign-in. macOS may ask for access to protected locations. Cloud storage and network shares depend on the providers and volumes available on the Mac. Opening or copying a cloud file may download it. Optional Show in Finder handling changes the account’s file viewer preference. Turn this off before uninstalling.

Network drives appear as macOS volumes. File Explorer does not replace Finder, assign Windows drive letters, install Windows shell extensions or run background folder sync. RAR is read-only. Some macOS permissions can limit the Trash listing or access to a share.

## Development

`swift test` runs filesystem, navigation, clipboard, search, archive, split-view, theme and undo/redo tests. Tests use temporary files, including a round trip through macOS Trash, and a private pasteboard for clipboard operations. Run `swift Scripts/Icon.swift` to regenerate the bundled icon.

This is an independent project. It is unaffiliated with Microsoft and Apple.
