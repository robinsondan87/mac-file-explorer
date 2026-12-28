# Install File Explorer on a MacBook Pro

File Explorer runs alongside Finder on macOS 14 and later. The universal disk image includes both Apple silicon and Intel builds. It includes the offline guide and the optional shortcut helper. You do not need Xcode to install the disk image.

## Download and check the disk image

1. Open [GitHub Releases](https://github.com/robinsondan87/mac-file-explorer/releases). Download the matching `.dmg` and `.dmg.sha256` files for the version you want. The Source code ZIP is for developers.
2. Check the release notes for signing status. With both files in Downloads, run the commands below in Terminal, substituting the release number if needed.

```sh
cd ~/Downloads
shasum -a 256 -c Mac-File-Explorer-1.6-universal.dmg.sha256
```

Expect an **OK** result. A checksum verifies the downloaded bytes against the release file. It cannot establish the publisher’s identity. Stop if the check fails.

## Install or upgrade

1. Wait for transfers to finish. If upgrading, quit File Explorer and its optional menu bar launcher. Keep a copy of the previous application if you want to roll back.
2. Open the DMG. Drag **File Explorer** to the **Applications** shortcut. For a per-user installation you can instead drag the app into your own Applications folder. Replace only the previous File Explorer app you installed.
3. Eject the disk image and launch File Explorer from the destination folder. Avoid keeping two installed copies. They share preferences and the same global shortcut.
4. Locally signed builds have no Apple notarisation. If macOS cannot verify the developer, review [Apple’s guidance for opening apps safely](https://support.apple.com/en-gb/102445) before deciding whether to open it. You can also [build from the source](../README.md#build-and-install). Leave Gatekeeper enabled. Stop if macOS reports malware or damage.
5. Open **File Explorer → About File Explorer** and check the version. Press **Command+/** for the illustrated offline guide.

## Quick acceptance test

- Create two disposable folders under your user folder. Use F2 to rename a sample file, copy it with Ctrl+C and Ctrl+V and check Ctrl+Z and Ctrl+Y.
- Open a new tab, move it and press Ctrl+W followed by Ctrl+Shift+T. Switch between Windows and Apple Liquid Glass in **View → Theme**. macOS 14 and 15 use classic Mac materials.
- With a different app active, press Option+Command+E to return to Explorer. Enable the menu bar launcher only if you also want the shortcut after quitting.
- For a NAS, use **File → Map Network Drive…**. Use a test folder you can write to. Connect, read a known file, copy a small file there and compare it after reconnecting. Use **File → Eject Drive…** when finished. Opening a share may require a macOS network-volume permission prompt. Approve only the locations you intend to use.
- Select a disposable file, press Option+Shift+P and check the Details pane. Add it to the shelf with Ctrl+Shift+B, switch folders and use **Copy Here**. Confirm the original is still present.
- Choose **Workspaces → Save Workspace…** with two tabs open. Open the saved name and confirm a fresh window appears. Try **Go → Gallery** with a small folder of test pictures.
- If you already use key-based SFTP, open **File → SFTP Browser…** and connect to a known host. Use a disposable file and an unused name. See [SFTP connections](Guide.md#sftp-connections).
- Quit and reopen with two tabs open. Check their locations and confirm the selected theme persisted. Default folder handling and the desktop stay with Finder.

## Uninstall

If you opted into **Handle Show in Finder Requests…**, choose it again and confirm **Restore** first. Finish transfers, quit File Explorer and its optional launcher, then move the application to Trash. Keep personal files and backups separate.

## Packaging from source

Run `./Scripts/package.sh` from the repository on a Mac with Xcode. The script creates a universal DMG and SHA-256 file in `dist/`. By default it signs locally. Release maintainers can set `SIGN_IDENTITY` to a Developer ID Application identity and `NOTARY_PROFILE` to an existing notarytool Keychain profile to submit, staple and verify the image. Keep credentials outside the repository.
