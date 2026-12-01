#!/sbin/sh
# hlte (Galaxy Note 3 SM-N9005) System 3.5 GiB repartitioner.
#
# Design based on html6405's n80xx-repartition (MIT). Only the start/end of
# GPT entries 23-26 (system, cache, hidden, userdata) change. Partitions 1-22,
# the Samsung PIT (sector 34+) and every other GPT byte must stay identical,
# and that is verified before and after the change.
#
#   repartition.sh --check   read-only preflight
#   repartition.sh --apply   back up, repartition, format system/cache/hidden/userdata
set -eu
umask 077
MODE=${1:---check}
case "$MODE" in --check|--apply) ;; *) echo 'Use --check or --apply'; exit 1;; esac
PATH=/sbin:/system/bin:/system/xbin:/vendor/bin:$PATH
export PATH
HERE=${0%/*}
DISK=${HLTE_DISK:-/dev/block/mmcblk0}
SYSFS=${HLTE_SYSFS:-/sys/class/block}
P=${HLTE_PART_PREFIX:-/dev/block/mmcblk0p}
BACKUP_ROOT_OVERRIDE=${HLTE_BACKUP_ROOT:-}
WORK=${HLTE_WORK:-/tmp/hlte-repartition-work}

say() {
    echo "$*"
    if [ -n "${OUTFD:-}" ]; then
        echo "ui_print $*" >&"$OUTFD"
        echo ui_print >&"$OUTFD"
    fi
}
die() { say "ERROR: $*"; exit 1; }
hash() { set -- $(sha256sum "$1") || die "Cannot hash $1"; echo "$1"; }
is_mounted() { awk -v mp="$1" '$2==mp {ok=1} END {exit !ok}' /proc/mounts; }

# ---------------------------------------------------------------- layout ---
LINUX_GUID=0FC63DAF-8483-4772-8E79-3D69D8477DE4
# number:name:first:last  -- must match exactly, never modified
FIXED='1:apnhlos:8192:38911 2:modem:38912:156543 3:sbl1:156544:157567 4:dbi:157568:157631
5:ddr:157632:157695 6:aboot:157696:161791 7:rpm:161792:162815 8:tz:162816:163839
9:pad:163840:184319 10:param:184320:204799 11:efs:204800:233471 12:modemst1:233472:239615
13:modemst2:239616:245759 14:boot:245760:268287 15:recovery:268288:294911 16:fota:294912:321535
17:backup:321536:335853 18:fsg:335854:341997 19:fsc:341998:341999 20:ssd:342000:342015
21:persist:342016:358399 22:persdata:358400:376831'
# Stock N9005 layout of the four movable entries (userdata end is read from the device).
ORIG='23:system:376832:5095423 24:cache:5095424:5709823 25:hidden:5709824:5730303'
ORIG_DATA_START=5730304
# Target: system 3584 MiB, cache 300 MiB, hidden 10 MiB, all 1 MiB aligned.
TARGET='23:system:376832:7716863 24:cache:7716864:8331263 25:hidden:8331264:8351743'
TARGET_DATA_START=8351744
SYSTEM_BYTES=3758096384
# Images saved before anything changes (partition number:file).
CRITICAL='10:param.img 11:efs.img 12:modemst1.img 13:modemst2.img 14:boot.img 15:recovery.img
17:backup.img 18:fsg.img 19:fsc.img 21:persist.img 22:persdata.img'

part_start() { cat "$SYSFS/mmcblk0p$1/start"; }
part_size()  { cat "$SYSFS/mmcblk0p$1/size"; }
part_name()  { sed -n 's/^PARTNAME=//p' "$SYSFS/mmcblk0p$1/uevent"; }
part_is() { # number name first last
    [ -e "$SYSFS/mmcblk0p$1/start" ] || return 1
    [ "$(part_name "$1")" = "$2" ] || return 1
    [ "$(part_start "$1")" = "$3" ] || return 1
    [ "$(part_size "$1")" = "$(($4 - $3 + 1))" ]
}
layout_is() { # list data_start data_end
    for e in $1; do
        IFS=: read n name first last <<EOF
$e
EOF
        part_is "$n" "$name" "$first" "$last" || return 1
    done
    part_is 26 userdata "$2" "$3"
}

# --------------------------------------------------------------- preflight ---
for tool in sgdisk e2fsck mke2fs tune2fs sha256sum dd cmp awk sed blockdev mount umount readlink df sync; do
    command -v "$tool" >/dev/null 2>&1 || die "Missing recovery tool: $tool"
done
DEVICE=$(getprop ro.product.device 2>/dev/null || true)
case "${HLTE_DEVICE:-$DEVICE}" in
    hlte|hltexx|hltespr|hltecan|hltetmo|hlteatt|hltevzw|hlteusc) ;;
    *) die "This zip is for the Galaxy Note 3 Snapdragon (hlte). Device '$DEVICE'. No changes made." ;;
esac
[ "$(cat "$SYSFS/mmcblk0/queue/logical_block_size" 2>/dev/null || echo 512)" = 512 ] || die 'Expected 512-byte sectors.'
DISK_SECTORS=$(cat "$SYSFS/mmcblk0/size")
[ -e "$SYSFS/mmcblk0p27" ] && die 'Unexpected partition 27. No changes made.'
for e in $FIXED; do
    IFS=: read n name first last <<EOF
$e
EOF
    part_is "$n" "$name" "$first" "$last" || die "Partition $n ($name) does not match the stock N9005 layout. No changes made."
done
DATA_END=$(( $(part_start 26) + $(part_size 26) - 1 ))
[ "$DATA_END" -le $((DISK_SECTORS - 34)) ] || die 'userdata overlaps the backup GPT. No changes made.'
[ $((DATA_END - TARGET_DATA_START)) -gt 4194304 ] || die 'Disk too small for the target layout. No changes made.'
if layout_is "$ORIG" "$ORIG_DATA_START" "$DATA_END"; then
    STATE=original
elif layout_is "$TARGET" "$TARGET_DATA_START" "$DATA_END"; then
    STATE=resized
else
    die 'system/cache/hidden/userdata match neither the stock nor the resized layout. No changes made.'
fi
# Every movable entry must still be a plain Linux-data entry with its stock unique GUID.
for n in 23 24 25 26; do
    info=$(sgdisk --info="$n" "$DISK") || die "Cannot read GPT entry $n."
    echo "$info" | grep -qi "Partition GUID code: $LINUX_GUID" || die "Entry $n has an unexpected type GUID."
    echo "$info" | grep -qi "Partition unique GUID: $(printf '%08X' "$n")-0000-0000-0000-000000000000" || die "Entry $n has an unexpected unique GUID."
done
sgdisk --verify "$DISK" >/dev/null 2>&1 || die 'sgdisk reports GPT problems. No changes made.'
say "Device: ${HLTE_DEVICE:-$DEVICE}, disk $DISK_SECTORS sectors, layout state: $STATE."

if [ "$STATE" = resized ]; then
    say 'Already resized: system 3584 MiB, cache 300 MiB, hidden 10 MiB.'
    need_format=
    for p in 23 24 25 26; do
        tune2fs -l "$P$p" >/dev/null 2>&1 || need_format="$need_format $p"
    done
    if [ -z "$need_format" ]; then
        if [ "$MODE" = --check ]; then say 'Read-only check passed; no changes made.'; exit 0; fi
        say 'All four filesystems exist. Nothing to do.'
        exit 0
    fi
    say "Unformatted after resize:$need_format"
    [ "$MODE" = --apply ] || { say 'Run the zip again to format them.'; exit 0; }
fi

# ------------------------------------------------------------ backup target ---
choose_backup() {
    if [ -n "$BACKUP_ROOT_OVERRIDE" ]; then BACKUP_BASE=$BACKUP_ROOT_OVERRIDE; return; fi
    BACKUP_BASE=
    for mp in /external_sd /external_sdcard /sdcard1 /usb-otg; do
        is_mounted "$mp" || continue
        src=$(awk -v mp="$mp" '$2==mp {print $1}' /proc/mounts)
        case "$(readlink -f "$src")" in
            /dev/block/mmcblk1*|/dev/block/sd[a-z]*|/dev/block/vold/*) ;;
            *) continue ;;
        esac
        awk -v mp="$mp" '$2==mp && $4 ~ /(^|,)rw(,|$)/ {ok=1} END {exit !ok}' /proc/mounts || continue
        free=$(df -k "$mp" | awk 'END {print $(NF-2)}')
        [ "${free:-0}" -ge 409600 ] || { say "$mp has only ${free} KiB free (need 400 MiB)."; continue; }
        BACKUP_BASE=$mp
        return
    done
    die 'Insert a microSD card (or USB OTG stick) with 400 MiB free and mount it in TWRP. Internal storage is wiped by this zip, so it cannot hold the backups. No changes made.'
}

if [ "$STATE" = original ]; then
    choose_backup
    BACKUP="$BACKUP_BASE/hlte-repartition-backup-$(date +%Y%m%d-%H%M%S 2>/dev/null || echo now)"
    say "Backups will go to $BACKUP"
    say 'WARNING: system, cache, hidden and ALL INTERNAL STORAGE (userdata) will be erased.'
    [ "$MODE" = --apply ] || { say 'Preflight passed. Check only; no changes made.'; exit 0; }
fi

# ---------------------------------------------------------------- unmount ---
for mp in /system_root /system /vendor /cache /sdcard /data /data/media /hidden /preload /efs /firmware /persist; do
    if is_mounted "$mp"; then umount "$mp" 2>/dev/null || umount -l "$mp" 2>/dev/null || die "Cannot unmount $mp. No changes made."; fi
done
for p in 23 24 25 26; do
    grep -q "${P##*/}$p " /proc/mounts && die "${P##*/}$p is still mounted. No changes made."
    grep -q "/by-name/$(part_name $p) " /proc/mounts && die "$(part_name $p) is still mounted. No changes made."
done

format_parts() {
    for p in "$@"; do
        dev=$P$p
        name=$(part_name "$p")
        say "Formatting $name (ext4)..."
        case "$name" in
            userdata)
                # Leave 16 KiB at the end (fstab length=-16384 on this family).
                # Sector arithmetic only: 4096-byte block = 8 sectors, 16 KiB = 32 sectors.
                blocks=$(( ($(part_size "$p") - 32) / 8 ))
                mke2fs -t ext4 -b 4096 -m 0 -L userdata -E nodiscard -F "$dev" "$blocks" >/dev/null ;;
            *)
                mke2fs -t ext4 -b 4096 -m 0 -L "$name" -E nodiscard -F "$dev" >/dev/null ;;
        esac
        e2fsck -fn "$dev" >/dev/null 2>&1 || die "Fresh $name filesystem fails e2fsck."
    done
}

