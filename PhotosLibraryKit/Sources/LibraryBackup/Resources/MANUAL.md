# Database manual

## Start here
This manual explains a database that Apple Photos keeps on a Mac: `store.cloudphotodb`. It is a **local copy of what iCloud knows about a photo library**: every photo, its date, place, albums, edits, and which file is which.

It's for anyone, person or AI agent, who has a backup and nothing else. You need:

| You have | What it is |
|---|---|
| `store.cloudphotodb` | The database. An ordinary SQLite file, often a few hundred MB |
| The **original files** | Photos and videos exactly as they were imported |
| The **finished edits** | The result of each edit, as a separate file |
| `icloud_db.py` | A script that reads the database. It is next to this file |

They sit in the backup folder like this. `README.md` explains the folders.

```text
iCloudPhotosLibrary/
├── icloud_db.py
├── files/kq/AWkQ7vN2xLr8bTz4YcHs9PdE1mFa.heic      originals and finished edits
├── archive/2027-01-10_2100/                        files no longer in use, kept for a year
│   └── archived.csv                                what each one was, and why it's here
└── database/2027-01-17_2100/                       one folder per backup, kept for two years
    ├── store.cloudphotodb, store.cloudphotodb-wal  the database and its newest changes
    ├── files.csv                                   which file belongs to which photo
    ├── missing.csv                                 files not saved, and why
    └── complete.txt                                only there if the backup finished
```

**Which database to use:** the newest folder that has `complete.txt`. For a photo deleted since then, use a folder from before the deletion, and look for its file in `archive`.

You **don't** need Photos, a Mac or an iCloud account. The script runs anywhere with Python 3.8 or newer and nothing else installed.

> **Work on a copy.**
> Never open, change or replace the database inside a live Photos library. Copy it first. The script opens it read-only.

**Written for:** macOS 26 and 27. Apple doesn't document this database and can change it at any time.

## Five-minute version
**Only want one photo?** Search `files.csv` from the newest finished backup for its name, check the date, and open the path in that row. No script needed.

For everything else, copy `icloud_db.py`, the database and its `-wal` file into one folder on your computer. Then, in a terminal in that folder:

```bash
python3 icloud_db.py store.cloudphotodb summary
```

```bash
python3 icloud_db.py store.cloudphotodb csv items.csv
```

```bash
python3 icloud_db.py store.cloudphotodb match /path/to/backup/files matched.csv
```

1. `summary` shows that the database opens and what's in it.
2. `items.csv` has one line per photo or video, with its date, place, title, and the **fingerprint** of its original and finished edit. It opens in any spreadsheet.
3. `matched.csv` says what each backup file is. It calculates every file's fingerprint from its contents, so **it works whatever the files are called**. It reads every file in full, so it can take hours. You only need it if the backup's own `files.csv` is missing or you want to check for damage.

To put them together, look for the same `item_id` in `items.csv` and in `files.csv` or `matched.csv`.

## The idea in one picture

```mermaid
flowchart LR
    AL["Album<br/>CPLAlbumChange"]
    R["Album link<br/>CPLContainerRelationChange"]
    I["Item: what you see in Photos<br/>CPLAssetChange"]
    O["Original<br/>CPLMasterChange"]
    F1[("Original file<br/>Live Photo video")]
    F2[("Finished edit")]
    P["Person<br/>CPLPersonChange"]
    C["Example face<br/>CPLFaceCropChange"]
    R --> AL
    R --> I
    I --> O
    O -- fingerprint --> F1
    I -- fingerprint --> F2
    C --> P
```

- An **item** is one entry in Photos. It holds the date, place, favorite, edits and so on.
- An **original** is the imported file. Every item points to one. Two items can share one.
- A **fingerprint** is the link from a record to a real file.

## Words used here

| Word | Meaning |
|---|---|
| Record | One row in the table `cloudCache`, describing one thing |
| Item ID | An item's iCloud ID, such as `1B2C3D4E-0000-4000-8000-123456789ABC`. The same on every device |
| Fingerprint | A 28-character code calculated from a file's contents, such as `AbCdEf…` |
| Type number | Says which version of a photo a file is: original, preview, finished edit |
| Merged person | A leftover record pointing to the person it was merged into |

## All the script's commands

