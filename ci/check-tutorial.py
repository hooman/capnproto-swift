#!/usr/bin/env python3
"""Build and run the DocC tutorial's code against this checkout.

No other gate compiles the tutorial: DocC shows its files as text, and every other check skips
`*.docc`. This script makes the tutorial's final Package.swift (03-Package.swift) depend on
this checkout by path, adds its schema (02-Person.capnp), and for each main.swift step builds
and runs the package. Its output must equal the step's shown output, except the `$ swift run`
prompt line and trailing spaces, which editors strip.

Each step overwrites main.swift and rebuilds incrementally. A CI run once printed the previous
step's output, so the build had missed the change. The copy's modification time is therefore
set past every file in `.build`. If a step still fails, the script cleans the package and
retries that step once, printing `RETRY`, so a failure that survives a clean build is real.

Usage: ci/check-tutorial.py [--work DIR]. Requires a Swift toolchain and `capnp` (the
package's build-tool plugin runs it).
"""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
parser.add_argument('--work', type=Path)
args = parser.parse_args()

root = Path(__file__).resolve().parent.parent
resources = root / 'Sources/CapnpRuntime/CapnpRuntime.docc/Tutorials/GettingStartedWithCapnProto/Resources'
tutorial = resources.parent / 'GettingStarted.tutorial'
work = (args.work or Path(tempfile.mkdtemp(prefix='capnp-tutorial-'))).resolve()
package = work / 'GettingStarted'
shutil.rmtree(package, ignore_errors=True)
(package / 'Sources/GettingStarted').mkdir(parents=True)

# The step pairs, as the tutorial shows them: each main.swift step, then its output.
shown = re.findall(r'@Code\(name: "([^"]+)", file: "([^"]+)"\)', tutorial.read_text())
steps = [(code, output) for (name, code), (oname, output) in zip(shown, shown[1:])
         if name == 'main.swift' and oname == 'Output']
assert len(steps) == 3, f'expected 3 main.swift steps with output, found {steps}'

manifest = (resources / '03-Package.swift').read_text()
dependency = re.compile(r'\.package\(url: "https://github\.com/hooman/capnproto-swift", [^)]*\)\)')
assert dependency.search(manifest), '03-Package.swift no longer depends on capnproto-swift by URL'
(package / 'Package.swift').write_text(
    dependency.sub(f'.package(name: "capnproto-swift", path: "{root}")', manifest))
shutil.copy(resources / '02-Person.capnp', package / 'Sources/GettingStarted/Person.capnp')


def lines(text):
    return [line.rstrip() for line in text.strip().splitlines() if not line.startswith('$ ')]


def newest_build_time():
    build = package / '.build'
    times = [f.stat().st_mtime for f in build.rglob('*') if f.is_file()] if build.exists() else []
    return max(times, default=0)


def run():
    result = subprocess.run(['swift', 'run', '-q', 'GettingStarted'], cwd=package,
                            capture_output=True, text=True)
    return result, lines(result.stdout)


failed = False
for code, output in steps:
    main = package / 'Sources/GettingStarted/main.swift'
    shutil.copy(resources / code, main)
    stamp = max(os.stat(main).st_mtime, newest_build_time() + 2)
    os.utime(main, (stamp, stamp))
    expected = lines((resources / output).read_text())
    result, got = run()
    if result.returncode or got != expected:
        print(f'RETRY {code} after a clean build: exit {result.returncode}, got {got}', flush=True)
        subprocess.run(['swift', 'package', 'clean'], cwd=package, check=True)
        result, got = run()
    if result.returncode or got != expected:
        failed = True
        print(f'FAIL {code}: exit {result.returncode}\n  expected {expected}\n  got      {got}\n'
              f'{result.stderr[-2000:]}', file=sys.stderr)
    else:
        print(f'PASS {code} -> {output} ({len(got)} lines)')
if failed:
    raise SystemExit(1)
print(f'TUTORIAL CHECK: PASS ({len(steps)} steps)')
