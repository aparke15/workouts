"""Desktop checks for the verification queue."""
import atexit
import os
import subprocess
import sys
import threading
import time
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

import turn


class TurnTests(unittest.TestCase):
    def setUp(self):
        folder = TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.queue = Path(folder.name)
        self.live = {os.getpid()}
        # os.kill(pid, 0) would end the process on Windows.
        for p in (patch.object(turn, "alive", lambda pid: pid in self.live), patch.object(atexit, "register"),
                  patch.dict(os.environ)):
            p.start()
            self.addCleanup(p.stop)
        os.environ.pop("VERIFY_NO_QUEUE", None)

    def ticket(self, when, pid):
        path = self.queue / f"{when:020d}-{pid}.ticket"
        path.write_text("elsewhere")
        return path

    def take(self, free=100e9):
        return turn.take_turn(self.queue, 0.01, lambda: free)

    def test_waits_for_an_earlier_run(self):
        first = self.ticket(1, 999_001)
        self.live.add(999_001)
        done = []
        waiter = threading.Thread(target=lambda: done.append(self.take()))
        waiter.start()
        time.sleep(0.2)
        self.assertEqual(done, [])
        first.unlink()
        waiter.join(5)
        self.assertTrue(done[0].exists())

    def test_a_run_that_gives_up_leaves_the_queue(self):
        code = ("import sys, pathlib, turn; "
                "print(turn.take_turn(pathlib.Path(sys.argv[1]), 0.01, lambda: 1e12).exists()); sys.exit('gave up')")
        run = subprocess.run([sys.executable, "-B", "-c", code, str(self.queue)], cwd=Path(__file__).parent,
                             capture_output=True, text=True)
        self.assertEqual((run.stdout.strip(), run.returncode, list(self.queue.iterdir())), ("True", 1, []))

    def test_a_killed_run_loses_its_place(self):
        dead = self.ticket(1, 999_002)
        self.assertTrue(self.take().exists())
        self.assertFalse(dead.exists())

    def test_a_later_run_does_not_hold_up_an_earlier_one(self):
        self.ticket(time.time_ns() + 10**12, 999_003)
        self.live.add(999_003)
        self.assertTrue(self.take().exists())

    def test_stops_when_the_disk_is_nearly_full(self):
        with self.assertRaisesRegex(SystemExit, "3.3 GB free"):
            self.take(3.3e9)


if __name__ == "__main__":
    unittest.main()