| Command | What you get |
|---|---|
| `summary` | Counts of records, items and files |
| `find TEXT` | Items whose file name, title, caption, keyword or ID contains the text. An original's full fingerprint works too |
| `show ITEM_ID` | Everything about one item, and all its files |
| `csv OUT.csv` | One line per item |
| `albums` | Each album's ID, item count, name and kind |
| `album ALBUM_ID` | The items in an album, in album order |
| `people` | People with their names and number of example faces |
| `faces OUT_DIR` | The example face pictures, as JPEG files named by person ID |
| `edit ITEM_ID` | An item's edit settings |
| `raw RECORD_ID` | One whole record with Apple's own field names |
| `match DIR OUT.csv` | What each file in a folder is |
| `hash FILE` | A file's fingerprint. Use `-` in place of the database |

Example:

```bash
python3 icloud_db.py store.cloudphotodb find "IMG_0001"
```

`summary` and `csv` include hidden items and items in Recently Deleted, but the backup doesn't keep their files. In the CSV, filter on `hidden` and `deleted`.

## Common jobs

**Find the file for a photo**
1. Run `find` with its name and copy the item ID.
2. Run `show` with that ID. `original` is the original's fingerprint, and `finished_edit` is the edit's.
3. Look for that fingerprint in `files.csv`. The path is next to it. Or work out the path yourself, as below.

**Turn a fingerprint into a path**
1. Replace every `/` with `_` and every `+` with `-`. That's the file name, before its ending.
2. Take the third and fourth characters in lower case. That's the folder.

So `AZ8rBk6yNfT1vXw4HmQs+DpLu7Ec` is `files/8r/AZ8rBk6yNfT1vXw4HmQs-DpLu7Ec.mov`. To go back from a name to a fingerprint, swap the two characters the other way.

**Find a deleted photo, or an older edit**
1. Search the `archived.csv` files under `archive` for its name. Each one is in the folder of the run that archived it.
2. For its albums and details, use a database copy from before that run.
3. If it isn't there, its year is probably over. Older databases still show that the photo existed.

**Rebuild a folder of photos with normal names:** join `items.csv` and `files.csv` on `item_id`. Use `finished_edit` if it isn't empty, otherwise `original`. Names repeat a lot, so add the date or ID to each name.

**Check the backup for missing files:** look in `missing.csv` first. To check it yourself, every value in the `original`, `live_video`, `finished_edit` and `edited_live_video` columns of `items.csv` should appear in the `fingerprint` column of `files.csv` from the same backup. Leave out hidden and deleted items.

**Check a file for damage:** run `hash` on it and compare the result with its name. `match` does the same for a whole folder: a damaged file gets a different fingerprint and shows as `unknown`.

**Put a Live Photo together:** the photo is `original` and its video is `live_video`.

**Find bursts:** items with the same `burst_id` belong together. Some single photos have one too.

## Inside the database

### The tables
Almost everything is in one table, **`cloudCache`**. Its useful columns:

| Column | Meaning |
|---|---|
| `class` | The kind of record |
| `identifier` | The record's own ID. For an original, it's the file's fingerprint |
| `relatedIdentifier` | What it points to, see below |
| `secondaryIdentifier` | For album links, the album |
| `scopeIndex` | Which library it belongs to. |
| `otherScopeIndex` | On an item: 0 means Personal Library. Anything else means Shared Library |
| `serializedRecord` | The details, packed as a property list |

Other scopes can hold a few extra records, such as posts shared with others. The script uses the scope with the most items.

The other tables are for syncing: waiting lists, sync bookmarks and account details. **`scopes` and `globals` contain account identifiers,** so don't share them.

### The record types

| `class` | What it is | Points to (`relatedIdentifier`) |
|---|---|---|
| `CPLAssetChange` | Item | Its original |
| `CPLMasterChange` | Original | Nothing |
| `CPLContainerRelationChange` | Album link | The item. The album is in `secondaryIdentifier` |
| `CPLAlbumChange` | Album, smart album or folder | Probably its folder. |
| `CPLMemoryChange` | Memory | Nothing. Item IDs are inside `aL` |
| `CPLPersonChange` | Person or pet | The person it was merged into, if any |
| `CPLFaceCropChange` | Example face | The person |
| `CPLSocialGroupChange` | Group of people | Person IDs are inside `prsD` |
| `CPLSuggestionChange` | Suggestion made by Photos | Nothing |

