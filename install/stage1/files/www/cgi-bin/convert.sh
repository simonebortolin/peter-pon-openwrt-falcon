#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# convert.sh — CGI script: receives the Peter-Pon sysupgrade image, verifies it, writes it to flash,
# rewrites the U-Boot env with the Peter-Pon boot chain, and reboots.
# Runs on the PMG3000-D20B from the stage 1 initramfs (everything in RAM, nothing mounted from flash).
set -eu

DIR=/tmp/convert
BLK=65536
SLOT_BLOCKS=57
LINUX_BLOCKS=120
OUR_MTDPARTS="mtdparts=sflash:384k(uboot)ro,64k(uboot_env),7680k(linux),64k(SECTION_EGIS)ro"

json_ok()  { printf 'Content-Type: application/json\r\n\r\n{"ok":true,"msg":"%s"}\n' "$1"; }
json_err() { printf 'Content-Type: application/json\r\n\r\n{"ok":false,"msg":"%s"}\n' "$1"; }
die()      { json_err "$1"; exit 0; }

hex_at()   { hexdump -v -s "$2" -n "$3" -e '1/1 "%02x"' "$1"; }
rev4()     { _x=$1; _a=${_x%??????}; _b=${_x#??}; _b=${_b%????}; _c=${_x#????}; _c=${_c%??}; _d=${_x#??????}; echo "$_d$_c$_b$_a"; }
le4()      { _x=$(hex_at "$1" "$2" 4); if [ "${#_x}" = 8 ]; then printf '%d' "0x$(rev4 "$_x")"; fi; }
be4()      { _x=$(hex_at "$1" "$2" 4); if [ "${#_x}" = 8 ]; then printf '%d' "0x$_x"; fi; }
fsize()    { wc -c < "$1" | sed 's/[^0-9]//g'; }
md5of()    { md5sum | cut -d' ' -f1; }
byte()     { printf "\\$(printf '%03o' "$1")"; }

crc32_stdin() {
	gzip -c > "$DIR/.z"
	_n=$(wc -c < "$DIR/.z" | sed 's/[^0-9]//g')
	_x=$(hex_at "$DIR/.z" $(( _n - 8 )) 4)
	rm -f "$DIR/.z"
	rev4 "$_x"
}
crc32_file() { crc32_stdin < "$1"; }

mks() { printf '%x' $(( ($1 + $1 / 10 + 65535) / 65536 * 65536 )); }

# ---- find the MTD devices (the vendor's partition names, handed by tw_boot)
# mtd_dev NAME: /dev/mtdN for dd reads
mtd_dev() {
	_d=$(awk -v n="$1" '$0 ~ "\"" n "\"" { sub(/:.*/, "", $1); print "/dev/" $1 }' /proc/mtd)
	[ -n "$_d" ] && [ -e "$_d" ] && echo "$_d"
}
# mtd_name: verify that a partition NAME exists in /proc/mtd (for mtd write, which takes a name)
mtd_name() {
	grep -q "\"$1\"" /proc/mtd
}

egis_mac() { hex_at "$1" 12 6 | sed 's/\(..\)/\1:/g; s/:$//'; }

# ---- verify the image is a Peter-Pon sysupgrade
img_check() {
	IMG_SIZE=$(fsize "$1")
	[ "$IMG_SIZE" -gt 131072 ] || { IMG_WHY="too small"; return 1; }
	[ "$(hex_at "$1" 0 4)" = 27051956 ] || { IMG_WHY="not a uImage"; return 1; }
	_nm=$(dd if="$1" bs=32 skip=1 count=1 2>/dev/null | tr -d '\000')
	case "$_nm" in "Peter-Pon "*) ;; *) IMG_WHY="not a Peter-Pon image (name: $_nm)"; return 1 ;; esac
	SPAN=$(( 64 + $(be4 "$1" 12) ))
	[ $(( SPAN % BLK )) = 0 ] && [ "$SPAN" -lt "$IMG_SIZE" ] || { IMG_WHY="rootfs not aligned"; return 1; }
	_c=$({ dd if="$1" bs=4 count=1; dd if=/dev/zero bs=4 count=1; dd if="$1" bs=8 skip=1 count=7; } 2>/dev/null | crc32_stdin)
	[ "$_c" = "$(hex_at "$1" 4 4)" ] || { IMG_WHY="header CRC mismatch"; return 1; }
	_c=$(dd if="$1" bs=1 skip=64 count="$(be4 "$1" 12)" 2>/dev/null | crc32_stdin)
	[ "$_c" = "$(hex_at "$1" 24 4)" ] || { IMG_WHY="data CRC mismatch (damaged file)"; return 1; }
	IMG_BLOCKS=$(( (IMG_SIZE + BLK - 1) / BLK ))
	[ "$IMG_BLOCKS" -le "$LINUX_BLOCKS" ] || { IMG_WHY="image too large ($IMG_BLOCKS blocks, max $LINUX_BLOCKS)"; return 1; }
	[ $(( LINUX_BLOCKS - IMG_BLOCKS )) -ge 5 ] || { IMG_WHY="not enough room for settings (overlay)"; return 1; }
	return 0
}

