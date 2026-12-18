import argparse
import os
from pathlib import Path
import runpy
import socket
import tempfile
import unittest
from unittest.mock import patch

module = runpy.run_path(str(Path(__file__).resolve().parents[1] / "fcvm"))


class PrivateVsock(unittest.TestCase):
    def test_default_enables_nothing(self):
        with module["private_vsock"](argparse.Namespace(vsock_dir=None)) as socket_path:
            self.assertIsNone(socket_path)

    def test_permissions_reservation_and_cleanup(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(os, "geteuid", return_value=1000):
            d = Path(tmp)
            args = argparse.Namespace(vsock_dir=d, jail_user=None)
            d.chmod(0o755)
            with self.assertRaisesRegex(ValueError, "owner-only"), module["private_vsock"](args):
                pass
            d.chmod(0o700)
            with module["private_vsock"](args) as path:
                other = d / "guest.vsock_3456"
                other.touch()
                with self.assertRaisesRegex(ValueError, "another VM"), module["private_vsock"](args):
                    pass
                with socket.socket(socket.AF_UNIX) as listener:
                    listener.bind(str(path))
            self.assertFalse(path.exists())
            self.assertTrue(other.exists())

    def test_preexisting_socket_path_is_not_removed(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(os, "geteuid", return_value=1000):
            d = Path(tmp)
            path = d / "guest.vsock"
            path.touch()
            args = argparse.Namespace(vsock_dir=d, jail_user=None)
            with self.assertRaisesRegex(ValueError, "already exists"), module["private_vsock"](args):
                pass
            self.assertTrue(path.exists())


if __name__ == "__main__":
    unittest.main()
