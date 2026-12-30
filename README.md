# ApplePhotosLibraryTools

**Photos Library Tools** is a macOS app that lists everything in an Apple Photos library: sortable
columns, search, filters, and an info panel.

It reads the library's `Photos.sqlite` directly and read-only, so it can show things PhotoKit doesn't
expose, such as titles, keywords, people and file sizes. It never downloads originals from iCloud.

## Build

Needs Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
xcodegen && open PhotosLibraryTools.xcodeproj
```

The app opens `~/Pictures/Photos Library.photoslibrary` by default; use File > Open Library… for another.
If macOS denies access, allow the app under System Settings > Privacy & Security > Full Disk Access.

## Layout

- `PhotosLibraryTools/`: the app.
- `PhotosLibraryKit/`: Swift package that reads the library. Run its tests with `swift test`.

Apple doesn't document the database and changes it between releases. `AssetLoader.swift` treats columns
as optional where it can and finds the numbered join tables by pattern. It was written against macOS 26.

## Demo library

To try the app without real photos:

```bash
cd PhotosLibraryKit && swift run make-demo-library /tmp/Demo.photoslibrary 300
```
