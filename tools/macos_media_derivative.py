"""Bounded PNG crop/resize with exact parent-pixel transform provenance."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import uuid

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'evals/macos-driver/harness'))
from host import validate_png
from safeio import read


def geometry(source_width, source_height, width, height, crop=None):
    region = list(crop) if crop is not None else [0, 0, source_width, source_height]
    values = [source_width, source_height, width, height] + region
    if len(region) != 4 or any(type(v) is not int for v in values):
        raise ValueError('integer dimensions and a four-integer crop required')
    x, y, w, h = region
    if (not 0 < width <= 4096 or not 0 < height <= 4096 or width * height > 4194304
            or min(source_width, source_height, w, h) <= 0 or min(x, y) < 0
            or x + w > source_width or y + h > source_height):
        raise ValueError('crop or output dimensions outside bounded image')
    return {'type': 'crop_resize', 'crop_parent_pixels': {'x': x, 'y': y, 'width': w, 'height': h},
            'parent_dimensions': {'width': source_width, 'height': source_height},
            'output_dimensions': {'width': width, 'height': height},
            'coordinate_space': 'image_pixels_top_left', 'mapping_convention': 'pixel-edge coordinates',
            'output_to_parent_affine': [w / width, 0, x, 0, h / height, y],
            'parent_to_output_affine': [width / w, 0, -x * width / w, 0, height / h, -y * height / h],
            'filter': 'nearest_neighbor', 'desktop_mapping': 'unavailable; not input authority'}


def derive_png(path, artifact, output, width, height, crop=None):
    data = read(Path(path), 2 * 1024 * 1024)
    dimensions = validate_png(data)
    digest = hashlib.sha256(data).hexdigest()
    if (artifact.get('mime_type') != 'image/png' or artifact.get('sha256') != digest
            or not isinstance(artifact.get('artifact_id'), str) or not artifact['artifact_id']
            or dimensions != {key: artifact.get(key) for key in ('width', 'height')}):
        raise ValueError('parent artifact receipt mismatch')
    transform = geometry(dimensions['width'], dimensions['height'], width, height, crop)
    output = Path(output)
    if not output.is_absolute() or output.suffix.lower() != '.png' or output.parent.resolve() != output.parent:
        raise ValueError('absolute PNG output in a directory without symlinks required')
    if output.exists() or output.is_symlink():raise FileExistsError('derivative output already exists')
    decoder = shutil.which('ffmpeg')
    if not decoder:raise ValueError('PNG derivation requires ffmpeg')
    c = transform['crop_parent_pixels']
    filter_spec = f"crop={c['width']}:{c['height']}:{c['x']}:{c['y']},scale={width}:{height}:flags=neighbor"
    version = subprocess.check_output([decoder, '-version'], text=True, timeout=5).splitlines()[0]
    result = subprocess.run([decoder, '-v', 'error', '-xerror', '-f', 'image2pipe', '-c:v', 'png',
                             '-i', 'pipe:0', '-vf', filter_spec, '-frames:v', '1', '-pix_fmt', 'rgb24',
                             '-f', 'image2pipe', '-c:v', 'png', 'pipe:1'],
                            input=data, capture_output=True, timeout=15, check=True)
    if validate_png(result.stdout) != {'width': width, 'height': height}:
        raise ValueError('derived PNG dimensions mismatch')
    fd = os.open(output, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    try:
        with os.fdopen(fd, 'wb') as stream:
            stream.write(result.stdout)
            stream.flush()
            os.fsync(stream.fileno())
    except Exception:
        output.unlink(missing_ok=True)
        raise
    return {'artifact_id': uuid.uuid4().hex, 'mime_type': 'image/png', 'path': str(output),
            'width': width, 'height': height, 'sha256': hashlib.sha256(result.stdout).hexdigest(),
            'parent_artifact_id': artifact['artifact_id'], 'parent_sha256': digest,
            'transform': transform, 'encoder': version}
