# File Explorer 1.5 verification

Tested on 28 December 2026 on Apple silicon running macOS 27.0.1. Both debug and release passed 156 automated tests each. File operations used disposable data. The checks below include additional integration runs and interactive tests.

| Area | Result | What was checked |
| --- | --- | --- |
| Installer | Pass on Apple silicon | Built a universal DMG, checked its checksum, mounted read-only, copied the app into an empty Applications folder, ejected the image and verified the signatures and bundled guide. Both executables contain arm64 and x86_64 slices targeting macOS 14. The isolated desktop test used a separate preferences identity. |
| Views | Pass | Tested 320 combinations across two themes, five widths, four grouping settings and eight layouts with 100 sample files. Checked boxes, hidden extensions, clipping, selection, group expansion, column widths and rename fields. |
| Keyboard and tabs | Pass | Opened multiple folders, changed tabs by number, recovered a closed tab and verified search and selection through repeated moves between panes and windows. Checked tab detachment with controller tests. |
| File drags | Pass in AppKit tests | Exercised drag callbacks for hovered folders, tabs and parent breadcrumbs, including revalidation at release. On a slow target a drop can be refused. Copy and paste is the fallback. |
| Properties | Pass | Checked General, Details and Permissions, file and folder counts and size totals, cancellation and Copy Paths. Opened the sheet on four selected items in the desktop app. Permissions are read-only. |
| Transfers | Pass locally | Queued paste, pause, resume, cancellation, failed-only retry, skipped items, clipboard changes and source replacement. Recovered a partial 100-file copy and verified all bytes. Opened Transfer Manager in the desktop app. |
| Search | Pass | This Mac found an indexed application outside the user folder. Tested tag, kind, folder-only and recursive filters and saving, rerunning and removing searches. The desktop kind:text search found both expected files. |
| NAS discovery, mount and eject | Pass | Used the app’s SMB discovery, NetFS mount and eject code against a real NAS. The app stayed usable during a blocked folder listing and returned to Home. No drive settings or Mac permissions changed. |
| NAS data path | Partial | An independent SMB client on the Mac created, renamed and retrieved a 1,048,909-byte file and checked every byte again after reconnecting. The macOS mounted-volume path stalled before Explorer could read the directory. Testing the two paths separately prevents a successful mount from masking a failed read. Physical sleep and wake remain untested. |
| Other regressions | Pass for automated coverage | Both builds exercised archives, Trash recovery, shortcuts, comparison, rename, history and guide rendering. The desktop guide opened at the new version with Properties available. |

The disk image uses a local ad-hoc signature. Developer ID signing did not complete and no notarisation was performed. An Intel boot and Gatekeeper’s first download experience on another Mac remain untested. See [Installation](Install.md) and [the 1.4 baseline](Smoke-test.md).
