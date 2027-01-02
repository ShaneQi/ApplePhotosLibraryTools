# ApplePhotosLibraryTools

**Photos Library Tools** is a macOS app that lists everything in an Apple Photos library: sortable
columns, a grid with adjustable tiles, search, filters, and an info panel.

It reads the library's `Photos.sqlite` directly and never writes to it, so it can show things PhotoKit doesn't
expose, such as titles, keywords, people and file sizes. Browsing uses only what is on this Mac.

## Build

Needs Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
xcodegen && open PhotosLibraryTools.xcodeproj
```

The app opens `~/Pictures/Photos Library.photoslibrary` by default; use File > Open Library… for another.
If macOS denies access, allow the app under System Settings > Privacy & Security > Full Disk Access.

## Viewing items

Press Space in the list or grid to fill the window with the selected item, and Space or Escape to go back. The
arrow keys go through the list, or through the selected items if there are several. A photo that is only in
iCloud is downloaded and then shown in full. A video plays with Return, and downloads first if needed.

Double-click an item to open it in Photos. Right-click items to show the file of one in Finder, copy the filenames, revert edits, review several, or delete them (⌘⌫).
The Item menu in the menu bar has the same actions.

Download and Save Original… saves the files as they were taken or imported, before any edits, to a folder you
choose. For an edited item, Download and Save Edited File… saves the finished version. Both save exactly what Photos
has, without converting it. Files are downloaded from iCloud if needed, and Photos may keep that copy in its library
too. A Live Photo is saved as a photo and a video. Downloading only works on the System Photo Library, and for hidden
items only while the Hidden album doesn’t need Touch ID or a password.

Revert to Original… removes all edits of the selected items, through PhotoKit. It also works where Photos has no
Revert button, such as on a video that only has the Cinematic effect switched off and takes up double the space for it.
It asks first, because it can’t be undone. It only works on the System Photo Library, and for hidden items only while
the Hidden album doesn’t need Touch ID or a password. To keep the edited version, save that first.

## Review mode

Select items in the list or grid and choose Review (⇧⌘R) to mark the ones to keep and delete the rest.

| | Grid | Single |
| --- | --- | --- |
| Move | arrow keys | ← → |
| Mark as keep | K, or the button on a tile | ↑ or K |
| Reset the mark | U, or the button again | ↓ or U |
| Switch view | Space, Return or double-click | Space or Escape |
| Other | − and + change the tile size | Return plays a video |

Items that are only in iCloud are downloaded in full while you review, videos included, starting with the one you
are on. Downloading stops when the review ends, or when less than 5 GB would be left on the disk.

To review items straight from Photos, select them there and choose Image > Edit With > Photos Library Tools. Photos
makes copies for that, which this app doesn't use or change.

Nothing changes in Photos until you press Done and confirm. Deleted items go to Recently Deleted, through
PhotoKit, so this only works on the System Photo Library. Everything without a keep mark is deleted, also items
you didn’t look at.

## iCloud backup preview

File > iCloud Backup Preview… shows what a backup of iCloud Photos to a folder would do: what would be saved, what
is saved already, and what would move to the archive because it was deleted, hidden or edited again. Hidden items and
Recently Deleted are left out, and so are Shared Albums and the JPEG copies Photos once made of some PNG and GIF files. Save Lists… writes the lists as CSV.

It is only a preview. Nothing is downloaded or saved, and nothing changes in Photos or the backup folder. It works on
a temporary copy of the database in which Photos keeps what iCloud holds, and finds files in the backup by name and size only:

- `files/<3rd and 4th character, lower case>/<fingerprint>.<ending>`
- `archive/<date_time of a run>/<fingerprint>.<ending>`

The fingerprint is the one iCloud uses, with `/` written as `_` and `+` as `-`.

## MCP server

While the app is running, AI tools can query the library through an MCP server at
`http://127.0.0.1:8717/mcp`. To add it to Claude Code, choose MCP Server > Copy Claude Code Command and
run the copied command in a terminal.

- It is read-only, and only reachable from this Mac with the access token in the copied command.
- Tools: `get_library_summary`, `search_items`, `get_item`, `get_item_image`, `list_names` and
  `get_selection` (what is selected in the app).
- Hidden items are never exposed.

## Layout

- `PhotosLibraryTools/`: the app.
- `PhotosLibraryKit/`: Swift package that reads the library, and the MCP server (`LibraryMCP`) and the
  backup preview (`LibraryBackup`). Run its tests with `swift test`.

Apple doesn't document the database and changes it between releases. `AssetLoader.swift` treats columns
as optional where it can and finds the numbered join tables by pattern. `Edits.swift` reads the files
Photos saves edits in, which are undocumented too. It was written against macOS 26.

## Demo library

To try the app without real photos:

```bash
cd PhotosLibraryKit && swift run make-demo-library /tmp/Demo.photoslibrary 300
```