### Unpack one record by hand
`serializedRecord` is an Apple **binary property list** with two parts: `c` is the record's type and `p` holds its fields. In Python:

```python
import sqlite3, plistlib
db = sqlite3.connect("file:store.cloudphotodb?mode=ro&immutable=1", uri=True)
rid, blob = db.execute("SELECT identifier, serializedRecord FROM cloudCache "
                       "WHERE class='CPLAssetChange' LIMIT 1").fetchone()
print(rid, plistlib.loads(blob)["p"])
```

Some fields hold another property list inside. `raw` opens those for you. It leaves out `anch` and `shAn`, which are sync data and can contain account identifiers.

**If there's a `-wal` file** beside the database and it isn't empty, it holds newer changes. Keep the two together and use the script, which handles it. The short code above ignores that file.

### How to read values
- **Dates** are seconds since **2001-01-01 00:00 UTC**. For local time, add `tzof`, which is also in seconds.
- **Missing field** means no, none or unknown. Only favorites have `fav`, for example.
- **Length** of a video (`dur`) is in milliseconds.

### Fields of an item (`CPLAssetChange`)

| Field | Meaning | How sure |
|---|---|---|
| `asdt` | Date taken | Checked |
| `tzof`, `tzna` | Time zone: offset in seconds, and name | Checked |
| `add` | Date added | Checked |
| `mod` | Last change to the record | Guess |
| `cp` | Title | Checked |
| `edsc` | Caption | Checked |
| `adsc` | Accessibility description | Checked |
| `kw` | Keywords | Checked |
| `loc` | Place: `lat`, `lng`, and usually `alt` | Checked (`alt` guess) |
| `fav`, `hid` | Favorite, hidden | Checked |
| `trsh`, `dadl` | In Recently Deleted, and since when | Checked |
| `dur` | Video length. Only videos have it | Checked |
| `ori` | Orientation code | Checked |
| `sbty` | Special kind: 1 panorama, 2 Live Photo, 3 screenshot, 100 slow-mo, 101 time-lapse, 102 screen recording. 4 and 104 are unknown | Partly checked |
| `bId`, `bufl` | Burst ID, and the frame's role: 16 cover, 2 hidden frame, 8 picked by hand | ID checked, roles guess |
| `vCt`, `pCt`, `sCt` | Times viewed, played, shared | Checked |
| `mGID` | Media group ID | Checked, use unknown |
| `adj` | The edit, see below | Checked |
| `res` | The files this item lists | Checked |
| `fDat` | Faces linked to a person. Most items have none | Partly checked |
| `ammd` | Technical details of the finished edit | Guess |

### Fields of an original (`CPLMasterChange`)

| Field | Meaning | How sure |
|---|---|---|
| `fNam` | File name when it was imported | Checked |
| `itty` | File type, such as `public.heic` | Checked |
| `crea`, `idat` | File date, import date | Checked |
| `imBI`, `imDN` | App that imported it: ID and name | Checked |
| `imId` | Import session: files imported together share it | Checked |
| `cdc`, `vFR` | Video codec, frame rate | Checked |
| `memd` | Camera details from the file, such as Exif and GPS | Seen |
| `res` | The files this original lists | Checked |

### Fields of other records

| Record | Fields |
|---|---|
| Album | `name`. `sqPa` marks a smart album. `abTy` is missing on normal albums. `trsh` deleted. The two `Root-Folder` records have no name |
| Album link | `rel.pos`: position in the album |
| Person | `fnam` full name, `dnam` short name. `vfTy` -2 means merged. `dtTy` 1 person, 3 or 4 pet. `prTy` 1 is probably a favorite |
| Example face | `rD`: a JPEG picture |
| Memory | `tit` title, `sT` subtitle, `crea` date made, `fav` favorite. `aL.data` has the item IDs, as readable text between other bytes |

### The files: `res`
Each entry in `res` is one file:

| Field | Meaning |
|---|---|
| `rt` | Type number, below |
| `Idy.fgp` | Fingerprint |
| `Idy.sz` | Size in bytes. Sometimes missing |
| `Idy.fUTI` | File type |
| `Idy.dim` | Width `w` and height `h` |

