#!/usr/bin/env python3
"""Replace the ramdisk of an Android vendor_boot v4 image for Xiaomi Pad 7 (uke).

The stock DTB, vendor ramdisk table, bootconfig and vbmeta are kept byte for
byte.  The output is padded to the device's 96 MiB vendor_boot partition, with
the AVB footer at the end of the partition (the layout the bootloader expects).
"""
import argparse
import hashlib
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from unixnu import vendor_boot  # noqa: E402

PARTITION_BYTES = 96 * 1024 * 1024


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--stock', required=True, type=Path,
                        help='vendor_boot.img from the matching stock ROM (or a previous uke image)')
    parser.add_argument('--payload', required=True, type=Path,
                        help='compressed UEFI payload (.uefi) to put in the vendor ramdisk')
    parser.add_argument('--output', required=True, type=Path)
    args = parser.parse_args()

    stock = args.stock.read_bytes()
    payload = args.payload.read_bytes()
    if args.output.exists():
        args.output.unlink()
    args.output.parent.mkdir(parents=True, exist_ok=True)
    vendor_boot.build(args.stock, args.payload, args.output, verify_against=True)

    image = args.output.read_bytes()
    if len(image) != PARTITION_BYTES:
        raise SystemExit(f'unexpected vendor_boot size: {len(image)} (expected {PARTITION_BYTES})')
    parts = vendor_boot.parse(image)
    if parts['ramdisk'] != payload:
        raise SystemExit('ramdisk readback does not match the input payload')
    digest = hashlib.sha256(image).hexdigest()
    print(f'{args.output}: {len(image)} bytes; sha256 {digest}')
    print(f'stock sha256: {hashlib.sha256(stock).hexdigest()}')


if __name__ == '__main__':
    main()