#!/usr/bin/env python3
"""Read a copy of Apple Photos' iCloud records (store.cloudphotodb).
Needs only Python 3.8+. Opens the database read-only.

  python3 icloud_db.py DB summary             counts of everything
  python3 icloud_db.py DB find TEXT           items by file name, title, caption, keyword, ID or original
  python3 icloud_db.py DB show ITEM_ID        every detail and file of one item
  python3 icloud_db.py DB csv OUT.csv         one line per item
  python3 icloud_db.py DB albums              albums and how many items each has
  python3 icloud_db.py DB album ALBUM_ID      the items in one album, in order
  python3 icloud_db.py DB people              person records, merged ones left out
  python3 icloud_db.py DB faces OUT_DIR       save the example face pictures
  python3 icloud_db.py DB edit ITEM_ID        the edit settings of one item
  python3 icloud_db.py DB raw RECORD_ID       one whole record, unpacked
  python3 icloud_db.py DB match DIR OUT.csv   work out what each file in DIR is
  python3 icloud_db.py - hash FILE...         print fingerprints, no database needed
"""
import base64, csv, hashlib, json, os, plistlib, shutil, sqlite3, sys, tempfile, zlib
from collections import Counter, defaultdict
from datetime import datetime, timedelta

TYPES = {1: "original", 2: "full-size JPEG/HEIC", 3: "large preview", 4: "medium preview",
         5: "thumbnail", 6: "720p video", 7: "360p video", 10: "photo metadata",
         14: "extra edit data", 15: "in-between photo", 16: "finished edited video",
         18: "Live Photo video", 19: "edited Live Photo video", 21: "1080p video",
         22: "edit sidecar (AAE)", 26: "video metadata", 28: "720p HDR video"}
PREVIEWS = {3, 4, 5, 6, 7, 21, 28}
SUBTYPES = {1: "panorama", 2: "Live Photo", 3: "screenshot", 4: "subtype 4", 100: "slow-mo",
            101: "time-lapse", 102: "screen recording", 104: "subtype 104"}
SALT = b"com.apple.XattrObjectSalt\0com.apple.DataObjectSalt\0"


def date(seconds, offset=0):
    """Apple dates count seconds from 2001-01-01 UTC."""
    if seconds is None:
        return ""
    try:
        return (datetime(2001, 1, 1) + timedelta(seconds=seconds + (offset or 0))).strftime("%Y-%m-%d %H:%M:%S")
    except OverflowError:
        return ""


def fingerprint(path):
    h = hashlib.sha1(SALT)
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return base64.b64encode(b"\x01" + h.digest()).decode()


class Store:
    def __init__(self, path):
        if not os.path.exists(path):
            sys.exit("No such database: " + path)
        # If a file ending in -wal was saved with the database, keep it beside it: it holds newer changes.
        uri = "file:%s?mode=ro" % path.replace("%", "%25").replace("?", "%3f").replace("#", "%23")
        self.db = sqlite3.connect(uri, uri=True)
        try:
            self.db.execute("SELECT count(*) FROM cloudCache")
        except sqlite3.OperationalError:
            wal = path + "-wal"
            if os.path.exists(wal) and os.path.getsize(wal):   # merge the newer changes in a temporary copy
                self.tmp = tempfile.TemporaryDirectory()
                copy = os.path.join(self.tmp.name, "db")
                shutil.copyfile(path, copy)
                shutil.copyfile(wal, copy + "-wal")
                self.db = sqlite3.connect(copy)
            else:
                self.db = sqlite3.connect(uri + "&immutable=1", uri=True)
        # The main library is the scope with the most items.
        self.scope = self.db.execute("SELECT scopeIndex FROM cloudCache WHERE class='CPLAssetChange' "
                                     "GROUP BY 1 ORDER BY count(*) DESC LIMIT 1").fetchone()[0]

    def records(self, cls):
        for rid, rel, sec, other, blob in self.db.execute(
                "SELECT identifier, relatedIdentifier, secondaryIdentifier, otherScopeIndex, serializedRecord "
                "FROM cloudCache WHERE class=? AND scopeIndex=?", (cls, self.scope)):
            yield rid, rel, sec, other, plistlib.loads(blob)["p"]

    def originals(self):
        return {rid: p for rid, _, _, _, p in self.records("CPLMasterChange")}

    def items(self):
        originals = self.originals()
        for rid, rel, _, other, p in self.records("CPLAssetChange"):
            yield rid, rel, bool(other), p, originals.get(rel, {})