| Type | On an original | On an item |
|---|---|---|
| **1** | **The original file** | |
| **18** | **Live Photo video** | |
| **2** | Full-size JPEG copy of a PNG or GIF | **Finished edited photo** |
| **16** | | **Finished edited video** |
| **19** | | **Edited Live Photo video** |
| 10, 26 | Extra photo or video data | |
| 14 | | Extra edit data |
| 15 | | Photo from an earlier edit that this edit builds on |
| 22 | Small edit file that came with the original, `.aae` | |
| 3, 4, 5 | Large, medium and thumbnail previews | The same, for the edit |
| 6, 7, 21, 28 | 720p, 360p, 1080p and 720p HDR video | The same, for the edit |

The backup keeps only the ones with **bold** names. Type 2 on an original isn't kept. Other fingerprints are listed here, but their files aren't in the backup.

For an edited video, type 2 is only a still picture. Type 16 is the finished video. Slow-mo videos have edit settings but no type 16:

### Fingerprints
The fingerprint is Base64 of: the byte `01`, then the SHA-1 of this text followed by the whole file:

```text
com.apple.XattrObjectSalt\0com.apple.DataObjectSalt\0
```

Each `\0` is one zero byte. In Python:

```python
import base64, hashlib
SALT = b"com.apple.XattrObjectSalt\0com.apple.DataObjectSalt\0"
def fingerprint(path):
    return base64.b64encode(b"\x01" + hashlib.sha1(SALT + open(path, "rb").read()).digest()).decode()
```

Fingerprints can contain `/` and `+`. A file name can't contain `/`, so in the backup's file names `/` is `_` and `+` is `-`. The fingerprints in the database and the CSV files keep the original characters. `match` ignores file names, so this doesn't affect it.

### Edits
`adj` on an item describes its edit. `adTy` is the format, and `adCC` is the app. The settings are in `spAD`, packed in one of these ways:

| Made by | How to unpack `spAD` |
|---|---|
| Photos (`com.apple.photo`) | Raw zlib (`zlib.decompress(data, -15)`), then JSON |
| Slow-mo and some markup apps | Property list |
| A few others | Unknown |

**Open an `.aae`:** this is the type 22 file on the original. It holds the edit settings that came with the file, while `adj` on the item holds the edit in use. An `.aae` is a property list, and its `adjustmentData` is packed like `spAD`. For one made by Photos:

```python
import json, plistlib, sys, zlib
edit = plistlib.load(open(sys.argv[1], "rb"))
print(json.dumps(json.loads(zlib.decompress(edit["adjustmentData"], -15)), indent=2))
```

If that gives an error, `adjustmentData` may be a property list instead, as with slow-mo.

These settings only make sense to the app that made them. The finished edit is what you'd normally use.

## What this database can't tell you
- **Who is in most photos.** It has names and example faces, but few items have a link to a person. The rest are in `Photos.sqlite`, the main Photos database on a Mac, which **isn't in this backup**.
- **Where a file was on the Mac.** Names inside a Photos library use a local ID, which is also only in `Photos.sqlite`.
- **Old-style Shared Albums** (made in version 26 or earlier and not upgraded). They're a separate system, and their photos aren't listed here. New-style ones are, each with its own `scopeIndex`, but the script only reads the main library.
- **Anything newer than the copy.** It's only as new as the Mac's last sync before the backup.
- **Smart album rules, in readable form.** They're packed in `sqPa`, and I haven't decoded them.

**It can't be put back into Photos.** To restore, import the files into Photos and add albums, titles, captions, keywords and favorites again, using Apple's tools. This hasn't been tested.

## If something doesn't work
- **"no such table: cloudCache" or a missing field:** Apple changed the format. Run `PRAGMA user_version` and compare it with 99. Look at a few records with `raw`, and compare the fields with a photo you know.
- **Many files show as `unknown`:** check that they're complete and weren't converted or changed. If even untouched originals don't match, Apple may have changed the fingerprint formula.
- **An item has no file:** check whether it's hidden or deleted, because the backup skips both. Then look in that backup's `missing.csv`. With an older database, also look in `archive`, because the file may have moved there or been removed after a year.
