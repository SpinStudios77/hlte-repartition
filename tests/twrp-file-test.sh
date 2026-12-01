#!/sbin/sh
# On-device rehearsal with the recovery's own sgdisk/cmp/awk, against a sparse
# FILE that carries a copy of the real partition table (the eMMC is not touched).
#   sh twrp-file-test.sh <head-8192.bin> <gpt-backup-33.bin> <workdir>
set -eu
HEAD=$1; TAIL=$2; W=$3
SECTORS=61071360
IMG=$W/gpt-test.img
LINUX_GUID=0FC63DAF-8483-4772-8E79-3D69D8477DE4
DATA_END=61071319
rm -f "$IMG"
dd if=/dev/zero of="$IMG" bs=512 count=0 seek=$SECTORS 2>/dev/null   # sparse
dd if="$HEAD" of="$IMG" conv=notrunc 2>/dev/null
dd if="$TAIL" of="$IMG" bs=512 seek=$((SECTORS - 33)) conv=notrunc 2>/dev/null
echo "image: $(ls -l "$IMG" | awk '{print $5}') bytes"
sgdisk --verify "$IMG" | tail -2
for n in $(seq 1 22); do sgdisk --info="$n" "$IMG"; done >"$W/entries-before.txt" 2>&1
dd if="$IMG" of="$W/head-before.bin" bs=512 count=8192 2>/dev/null
dd if="$IMG" of="$W/tail-before.bin" bs=512 skip=$((SECTORS - 33)) count=33 2>/dev/null

set --
for e in 23:system:376832:7716863 24:cache:7716864:8331263 25:hidden:8331264:8351743 26:userdata:8351744:$DATA_END; do
    IFS=: read n name first last <<EOF
$e
EOF
    set -- "$@" --new="$n:$first:$last" --change-name="$n:$name" --typecode="$n:$LINUX_GUID" --partition-guid="$n:$(printf '%08X' "$n")-0000-0000-0000-000000000000"
done
echo "== sgdisk command:"; echo sgdisk --delete=26 --delete=25 --delete=24 --delete=23 "$@"
sgdisk --delete=26 --delete=25 --delete=24 --delete=23 "$@" "$IMG"

dd if="$IMG" of="$W/head-after.bin" bs=512 count=8192 2>/dev/null
dd if="$IMG" of="$W/tail-after.bin" bs=512 skip=$((SECTORS - 33)) count=33 2>/dev/null
allowed_diffs() { # identical to repartition.sh
    cmp -l "$1" "$2" | awk -v h="$3" -v e="$4" -v mbr="${5:-0}" '
        { off = $1 - 1; ok = 0
          if (mbr && off >= 440 && off < 510) ok = 1
          if (off >= h + 16 && off < h + 20) ok = 1
          if (off >= h + 88 && off < h + 92) ok = 1
          for (i = 23; i <= 26; i++) {
              base = e + (i - 1) * 128
              if (off >= base + 32 && off < base + 48) ok = 1
          }
          if (!ok) { printf "unexpected change at byte %d\n", off; bad = 1 } }
        END { exit bad }'
}
echo "== changed bytes (primary): $(cmp -l "$W/head-before.bin" "$W/head-after.bin" | wc -l)"
allowed_diffs "$W/head-before.bin" "$W/head-after.bin" 512 1024 1 && echo "primary GPT: only allowed fields changed"
echo "== changed bytes (backup): $(cmp -l "$W/tail-before.bin" "$W/tail-after.bin" | wc -l)"
allowed_diffs "$W/tail-before.bin" "$W/tail-after.bin" $((32 * 512)) 0 && echo "backup GPT: only allowed fields changed"
for n in $(seq 1 22); do sgdisk --info="$n" "$IMG"; done >"$W/entries-after.txt" 2>&1
cmp -s "$W/entries-before.txt" "$W/entries-after.txt" && echo "entries 1-22: identical"
a=$(dd if="$W/head-before.bin" bs=512 skip=34 2>/dev/null | sha256sum); b=$(dd if="$W/head-after.bin" bs=512 skip=34 2>/dev/null | sha256sum)
[ "$a" = "$b" ] && echo "PIT region (sector 34+): identical"
sgdisk --verify "$IMG" | tail -2
sgdisk --print "$IMG" | tail -5
for n in 23 24 25 26; do sgdisk --info="$n" "$IMG" | grep -E 'unique|name'; done
rm -f "$IMG"
echo "== REHEARSAL OK"
