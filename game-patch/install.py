"""Patch (or restore) the Turing Complete .pck so the in-game bridge exists.

    python install.py                       # auto-detect the game folder
    python install.py --game "D:/Games/Turing Complete"
    python install.py --game ... --dry-run  # only report what would happen

The first run copies the pristine pack to "Turing Complete.pck.orig" and never
touches it again, so "python uninstall.py" always restores the original game.
"""
import argparse
import hashlib
import os
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import pck  # noqa: E402

SCENE = "res://level scene.tscn"
BOOT = "res://tc/tcboot.gd"
BRIDGE = "res://tc/tcbridge.gd"
EXT_MARK = '[ext_resource path="res://components/Output 4.gd" type="Script" id=1]'
NODE_MARK = '[node name="print_version" type="Node" parent="."]'

CANDIDATES = [
    r"D:/Steam/steamapps/common/Turing Complete",
    r"C:/Program Files (x86)/Steam/steamapps/common/Turing Complete",
    r"C:/Program Files/Steam/steamapps/common/Turing Complete",
    os.path.join(os.environ.get("PROGRAMFILES", r"C:/Program Files"),
                 "Steam/steamapps/common/Turing Complete"),
]


def scan(roots=("C:/", "D:/", "E:/", "F:/"), depth=2):
    """Best-effort lookup for a non-Steam install (top-level folders only)."""
    def walk(base, level):
        try:
            names = os.listdir(base)
        except OSError:
            return None
        for name in names:
            path = os.path.join(base, name)
            if not os.path.isdir(path):
                continue
            if os.path.isfile(os.path.join(path, "Turing Complete.exe")):
                return path
            if level > 1:
                found = walk(path, level - 1)
                if found:
                    return found
        return None
    for root in roots:
        found = walk(root, depth)
        if found:
            return found
    return None


def find_game(explicit):
    if explicit:
        return explicit
    for cand in CANDIDATES:
        if os.path.isfile(os.path.join(cand, "Turing Complete.exe")):
            return cand
    return scan()


def patch_scene(src):
    assert EXT_MARK in src, "unexpected scene format: ext_resource marker missing"
    assert NODE_MARK in src, "unexpected scene format: print_version node missing"
    src = src.replace(
        EXT_MARK,
        EXT_MARK + '\n[ext_resource path="res://tc/tcboot.gd" type="Script" id=4096]',
        1,
    )
    src = src.replace(
        NODE_MARK,
        '[node name="TCBoot" type="Node" parent="."]\nscript = ExtResource( 4096 )\n\n' + NODE_MARK,
        1,
    )
    # load_steps is a hint; bump it if it is the known 2038 value
    src = src.replace("[gd_scene load_steps=2038 format=2]", "[gd_scene load_steps=2039 format=2]", 1)
    return src


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--game", help="folder that contains Turing Complete.exe")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    game = find_game(args.game)
    if not game or not os.path.isfile(os.path.join(game, "Turing Complete.exe")):
        sys.exit("game folder not found - pass --game <folder with Turing Complete.exe>")

    pck_path = os.path.join(game, "Turing Complete.pck")
    orig = pck_path + ".orig"
    if not os.path.isfile(pck_path):
        sys.exit("missing " + pck_path)

    if not os.path.isfile(orig):
        print("backing up original pack ->", orig)
        if not args.dry_run:
            shutil.copyfile(pck_path, orig)
    else:
        print("using existing backup", orig)
    src_pack = orig if os.path.isfile(orig) else pck_path

    scene = pck.read_entry(src_pack, SCENE)
    if scene is None:
        sys.exit("this pack has no %s - is it really Turing Complete?" % SCENE)
    scene_text = scene.decode("utf-8", "replace")
    if "TCBoot" in scene_text:
        print("bridge already installed in", pck_path)
        return
    patched = patch_scene(scene_text)

    import tempfile
    tmp_dir = tempfile.mkdtemp(prefix="turing-complete-")
    tmp_scene = os.path.join(tmp_dir, "level scene.tscn")
    with open(tmp_scene, "w", encoding="utf-8", newline="") as fh:
        fh.write(patched)

    out = pck_path + ".new"
    print("building patched pack ...")
    pck.build(src_pack, out, {
        SCENE: tmp_scene,
        BOOT: os.path.join(HERE, "bridge", "tcboot.gd"),
        BRIDGE: os.path.join(HERE, "bridge", "tcbridge.gd"),
    })
    size = os.path.getsize(out)
    print("wrote %s (%d bytes)" % (out, size))
    if args.dry_run:
        os.remove(out)
        print("dry run - nothing installed")
        return
    os.replace(out, pck_path)
    check = pck.read_entry(pck_path, BRIDGE)
    assert check and hashlib.md5(check).hexdigest() == hashlib.md5(
        open(os.path.join(HERE, "bridge", "tcbridge.gd"), "rb").read()).hexdigest(), "bridge not stored"
    print("installed. start the game; the bridge folder appears under")
    print("  %APPDATA%/Godot/app_userdata/Turing Complete/tcbridge")


if __name__ == "__main__":
    main()
