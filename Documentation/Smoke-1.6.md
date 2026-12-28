# File Explorer 1.6 verification

Tested on 28 December 2026 on Apple silicon running macOS 27.0.1. The Swift package has 186 tests. The integration runs below used disposable files and an isolated desktop build. The [1.5 report](Smoke-1.5.md) covers the previous release.

## What passed and what still needs a second Mac

| Area | Result | Checks and limits |
| --- | --- | --- |
| Regression suite | Pass | 186 tests passed in debug and 186 in release. Coverage includes archives, search, file history, Trash, folder comparison, saved sessions, rename, tabs, keyboard bindings, themes and transfers. |
| Additional integration runs | Pass with the SMB limit below | Seven checks covered the real NAS, 100-file folder layouts and shortcuts, repeated tab moves, focus, transfer progress, cancellation and recovery. A blocked read passes the recovery check only if Explorer can stop waiting and subsequently eject the test drive. |
| Cloud availability | Partial | Tested placeholder flags, download eligibility, provider labels, preview checks, stale entries and coordinated reads with fixtures. The real OneDrive and iCloud roots waited on this Mac. Esc stopped each listing and Back returned to local files. No personal cloud files were opened, downloaded, pinned or evicted. Provider sync and offline actions still need a live test. |
| Details and metadata | Pass | Verified image dimensions and EXIF, three PDF pages, a two-second movie, selection summaries, tag and comment edits, refusal of stale writes and switching between Preview and Details. Checked the desktop pane after revealing a Gallery image. |
| Workspaces | Pass | Saved and reopened a layout in the desktop app, including its selection and inspector. Checked multi-window, split-pane and named snapshots, name collision handling, deletion, restore opt-out and migration from 1.5. |
| Gallery | Pass locally | Tested a synthetic multi-month collection in both themes, changing sources, refreshing, timeline navigation and jumping to a file in Explorer. Checked that placeholders skip thumbnail generation. |
| Home | Pass | Favourites, visit ranking, independent clear actions, startup selection and relocation of saved paths passed. |
| File Shelf | Pass | Copied four entries into a new folder from the desktop app. Compared all files with the originals. Tested multiple sources, deduplication, stale paths, reordered columns, cancellation, move and undo with disposable files. |
| SFTP | Pass on a real NAS | Verified a trusted host with key authentication. Opened the desktop browser, chose a test profile, clicked Connect, refreshed and checked the listing. The client uploaded a 2,097,457-byte file, refused a conflicting upload and verified every byte on two separate downloads. Tested spaces and Unicode in names. Uploads require server hard-link support. |
| Mounted SMB | Partial | Discovery, guest mount, cancellation, navigation away and eject passed. The system-mounted filesystem still stalled on a directory read. A separate direct read through that mount also timed out after 175 seconds. An independent SMB client on this Mac wrote, renamed, read and verified 1,048,909 bytes again after reconnecting. The app’s mounted path remains unverified for data transfer. |
| Mac integration | Partial | Tested Services selection export on a private pasteboard, grouping incoming reveal requests by folder, choosing a Terminal folder and restoring a simulated viewer preference. Left the account’s file viewer, security settings and SSH configuration unchanged. Third-party requests, Services registration and opening Terminal need user-level verification. |
| Distribution | Pass on Apple silicon | Verified the universal disk image, checksum, Applications shortcut, copy into a clean Applications folder, code signatures, offline guide and ejection. Both executables include arm64 and x86_64 slices targeting macOS 14. The installer uses local ad-hoc signing. Intel execution, physical sleep and wake, and first download on another Mac remain untested. |

All test files created on the NAS were removed. The test share was ejected.

## Fixes found during testing

- Registered Gallery views before the first AppKit layout pass and corrected the selected month’s contrast.
- Preserved old custom shortcuts when a new default used the same key. A workspace named after a command cannot acquire that command’s shortcut.
- Kept shelf names and original paths under the right headers when columns move.
- Decoded mixed literal spaces and percent escapes once in SFTP paths. Changed address submission so focusing the field or choosing a saved profile cannot start a connection.
- Moved file observation, provider checks and remote preview reads off the UI thread. Added Escape, timeout and retry feedback to cloud listings. File Provider and mounted-file previews use temporary private copies up to 64 MiB.

For the MacBook Pro test, follow the [installation checklist](Install.md) and use a disposable folder on the NAS. The [guide](Guide.md) explains cloud availability, SFTP prerequisites and the optional file viewer setting.
