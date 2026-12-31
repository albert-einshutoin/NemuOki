"""Exercise the CLI checks with disposable pipes and synthetic bundle inputs."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import bench
import verify
from script.products import cli_io, package_cli


class ResponseTests(unittest.TestCase):
    def run_fake(self, method, programs, failure, pattern):
        children = []
        popen = subprocess.Popen
        commands = iter(programs)

        def launch(command, **kwargs):
            child = popen([sys.executable, '-c', next(commands)], **kwargs)
            children.append(child)
            return child

        with patch.object(subprocess, 'Popen', launch):
            with self.assertRaisesRegex(failure, pattern):
                method('unused')
        self.assertEqual(len(children), len(programs))
        for child in children:
            self.assertIsNotNone(child.returncode)
            with self.assertRaises(ChildProcessError):
                os.waitpid(child.pid, os.WNOHANG)

    def test_partial_and_trickling_replies_time_out_and_are_reaped(self):
        start = "import sys,time; sys.stdin.buffer.readline(); print('{', end='', flush=True)\n"
        with patch.object(cli_io, 'TIMEOUT', 0.5):
            self.run_fake(verify.verify, [start + 'time.sleep(2)'], TimeoutError, 'deadline')
            self.run_fake(bench.bench, [start + (
                "for i in range(20): time.sleep(.05); print(' ', end='', flush=True)"
            )], TimeoutError, 'deadline')

    def test_duplicate_keys_even_if_last_value_is_correct(self):
        example = json.loads(Path('examples/request.jsonl').read_text())
        case = json.loads(Path('contracts/v1/cases.json').read_text())[0]
        example.pop('input')
        example['expectedRevision'] = example.pop('revision')
        example['output'] = case['output']
        good = json.dumps(example)
        bad = '{"schema":"wrong",' + good[1:]
        nested = good.replace('"reason":', '"\\u0072eason":"wrong","reason":')
        for method, reply in [(verify.verify, bad), (bench.bench, nested)]:
            self.assertEqual(json.loads(reply), example)
            self.run_fake(method, [f'import sys; sys.stdin.readline(); print({reply!r},flush=True)'],
                          ValueError, 'duplicate JSON key')
        # The second child handles the entire batch after a successful live probe.
        batch = f'import sys; data=sys.stdin.buffer.read(); print(({bad!r}+"\\n")*(data.count(b"\\n")+1),end="")'
        self.run_fake(verify.verify, [f'import sys; sys.stdin.readline(); print({good!r},flush=True)', batch],
                      ValueError, 'duplicate JSON key')

    def test_limit_excludes_lf_and_resets_for_each_response(self):
        for n in (cli_io.MAX_LINE, cli_io.MAX_LINE + 1):
            code = f'import sys; sys.stdin.buffer.read(); print("a"*{n}); print("ok")'
            with self.subTest(n=n):
                if n == cli_io.MAX_LINE:
                    with cli_io.session([sys.executable, '-c', code]) as child:
                        replies = cli_io.responses(child, b'a\nb', 2, close=True)
                        self.assertEqual(replies, [b'a' * n, b'ok'])
                else:
                    with self.assertRaisesRegex(ValueError, '1 MiB'):
                        with cli_io.session([sys.executable, '-c', code]) as child:
                            cli_io.responses(child, b'a\nb', 2, close=True)

    def test_eof_and_excess_output_are_rejected(self):
        for code, error, pattern in [("print('{}',end='')", EOFError, 'before LF'),
                                     ("print('{}\\n{}')", ValueError, 'extra CLI')]:
            self.run_fake(bench.bench, ['import sys; sys.stdin.readline(); ' + code], error, pattern)


class BundleTests(unittest.TestCase):
    def test_no_symlink_or_special_member_can_be_packaged(self):
        with tempfile.TemporaryDirectory() as tmp:
            parent = Path(tmp)
            outside = parent / 'outside'
            outside.write_text('0.1.0')
            outside.chmod(0o700)
            (parent / 'fixture').mkdir()
            old = Path.cwd()
            os.chdir(parent / 'fixture')
            try:
                paths = ['VERSION', 'LICENSE', 'README.md', 'docs/contract.md',
                         'contracts/v1/schema.json', 'contracts/v1/cases.json',
                         'examples/request.jsonl', 'cli']
                for name in paths:
                    p = Path(name)
                    p.parent.mkdir(exist_ok=True, parents=True)
                    p.write_text('0.1.0' if name == 'VERSION' else '{}')
                Path('cli').chmod(0o700)
                with patch.object(package_cli, 'single') as run:
                    for name in paths + ['docs']:
                        with self.subTest(member=name):
                            p = Path(name)
                            p.rename('original')
                            p.symlink_to(Path.cwd() / 'original' if name == 'docs' else outside)
                            with self.assertRaises(OSError):
                                package_cli.bundle(Path('cli'), Path('out'))
                            p.unlink()
                            Path('original').rename(p)
                    Path('LICENSE').unlink()
                    os.mkfifo('LICENSE')
                    with self.assertRaisesRegex(ValueError, 'Invalid bundle member'):
                        package_cli.bundle(Path('cli'), Path('out'))
                    run.assert_not_called()
                    self.assertFalse(Path('out').exists())
            finally:
                os.chdir(old)
