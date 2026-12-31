"""Validate the development CLI bundle in memory. Only --output saves an archive."""
import argparse
from contextlib import ExitStack
import hashlib
import io
import json
import os
from pathlib import Path
import platform
import re
import stat
import tempfile
import zipfile

if __package__:
    from .cli_io import single
else:
    from cli_io import single


def regular_bytes(path, *, executable=False):
    # Pin each parent and read from the checked descriptor. ZipFile.write reopens by name.
    path = Path(path)
    if not path.name or '..' in path.parts:
        raise ValueError('Invalid bundle path')
    with ExitStack() as stack:
        parent = None
        flags = os.O_RDONLY | os.O_NOFOLLOW
        for part in path.parts[:-1]:
            parent = os.open(part, flags | os.O_DIRECTORY, dir_fd=parent)
            stack.callback(os.close, parent)
        fd = os.open(path.name, flags | os.O_NONBLOCK, dir_fd=parent)
        stack.callback(os.close, fd)
        mode = os.fstat(fd).st_mode
        if not stat.S_ISREG(mode) or (executable and not mode & 0o111):
            raise ValueError(f'Invalid bundle member: {path}')
        with os.fdopen(fd, 'rb', closefd=False) as source:
            return source.read()


def bundle(cli, output):
    version_bytes = regular_bytes('VERSION')
    version = version_bytes.decode().strip()
    if not re.fullmatch(r'(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}(?:-dev\.[1-9][0-9]*)?', version):
        raise ValueError('Use MAJOR.MINOR.PATCH with an optional -dev.N suffix')
    name = f'nemuoki-{version}-macos-{platform.machine()}.zip'
    files = ['LICENSE', 'README.md', 'docs/contract.md', 'contracts/v1/schema.json',
             'contracts/v1/cases.json', 'examples/request.jsonl']
    binary = regular_bytes(cli, executable=True)
    data = io.BytesIO()
    with zipfile.ZipFile(data, 'w', zipfile.ZIP_DEFLATED) as archive:
        entry = zipfile.ZipInfo('bin/nemuoki')
        entry.external_attr = (stat.S_IFREG | 0o755) << 16
        archive.writestr(entry, binary, compress_type=zipfile.ZIP_DEFLATED)
        archive.writestr('VERSION', version_bytes)
        for path in files:
            archive.writestr(path, regular_bytes(path))
    with zipfile.ZipFile(data) as archive:
        if archive.testzip() or not (archive.getinfo('bin/nemuoki').external_attr >> 16) & 0o111:
            raise ValueError('Corrupt archive or missing execute bit')
        request = archive.read('examples/request.jsonl')
        # Run precisely the archived payload, even if a source path was replaced.
        with tempfile.TemporaryDirectory() as directory:
            staged = Path(directory) / 'nemuoki'
            staged.write_bytes(archive.read('bin/nemuoki'))
            staged.chmod(0o700)
            reply = single(staged, request)
        examples = re.findall(r'```json\n(.*?)\n```', archive.read('README.md').decode(), re.S)
        if [json.loads(s) for s in examples] != [json.loads(request), reply]:
            raise ValueError('README request/response differs from the packaged CLI')
    if output:
        output.mkdir(parents=True, exist_ok=True)
        with (output / name).open('xb') as dest:
            dest.write(data.getbuffer())
        print(output / name, 'SHA-256', hashlib.sha256(data.getbuffer()).hexdigest())
    else:
        print(f'{name}: archive and README verified')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('cli', type=Path)
    parser.add_argument('--output', type=Path)
    args = parser.parse_args()
    bundle(args.cli, args.output)