def files(record):
    return [(r["rt"], r["Idy"]["fgp"], r["Idy"].get("sz"), r["Idy"].get("fUTI"), r["Idy"].get("dim") or {})
            for r in record.get("res") or []]


def best(files_, *wanted):
    for w in wanted:
        for f in files_:
            if f[0] == w:
                return f
    return (None, "", "", "", {})


def row(rid, original_id, shared, p, o):
    loc, fo, fe = p.get("loc") or {}, files(o), files(p)
    video = p.get("dur") is not None
    return {
        "item_id": rid, "file_name": o.get("fNam", ""), "kind": "video" if video else "photo",
        "subtype": SUBTYPES.get(p.get("sbty"), ""), "taken_local": date(p.get("asdt"), p.get("tzof")),
        "taken_utc": date(p.get("asdt")), "time_zone": p.get("tzna", ""), "added_utc": date(p.get("add")),
        "title": p.get("cp", ""), "caption": p.get("edsc", ""), "keywords": "; ".join(p.get("kw") or []),
        "favorite": bool(p.get("fav")), "hidden": bool(p.get("hid")), "deleted": bool(p.get("trsh")),
        "library": "shared" if shared else "personal",
        "latitude": loc.get("lat", ""), "longitude": loc.get("lng", ""),
        "seconds": p["dur"] / 1000 if video else "", "burst_id": p.get("bId", ""),
        "edited": "adj" in p, "original": original_id,
        "live_video": best(fo, 18)[1], "finished_edit": best(fe, 16, 2)[1] if "adj" in p else "",
        "edited_live_video": best(fe, 19)[1]}


def edit_settings(adj):
    data = adj.get("spAD", b"")
    if data[:6] == b"bplist":
        return plistlib.loads(data)
    try:
        return json.loads(zlib.decompress(data, -15))
    except (zlib.error, ValueError):
        return data


def plain(v):
    """Make any value printable; opens property lists stored inside fields."""
    if isinstance(v, dict):
        return {str(k): plain(x) for k, x in v.items() if k not in ("anch", "shAn")}
    if isinstance(v, (list, tuple)):
        return [plain(x) for x in v]
    if isinstance(v, bytes):
        if v[:6] == b"bplist":
            try:
                return plain(plistlib.loads(v))
            except Exception:
                pass
        return "<%d bytes: %s%s>" % (len(v), v[:16].hex(), "..." if len(v) > 16 else "")
    return v if isinstance(v, (str, int, float, bool, type(None))) else str(v)


def dump(v):
    print(json.dumps(plain(v), indent=2, ensure_ascii=False))


