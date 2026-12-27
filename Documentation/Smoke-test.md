# File Explorer 1.4 smoke test

Tested on 27 December 2026 on Apple silicon, macOS 27.0.1. The two rollout checkpoints were [1.3](https://github.com/robinsondan87/mac-file-explorer/commit/7464c2a) and [1.4](https://github.com/robinsondan87/mac-file-explorer/commit/a9d31b1). The guide and the last display fixes follow those commits.

Both debug and release builds passed **130 tests with zero failures**. The debug run used a fresh anonymous clone of the public repository. Its release build passed signature verification and bundled the same guide and screenshots as the installed app. File-changing tests used disposable fixtures. Interactive checks used a separate preferences domain for the test bundle. The installed build was checked under its normal bundle identifier too. No production NAS or personal files were used for the transfer tests.

## Results

| Area | Result | Checks performed |
| --- | --- | --- |
| Build and upgrade | Pass | 81 tests passed at the 1.3 checkpoint. A 1.3 split workspace reopened in 1.4. The release bundle and menu bar helper passed local signature checks. |
| Windows and Liquid Glass | Pass | Switched both ways in the installed app. Verified light and dark renders, active pane, selection, split and preview. The 100-file layout check covered 80 view, grouping, width and theme combinations. |
| Navigation and tabs | Pass | Checked address editing, path completion, Back, Up, new and closed tabs, session restore and hidden panes. Dragged an archive destination tab to the opposite pane. Exercised separate windows and tab reordering with controller tests. |
| Search | Pass | Combined extension, size and modification date returned the expected 22-byte file. Checked multiple extensions, search limits, local week boundaries, a daylight-saving transition, cancellation and unindexed text fallback. |
| Views and shortcuts | Pass | Switched List, Details, Tiles and Content with Ctrl+Shift+5 through 8. Checked columns, sorting, grouped scrolling and saved layouts. Rebound New Tab, used the new chord and restored the factory aliases. |
| Copy and move | Pass on local storage | Kept both versions of a duplicate and confirmed the numbered copy. Automated coverage includes merge, replace, skip, apply to all, nested conflicts, pause, speed, estimates and cancellation. A 100-file transfer was cancelled partway and the remaining files were copied and checked. |
| Rename | Pass | Renamed inline with the extension intact. Previewed and applied a four-item batch, then verified all four names through Undo and Redo. |
| Trash | Pass within granted access | Sent a disposable file to macOS Trash, found the recorded original folder, restored it and verified its contents. The Mac restricted a complete Trash listing. The app reported that limitation. |
| Compare and synchronise | Pass | A live two-way synchronisation filled five missing files. A recursive disk comparison found only the intentionally different file. Automated tests cover stale previews, excluded links and directional copies. |
| Archives | Pass for tested formats | Previewed nested text in a RAR5 file and extracted the selected 21-byte file into the other pane. Verified ZIP, 7z and four TAR variants by round trip. Tested RAR4 and RAR5 including damaged records with checksums. |
| Help | Pass | Opened the installed guide, filtered it by a search keyword and checked inline screenshots and contrast in Dark Mode. |
| Global launch key | Partial | Registered and released a real system chord, exercised the handler inside the test process, verified the helper ran on quit and handed back control on relaunch. The desktop driver did not reproduce a physical global keypress from another app. |
| Network volumes | Partial | Both loopback guest SMB mounts succeeded and the server received metadata requests. Verified saved-drive reconnect, refusal while offline, pane switching and Back during a stalled read. A full SMB directory listing and file read did not complete. A separate anonymous WebDAV mount stalled. Test volumes were detached and test servers stopped. |
| Cross-volume moves | Pass with a disk image | Moved a folder in both directions between the Mac and a separately mounted APFS image. Checked the nested file byte for byte after each move, Undo and Redo, and verified the source disappeared each time. Both volumes used one physical disk. |

## Bugs fixed during verification

- A single extension filter produced an invalid one-child Spotlight OR predicate. The app now sends a lone condition directly.
- Directory aliases could duplicate Trash rows or make a comparison report mismatched paths. Checks now account for the identity of the parent folder and retain the path used to open it.
- Undo could follow a replacement parent or continue removing a dependent copy after a restore failed. The history now checks parent identity, validates linked steps and stops dependent writes on failure.
- Remote metadata calls could block the interface. The drive list uses cached mount data, with separate workers for external browsing. A stalled listing has an Esc action and timeout.
- A damaged stored RAR member could pass through the system reader without an error. Preview and extraction now check file CRCs when available.
- Horizontal List scrolling, grouped count clipping, guide contrast and the guide shortcut’s collision with the macOS Help menu were corrected.

## Repeat the checks

Run these commands from a clean checkout on macOS. The build signs the app locally. The tests create temporary files and exercise macOS Trash.

```sh
swift test
swift test -c release
./Scripts/build.sh
codesign --verify --strict --deep "dist/File Explorer.app"
open "dist/File Explorer.app"
```

For an interactive check, create two empty test folders. Put a different version of the same text file on either side and a unique file on each side. Follow [Compare and synchronise](Guide.md#compare-and-synchronise), then verify the unique files appeared on both sides and both original versions are intact. Repeat after switching themes.

For a deployment on a network, use a permitted test share. Verify a directory listing, an actual file read and reconnect after ejecting the volume. Test writing only in a designated disposable folder. Check any macOS access prompt locally. Test the global launch key from another app, with Explorer running and again after enabling the optional menu bar helper and quitting.
