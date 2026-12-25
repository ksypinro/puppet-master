import hashlib
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import macos_media_derivative as derivative
from test_macos_model_media import png


class DerivativeTests(unittest.TestCase):
    def test_crop_resize_maps_output_edges_to_parent(self):
        g = derivative.geometry(100, 80, 40, 20, (10, 20, 20, 10))
        self.assertEqual(g['output_to_parent_affine'], [.5, 0, 10, 0, .5, 20])
        self.assertEqual(g['parent_to_output_affine'], [2, 0, -20, 0, 2, -40])
        self.assertIn('not input authority', g['desktop_mapping'])

    def test_bounds_and_noninteger_geometry(self):
        for args in [(100, 80, 0, 1, None), (100, 80, 4096, 4096, None),
                     (100, 80, 10, 10, (-1, 0, 2, 2)), (100, 80, 10, 10, (99, 0, 2, 2)),
                     (100, 80, True, 10, None), (100, 80, 10, 10, (1, 2))]:
            with self.subTest(args=args), self.assertRaises(ValueError):derivative.geometry(*args)

    def test_derivative_is_exclusive_and_hash_bound(self):
        with tempfile.TemporaryDirectory() as scratch:
            root = Path(scratch).resolve()
            source, output = root / 'source.png', root / 'output.png'
            source.write_bytes(png())
            artifact = {'artifact_id': 'source-1', 'mime_type': 'image/png', 'width': 1, 'height': 1,
                        'sha256': hashlib.sha256(png()).hexdigest()}
            with patch.object(derivative.shutil, 'which', return_value='/fixture/ffmpeg'), \
                    patch.object(derivative.subprocess, 'check_output', return_value='fixture ffmpeg\n'), \
                    patch.object(derivative.subprocess, 'run', return_value=subprocess.CompletedProcess([], 0, png(), b'')) as run:
                receipt = derivative.derive_png(source, artifact, output, 1, 1)
                self.assertEqual(run.call_args.kwargs['input'], png())
                self.assertEqual(receipt['parent_sha256'], artifact['sha256'])
                self.assertEqual(receipt['sha256'], hashlib.sha256(output.read_bytes()).hexdigest())
                self.assertEqual(output.stat().st_mode & 0o777, 0o600)
                with self.assertRaises(FileExistsError):derivative.derive_png(source, artifact, output, 1, 1)
                with self.assertRaises(ValueError):derivative.derive_png(source, artifact | {'sha256': 'wrong'}, root / 'other.png', 1, 1)


if __name__ == '__main__':unittest.main()
