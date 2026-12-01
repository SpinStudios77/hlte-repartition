# Galaxy Note 3 (hlte) System 3.5 GiB repartitioner

A TWRP zip for the Snapdragon Galaxy Note 3 (SM-N9005 / hlte) that grows
`system` from 2304 MiB to **3584 MiB**, so LineageOS 23.2+ fits with a
GApps package.

| # | Partition | Stock | After |
|---|---|---|---|
| 1–22 | bootloaders, modem, EFS, boot, recovery… | unchanged | **unchanged, verified** |
| 23 | system | 2304 MiB | **3584 MiB** (same start sector) |
| 24 | cache | 300 MiB | 300 MiB (moved) |
| 25 | hidden | 10 MiB | 10 MiB (moved) |
| 26 | userdata | ≈26.4 GiB (16 GB model) | ≈25.1 GiB (same end sector) |

## What it does

1. Refuses to run unless partitions 1–22 match the stock N9005 layout exactly
   and 23–26 are either stock or already resized.
2. Backs up `param efs modemst1 modemst2 boot recovery backup fsg fsc persist
   persdata`, the first 4 MiB of the eMMC (protective MBR, primary GPT, Samsung
   PIT) and an `sgdisk` table backup (which also holds the backup GPT) to
   **microSD / USB OTG**,
   each verified by SHA-256.
3. Rewrites only GPT entries 23–26 with `sgdisk`, keeping their names, type
   GUIDs and unique GUIDs.
4. Compares the old and new GPT byte by byte (primary and backup copy): only the
   first/last-LBA fields of entries 23–26, the header CRCs and the protective MBR
   record may differ. Partition 1–22 contents and the PIT are hashed before and
   after.
5. Formats system, cache, hidden and userdata as ext4.

**All internal storage is erased.** Copy everything you need to a PC first.

## Use

1. Put the zip on a microSD card (≥ 400 MiB free) and boot TWRP.
2. Optional: flash `hlte-System-3.5GiB-check.zip` first. It only runs the
   read-only preflight and changes nothing.
3. Flash `hlte-System-3.5GiB.zip`.
4. Reboot to recovery, then install the ROM (from microSD or `adb sideload`).
5. Copy the `hlte-repartition-backup-*` folder from the microSD to a PC.

Running it again on an already resized phone is a no-op.

## Going back to stock / Odin

Samsung's PIT is **not** modified, so it still describes the old layout. Before
flashing stock firmware with Odin, flash a **stock N9005 PIT with Re-Partition
ticked**, otherwise Odin may write the stock cache image into the new system
area. Restoring the old table from TWRP (its sgdisk only accepts long
options): `sgdisk --load-backup=<backup>/sgdisk-backup.bin /dev/block/mmcblk0`,
then reboot recovery and reformat system/cache/hidden/userdata.

## Testing

- `tests/chroot-test.sh`: full rehearsal with the **recovery's own binaries**
  (TWRP 3.7.0_9-0 busybox, sgdisk 0.8.10.2, e2fsprogs 1.42.9) in an ARM chroot
  under qemu-user, against a loop device carrying a copy of a real hlte
  partition table. `sudo bash tests/chroot-test.sh <twrp-sbin> head-8192.bin gpt-backup-33.bin`
- `tests/loop-test.sh`: the same flow with the host's tools.

Recovery quirks handled: busybox `dd` cannot seek past 4 GiB (the backup GPT is
read through `sgdisk --backup`), TWRP's sgdisk only accepts long options, and
it exits 0 even when it refuses to write (every entry is re-read and checked).

## Credits

Design based on [html6405/n80xx-repartition](https://github.com/html6405/n80xx-repartition)
(MIT): exact-layout profiles, verified critical backups, refuse unknown layouts.
