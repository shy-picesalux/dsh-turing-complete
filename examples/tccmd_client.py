#!/usr/bin/env python3
"""Minimal client for the in-game bridge (no plugin, no external deps).

    python tccmd_client.py status
    python tccmd_client.py open level=not_gate
    python tccmd_client.py place kind=Nand pos=[-1,0]
    python tccmd_client.py wire points=[[-2,-1],[-3,-1]]
    python tccmd_client.py eval "g.tick"

Bridge dir defaults to %APPDATA%/Godot/app_userdata/Turing Complete/tcbridge
and can be overridden with the TC_BRIDGE environment variable.
"""
import json
import os
import sys
import time
import uuid


def bridge_dir():
    env = os.environ.get("TC_BRIDGE")
    if env:
        return env
    appdata = os.environ.get("APPDATA") or os.path.expanduser("~/AppData/Roaming")
    return os.path.join(appdata, "Godot", "app_userdata", "Turing Complete", "tcbridge")


BDIR = bridge_dir()
CMD = os.path.join(BDIR, "cmd.json")
RES = os.path.join(BDIR, "res.json")


def request(payload, timeout=30.0):
    os.makedirs(BDIR, exist_ok=True)
    rid = uuid.uuid4().hex
    payload = dict(payload, id=rid)
    for path in (RES, RES + ".tmp"):
        try:
            os.remove(path)
        except OSError:
            pass
    started = time.time()
    tmp = CMD + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(payload, fh, ensure_ascii=False)
    os.replace(tmp, CMD)
    deadline = started + timeout
    # the game may still be holding a stale answer; only accept one written
    # after this request and carrying our id
    while time.time() < deadline:
        if os.path.isfile(RES):
            try:
                if os.path.getmtime(RES) + 0.05 < started:
                    pass
                else:
                    with open(RES, encoding="utf-8") as fh:
                        data = json.load(fh)
                    if str(data.get("id", "")) in ("", rid):
                        return data
            except (ValueError, OSError):
                pass
        time.sleep(0.02)
    raise SystemExit("bridge timeout - is the game running?")


def cmd(name, **kwargs):
    res = request({"op": "cmd", "cmd": name, "id": uuid.uuid4().hex, **kwargs})
    if not res.get("ok"):
        return res
    results = res.get("results") or []
    return results[0] if results else res


def evaluate(expr):
    res = request({"ops": [{"op": "eval", "expr": expr}]})
    results = res.get("results") or []
    return results[0].get("value") if results and isinstance(results[0], dict) else results


def parse_value(text):
    try:
        return json.loads(text)
    except ValueError:
        return text


def main(argv):
    if not argv:
        sys.exit(__doc__)
    name, rest = argv[0], argv[1:]
    if name == "eval":
        print(json.dumps(evaluate(" ".join(rest)), ensure_ascii=False))
        return
    kwargs = {}
    for item in rest:
        key, _, value = item.partition("=")
        kwargs[key] = parse_value(value)
    print(json.dumps(cmd(name, **kwargs), ensure_ascii=False))


if __name__ == "__main__":
    main(sys.argv[1:])
