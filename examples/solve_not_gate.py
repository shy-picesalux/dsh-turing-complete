#!/usr/bin/env python3
"""Example: solve a simple gate level from code (no plugin, no dependencies).

    python solve_not_gate.py                 # auto-pick a level
    python solve_not_gate.py --level not_gate

It builds NOT (a NAND with both inputs tied together) and presses the game's own
"next tick" button until the level is complete.  Every call here is the same JSON
protocol the DSH plugin uses, so this file doubles as documentation.
"""
import argparse
import sys
import time

sys.path.insert(0, ".")
from tccmd_client import cmd, evaluate  # noqa: E402


def pick_level(wanted):
    if wanted:
        return wanted
    res = cmd("levels", filter="incomplete")
    for item in res.get("levels") or []:
        if item.get("code_level") or item.get("playground"):
            continue
        if item.get("unlocked", True):
            return item.get("id") or item.get("level")
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--level", help="gate level id, e.g. not_gate")
    args = ap.parse_args()

    level = pick_level(args.level)
    if not level:
        sys.exit("no unlocked, unfinished gate level found - finish some levels or pass --level")

    print("level:", level)
    print("open:", cmd("open", level=level).get("ok"))
    # unlimited components (a shipped save may not have unlocked what we need)
    evaluate('tcb.setprop("g","LEVEL_DEV_MODE",true)')
    print("clear:", cmd("clear"))

    # one NAND gate with both inputs tied together == NOT
    placed = cmd("place", kind="Nand", pos=[-1, 0])
    print("place:", placed)
    if not placed.get("ok"):
        sys.exit("cannot place on this level (finished levels are read-only) - pass another --level")

    # wire level input -> both NAND inputs, NAND out -> level output.
    # pin cells for a NAND at (-1,0): inputs (-2,-1) and (-2,1), output (1,0).
    print(cmd("wire", points=[[x, 0] for x in range(-12, -1)] + [[-2, -1]]))
    print(cmd("wire", points=[[-2, 1], [-2, 0], [-2, -1]]))
    print(cmd("wire", points=[[1, 0]] + [[x, 0] for x in range(2, 13)]))

    for _ in range(8):
        cmd("tick")
        time.sleep(0.15)
        status = cmd("status")["status"]
        print("tick", status["tick"], "in", status["inputs"], "out", status["outputs"],
              "complete", status["complete"])
        if status["complete"]:
            break


if __name__ == "__main__":
    main()
