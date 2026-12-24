#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# build.sh — build the stage 1 installer image for the Zyxel PMG3000-D20B.
#
# Run from the peter-pon-openwrt-falcon repository root AFTER setup.sh has created the OpenWrt tree.
#
# Usage:
#   sh install/stage1/build.sh [OPENWRT_DIR]
#
# OPENWRT_DIR defaults to ./openwrt. The script:
#   1. Copies the stage 1 config.seed as .config and runs make defconfig
#   2. Copies the stage 1 overlay files into files/
#   3. Runs make (the initramfs kernel)
#   4. Wraps the initramfs kernel in a T&W header with tw_pack.py
#   5. Produces install/stage1/pmg3000-stage1.bin — ready for the stock Zyxel web GUI
set -eu

here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
dir=${1:-openwrt}

die() { echo "stage1/build.sh: $*" >&2; exit 1; }

[ -d "$dir" ] || die "$dir does not exist — run setup.sh first"
[ -f "$dir/Makefile" ] || die "$dir is not an OpenWrt tree"

echo "stage1/build.sh: preparing the stage 1 build in $dir"

# save the main config if it exists
if [ -f "$dir/.config" ]; then
	cp "$dir/.config" "$dir/.config.main.bak"
	echo "  saved .config as .config.main.bak"
fi

# stage 1 config
cp "$here/config.seed" "$dir/.config"
( cd "$dir" && make defconfig )

# stage 1 overlay files (save the main overlay if it exists)
if [ -d "$dir/files" ]; then
	mv "$dir/files" "$dir/files.main.bak"
	echo "  saved files/ as files.main.bak/"
fi
cp -a "$here/files" "$dir/files"

echo "stage1/build.sh: building (this takes a while on the first run)..."
( cd "$dir" && FORCE_UNSAFE_CONFIGURE=1 make -j"$(nproc)" )

# find the initramfs kernel
INITRAMFS=$(find "$dir/bin" -name '*-initramfs-kernel.bin' -type f 2>/dev/null | head -1)
[ -n "$INITRAMFS" ] && [ -f "$INITRAMFS" ] || die "initramfs kernel not found in $dir/bin — build failed?"

echo "stage1/build.sh: initramfs kernel: $INITRAMFS ($(wc -c < "$INITRAMFS" | tr -d ' ') bytes)"

# wrap in T&W header
OUT="$here/pmg3000-stage1.bin"
python3 "$here/tw_pack.py" "$INITRAMFS" "$OUT" || die "tw_pack.py failed"

# wrap in UPF header for the stock web GUI
UPF="$here/pmg3000-stage1.upf"
python3 "$here/upf_pack.py" "$OUT" "$UPF" || die "upf_pack.py failed"

echo ""
echo "stage1/build.sh: done."
echo "  Output: $UPF"
echo "  Upload this file through the stock Zyxel web GUI to install Peter-Pon."
echo ""

# restore the main config and files
rm -rf "$dir/files"
if [ -d "$dir/files.main.bak" ]; then
	mv "$dir/files.main.bak" "$dir/files"
	echo "  restored files/ from files.main.bak/"
fi
if [ -f "$dir/.config.main.bak" ]; then
	cp "$dir/.config.main.bak" "$dir/.config"
	( cd "$dir" && make defconfig )
	echo "  restored .config from .config.main.bak"
fi
