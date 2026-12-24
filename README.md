# Name Fixer

Formerly called Drive Name Fixer.

Ever had a copy fail because of a question mark in a song title? Name Fixer checks a folder or whole drive before you copy it to an exFAT drive, USB stick or Windows PC. It finds characters that aren't allowed, names that clash, and names or folder paths that are too long.

You see each problem with a suggested new name, then approve it, edit it or skip it. It never deletes files or renames over an existing one, and you can undo your changes. No accounts, no cloud, no tracking.

## What it finds

- Characters exFAT does not allow: `" * / : < > ? \ |`
- Names that clash because exFAT ignores upper and lower case, such as `Nirvana` and `nirvana`
- Names longer than 255 characters
- Full paths that would be too long once copied
- Names Windows has trouble with: reserved names such as `CON`, and names ending in a space or dot

The Windows checks can be turned off.

## How it works

1. Choose a folder or drive. Scanning only reads names.
2. Review each item, with a suggested new name you can edit.
3. Click **Approve Rename** or **Skip**.

Nothing is renamed until you approve it, one item at a time. The app never deletes files and never renames over an existing one. **Undo Last Rename** steps back through your changes while the app is open, and asks first if the last one was in a different folder.

Each rename is recorded in `~/Library/Logs/NameFixer.log`.

It does not look inside apps and libraries (such as `.app` or `.photoslibrary`), where a rename could break them.

## Install

Download `Name.Fixer.zip` from the [latest release](https://github.com/RWiwNwvQPSSHclWoCVXwueZzrrgskU/DriveNameFixer/releases/latest), unzip it, and move `Name Fixer.app` to your Applications folder. Needs macOS 13 or later.

### Opening it the first time

The app is ad-hoc signed but not notarized by Apple (that needs a paid developer account), so macOS warns you the first time you open it. Try to open the app once, then go to **System Settings > Privacy & Security**, scroll down and click **Open Anyway**. On macOS 14 and earlier you can also right-click the app and choose **Open**.

To check an external drive, click **Allow** when macOS asks.

## Good to know

Renaming files can break links in apps that remember where files are, such as Rekordbox. You may need to relocate those files in the app afterwards.

## Building

Needs Apple's command line tools (`xcode-select --install`). Full Xcode is not needed.

```
bash build.sh
```

This compiles the app for Apple Silicon and Intel, makes the icon from `icon_1024.png`, signs it ad-hoc, zips it for sharing and opens it. Add `--no-open` to skip opening it.

| File | What it does |
| --- | --- |
| `Core.swift` | Scanning, name rules and renaming |
| `App.swift` | The window |

## Licence

Released under the GNU General Public License v3.0. See [LICENSE](LICENSE). This software comes with no warranty.
