"""Keep the addons Lightforge installed the same on every machine.

Each machine writes only its own WTF/.addons/<host>.json, so git never has a conflict
there: {"curse:123": {"name": ..., "on": bool, "n": int}}. "n" counts the choices made
about that addon: a new choice here gets one more than any machine has seen, and the
highest wins. No clocks involved. On a tie the addon stays.

    addons.py record    note what was added or removed here since last time
    addons.py apply     record, then install and remove to match the other machines
    addons.py settle    close what a killed apply left open; the launchers run this while
                        holding the lock, before the user can change addons again

A machine's file only ever describes what is really installed there. A failed install
is therefore not written down, is not mistaken for a removal, and is tried again. What
apply is about to do is noted first ("next"), so being killed halfway is not mistaken
for the user's choice either.
"""

import fcntl
import hashlib
import json
import os
import pathlib
import re
import subprocess
import sys

PRODUCT = "wowf"


def read(path):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return None


def write(path, state):
    path.parent.mkdir(parents=True, exist_ok=True)
    temp = path.with_suffix(".tmp")
    temp.write_text(json.dumps(state, indent=1, sort_keys=True) + "\n", encoding="utf-8")
    temp.replace(path)


def ledger_path(wtf, data_dir):
    """Lightforge's list for the install next to this WTF folder, named after its path's hash."""
    shown = subprocess.run(["lightforge", "addons", "--product", PRODUCT], capture_output=True, text=True, timeout=120)
    found = re.search(r"^addons dir\s+(.+)$", shown.stdout, re.M)
    if not found or not os.path.exists(found[1]) or not os.path.samefile(found[1], wtf.parent / "Interface/AddOns"):
        raise SystemExit("addon sync: Lightforge is not set up for this WoW folder; nothing to do")
    return data_dir / f"{PRODUCT}-{hashlib.sha256(found[1].encode()).hexdigest()[:8]}.json"


def installed(ledger):
    """What Lightforge tracks: {"curse:123": "Name"}."""
    return {f"{a['provider']}:{a['id']}": a["name"] for a in (read(ledger) or {"addons": []})["addons"]}


def machines(mine_path):
    return [read(path) for path in sorted(mine_path.parent.glob("*.json"))]


def settle(mine, have):
    """Close the plans of an apply that was killed: done if it shows, dropped if not."""
    for key, addon in mine.items():
        planned = addon.pop("next", None)
        if planned and planned["on"] == (key in have):
            mine[key] = planned
    return mine


def record(mine_path, have):
    mine = settle(read(mine_path) or {}, have)
    if not have:
        # A new machine, a reinstalled game or a lost list, not someone removing every addon:
        # forget what was here, so nothing is removed elsewhere and apply brings it all back.
        mine = {key: addon for key, addon in mine.items() if not addon["on"]}
    # On a first run nobody chose anything just now, so choices made elsewhere win.
    first = not any(addon["on"] for addon in mine.values())
    everyone = [mine, *machines(mine_path)]

    def following(key):
        return 1 + max(machine[key]["n"] for machine in everyone if key in machine)

    for key, name in have.items():
        if key not in mine:
            known = any(key in machine for machine in everyone)
            mine[key] = {"name": name, "on": True, "n": following(key) if known and not first else 0}
        elif not mine[key]["on"]:
            mine[key] = {"name": name, "on": True, "n": following(key)}
    for key, addon in mine.items():
        if addon["on"] and key not in have:
            mine[key] = {"name": addon["name"], "on": False, "n": following(key)}
    write(mine_path, mine)
    return mine


def busy():
    return any(
        subprocess.run(["pgrep", *args], stdout=subprocess.DEVNULL).returncode == 0
        for args in (["-x", r"\.?lightforge-gui.*"], ["-f", r"[Ww]ow\.exe|Battle\.net\.exe"])
    )


def lightforge(command, key):
    provider, _, addon_id = key.partition(":")
    subprocess.run(
        ["lightforge", command, addon_id, "--provider", provider, "--product", PRODUCT],
        check=False, timeout=300,
    )


def apply(mine_path, ledger):
    mine = record(mine_path, installed(ledger))
    wanted = {}
    for machine in machines(mine_path):
        for key, addon in machine.items():
            if key not in wanted or (addon["n"], addon["on"]) > (wanted[key]["n"], wanted[key]["on"]):
                wanted[key] = {field: addon[field] for field in ("name", "on", "n")}
    for key, addon in sorted(wanted.items()):
        if addon["on"] != (key in installed(ledger)):
            if busy():
                print("addon sync: WoW, Battle.net or Lightforge is open; the rest waits")
                return
            print(f"addon sync: {'adding' if addon['on'] else 'removing'} {addon['name']}", flush=True)
            mine.setdefault(key, {"name": addon["name"], "on": not addon["on"], "n": -1})["next"] = addon
            write(mine_path, mine)
            try:
                lightforge("addon-install" if addon["on"] else "addon-remove", key)
            except subprocess.TimeoutExpired:
                pass
            if addon["on"] != (key in installed(ledger)):
                print(f"addon sync: that did not work for {addon['name']}; trying again next time")
                continue
        if mine.get(key) != addon:
            mine[key] = addon
            write(mine_path, mine)


def main():
    if sys.argv[1:] not in (["record"], ["apply"], ["settle"]):
        raise SystemExit("usage: addons.py record|apply|settle")
    wtf = pathlib.Path(os.environ["WTF_DIR"])
    home = pathlib.Path.home()
    data_dir = pathlib.Path(os.environ.get("XDG_DATA_HOME") or home / ".local/share") / "lightforge/addons"
    config = pathlib.Path(os.environ.get("XDG_CONFIG_HOME") or home / ".config") / "lightforge/config.toml"
    if not (wtf / ".git").is_dir() or not config.exists():
        print("addon sync: WoW settings are not cloned or Lightforge is not set up; nothing to do")
        return
    mine_path = wtf / ".addons" / f"{os.uname().nodename}.json"
    if sys.argv[1] == "settle":
        mine = read(mine_path) or {}
        if any("next" in addon for addon in mine.values()):
            write(mine_path, settle(mine, installed(ledger_path(wtf, data_dir))))
        return
    # The launchers wait for this lock, so none opens while addon folders change.
    with open(wtf / ".git/wow-write.lock", "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        ledger = ledger_path(wtf, data_dir)
        if sys.argv[1] == "record":
            record(mine_path, installed(ledger))
        else:
            apply(mine_path, ledger)


if __name__ == "__main__":
    main()