def main(argv):
    if len(argv) < 2:
        sys.exit(__doc__)
    path, cmd, args = argv[0], argv[1], argv[2:]
    need = {"find": 1, "show": 1, "csv": 1, "album": 1, "faces": 1, "edit": 1, "raw": 1, "match": 2, "hash": 1}
    if len(args) < need.get(cmd, 0):
        sys.exit(__doc__)
    if cmd == "hash":
        for f in args:
            print(fingerprint(f), f)
        return
    s = Store(path)

    if cmd == "summary":
        for cls, n in s.db.execute("SELECT class, count(*) FROM cloudCache WHERE scopeIndex=? GROUP BY 1 ORDER BY 2 DESC", (s.scope,)):
            print("%8d  %s" % (n, cls))
        n, seen = Counter(), defaultdict(dict)
        for rid, rel, shared, p, o in s.items():
            r = row(rid, rel, shared, p, o)
            n["items"] += 1
            n[r["library"]] += 1
            n[r["kind"] + "s"] += 1
            for k in ("deleted", "edited", "hidden", "favorite"):
                n[k] += r[k]
            n["items without an original"] += not o
            for where, rec in (("original", o), ("item", p)):
                for t, fp, size, _, _ in files(rec):
                    seen[(where, t)][fp] = size or 0
        print()
        for k, v in n.items():
            print("%8d  %s" % (v, k))
        print("\nDifferent files, by the record that lists them:")
        for (where, t), f in sorted(seen.items(), key=lambda x: (x[0][0] != "original", x[0][1])):
            print("%-8s type %2d  %-24s %7d files %9.2f GB%s" % (where, t, TYPES.get(t, "?"), len(f), sum(f.values()) / 1e9,
                                                                "  (preview)" if t in PREVIEWS else ""))
    elif cmd == "find":
        q = args[0].lower()
        for it in s.items():
            r = row(*it)
            if any(q in str(r[k]).lower() for k in ("item_id", "file_name", "title", "caption", "keywords")) or args[0] == r["original"]:
                print(r["item_id"], r["taken_local"], r["file_name"], "(deleted)" if r["deleted"] else "", sep="  ")
    elif cmd == "show":
        for it in s.items():
            if it[0] == args[0]:
                dump(row(*it))
                for where, rec in (("original", it[4]), ("item", it[3])):
                    for t, fp, size, uti, dim in files(rec):
                        print("%-8s type %2d  %-24s %s  %s bytes  %s  %sx%s" % (
                            where, t, TYPES.get(t, "?"), fp, size, uti, int(dim.get("w", 0)), int(dim.get("h", 0))))
                return
        sys.exit("No item with that ID")
    elif cmd == "csv":
        n, w = 0, None
        with open(args[0], "w", newline="", encoding="utf-8") as f:
            for it in s.items():
                r = row(*it)
                if w is None:
                    w = csv.DictWriter(f, fieldnames=list(r))
                    w.writeheader()
                w.writerow(r)
                n += 1
        print(n, "items written to", args[0])
    elif cmd in ("albums", "album"):
        members = defaultdict(list)
        for _, item, album, _, p in s.records("CPLContainerRelationChange"):
            members[album].append((p["rel"].get("pos", 0), item))
        if cmd == "albums":
            for rid, parent, _, _, p in s.records("CPLAlbumChange"):
                if "name" in p:
                    kind = "smart album" if "sqPa" in p else "type %s" % p["abTy"] if "abTy" in p else "album"
                    print("%s  %5d  %s  [%s%s]%s" % (rid, len(members[rid]), p["name"], kind,
                                                     ", deleted" if p.get("trsh") else "",
                                                     "  in folder " + parent if parent else ""))
        else:
            by_id = {it[0]: row(*it) for it in s.items()}
            for pos, item in sorted(members[args[0]]):
                r = by_id.get(item, {})
                print(item, r.get("taken_local", "?"), r.get("file_name", "?"), sep="  ")
    elif cmd == "people":
        faces = Counter(rel for _, rel, _, _, _ in s.records("CPLFaceCropChange"))
        for rid, _, _, _, p in s.records("CPLPersonChange"):
            if p.get("vfTy") != -2:
                print(rid, "%3d example faces" % faces[rid], p.get("fnam") or p.get("dnam") or "(no name)", sep="  ")
    elif cmd == "faces":
        os.makedirs(args[0], exist_ok=True)
        n = 0
        for rid, person, _, _, p in s.records("CPLFaceCropChange"):
            with open(os.path.join(args[0], "%s__%s.jpg" % (person, rid.replace("/", "_"))), "wb") as f:
                f.write(p["rD"])
            n += 1
        print(n, "face pictures written to", args[0])
    elif cmd == "edit":
        for rid, _, _, _, p in s.records("CPLAssetChange"):
            if rid == args[0]:
                if "adj" not in p:
                    sys.exit("This item has no edit")
                dump({k: v for k, v in p["adj"].items() if k != "spAD"})
                dump(edit_settings(p["adj"]))
                return
        sys.exit("No item with that ID")
    elif cmd == "raw":
        found = s.db.execute("SELECT class, relatedIdentifier, secondaryIdentifier, serializedRecord FROM cloudCache "
                             "WHERE identifier=?", (args[0],)).fetchall()
        for cls, rel, sec, blob in found:
            print(cls, "related:", rel, "secondary:", sec)
            dump(plistlib.loads(blob)["p"])
        if not found:
            sys.exit("No record with that ID")
    elif cmd == "match":
        where = defaultdict(set)
        for rid, rel, shared, p, o in s.items():
            for side, rec in (("original", o), ("item", p)):
                for t, fp, *_ in files(rec):
                    name = "finished edited photo" if (side, t) == ("item", 2) else TYPES.get(t, "type %d" % t)
                    where[fp].add((rid, name, o.get("fNam", "")))
        n = Counter()
        with open(args[1], "w", newline="", encoding="utf-8") as f:
            w = csv.writer(f)
            w.writerow(["path", "fingerprint", "item_id", "what", "file_name"])
            for root, _, names in os.walk(args[0]):
                for name in names:
                    full = os.path.join(root, name)
                    fp = fingerprint(full)
                    n["matched" if fp in where else "unknown"] += 1
                    for hit in sorted(where.get(fp) or [("", "unknown", "")]):
                        w.writerow([full, fp, *hit])
        print(dict(n), "written to", args[1])
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except BrokenPipeError:   # output was cut off, for example by head
        os.dup2(os.open(os.devnull, os.O_WRONLY), 1)
