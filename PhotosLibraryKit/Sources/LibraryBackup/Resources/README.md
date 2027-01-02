# iCloud Photos backup

Photos Library Tools made this folder. It holds the original photos and videos of an iCloud Photos library, the
finished edits, and the database with all details. The app keeps this file, `MANUAL.md` and `icloud_db.py` up to date
and replaces changes to them.

| Folder | What is in it |
|---|---|
| `files` | Every photo and video in use, each stored once |
| `archive` | Files no longer in use, in one folder per backup. Each is kept for a year |
| `database` | One folder per backup, kept for two years |
| `logs` | What each backup did, step by step and file by file |

Hidden items, Recently Deleted and Shared Albums are left out.

## Find a photo
1. In `database`, open the newest folder that has `complete.txt`. Without that file, the backup didn't finish.
2. Open its `files.csv` in a spreadsheet and search for the file name. Names repeat, so check the date.
3. The `path` column says where the file is. It opens like any other photo or video.

For a photo that was deleted, hidden or edited again, search the `archived.csv` files in `archive`.

## File names
A file is named after its fingerprint, which is calculated from its contents. `/` is written as `_`, and `+` as `-`.
Its folder is the third and fourth character in lower case. To check a file for damage, run
`python3 icloud_db.py - hash FILE` and compare the result with its name.

`missing.csv` lists files that weren't saved, and why. `not-recorded.csv`, if there is one, lists files in `files` that
nothing uses and that the app didn't put there. `MANUAL.md` explains the database.
