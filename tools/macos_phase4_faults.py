"""Harness-only deterministic barrier coordination; never installed into a driver request."""
import json
import random
import time
from pathlib import Path

POINTS = ('input_prepared', 'before_intent', 'after_intent', 'before_permit', 'after_permit',
          'before_call', 'after_call', 'before_fixture_commit', 'after_fixture_commit',
          'before_receipt', 'after_receipt') + tuple('after_unit_'+str(i) for i in range(64))

def ordered_points(seed):
    result = list(POINTS)
    random.Random(seed).shuffle(result)
    return result

def await_barrier(root: Path, point: str, nonce: str, timeout=10):
    if point not in POINTS or not 0 < timeout <= 60:
        raise ValueError('invalid barrier configuration')
    path = root / (point + '.' + nonce + '.entered')
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if path.exists():
            if path.is_symlink() or path.stat().st_mode & 0o077:
                raise ValueError('unsafe acknowledgment')
            record = json.loads(path.read_text())
            if record.get('nonce') != nonce or record.get('point') != point:
                raise ValueError('wrong barrier acknowledgment')
            return record
        time.sleep(.005)
    raise TimeoutError(point)

def release_barrier(root: Path, point: str, nonce: str):
    if point not in POINTS or len(nonce) < 32:
        raise ValueError('invalid release')
    path = root / (point + '.' + nonce + '.release')
    import os
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    try:
        os.write(fd, nonce.encode()); os.fsync(fd)
    finally:
        os.close(fd)


def await_fixture_barrier(root: Path, operation: str, phase: str, timeout=10):
    if operation not in {'apply','submit','delayed'} or phase not in {'before','after'} or not 0 < timeout <= 60:
        raise ValueError('invalid fixture barrier')
    point = f'{phase}_{operation}_commit'
    path = root / (point+'.entered')
    deadline = time.monotonic()+timeout
    while time.monotonic() < deadline:
        if path.exists():
            if path.is_symlink() or path.stat().st_mode & 0o077 or path.read_text() != point+'\n':
                raise ValueError('wrong independent fixture acknowledgment')
            return point
        time.sleep(.005)
    raise TimeoutError(point)


def release_fixture_barrier(root: Path, point: str):
    import os
    if point not in {f'{phase}_{operation}_commit' for phase in ('before','after') for operation in ('apply','submit','delayed')}:
        raise ValueError('invalid fixture point')
    fd = os.open(root/(point+'.release'), os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW, 0o600)
    try:
        os.write(fd, (point+'\n').encode()); os.fsync(fd)
    finally:
        os.close(fd)
