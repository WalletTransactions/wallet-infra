"""Тесты решения о готовности: python3 -m unittest discover -s infra/satellite."""
import importlib.util
import os
import unittest

spec = importlib.util.spec_from_file_location("accel", os.path.join(os.path.dirname(__file__), "report-accel.py"))
accel = importlib.util.module_from_spec(spec)
spec.loader.exec_module(accel)
V = ("0.4.2", "0.4.2")


def src(**kw):
    return {"schema": 30, "dirty": False, "slot": "active", "seq": {"a": 10, "b": 3}, **kw}


def rep(**kw):
    return {"schema": 30, "copied": True, "seq": {"a": 10, "b": 3}, **kw}


class Decide(unittest.TestCase):
    def check(self, want, *args):
        ready, _, action = accel.decide(*args)
        self.assertEqual((ready, action), want)

    def test_ready(self):
        self.check((True, None), src(), rep(), V)
        self.check((True, None), src(), rep(seq={"a": 11, "b": 3}), V)

    def test_no_answer(self):
        self.check((False, None), None, rep(), V)
        self.check((False, None), src(), None, V)

    def test_behind_or_unknown_stream(self):
        self.check((False, "wait"), src(), rep(seq={"a": 9, "b": 3}), V)
        self.check((False, "wait"), src(), rep(seq={"a": 10}), V)

    def test_copying_ignores_schema(self):
        self.check((False, "wait"), src(), rep(copied=False, schema=None, seq={}), V)

    def test_schema(self):
        self.check((False, "recreate"), src(schema=31), rep(), V)
        self.check((False, None), src(schema=31, dirty=True), rep(), V)

    def test_slot(self):
        for slot in (None, "lost"):
            self.check((False, "recreate"), src(slot=slot), rep(), V)
        self.check((False, "wait"), src(slot="idle"), rep(), V)
        # Pi восстановлена из дампа: на реплике номера больше, но слота уже нет.
        self.check((False, "recreate"), src(slot=None, seq={"a": 5, "b": 3}), rep(), V)

    def test_no_replica(self):
        self.check((False, "recreate"), src(slot=None), {"exists": False}, V)

    def test_versions(self):
        for v in (("0.4.2", "0.4.1"), (None, "0.4.2"), ("0.4.2", None), (None, None)):
            self.check((False, None), src(), rep(), v)


class Track(unittest.TestCase):
    def test_one_miss_keeps_open(self):
        t = accel.Tracker(stuck=600)
        self.assertEqual(t.step(0, True, None), (True, False))
        self.assertEqual(t.step(5, False, "wait"), (True, False))
        self.assertEqual(t.step(10, False, "wait"), (False, False))
        self.assertEqual(t.step(15, True, None), (True, False))

    def test_first_miss_does_not_open(self):
        self.assertEqual(accel.Tracker().step(0, False, None), (False, False))

    def test_recreate_closes_at_once_and_backs_off(self):
        t = accel.Tracker()
        t.step(0, True, None)
        self.assertEqual(t.step(5, False, "recreate"), (False, True))
        self.assertEqual(t.step(10, False, "recreate"), (False, False))
        self.assertEqual(t.step(66, False, "recreate"), (False, True))
        self.assertEqual(t.step(130, False, "recreate"), (False, False))
        self.assertEqual(t.step(190, False, "recreate"), (False, True))

    def test_stuck(self):
        t = accel.Tracker(stuck=600)
        self.assertEqual(t.step(0, False, "wait"), (False, False))
        self.assertEqual(t.step(599, False, "wait"), (False, False))
        self.assertEqual(t.step(600, False, "wait"), (False, True))

    def test_pi_silence_is_not_stuck(self):
        t = accel.Tracker(stuck=600)
        t.step(0, False, "wait")
        t.step(300, False, None)
        self.assertEqual(t.step(700, False, "wait"), (False, False))


if __name__ == "__main__":
    unittest.main()