if [ "$STATE" = resized ]; then
    format_parts $need_format
    say 'Done. Reboot to recovery, then install the ROM.'
    exit 0
fi

# ---------------------------------------------------------------- backups ---
mkdir -p "$BACKUP" "$WORK"
save() { # src dst
    dd if="$1" of="$BACKUP/$2" bs=1048576 2>/dev/null || die "Backup failed: $2"
    sync
    [ "$(hash "$1")" = "$(hash "$BACKUP/$2")" ] || die "Backup checksum mismatch: $2"
    echo "$(hash "$BACKUP/$2")  $2" >>"$BACKUP/SHA256SUMS"
}
say 'Backing up critical partitions...'
for item in $CRITICAL; do
    save "$P${item%%:*}" "${item#*:}"
done
# Sectors 0-8191: protective MBR, primary GPT and Samsung PIT. Recovery dd
# cannot seek past 4 GiB, so the backup GPT at the end of the eMMC is captured
# through sgdisk (64-bit safe): its backup file holds MBR, both headers and
# the entry array.
dd if="$DISK" of="$BACKUP/head-8192.bin" bs=512 count=8192 2>/dev/null || die 'GPT head backup failed.'
[ "$(wc -c <"$BACKUP/head-8192.bin")" = 4194304 ] || die 'GPT head backup has the wrong size.'
sgdisk --backup="$BACKUP/sgdisk-backup.bin" "$DISK" >/dev/null 2>&1 || die 'sgdisk table backup failed.'
[ "$(wc -c <"$BACKUP/sgdisk-backup.bin")" = $((3 * 512 + 128 * 128)) ] || die 'sgdisk backup has an unexpected size.'
sgdisk --print "$DISK" >"$BACKUP/partitions-before.txt" 2>&1 || true
for f in head-8192.bin sgdisk-backup.bin partitions-before.txt; do
    echo "$(hash "$BACKUP/$f")  $f" >>"$BACKUP/SHA256SUMS"
