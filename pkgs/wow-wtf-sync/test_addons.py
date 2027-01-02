"""Two machines sharing WTF/.addons, with a stand-in for Lightforge."""

import importlib.util
import json
import pathlib
import sys
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("addons", sys.argv.pop(1))
addons = importlib.util.module_from_spec(spec)
spec.loader.exec_module(addons)


class Machine:
    def __init__(self, root, name):
        self.data = root / name
        self.data.mkdir()
        self.mine = root / "shared" / f"{name}.json"
        self.broken, self.calls = set(), []

    def ledger(self):
        return addons.read(self.data / "wowf-1.json") or {"addons": []}

    def have(self):
        return {a["id"] for a in self.ledger()["addons"]}

    def set(self, *ids):
        ledger = {"addons": [{"provider": "curse", "id": i, "name": i.upper()} for i in ids]}
        (self.data / "wowf-1.json").write_text(json.dumps(ledger))
        (self.data / "wowf-1.history.json").write_text("{}")

    def lightforge(self, command, key):
        addon = key.split(":")[1]
        self.calls.append((command, addon))
        if addon not in self.broken:
            self.set(*(self.have() | {addon} if command == "addon-install" else self.have() - {addon}))

    def record(self):
        addons.record(self.mine, addons.installed(self.data / "wowf-1.json"))

    def sync(self, busy=False):
        addons.lightforge, addons.busy = self.lightforge, lambda: busy
        addons.apply(self.mine, self.data / "wowf-1.json")


class Addons(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = pathlib.Path(temp.name)
        self.pc, self.deck = Machine(root, "pc"), Machine(root, "deck")
        self.pc.set("a", "b")
        self.pc.sync()
        self.deck.sync()

    def both(self, *ids):
        self.assertEqual((self.pc.have(), self.deck.have()), (set(ids), set(ids)))

    def test_new_machine_gets_everything(self):
        self.both("a", "b")
        self.assertEqual(self.pc.calls, [])

    def test_add_and_remove_travel_both_ways(self):
        self.deck.set("a", "c")
        self.deck.sync()
        self.pc.sync()
        self.both("a", "c")
        self.pc.set("a", "b", "c")
        self.pc.sync()
        self.deck.sync()
        self.both("a", "b", "c")
        self.pc.sync()
        self.both("a", "b", "c")

    def test_newest_choice_wins(self):
        self.pc.set("a")
        self.pc.record()
        self.deck.set("a")
        self.deck.sync()
        self.deck.set("a", "b")
        self.deck.sync()
        self.pc.sync()
        self.both("a", "b")

    def test_failed_install_is_not_a_removal(self):
        self.deck.broken = {"c"}
        self.pc.set("a", "b", "c")
        self.pc.sync()
        self.deck.sync()
        self.deck.sync()
        self.pc.sync()
        self.assertEqual(self.pc.have(), {"a", "b", "c"})
        self.deck.broken = set()
        self.deck.sync()
        self.both("a", "b", "c")

    def test_lost_list_is_restored_not_spread(self):
        (self.deck.data / "wowf-1.json").unlink()
        self.deck.sync()
        self.pc.sync()
        self.both("a", "b")

    def test_new_machine_does_not_bring_back_removed_addons(self):
        self.pc.set("a")
        self.pc.sync()
        self.deck.mine.unlink()
        self.deck.sync()
        self.both("a")

    def test_killed_after_a_removal_is_not_a_new_choice(self):
        self.pc.set("a")
        self.pc.sync()
        for command in ("dies after", "dies before"):
            real = self.deck.lightforge

            def dies(*args):
                if command == "dies after":
                    real(*args)
                raise KeyboardInterrupt

            self.deck.lightforge = dies
            with self.assertRaises(KeyboardInterrupt):
                self.deck.sync()
            self.deck.lightforge = real
            self.pc.set("a", "b")
            self.pc.sync()
            self.deck.sync()
            self.pc.sync()
            self.both("a", "b")
            self.pc.set("a")
            self.pc.sync()

    def test_reinstall_where_a_removal_was_killed(self):
        self.pc.set("a")
        self.pc.sync()
        real = self.deck.lightforge

        def dies(*args):
            real(*args)
            raise KeyboardInterrupt

        self.deck.lightforge = dies
        with self.assertRaises(KeyboardInterrupt):
            self.deck.sync()
        self.deck.lightforge = real
        mine = addons.settle(addons.read(self.deck.mine), addons.installed(self.deck.data / "wowf-1.json"))
        addons.write(self.deck.mine, mine)
        self.deck.set("a", "b")
        self.deck.sync()
        self.pc.sync()
        self.both("a", "b")

    def test_reinstall_after_a_remote_removal_sticks(self):
        self.deck.set("a")
        self.deck.sync()
        self.pc.sync()
        self.both("a")
        self.pc.set("a", "b")
        self.pc.sync()
        self.deck.sync()
        self.both("a", "b")

    def test_removing_an_addon_twice(self):
        for _ in range(2):
            self.pc.set("a")
            self.pc.sync()
            self.deck.sync()
            self.both("a")
            self.deck.set("a", "b")
            self.deck.sync()
            self.pc.sync()
            self.both("a", "b")

    def test_waits_while_open(self):
        self.pc.set("a", "b", "c")
        self.pc.sync()
        self.deck.sync(busy=True)
        self.assertEqual(self.deck.have(), {"a", "b"})
        self.deck.sync()
        self.both("a", "b", "c")


unittest.main()
