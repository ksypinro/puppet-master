"""Offline checks for the bounded macOS storage-pressure fixture."""
import errno
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import qualify_macos_storage_pressure as pressure
import qualify_macos_phase10 as phase10


class StoragePressureTests(unittest.TestCase):
    def test_fill_helper_stops_only_after_enospc(self):
        with tempfile.TemporaryDirectory() as scratch:
            path = Path(scratch) / 'filler.bin'
            with patch.object(pressure.os, 'urandom', return_value=b'1234'), \
                    patch.object(pressure.os, 'write', side_effect=[4, OSError(errno.ENOSPC, 'full')]), \
                    patch.object(pressure.os, 'fsync', return_value=0):
                result = pressure.fill_to_enospc(path, chunk_size=4)
            self.assertEqual(result['bytes_written'], 4)
            self.assertEqual(result['full_errno'], errno.ENOSPC)
            self.assertEqual(result['full_error'], 'No space left on device')

    def test_fill_helper_rejects_no_progress(self):
        with tempfile.TemporaryDirectory() as scratch:
            path = Path(scratch) / 'filler.bin'
            with patch.object(pressure.os, 'urandom', return_value=b'1234'), \
                    patch.object(pressure.os, 'write', return_value=0), \
                    self.assertRaises(OSError) as error:
                pressure.fill_to_enospc(path, chunk_size=4)
            self.assertEqual(error.exception.errno, errno.EIO)

    def test_volume_size_is_bounded(self):
        for size in (63, 513):
            with self.subTest(size=size), tempfile.TemporaryDirectory() as scratch:
                with patch.object(pressure.platform, 'system', return_value='Darwin'), \
                        self.assertRaises(ValueError):
                    pressure.qualify(Path(scratch) / 'run', size)
                self.assertFalse((Path(scratch) / 'run').exists())

    def test_runner_hashes_storage_lane_and_keeps_remaining_gates(self):
        paths = phase10.sources()
        self.assertIn('tools/qualify_macos_storage_pressure.py', paths)
        self.assertIn('tools/test_macos_storage_pressure.py', paths)
        self.assertIn('T12-storage-pressure', phase10.REMAINING)


if __name__ == '__main__':
    unittest.main()
