"""One verification at a time on this Mac, first come first served. See ios/README.md."""
import atexit
import os
from pathlib import Path
import shutil
import sys
import tempfile
import time

QUEUE = Path.home() / "Library/Caches/WorkoutGuyVerify"
FREE_GB = 15  # A full run once left 3.3 GB on Gaius.


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        pass
    return True


def ahead(queue, ticket):
    """The oldest live run that queued before this one. Clears tickets of runs that were killed."""
    for other in sorted(queue.glob("*.ticket")):
        if other.name == ticket.name:
            return None
        pid = int(other.stem.split("-")[1])
        if alive(pid):
            return pid, other
        other.unlink(missing_ok=True)
    return None


def describe(ticket):
    try:
        return ticket.read_text()
    except FileNotFoundError:  # It finished just now.
        return ""


def take_turn(queue=QUEUE, poll=15, free=lambda: shutil.disk_usage(tempfile.gettempdir()).free):
    if os.getenv("VERIFY_NO_QUEUE"):
        return None
    queue.mkdir(parents=True, exist_ok=True)
    ticket = queue / f"{time.time_ns():020d}-{os.getpid()}.ticket"
    ticket.write_text(f"{Path.cwd()} {' '.join(sys.argv[1:])}".strip())
    atexit.register(ticket.unlink, missing_ok=True)
    time.sleep(min(poll, 1))  # Let a run that started in the same moment write its ticket.
    started, shown = time.monotonic(), None
    while found := ahead(queue, ticket):
        if found[0] != shown:
            shown = found[0]
            print(f"Waiting for verification {shown}: {describe(found[1])}")
        time.sleep(poll)
    if shown:
        print(f"Queue wall {time.monotonic() - started:.2f}s")
    if free() < FREE_GB * 1e9:
        sys.exit(f"Only {free() / 1e9:.1f} GB free. Verification needs {FREE_GB} GB")
    return ticket
