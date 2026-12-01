"""Restore the original Turing Complete.pck from the .orig backup."""
import argparse, os, shutil, sys

ap = argparse.ArgumentParser()
ap.add_argument("--game", required=True, help="folder that contains Turing Complete.exe")
args = ap.parse_args()
pck = os.path.join(args.game, "Turing Complete.pck")
orig = pck + ".orig"
if not os.path.isfile(orig):
    sys.exit("no backup at " + orig)
shutil.copyfile(orig, pck)
print("restored", pck)
