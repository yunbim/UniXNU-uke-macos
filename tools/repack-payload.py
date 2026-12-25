#!/usr/bin/env python3
"""Make a quiet, self-contained uke vendor_boot payload.

Starting from an existing uke vendor_boot (or its compressed UEFI payload), this
script decodes the FAT payload with EDK2 TianoCompress, optionally replaces the
first-install Data seed, removes on-screen kernel diagnostics and the debug
Tools menu from unixnu.toml, then repacks a full 96 MiB vendor_boot image.

Requirements: Python 3, mtools (mcopy/mtype) and EDK2's TianoCompress binary.
"""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from unixnu import vendor_boot  # noqa: E402

PARTITION_BYTES = 96 * 1024 * 1024
DIAGNOSTIC_ARGS = {'-v', '-uketextconsole', 'debug=0x14a'}


def find_tiano(explicit: str | None) -> Path:
    candidates: list[Path] = []
    if explicit:
        candidates.append(Path(explicit))
    if os.environ.get('TIANO_COMPRESS'):
        candidates.append(Path(os.environ['TIANO_COMPRESS']))
    found = shutil.which('TianoCompress')
    if found:
        candidates.append(Path(found))
    for root in (Path.cwd(), Path(__file__).resolve().parent.parent):
        candidates += [
            root / 'uefi-uke/Mu_Basecore/BaseTools/Source/C/bin/TianoCompress',
            root / 'Mu_Basecore/BaseTools/Source/C/bin/TianoCompress',
            root / 'BaseTools/Source/C/bin/TianoCompress',
        ]
    for path in candidates:
        if path.is_file() and os.access(path, os.X_OK):
            return path.resolve()
    raise SystemExit('TianoCompress not found; pass --tiano /path/to/TianoCompress '
                     '(build EDK2 BaseTools, or use uefi-uke/Mu_Basecore/BaseTools/Source/C/bin/TianoCompress)')


def run(cmd: list[str], *, capture: bool = True) -> subprocess.CompletedProcess:
    env = dict(os.environ, MTOOLS_SKIP_CHECK='1')
    return subprocess.run(cmd, check=True, capture_output=capture, env=env)


def read_toml(fat: Path) -> bytes:
    return run(['mtype', '-i', str(fat), '::/EFI/UniXNU/unixnu.toml']).stdout


def strip_demo(config: str) -> tuple[str, list[str]]:
    removed: list[str] = []

    def clean_args(match: re.Match) -> str:
        tokens = match.group(1).split()
        kept = [token for token in tokens if token not in DIAGNOSTIC_ARGS]
        removed.extend(token for token in tokens if token in DIAGNOSTIC_ARGS)
        return 'args = "' + ' '.join(kept) + '"'

    config, count = re.subn(r'^args\s*=\s*"([^"]*)"', clean_args, config, count=1, flags=re.M)
    if count != 1:
        raise SystemExit('unixnu.toml has no kernel args line')

    # Clean developer-facing title; keep the OS version only.
    config = re.sub(r'^title\s*=\s*"macOS 27\.3[^"]*"', 'title = "macOS 27.3"', config, count=1, flags=re.M)

    # Drop the Tools submenu block (id = "tools").
    config = re.sub(r'\n\[\[entry\]\]\nid = "tools"\n(?:[^\[]*)', '\n', config, count=1)
    if 'id = "tools"' in config:
        raise SystemExit('failed to remove Tools menu block')
    return config, removed


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--vendor-boot', required=True, type=Path,
                        help='an existing uke vendor_boot image (its payload is reused)')
    parser.add_argument('--base-vendor-boot', type=Path,
                        help='optional vendor_boot image whose DTB, bootconfig and vbmeta are used for the '
                             'output (defaults to --vendor-boot); use the stock vendor_boot.img from the '
                             'device\'s own ROM when the release image does not match the installed firmware')
    parser.add_argument('--seed', type=Path,
                        help='optional fresh packed Data seed (.dbr) to replace scratch-data.img')
    parser.add_argument('--tiano', help='path to EDK2 TianoCompress (optional if found in PATH)')
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--no-quiet', action='store_true',
                        help='do not strip -v/-uketextconsole/debug=0x14a or the Tools menu')
    args = parser.parse_args()

    tiano = find_tiano(args.tiano)
    original = args.vendor_boot.read_bytes()
    parts = vendor_boot.parse(original)
    payload = parts['ramdisk']

    with tempfile.TemporaryDirectory(prefix='uke-payload-') as tmp:
        tmpdir = Path(tmp)
        fat = tmpdir / 'payload.img'
        compressed = tmpdir / 'input.uefi'
        compressed.write_bytes(payload)
        run([str(tiano), '-d', '--uefi', '-q', '-o', str(fat), str(compressed)])

        if args.seed:
            if not args.seed.is_file():
                raise SystemExit(f'seed not found: {args.seed}')
            run(['mcopy', '-o', '-i', str(fat), str(args.seed), '::/EFI/UniXNU/Payloads/scratch-data.img'])

        if not args.no_quiet:
            config = read_toml(fat).decode('utf-8')
            cleaned, removed = strip_demo(config)
            toml = tmpdir / 'unixnu.toml'
            toml.write_text(cleaned)
            run(['mcopy', '-o', '-i', str(fat), str(toml), '::/EFI/UniXNU/unixnu.toml'])
            print('removed kernel args:', ', '.join(removed) if removed else '(none)')

        out_uefi = tmpdir / 'payload.uefi'
        run([str(tiano), '-e', '--uefi', '-q', '-o', str(out_uefi), str(fat)])
        check = tmpdir / 'payload.check.img'
        run([str(tiano), '-d', '--uefi', '-q', '-o', str(check), str(out_uefi)])
        if check.read_bytes() != fat.read_bytes():
            raise SystemExit('TianoCompress round-trip mismatch')

        args.output.parent.mkdir(parents=True, exist_ok=True)
        base = args.base_vendor_boot or args.vendor_boot
        if not base.is_file():
            raise SystemExit(f'base vendor_boot not found: {base}')
        vendor_boot.build(base, out_uefi, args.output, verify_against=True)
        image = args.output.read_bytes()
        if len(image) != PARTITION_BYTES:
            raise SystemExit(f'unexpected output size {len(image)} (expected {PARTITION_BYTES})')
        if vendor_boot.parse(image)['ramdisk'] != out_uefi.read_bytes():
            raise SystemExit('repacked vendor_boot ramdisk mismatch')
        print(f'wrote {args.output} ({len(image)} bytes)')


if __name__ == '__main__':
    main()