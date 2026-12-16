import socket
import tempfile
import unittest
from pathlib import Path

from ensure_daemon import ensure_daemon, needs_daemon


class StartupTest(unittest.TestCase):
    def setUp(self):
        directory = self.enterContext(tempfile.TemporaryDirectory())
        self.path = directory + '/daemon.sock'

    def test_missing_and_stale(self):
        self.assertTrue(needs_daemon(self.path))
        with socket.socket(socket.AF_UNIX) as server:
            server.bind(self.path)
        self.assertTrue(needs_daemon(self.path))

    def test_unrelated_file(self):
        Path(self.path).touch()
        self.assertFalse(needs_daemon(self.path))

    def test_busy_listener_and_full_queue(self):
        with socket.socket(socket.AF_UNIX) as server:
            server.bind(self.path)
            server.listen(1)
            # Never accept or reply. A probe must neither read a response
            # nor try to launch a replacement when the queue fills up.
            for _ in range(5):
                ensure_daemon('/no/such/daemon', self.path, self.path + '.log')
            self.assertTrue(Path(self.path).is_socket())


if __name__ == '__main__':
    unittest.main()
