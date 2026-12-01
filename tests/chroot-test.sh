#!/bin/bash
# Full rehearsal of repartition.sh using the recovery's OWN binaries (busybox,
# sgdisk, e2fsprogs) in an ARM chroot under qemu-user, against a loop device
# that carries a copy of a real hlte partition table.
#   sudo bash tests/chroot-test.sh <twrp-sbin-dir> <head-8192.bin> <gpt-backup-33.bin>
set -euo pipefail
SBIN=$1; HEAD=$2; TAIL=$3
HERE=$(cd "$(dirname "$0")/.." && pwd)
[ -e /proc/sys/fs/binfmt_misc/qemu-arm ] || { echo "qemu-arm binfmt not registered"; exit 1; }
W=$(mktemp -d /tmp/hlte-chroot.XXXX)
SECTORS=61071360
IMG=$W/disk.img
truncate -s $((SECTORS * 512)) "$IMG"
dd if="$HEAD" of="$IMG" conv=notrunc status=none
dd if="$TAIL" of="$IMG" bs=512 seek=$((SECTORS - 33)) conv=notrunc status=none
for n in 11 12 14 21; do
  start=$(sgdisk --info="$n" "$IMG" | awk '/First sector/ {print $3}')
  head -c 1048576 /dev/urandom | dd of="$IMG" bs=512 seek="$start" conv=notrunc status=none
done
LOOP=$(losetup -fP --show "$IMG"); L=${LOOP##*/}
R=$W/root
cleanup() { umount -l "$R/dev" "$R/proc" "$R/sys" 2>/dev/null || true; losetup -d "$LOOP" 2>/dev/null || true; rm -rf "$W"; }
trap cleanup EXIT
sleep 1
mkdir -p "$R"/{dev,proc,sys,tmp/tools,tmp/fsys,tmp/backup}
cp -a "$SBIN" "$R/sbin"; chmod -R 0755 "$R/sbin"
ln -s /sbin "$R/system"; mkdir -p "$R/bin"; ln -s /sbin/sh "$R/bin/sh"
mount --bind /dev "$R/dev"; mount --bind /proc "$R/proc"; mount --bind /sys "$R/sys"
cp "$HERE/package/tools/repartition.sh" "$R/tmp/tools/"
relink() {
  rm -f "$R"/tmp/fsys/*
  ln -s "/sys/class/block/$L" "$R/tmp/fsys/mmcblk0"
  for d in /sys/class/block/${L}p*; do ln -s "$d" "$R/tmp/fsys/mmcblk0p${d##*p}"; done
}
relink
run() {
  chroot "$R" /sbin/busybox env -i PATH=/sbin HLTE_DISK="$LOOP" HLTE_SYSFS=/tmp/fsys \
    HLTE_PART_PREFIX="${LOOP}p" HLTE_DEVICE=hlte HLTE_BACKUP_ROOT=/tmp/backup HLTE_WORK=/tmp/work \
    /sbin/sh /tmp/tools/repartition.sh "$1"
}
echo "recovery sgdisk: $(chroot "$R" /sbin/sgdisk --version 2>&1 | head -1)"
echo "recovery shell : $(chroot "$R" /sbin/sh -c 'echo $((61071360*512))')"
sha_before=$(for n in $(seq 1 22); do sha256sum "${LOOP}p$n" | cut -d' ' -f1; done | sha256sum)
pit_before=$(dd if="$LOOP" bs=512 skip=34 count=$((8192 - 34)) status=none | sha256sum)

echo "===== --check (stock)";  run --check
echo "===== --apply";          run --apply
relink
echo "===== --check (resized)"; run --check
echo "===== --apply again";    run --apply

echo "===== independent verification (host tools)"
sgdisk --verify "$LOOP" | tail -1
sgdisk --print "$LOOP" | tail -4
sha_after=$(for n in $(seq 1 22); do sha256sum "${LOOP}p$n" | cut -d' ' -f1; done | sha256sum)
pit_after=$(dd if="$LOOP" bs=512 skip=34 count=$((8192 - 34)) status=none | sha256sum)
[ "$sha_before" = "$sha_after" ] && echo "partitions 1-22 content: UNCHANGED" || { echo "FAIL: partitions 1-22 changed"; exit 1; }
[ "$pit_before" = "$pit_after" ] && echo "PIT region: UNCHANGED" || { echo "FAIL: PIT changed"; exit 1; }
for n in 23 24 25 26; do
  info=$(sgdisk --info="$n" "$LOOP")
  printf '%-9s %s | %s | ' "$(echo "$info" | sed -n "s/^Partition name: '\(.*\)'/\1/p")" \
    "$(echo "$info" | awk '/unique GUID/ {print $4}')" "$(echo "$info" | awk '/GUID code/ {print $4}')"
  dumpe2fs -h "${LOOP}p$n" 2>/dev/null | awk -F: '/Block count/ {c=$2} /Block size/ {s=$2} END {printf "%d MiB ext4\n", c*s/1048576}'
done
B=$(echo "$R"/tmp/backup/hlte-repartition-backup-*)
ls "$B"
(cd "$B" && sha256sum -c SHA256SUMS --quiet && echo "backup checksums OK")
echo "sgdisk backup size: $(stat -c %s "$B/sgdisk-backup.bin")"
echo "===== CHROOT REHEARSAL PASSED"