done
sync
say "Backups verified in $BACKUP"

# Fingerprints of everything that must not change.
cp "$BACKUP/head-8192.bin" "$WORK/head-before.bin"
cp "$BACKUP/sgdisk-backup.bin" "$WORK/sgd-before.bin"
for e in $FIXED; do n=${e%%:*}; echo "$n $(hash $P$n)"; done >"$WORK/fixed-before.txt"
for n in $(seq 1 22); do sgdisk --info="$n" "$DISK"; done >"$WORK/entries-before.txt" 2>&1

# ------------------------------------------------------------ GPT update ---
say 'Updating GPT entries 23-26. Do not interrupt.'
set --
for e in $TARGET "26:userdata:$TARGET_DATA_START:$DATA_END"; do
    IFS=: read n name first last <<EOF
$e
EOF
    set -- "$@" --new="$n:$first:$last" --change-name="$n:$name" --typecode="$n:$LINUX_GUID" --partition-guid="$n:$(printf '%08X' "$n")-0000-0000-0000-000000000000"
done
sgdisk --delete=26 --delete=25 --delete=24 --delete=23 "$@" "$DISK" >"$WORK/sgdisk.log" 2>&1 || {
    cat "$WORK/sgdisk.log"
    die "sgdisk failed. Restore with: sgdisk --load-backup=$BACKUP/sgdisk-backup.bin $DISK"
}
sync
# Old sgdisk builds exit 0 even when they refuse to write, so check the result.
entry_bounds() { sgdisk --info="$1" "$DISK" 2>/dev/null | awk '/^First sector:/ {f=$3} /^Last sector:/ {l=$3} END {print f ":" l}'; }
if [ "$(entry_bounds 23)" = 376832:5095423 ] && grep -qi 'abort' "$WORK/sgdisk.log"; then
    cat "$WORK/sgdisk.log"
    die 'sgdisk refused to write. The partition table is unchanged.'
