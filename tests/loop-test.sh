#!/bin/bash
# Rehearse repartition.sh against a sparse image carrying a copy of a real
# hlte partition table. Run as root inside WSL/Linux:
#   sudo bash tests/loop-test.sh <head-8192.bin> <gpt-backup-33.bin>
set -euo pipefail
HEAD=$1; TAIL=$2
HERE=$(cd "$(dirname "$0")/.." && pwd)
W=$(mktemp -d /tmp/hlte-loop.XXXX)
SECTORS=61071360
IMG=$W/disk.img
truncate -s $((SECTORS * 512)) "$IMG"
dd if="$HEAD" of="$IMG" conv=notrunc status=none
dd if="$TAIL" of="$IMG" bs=512 seek=$((SECTORS - 33)) conv=notrunc status=none
# Put recognisable data in a few protected partitions so content hashes mean something.
for p in 11:efs 12:modemst1 14:boot 21:persist; do
  n=${p%%:*}; start=$(sgdisk --info="$n" "$IMG" | awk '/First sector/ {print $3}')
  head -c 1048576 /dev/urandom | dd of="$IMG" bs=512 seek="$start" conv=notrunc status=none
done
LOOP=$(losetup -fP --show "$IMG")
trap 'losetup -d "$LOOP" 2>/dev/null; rm -rf "$W"' EXIT
sleep 1
L=${LOOP##*/}
mkdir -p "$W/sys" "$W/backup"
ln -s "/sys/class/block/$L" "$W/sys/mmcblk0"
for d in /sys/class/block/${L}p*; do ln -s "$d" "$W/sys/mmcblk0p${d##*p}"; done
export HLTE_DISK=$LOOP HLTE_SYSFS=$W/sys HLTE_PART_PREFIX=${LOOP}p HLTE_DEVICE=hlte \
       HLTE_BACKUP_ROOT=$W/backup HLTE_WORK=$W/work
SCRIPT=$HERE/package/tools/repartition.sh
sha_before=$(for n in $(seq 1 22); do sha256sum "${LOOP}p$n" | cut -d' ' -f1; done | sha256sum)
pit_before=$(dd if="$LOOP" bs=512 skip=34 count=$((8192 - 34)) status=none | sha256sum)

echo "===== --check (original)";  sh "$SCRIPT" --check
echo "===== --apply";             sh "$SCRIPT" --apply
# Refresh sysfs links after the reread.
rm -f "$W"/sys/mmcblk0p*; for d in /sys/class/block/${L}p*; do ln -s "$d" "$W/sys/mmcblk0p${d##*p}"; done
echo "===== --check (resized)";   sh "$SCRIPT" --check
echo "===== --apply again (must be a no-op)"; sh "$SCRIPT" --apply

echo "===== independent verification"
sgdisk -v "$LOOP"
sgdisk -p "$LOOP" | tail -6
sha_after=$(for n in $(seq 1 22); do sha256sum "${LOOP}p$n" | cut -d' ' -f1; done | sha256sum)
pit_after=$(dd if="$LOOP" bs=512 skip=34 count=$((8192 - 34)) status=none | sha256sum)
[ "$sha_before" = "$sha_after" ] && echo "partitions 1-22 content: UNCHANGED" || { echo "partitions 1-22 CHANGED"; exit 1; }
[ "$pit_before" = "$pit_after" ] && echo "PIT region: UNCHANGED" || { echo "PIT CHANGED"; exit 1; }
for n in 23 24 25 26; do
  printf '%s: ' "$(sed -n 's/^PARTNAME=//p' /sys/class/block/${L}p$n/uevent)"
  dumpe2fs -h "${LOOP}p$n" 2>/dev/null | awk -F: '/Block count/ {c=$2} /Block size/ {s=$2} END {printf "%d MiB ext4\n", c*s/1048576}'
done
ls "$W"/backup/*/
(cd "$W"/backup/*/ && sha256sum -c SHA256SUMS --quiet && echo "backup checksums OK")
