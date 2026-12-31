"""Bounded JSON Lines transport for local CLI checks on macOS."""
from contextlib import contextmanager
import json
import os
import select
import subprocess
import time

MAX_LINE = 1 << 20  # LF is a delimiter, not part of the payload.
TIMEOUT = 5


def _unique(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError('duplicate JSON key in CLI response')
    return obj


def decode(raw):
    return json.loads(raw.decode('utf-8'), object_pairs_hook=_unique)


@contextmanager
def session(command):
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0) as child:
        try:
            os.set_blocking(child.stdin.fileno(), False)
            os.set_blocking(child.stdout.fileno(), False)
            yield child
            child.stdin.close()
            if child.wait(timeout=TIMEOUT):
                raise ValueError('CLI exited unsuccessfully')
            if os.read(child.stdout.fileno(), 1):
                raise ValueError('extra CLI output')
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()


def responses(child, data, count, *, close=False):
    """Pump both pipes so large input cannot block a child writing replies."""
    pending = memoryview(data)
    lines, line = [], bytearray()
    start = time.monotonic()
    deadline = start + TIMEOUT
    while len(lines) < count:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError('CLI response deadline exceeded')
        readable, writable, _ = select.select(
            [child.stdout], [child.stdin] if pending else [], [], remaining)
        if time.monotonic() >= deadline:
            raise TimeoutError('CLI response deadline exceeded')
        if writable:
            pending = pending[os.write(child.stdin.fileno(), pending):]
            if not pending and close:
                child.stdin.close()
        if not readable:
            continue
        chunk = os.read(child.stdout.fileno(), min(65536, MAX_LINE + 1 - len(line)))
        if not chunk:
            raise EOFError('CLI closed before LF')
        parts = chunk.split(b'\n')
        for part in parts[:-1]:
            line.extend(part)
            lines.append(bytes(line))
            line.clear()
            if len(lines) > count:
                raise ValueError('extra CLI response')
            # Partial progress never extends the deadline. Preserve the batch cap.
            deadline = min(start + 30, time.monotonic() + TIMEOUT)
        line.extend(parts[-1])
        if len(line) > MAX_LINE:
            raise ValueError('CLI response exceeds 1 MiB')
    if pending or line:
        raise ValueError('unexpected CLI output or incomplete request')
    return lines


def exchange(child, request):
    return responses(child, request, 1)[0]


def single(executable, request):
    with session([executable]) as child:
        return decode(responses(child, request, 1, close=True)[0])
