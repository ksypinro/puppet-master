"""Bounded JSON and private, exclusive output shared by offline tools."""
import json
import os
import stat
from pathlib import Path

LIMIT = 16 * 1024 * 1024

def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError('duplicate JSON key')
        result[key] = value
    return result

def loads(raw):
    if len(raw.encode('utf-8') if isinstance(raw, str) else raw) > LIMIT:
        raise ValueError('JSON byte budget exceeded')
    return json.loads(raw, object_pairs_hook=unique_object,
                      parse_constant=lambda value: (_ for _ in ()).throw(ValueError('nonfinite JSON')))

def read(path, limit=LIMIT):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_size > limit:
            raise ValueError('expected a bounded regular file')
        with os.fdopen(fd, 'rb', closefd=False) as source:
            data = source.read(limit + 1)
        if len(data) > limit:
            raise ValueError('file grew beyond byte budget')
        return data
    finally:
        os.close(fd)

def write_new(path, value):
    data = (json.dumps(value, sort_keys=True, ensure_ascii=True, allow_nan=False, indent=2) + '\n').encode()
    if len(data) > LIMIT:
        raise ValueError('output byte budget exceeded')
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, 'wb') as out:
        out.write(data)

def rows(path):
    values = [loads(line) for line in read(path).splitlines() if line.strip()]
    if len(values) > 10000 or any(not isinstance(v, dict) for v in values):
        raise ValueError('invalid row collection')
    return values
