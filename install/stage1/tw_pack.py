#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
# tw_pack.py — wrap a uImage (or any binary) in a 512-byte T&W header for the Zyxel PMG3000-D20B.
#
# The T&W header format (reverse-engineered from pmg3000.sh tw_check):
#   Offset  Size  Description
#   0       4     Total length in bytes (LE): header (512) + content. Must be >= 1024, multiple of 512.
#   4       24    Reserved (zero-filled)
#   28      4     Content CRC32 (byte order: big-endian of the CRC value, stored reversed in the header)
#   32      4     Header CRC32 (same byte order; computed with this field zeroed)
#   36      476   Reserved (zero-filled)
#
# Usage:
#   python3 tw_pack.py INPUT OUTPUT [--max-size BYTES]
#
# INPUT:  the initramfs uImage (*-initramfs-kernel.bin)
# OUTPUT: the T&W-wrapped image ready for the stock Zyxel web GUI
#
# The content is padded to a multiple of 512 bytes. Total length (header + padded content) must be
# a multiple of 512 and at most --max-size (default: 3735552 = 3648 KiB = ImageA).

import struct
import sys
import os

def crc32(data: bytes) -> int:
    import binascii
    return binascii.crc32(data) & 0xFFFFFFFF

def rev4(crc: int) -> bytes:
    b = struct.pack('>I', crc)
    return bytes([b[3], b[2], b[1], b[0]])

def main():
    import argparse
    p = argparse.ArgumentParser(description='Wrap a binary in a T&W header for the Zyxel PMG3000-D20B')
    p.add_argument('input', help='Input file (uImage)')
    p.add_argument('output', help='Output file (T&W wrapped)')
    p.add_argument('--max-size', type=int, default=3648*1024, help='Maximum total size in bytes (default: 3648 KiB)')
    args = p.parse_args()

    content = open(args.input, 'rb').read()
    if len(content) < 512:
        print(f'Error: input too small ({len(content)} bytes)', file=sys.stderr)
        sys.exit(1)

    pad = (512 - (len(content) % 512)) % 512
    content += b'\x00' * pad

    total_len = 512 + len(content)
    if total_len < 1024:
        print(f'Error: total length {total_len} < 1024', file=sys.stderr)
        sys.exit(1)
    if total_len > args.max_size:
        print(f'Error: total length {total_len} > max {args.max_size} ({args.max_size // 1024} KiB)', file=sys.stderr)
        print(f'  Content: {len(content)} bytes, header: 512 bytes', file=sys.stderr)
        sys.exit(1)
    if total_len % 512 != 0:
        print(f'Error: total length {total_len} not a multiple of 512', file=sys.stderr)
        sys.exit(1)

    content_crc = crc32(content)

    header = bytearray(512)
    struct.pack_into('<I', header, 0, total_len)
    struct.pack_into('4s', header, 28, rev4(content_crc))
    # header CRC: computed with bytes 32-35 zeroed (they already are)
    header_crc = crc32(bytes(header))
    struct.pack_into('4s', header, 32, rev4(header_crc))

    with open(args.output, 'wb') as f:
        f.write(bytes(header))
        f.write(content)

    print(f'T&W packed: {os.path.basename(args.input)} -> {os.path.basename(args.output)}')
    print(f'  Content:    {len(content):>8d} bytes ({len(content) // 1024} KiB)')
    print(f'  Total:      {total_len:>8d} bytes ({total_len // 1024} KiB)')
    print(f'  Slot limit: {args.max_size:>8d} bytes ({args.max_size // 1024} KiB)')
    print(f'  Margin:     {args.max_size - total_len:>8d} bytes ({(args.max_size - total_len) // 1024} KiB)')
    print(f'  Content CRC32: {content_crc:08x}')
    print(f'  Header CRC32:  {header_crc:08x}')

if __name__ == '__main__':
    main()
