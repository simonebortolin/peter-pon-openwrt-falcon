#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
# upf_pack.py — wrap a T&W-packed image in the UPF header the stock Zyxel web GUI expects.
#
# The stock web GUI of the Zyxel PMG3000-D20B accepts .upf files:
#   UPF header (512 bytes) + T&W header (512 bytes) + firmware content
#
# UPF header layout (from https://gist.github.com/maurice-w/faeb60bf8201ce70391873bcb9059bc2):
#   Offset  Size  Description
#   0       64    Copyright string "Copyright 2000-2010 T&W. All rights reserved.\0" + padding
#   64      32    Build date string + padding
#   96      4     Version bytes (02 01 00 00)
#   100     4     Product magic (dc 4d 9f 6f for PMG3000-D20B)
#   104     4     CRC32 of entire file (LE), computed with this field zeroed
#   108     16    Model code "ABC\0" + padding
#   124     32    Software version string (e.g. "V1.00(ABVJ.0)b3v\0" + padding)
#   156     4     Flags (0e 00 00 00)
#   160     352   Reserved (zeros)
#
# Usage:
#   python3 upf_pack.py INPUT OUTPUT [--version VERSION]
#
# INPUT:  the T&W-wrapped image (from tw_pack.py)
# OUTPUT: the .upf file ready for the stock Zyxel web GUI

import struct
import sys
import os
import zlib
import time


def build_upf_header(sw_version: str) -> bytearray:
    hdr = bytearray(512)

    copyright_str = b'Copyright 2000-2010 T&W. All rights reserved.\x00'
    hdr[0:len(copyright_str)] = copyright_str

    date_str = time.strftime('%a %b %d %H:%M:%S %Y').encode('ascii') + b'\x00'
    hdr[64:64 + len(date_str)] = date_str

    hdr[96:100] = bytes([0x02, 0x01, 0x00, 0x00])

    hdr[100:104] = bytes([0xdc, 0x4d, 0x9f, 0x6f])

    # offset 104: CRC32 placeholder (filled later)

    hdr[108:112] = b'ABC\x00'

    ver_bytes = sw_version.encode('ascii')[:31] + b'\x00'
    hdr[124:124 + len(ver_bytes)] = ver_bytes

    hdr[156:160] = bytes([0x0e, 0x00, 0x00, 0x00])

    return hdr


def main():
    import argparse
    p = argparse.ArgumentParser(description='Wrap a T&W image in UPF format for the Zyxel PMG3000-D20B web GUI')
    p.add_argument('input', help='Input file (T&W-wrapped .bin from tw_pack.py)')
    p.add_argument('output', help='Output file (.upf for the stock web GUI)')
    p.add_argument('--version', default='V3.00(ABVJ.0)b1a',
                   help='Software version string (default: V3.00(ABVJ.0)b1a)')
    args = p.parse_args()

    SLOT_SIZE = 3648 * 1024  # ImageA partition: 3735552 bytes

    tw_image = open(args.input, 'rb').read()
    if len(tw_image) < 1024:
        print(f'Error: input too small ({len(tw_image)} bytes)', file=sys.stderr)
        sys.exit(1)
    if len(tw_image) > SLOT_SIZE:
        print(f'Error: input too large ({len(tw_image)} bytes > {SLOT_SIZE})', file=sys.stderr)
        sys.exit(1)

    # pad to full partition size (the stock web GUI expects an exact mtd dump)
    tw_image += b'\xff' * (SLOT_SIZE - len(tw_image))

    hdr = build_upf_header(args.version)

    upf = bytes(hdr) + tw_image

    crc = zlib.crc32(upf) & 0xFFFFFFFF
    upf = bytearray(upf)
    struct.pack_into('>I', upf, 104, crc)  # big-endian per the T&W UPF format

    with open(args.output, 'wb') as f:
        f.write(bytes(upf))

    print(f'UPF packed: {os.path.basename(args.input)} -> {os.path.basename(args.output)}')
    print(f'  T&W image: {len(tw_image):>8d} bytes ({len(tw_image) // 1024} KiB)')
    print(f'  UPF total: {len(upf):>8d} bytes ({len(upf) // 1024} KiB)')
    print(f'  Version:   {args.version}')
    print(f'  UPF CRC32: {crc:08x}')


if __name__ == '__main__':
    main()