fi
for e in $TARGET "26:userdata:$TARGET_DATA_START:$DATA_END"; do
    IFS=: read n name first last <<EOF
$e
EOF
    [ "$(entry_bounds "$n")" = "$first:$last" ] || {
        cat "$WORK/sgdisk.log"
        die "Entry $n was not written as $first-$last. Restore with: sgdisk --load-backup=$BACKUP/sgdisk-backup.bin $DISK"
    }
done
blockdev --rereadpt "$DISK" 2>/dev/null || true
sleep 2

# ------------------------------------------------------------ verification ---
dd if="$DISK" of="$WORK/head-after.bin" bs=512 count=8192 2>/dev/null
sgdisk --backup="$WORK/sgd-after.bin" "$DISK" >/dev/null 2>&1 || die 'Cannot re-read the GPT after the update.'
# Allowed byte offsets (1-based, as printed by cmp -l): the protective MBR
# record (optional), CRC32 fields of the given headers, and the first/last LBA
# fields (entry offset 32..47) of entries 23-26.
allowed_diffs() { # file_before file_after "header_offsets" entries_offset [mbr]
    cmp -l "$1" "$2" | awk -v hs="$3" -v e="$4" -v mbr="${5:-0}" '
        BEGIN { nh = split(hs, h, " ") }
        { off = $1 - 1; ok = 0
          if (mbr && off >= 440 && off < 510) ok = 1
          for (j = 1; j <= nh; j++) {
              if (off >= h[j] + 16 && off < h[j] + 20) ok = 1   # header CRC32
              if (off >= h[j] + 88 && off < h[j] + 92) ok = 1   # entry array CRC32
          }
          for (i = 23; i <= 26; i++) {
              base = e + (i - 1) * 128
              if (off >= base + 32 && off < base + 48) ok = 1
          }
          if (!ok) { printf "unexpected change at byte %d\n", off; bad = 1 } }
        END { exit bad }'
}
allowed_diffs "$WORK/head-before.bin" "$WORK/head-after.bin" 512 1024 1 ||
    die "Primary GPT/PIT changed outside entries 23-26! Restore: sgdisk --load-backup=$BACKUP/sgdisk-backup.bin $DISK"
# sgdisk backup file: MBR @0, main header @512, backup header @1024, entries @1536.
allowed_diffs "$WORK/sgd-before.bin" "$WORK/sgd-after.bin" "512 1024" 1536 1 ||
    die "Backup GPT changed outside entries 23-26! Restore: sgdisk --load-backup=$BACKUP/sgdisk-backup.bin $DISK"
cmp -s "$WORK/head-before.bin" "$WORK/head-after.bin" && die 'GPT unchanged after sgdisk. Nothing was written.'
sgdisk --verify "$DISK" >/dev/null 2>&1 || die 'sgdisk verify failed after update.'
for n in $(seq 1 22); do sgdisk --info="$n" "$DISK"; done >"$WORK/entries-after.txt" 2>&1
cmp -s "$WORK/entries-before.txt" "$WORK/entries-after.txt" || die 'Entries 1-22 differ after update!'
sgdisk --print "$DISK" >"$BACKUP/partitions-after.txt" 2>&1 || true

if ! layout_is "$TARGET" "$TARGET_DATA_START" "$DATA_END"; then
    say 'GPT updated and verified, but the kernel still uses the old table.'
    say 'Reboot to recovery and flash this zip again to format the resized partitions.'
    exit 0
fi
format_parts 23 24 25 26
for e in $FIXED; do n=${e%%:*}; echo "$n $(hash $P$n)"; done >"$WORK/fixed-after.txt"
cmp -s "$WORK/fixed-before.txt" "$WORK/fixed-after.txt" || die 'A protected partition changed content!'
sync
say 'Done. system 3584 MiB, cache 300 MiB, hidden 10 MiB, userdata resized.'
say 'Partitions 1-22, the PIT and all other GPT fields verified unchanged.'
say "Backups: $BACKUP (copy them to a PC)."
say 'Reboot to recovery before installing the ROM.'
