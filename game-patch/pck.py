import struct, sys, os, hashlib

MAGIC = b"GDPC"

def parse(pck_path):
    f = open(pck_path, "rb")
    if f.read(4) != MAGIC:
        raise SystemExit("bad magic")
    pack_version, major, minor, patch = struct.unpack("<4I", f.read(16))
    reserved = f.read(64)
    file_count = struct.unpack("<I", f.read(4))[0]
    entries = []
    for _ in range(file_count):
        plen = struct.unpack("<I", f.read(4))[0]
        raw = f.read(plen)
        pad = (4 - (plen % 4)) % 4
        f.read(pad)
        offset, size = struct.unpack("<QQ", f.read(16))
        md5 = f.read(16)
        path = raw.split(b"\x00", 1)[0].decode("utf-8", "replace")
        entries.append(dict(path=path, plen=plen, raw=raw, pad=pad, offset=offset, size=size, md5=md5))
    dir_end = f.tell()
    f.close()
    data_start = min(e["offset"] for e in entries)
    return dict(pack_version=pack_version, ver=(major, minor, patch), reserved=reserved,
                entries=entries, dir_end=dir_end, data_start=data_start)

def norm(p):
    if not p.startswith("res://"):
        p = "res://" + p.lstrip("/")
    return p

def build(orig_path, out_path, replacements):
    """replacements: dict res://path -> local file. Paths absent from the pack are added."""
    info = parse(orig_path)
    entries = info["entries"]
    rep = {norm(k): v for k, v in replacements.items()}
    known = {e["path"] for e in entries}
    for p in rep:
        if p not in known:
            # Godot writes path entries already 4-byte aligned inside the length field:
            # plen = align4(strlen + 1), buffer = path + NUL + zero padding
            b = p.encode("utf-8")
            plen = (len(b) + 1 + 3) & ~3
            raw = b + b"\x00" * (plen - len(b))
            entries.append(dict(path=p, plen=plen, raw=raw, pad=0,
                                offset=0, size=0, md5=b"\x00" * 16, new=True))

    for e in entries:
        p = e["path"]
        if p in rep:
            data = open(rep[p], "rb").read()
            e["payload"] = data
            e["size"] = len(data)
            e["md5"] = hashlib.md5(data).digest()
        elif e.get("new"):
            raise SystemExit("internal: new entry without payload " + p)

    def ent_bytes(e):
        if e.get("new"):
            raw = e["raw"]
            plen = len(raw)
            return plen, raw, (4 - plen % 4) % 4
        return e["plen"], e["raw"], e["pad"]

    dir_size = 0
    for e in entries:
        plen, raw, pad = ent_bytes(e)
        dir_size += 4 + plen + pad + 8 + 8 + 16

    data_start_old = info["data_start"]
    dir_end_new = 88 + dir_size
    new_data_start = (dir_end_new + 7) & ~7
    delta = new_data_start - data_start_old

    old_end = os.path.getsize(orig_path)

    # Files we store in the appended region: replaced + brand-new entries.
    replaced = [e for e in entries if not e.get("new") and e["path"] in rep]
    appended = [e for e in entries if e.get("new") or e["path"] in rep]
    for e in entries:
        if e.get("new") or e["path"] in rep:
            e["offset"] = None
        else:
            e["offset"] = e["offset"] + delta
    cur = old_end + delta
    for e in appended:
        e["offset"] = cur
        cur += e["size"]

    out = open(out_path, "wb")
    out.write(MAGIC)
    out.write(struct.pack("<4I", info["pack_version"], *info["ver"]))
    out.write(info["reserved"])
    out.write(struct.pack("<I", len(entries)))
    for e in entries:
        plen, raw, pad = ent_bytes(e)
        out.write(struct.pack("<I", plen))
        out.write(raw)
        out.write(b"\x00" * pad)
        out.write(struct.pack("<QQ", e["offset"], e["size"]))
        out.write(e["md5"])
    pos = out.tell()
    out.write(b"\x00" * (new_data_start - pos))
    assert out.tell() == new_data_start

    src = open(orig_path, "rb")
    src.seek(data_start_old)
    remaining = old_end - data_start_old
    chunk = 1 << 24
    while remaining > 0:
        b = src.read(min(chunk, remaining))
        if not b:
            break
        out.write(b)
        remaining -= len(b)
    src.close()
    for e in appended:
        out.write(e["payload"])
    out.close()
    print("wrote", out_path, os.path.getsize(out_path), "entries", len(entries),
          "replaced", len(replaced), "appended", len(appended))

if __name__ == "__main__":
    orig, outdir, patchdir = sys.argv[1], sys.argv[2], sys.argv[3]
    repl = {}
    for root, _, files in os.walk(patchdir):
        for fn in files:
            full = os.path.join(root, fn)
            rel = os.path.relpath(full, patchdir).replace("\\", "/")
            repl[rel] = full
    os.makedirs(outdir, exist_ok=True)
    build(orig, os.path.join(outdir, "Turing Complete.pck"), repl)

def read_entry(pck_path, res_path):
    """Return the bytes of one res:// entry, or None."""
    info = parse(pck_path)
    for e in info["entries"]:
        if e["path"] == res_path:
            f = open(pck_path, "rb")
            f.seek(e["offset"])
            data = f.read(e["size"])
            f.close()
            return data
    return None
