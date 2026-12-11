# Experimental Arch R profile for R36S Multiboot

**Status: host tests only. NOT a hardware-verified or image-verified release. Do not flash over your working SD card.**

Base: jackomix/R36S-Multiboot main, commit `2f9114a70f738912a037f40b917625ea7c5ccc06`. Target: Arch R v3.2.0 (2026-12-07), R36S Original, not clone/soysauce. The existing andr36oid profile is unchanged (March 2026 image); newer Android layout is not supported by this patch.

## Checkout and tests
```sh
git clone --branch archr-multiboot https://github.com/ruslan-k/R36S-Multiboot.git
cd R36S-Multiboot
python3 tests/test_archr_multiboot.py
bash tests/test_archr_guards.sh
```
GitHub Actions may need to be enabled manually on this fork. CI runs host tests, not full image builds.

## Build locally (Linux with loop and device-mapper support)
Copy the working `/flash/overlays/mipi-panel.dtbo` from your own standalone Arch R console. Do not use the Armbian overlay. Install upstream builder dependencies plus python3, curl, gzip, dosfstools, e2fsprogs, util-linux and rsync. Use a dedicated directory with at least 40 GiB free (more for dual boot).
```sh
export ARCHR_PANEL_DTBO="$HOME/mipi-panel.dtbo"
bash ./buildimg.sh archr
# Only after successful validation of Arch R alone:
bash ./buildimg.sh archr andr36oid
```
The official pinned image is verified against upstream SHA256SUMS. Alternatively set `ARCHR_IMAGE` to an absolute path to an uncompressed original image and `ARCHR_IMAGE_SHA256` to its independently verified digest. Never supply a live device.

Default boot: first profile. Y = Arch R, A = andr36oid, Fn+Y = sticky Arch R. `ARCHR_HWID_ADC` defaults to 165 (upstream R36S range midpoint, not measured on your board).

## Implementation
- 256 MiB FAT boot, 6144 MiB ext4 root, 8192 MiB ext4 storage, as independent logical partitions.
- Source attached read-only; copy filesystems only, never its MBR, partition table or loader. Grow storage offline. Randomize UUIDs and bind boot/root/storage by UUID. Reject unexpected source layout and kernel format.
- Explicit U-Boot booti loads Arch R kernel, original R36S DTB and owner-supplied panel overlay. Actual U-Boot compatibility is not yet verified.
- Remove resize/migration markers, mask systemd maintenance units, block direct resize and ROM migration. Keep ROMs on private ext4 storage. No automatic expansion or EZSTORAGE sharing.
- Native Arch R pacman-based updates (including the Settings updater and signed offline package bundles) are the intended update path. Experimental: no real-device transaction validated. Legacy image updates, ROM migration, and raw bootloader writes remain unsupported.

## Acceptance gates
1. Host tests and syntax checks pass.
2. Build completes; inspect only the resulting image with fdisk, sfdisk --verify and read-only loop attachment. Verify partition sizes, labels, unique UUIDs, rendered boot script and absent resize markers. Unmount and detach.
3. Flash a spare card, not the working one. Test Arch R alone: boot Y, verify /flash, / and /storage UUIDs against /proc/cmdline, check resize and migration units are masked, verify partition table unchanged after cold boots. Test display, controls, audio, PortMaster, Wi-Fi, reboot and shutdown.
4. Dual boot: cold boot A, Y, A; verify independent storage and sticky selection. Check partition table before and after each first boot. Stop on unexpected resizing or boot failure; preserve logs.

Sources: [Arch R v3.2.0](https://github.com/archr-linux/Arch-R/tree/v3.2.0), [original boot script](https://github.com/archr-linux/Arch-R/blob/v3.2.0/projects/ArchR/devices/RK3326/packages/u-boot/config/original_boot.ini), [resize script](https://github.com/archr-linux/Arch-R/blob/v3.2.0/projects/ArchR/packages/sysutils/busybox/scripts/fs-resize), [upstream builder](https://github.com/jackomix/R36S-Multiboot/blob/main/buildimg.sh).

## Update compatibility (experimental)

Arch R v3.2.0 uses pacman for native online and offline bundle updates. The upstream 90-archr-flash-sync hook updates only KERNEL and existing DTBs in the private /flash. Our local pre-transaction hook verifies the actual mounted filesystem UUIDs and boot manifest, and the post-transaction hook reinstates resize/migration guards and independently checks kernel/DTB synchronization. A post-hook failure is not a rollback: do not reboot until corrected. The initramfs mount-storage.sh override disables the legacy image update path (which otherwise calls a script that writes U-Boot to the physical disk). Do not put legacy images into /storage/.update or update U-Boot from either OS. A future upstream initramfs that drops the mount-storage.sh interface requires revalidation.

Android: current builder uses a March 2026 image and relocated Android partitions. The newer andr36oid upstream updater stages an entire image and reboots into an independent installer. Its current on-device layout and installer are not adapted here. Do not run Android firmware OTA or firmware hotfixes on a multiboot card until the installer has an explicit relocated-partition mode. Ordinary app updates are separate from firmware OTA. No claim of safe Android firmware updates is made.

Acceptance: record partition table and raw bootloader hashes on a spare card before and after a native Arch R update; verify all UUIDs and boot assets, then cold-boot both OSes. Repeat for a kernel update and an offline package bundle. Verify that a legacy staged image is not consumed, including after a kernel update. Host tests do not establish power-loss recovery or prove future upstream packages cannot change the update contract.
