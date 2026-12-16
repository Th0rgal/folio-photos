"""Start folio-photosd only if its socket is missing or stale."""

import errno
from pathlib import Path
import socket
import subprocess
import sys
import time


def needs_daemon(path):
    # A full listen queue (EAGAIN) still means a daemon owns the socket.
    # Never replace a live endpoint just because its catalog is busy.
    with socket.socket(socket.AF_UNIX) as client:
        client.setblocking(False)
        result = client.connect_ex(path)
    return result == errno.ENOENT or (
        result == errno.ECONNREFUSED and Path(path).is_socket()
    )


def ensure_daemon(binary, path, log):
    if not needs_daemon(path):
        return
    with open(log, 'wb') as output:
        daemon = subprocess.Popen(
            [binary, 'daemon', '--socket', path], start_new_session=True,
            stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.STDOUT,
        )
    # Give a new daemon time to bind before the UI's first async refresh.
    for _ in range(40):
        if not needs_daemon(path) or daemon.poll() is not None:
            break
        time.sleep(0.05)


if __name__ == '__main__':
    ensure_daemon(*sys.argv[1:])
