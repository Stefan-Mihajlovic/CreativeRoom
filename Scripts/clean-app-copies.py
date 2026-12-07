#!/usr/bin/env python3
"""Remove obsolete CreativeRoom bundles, never documents or preferences.

Dry-run by default. The shared /Applications installation is always retained.
Other macOS users' private applications are deliberately outside automatic scope.
"""
import argparse
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess

REGISTRAR = '/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister'
BUNDLE_ID = 'studio.creativeroom.editor'
KEEP = Path('/Applications/CreativeRoom.app').resolve()
HOME_DIR = Path.home().resolve()
REPO = Path(__file__).resolve().parent.parent


def output(*args):
    return subprocess.run(args, text=True, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL, check=True).stdout


def candidates():
    dump = output(REGISTRAR, '-dump')
    paths = set(re.findall(r'^path:\s+(.+?\.app)(?: \(0x[0-9a-f]+\))?$', dump, re.M))
    paths.update(output('mdfind', 'kMDItemFSName == "CreativeRoom*.app"c').splitlines())
    for root, pattern in [
        (Path('/Applications'), '.CreativeRoom*/**/*.app'),
        (HOME_DIR / 'Applications', 'CreativeRoom*.app'),
        (HOME_DIR / 'Library/Developer/Xcode/DerivedData', 'CreativeRoom*/Build/Products/*/CreativeRoom.app'),
        (HOME_DIR / 'Library/Application Support/CreativeRoom/Build Backups', '*.app'),
        (REPO / 'build', '**/CreativeRoom.app'),
        (REPO / 'DerivedData', '**/CreativeRoom.app'),
        (Path('/tmp'), 'CreativeRoom*.app'),
    ]:
        if root.exists():
            paths.update(str(p) for p in root.glob(pattern))
    return sorted({Path(p).resolve() for p in paths if 'CreativeRoom' in Path(p).name})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--apply', action='store_true')
    parser.add_argument('--exclude', action='append', default=[], type=Path)
    args = parser.parse_args()
    excluded = [p.resolve() for p in args.exclude]
    allowed = [HOME_DIR, Path('/Applications'), Path('/private/tmp'),
               Path(os.environ.get('TMPDIR', '/tmp')).resolve()]
    processes = output('ps', '-axo', 'command=').splitlines()
    removed = 0
    for app in candidates():
        if app == KEEP or any(app == p or p in app.parents for p in excluded):
            continue
        if not any(root in app.parents for root in allowed):
            continue
        if not app.exists():
            if args.apply:
                subprocess.run([REGISTRAR, '-u', str(app)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            continue
        if app.stat().st_uid != os.getuid():
            continue
        try:
            info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
        except (OSError, plistlib.InvalidFileException):
            continue
        if info.get('CFBundleIdentifier') != BUNDLE_ID:
            continue
        executable = str(app / 'Contents/MacOS' / info.get('CFBundleExecutable', 'CreativeRoom'))
        if any(line == executable or line.startswith(executable + ' ') for line in processes):
            raise SystemExit(f'Quit the running copy before cleaning: {app}')
        print(('Removing' if args.apply else 'Would remove'), app, flush=True)
        if args.apply:
            subprocess.run([REGISTRAR, '-u', str(app)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            shutil.rmtree(app)
            removed += 1
    if args.apply:
        if KEEP.exists():
            subprocess.run([REGISTRAR, '-f', str(KEEP)], check=True)
        print(f'Removed {removed} obsolete bundles. Shared installation: {KEEP}')


if __name__ == '__main__':
    main()