# ---- build the env block
env_load() {
	dd if="$1" bs=$BLK count=1 2>/dev/null > "$DIR/.envb"
	[ "$(fsize "$DIR/.envb")" = $BLK ] || { rm -f "$DIR/.envb"; return 1; }
	dd if="$DIR/.envb" bs=4 skip=1 2>/dev/null > "$DIR/.envd"
	_c=$(crc32_file "$DIR/.envd"); _s=$(hex_at "$DIR/.envb" 0 4)
	rm -f "$DIR/.envb"
	[ "$_c" = "$_s" ] || { rm -f "$DIR/.envd"; return 1; }
	tr '\000' '\n' < "$DIR/.envd" | awk 'length($0) == 0 { exit } { print }' > "$2"
	rm -f "$DIR/.envd"
	return 0
}

env_of() { sed -n "s/^$2=//p" "$1" | sed -n 1p; }

chain() {
	echo "bootcmd=run boot_image0"
	echo 'boot_image0=run kernel0_from_sf flashargs addmtdparts0 addmisc && bootm ${ram_addr}'
	echo 'kernel0_from_sf=sf probe 0;sf read ${ram_addr} ${kernel0_offs} ${max_kernel_size}'
	echo "kernel0_offs=0x70000"
	echo "max_kernel_size=$2"
	echo "ram_addr=80F00000"
	echo "flashargs=setenv bootargs rootfstype=squashfs,jffs2"
	echo "addmtdparts0=setenv mtdparts $OUR_MTDPARTS"
	echo 'addmisc=setenv bootargs ${bootargs} ethaddr=${ethaddr} machtype=${machtype} ignore_loglevel vpe1_load_addr=0x83f00000 vpe1_mem=1M mem=63M ${mtdparts}'
	echo "machtype=SFP"
	echo "ethaddr=$1"
}

env_build() {
	tr '\n' '\000' < "$1" > "$DIR/.envd"
	_n=$(fsize "$DIR/.envd")
	[ "$_n" -le 65530 ] || { rm -f "$DIR/.envd"; return 1; }
	dd if=/dev/zero bs=1 count=$(( 65532 - _n )) 2>/dev/null >> "$DIR/.envd"
	_c=$(crc32_file "$DIR/.envd")
	{ byte "0x${_c%??????}"; _t=${_c#??}; byte "0x${_t%????}"; _t=${_c#????}; byte "0x${_t%??}"; byte "0x${_c#??????}"; cat "$DIR/.envd"; } > "$2"
	rm -f "$DIR/.envd"
	[ "$(fsize "$2")" = $BLK ]
}

# ---- receive the upload (raw binary via POST body) ----
mkdir -p "$DIR"
IMAGE="$DIR/firmware.bin"

# the browser sends the file as raw application/octet-stream POST body — just save stdin
cat > "$IMAGE"

[ -f "$IMAGE" ] && [ "$(fsize "$IMAGE")" -gt 0 ] || die "No firmware file received"

# ---- verify the image ----
if ! img_check "$IMAGE"; then
	die "Not a valid Peter-Pon image: $IMG_WHY"
fi

# ---- check we are on a PMG3000-D20B ----
ENV_DEV=$(mtd_dev Env) || die "Cannot find Env partition — not a PMG3000-D20B?"
EGIS_DEV=$(mtd_dev SECTION_EGIS) || die "Cannot find SECTION_EGIS partition"

# read the MAC from SECTION_EGIS
MAC=$(egis_mac "$EGIS_DEV") || die "Cannot read MAC from SECTION_EGIS"
[ -n "$MAC" ] || die "Empty MAC from SECTION_EGIS"

# read the current env
env_load "$ENV_DEV" "$DIR/env.txt" || die "Cannot read U-Boot env (CRC mismatch)"

# verify bootcmd is tw_boot (we are running from the stock layout)
BOOTCMD=$(env_of "$DIR/env.txt" bootcmd)
case "$BOOTCMD" in
	tw_boot) ;;
	"run boot_image0") die "This module already runs the Peter-Pon boot chain. Use sysupgrade instead." ;;
	*) die "Unknown bootcmd '$BOOTCMD' — not a stock PMG3000-D20B setup" ;;
esac

MKS=$(mks "$SPAN")

# ---- build the new env (boot chain) ----
CHAIN_NAMES="bootcmd boot_image0 kernel0_from_sf kernel0_offs max_kernel_size ram_addr flashargs addmtdparts0 addmisc machtype ethaddr"
_e=""; for _v in $CHAIN_NAMES; do _e="$_e -e ^$_v="; done
grep -v $_e "$DIR/env.txt" > "$DIR/env.new" || true
chain "$MAC" "$MKS" >> "$DIR/env.new"
env_build "$DIR/env.new" "$DIR/env.new.bin" || die "Boot chain does not fit the 64 KiB env block"

# ---- calculate the write plan ----
# image split across the vendor partitions: ImageA (57 blocks) + ImageB (57 blocks) + Config (6 blocks)
A_N=$SLOT_BLOCKS
[ "$IMG_BLOCKS" -lt "$A_N" ] && A_N=$IMG_BLOCKS
B_START=$SLOT_BLOCKS; B_N=0; C_START=$(( 2 * SLOT_BLOCKS )); C_N=0
if [ "$IMG_BLOCKS" -gt "$SLOT_BLOCKS" ]; then
	B_N=$(( IMG_BLOCKS - SLOT_BLOCKS ))
	[ "$B_N" -gt "$SLOT_BLOCKS" ] && { C_N=$(( B_N - SLOT_BLOCKS )); B_N=$SLOT_BLOCKS; }
fi

# ---- write the image ----
# from here: DO NOT POWER OFF
# stage 1 runs from initramfs (RAM) — no flash partition is mounted or in use.
# mtd write takes the partition NAME; dd reads use the /dev/mtdN device path.
IMGA_DEV=$(mtd_dev ImageA) || die "Cannot find ImageA"
IMGB_DEV=$(mtd_dev ImageB) || die "Cannot find ImageB"
CFG_DEV=$(mtd_dev Config) || die "Cannot find Config"
mtd_name ImageA || die "ImageA not in /proc/mtd"
mtd_name ImageB || die "ImageB not in /proc/mtd"
mtd_name Config || die "Config not in /proc/mtd"
mtd_name Env || die "Env not in /proc/mtd"

# W1: write ImageA portion (all blocks or the first SLOT_BLOCKS of the image)
dd if="$IMAGE" bs=$BLK count=$A_N 2>/dev/null | mtd write - ImageA >/dev/null 2>&1 || true
_w=$(dd if="$IMGA_DEV" bs=$BLK count=$A_N 2>/dev/null | md5of)
_i=$(dd if="$IMAGE" bs=$BLK count=$A_N 2>/dev/null | md5of)
[ "$_w" = "$_i" ] || die "ImageA write verification failed"

# write ImageB portion
if [ "$B_N" -gt 0 ]; then
	dd if="$IMAGE" bs=$BLK skip=$SLOT_BLOCKS count=$B_N 2>/dev/null | mtd write - ImageB >/dev/null 2>&1 || true
	_w=$(dd if="$IMGB_DEV" bs=$BLK count=$B_N 2>/dev/null | md5of)
	_i=$(dd if="$IMAGE" bs=$BLK skip=$SLOT_BLOCKS count=$B_N 2>/dev/null | md5of)
	[ "$_w" = "$_i" ] || die "ImageB write verification failed"
fi

# write Config portion
if [ "$C_N" -gt 0 ]; then
	dd if="$IMAGE" bs=$BLK skip=$(( 2 * SLOT_BLOCKS )) count=$C_N 2>/dev/null | mtd write - Config >/dev/null 2>&1 || true
	_w=$(dd if="$CFG_DEV" bs=$BLK count=$C_N 2>/dev/null | md5of)
	_i=$(dd if="$IMAGE" bs=$BLK skip=$(( 2 * SLOT_BLOCKS )) count=$C_N 2>/dev/null | md5of)
	[ "$_w" = "$_i" ] || die "Config write verification failed"
fi

# W2: write the boot chain to the env block — LAST
mtd write "$DIR/env.new.bin" Env >/dev/null 2>&1 || true
_w=$(dd if="$ENV_DEV" bs=$BLK count=1 2>/dev/null | md5of)
_i=$(md5of < "$DIR/env.new.bin")
[ "$_w" = "$_i" ] || die "Env write verification failed — boot chain may be corrupt. Serial recovery needed."

# done — respond and reboot
json_ok "Peter-Pon written and verified. Rebooting..."
sync
sleep 1
reboot -f &
exit 0
