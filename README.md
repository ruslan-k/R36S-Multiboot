# R36S GPT Multiboot (Arch-R + andr36oid Season 4)

Native GPT multiboot for the **Game Console R36S** (RK3326) combining **[Arch-R / ArcherOS](https://arch-r.io/)** (Linux 6.12) and **[andr36oid Season 4](https://github.com/andr36oid)** (LineageOS 18.1, Linux 5.10 + Vulkan) on a single microSD card — with no legacy MBR/extended-partition hacks and no modifications to Android's system image.

## Architecture

- **Single mainline bootloader (`andr36oid/uboot-mainline`):** Uses **U-Boot 2026.10 + BL31 v1.34** (`idbloader.img` on `p3` + `u-boot.itb` on `p4`, `cfgload` → `BOOT/boot.ini`), which boots both `andr36oid` Season 4 (Linux 5.10) and `Arch-R` (Linux 6.12) and natively supports GPT, on-screen LCD output (`lcd`), GPIO button polling (`gpio input`), I2C PMIC configuration (`i2c`), runtime device-tree overlays (`fdt apply`), and FAT32 writes (`fatwrite`).
- **RK817 PMIC hand-off for Linux 6.12:** `andr36oid`'s mainline U-Boot sets `RK817_SLPPIN_SLEEP` in PMIC register `SYS_CFG3 (0xf4)`. Before booting `Arch-R`, `boot.ini` clears `SLPPIN_FUNC` via `i2c` and drops `pmic-reset` from the in-memory FDT so Arch-R's `rk8xx_probe()` does not trigger hardware PMIC sleep during boot. `andr36oid` boot is completely untouched.
- **100% `andr36oid` `prepared-1` layout compliance:** The GPT table strictly satisfies `andr36oid`'s `layout_audit()` and `prepared_layout_valid()` checks. On first boot, Android formats `userdata` as compressed `f2fs`, installs bundled apps from `AUTOAPK` (`p13`), and automatically reclaims that 2 GiB back into `userdata`.
- **Native Arch-R boot & OTA support:** Arch-R's `KERNEL`, `dtbs/`, and `overlays/mipi-panel.dtbo` live on the shared `BOOT` partition (`p1`, 256 MiB FAT32) with zero filename collisions against `andr36oid`. U-Boot applies `overlays/mipi-panel.dtbo` (and `overlays/tuning.dtbo` if present) dynamically at boot via `fdt apply`, so Arch-R OTA updates continue working without manual DTB pre-merging.
- **Arch-R rootfs + `/storage` in protected `LINUX` (`p14`):** Partition `p14` (`PARTLABEL=LINUX`, ext4 `LABEL=ARCHR_ROOT`) is an official slot in `andr36oid`'s GPT schema that Android never touches. Arch-R's built-in initramfs hook [`boot/mount-storage.sh`](boot/mount-storage.sh) bind-mounts `/sysroot/archr-storage` → `/storage` and mounts the shared `EASYROMS` (`p7`, exFAT) partition at `/storage/roms`.
- **Shared ROMs + TF2 support:** `EASYROMS` (`p7`, exFAT) is accessible from a PC, `andr36oid` (`sdcard1`), and `Arch-R` (`/storage/roms`). A second microSD card in slot TF2 continues auto-mounting in both OSes (`sdcard2` in Android, `/storage/games-external` in Arch-R).

## Partition Layout (GPT `prepared-1`)

Example for a 64 GB card (~58.3 GiB):

| Part  | GPT Name    | Filesystem / Purpose                                    | Size (64 GB)   |
| ----- | ----------- | ------------------------------------------------------- | -------------- |
| `p3`  | `idbloader` | `andr36oid/uboot-mainline` SPL (`idbloader.img`)        | 8 MiB          |
| `p4`  | `uboot`     | `andr36oid/uboot-mainline` U-Boot 2026.10 + BL31 v1.34  | 4 MiB          |
| `p5`  | `trust`     | Reserved trust slot (`andr36oid` GPT geometry)          | 4 MiB          |
| `p1`  | `BOOT`      | FAT32 — shared boot partition (`andr36oid` + `Arch-R`)  | 256 MiB        |
| `p8`  | `vendor`    | `andr36oid` vendor (EROFS)                              | 160 MiB        |
| `p9`  | `metadata`  | `andr36oid` metadata (ext4)                             | 16 MiB         |
| `p10` | `misc`      | `andr36oid` misc                                        | 4 MiB          |
| `p11` | `cache`     | `andr36oid` cache (ext4)                                | 76 MiB         |
| `p2`  | `system`    | `andr36oid` system (EROFS)                              | ~2.2 GiB       |
| `p6`  | `userdata`  | `andr36oid` data (f2fs, ~20 GiB after reclaiming `p13`) | 18 GiB (+2 GiB)|
| `p13` | `AUTOAPK`   | `andr36oid` bundled APKs (reclaimed into `p6` after setup)| 2 GiB        |
| `p7`  | `EASYROMS`  | exFAT — shared ROMs for both OSes and PC                | ~15.5 GiB      |
| `p14` | `LINUX`     | ext4 (`ARCHR_ROOT`) — **Arch-R** rootfs + `/storage`    | 20 GiB         |

## Boot Controls

When the R36S powers on, U-Boot shows the multiboot prompt on screen and polls for **5 seconds** (exiting immediately once a button is detected):

| Button(s)                | Action                                                    |
| ------------------------ | --------------------------------------------------------- |
| *(none)*                 | Boot saved default OS (`BOOT/multiboot-default.txt`)      |
| **A** or **L1**          | Boot **andr36oid** (one-time)                             |
| **B** or **R1**          | Boot **Arch-R** (one-time)                                |
| **X** or **R2** + **A/L1** | Boot **andr36oid** and save as default                  |
| **X** or **R2** + **B/R1** | Boot **Arch-R** and save as default                     |

Native OS shortcuts remain untouched:
- **FN** — `andr36oid` Recovery (when booting Android)
- **Select** — `andr36oid` Boot Log (Android) or verbose kernel log (Arch-R)
- **Start + Select** — `andr36oid` Safe Start (no Kernel Tweaks, no Magisk)
- **Vol-** — `Arch-R` USB MSC Recovery

### Switching the Default OS from Arch-R or a PC

- **From Arch-R (SSH):**
  ```sh
  multiboot-select android --reboot
  multiboot-select archr --reboot
  multiboot-select status
  ```
- **From EmulationStation (Arch-R):** run `tools/Switch to andr36oid.sh` on `EASYROMS`.
- **From any PC:** edit `BOOT/multiboot-default.txt` (`mb_default=archr` or `mb_default=android`).

## Usage

Requirements on Linux: `python3`, `sudo`, `losetup`, `rsync`, `mkfs.ext4`, `mkfs.exfat`, `fdtoverlay` (`dtc`), `partprobe`, `xz`, `gzip` (and GitHub CLI `gh` if using `--download`).

### Flash directly to a microSD card (auto-downloading latest releases)

```bash
./build-multiboot.sh \
  --target /dev/sdX \
  --download \
  --profile Experimental/R36S-V21 \
  --panel-dtbo panels/r36s-v21/mipi-panel.dtbo \
  --archr-gib 20 \
  --android-gib 20 \
  --default-os archr
```

### Flash using local images

```bash
./build-multiboot.sh \
  --target /dev/sdX \
  --andr36oid-img /path/to/andr36oid-20261215-1637-release-5.10-vulkan.img.xz \
  --archr-img /path/to/ArchR-R36S.aarch64-20261219-original.img.gz \
  --uboot-dir /path/to/uboot-mainline \
  --profile Experimental/R36S-V21 \
  --panel-dtbo panels/r36s-v21/mipi-panel.dtbo
```

### Dry-run layout check or build a raw `.img` file

```bash
# Preview exact GPT geometry and verify DTB/overlay without writing
./build-multiboot.sh --target /dev/sdX --andr36oid-img ... --archr-img ... --dry-run

# Build a 58 GiB raw image file
./build-multiboot.sh --target ./r36s-multiboot.img --img-gib 58 --andr36oid-img ... --archr-img ...
```

## Custom Panels, DTBs & Other Revisions

Both operating systems keep their own device trees on the shared `BOOT` (FAT32) partition without conflicts, so you are not locked to a single R36S screen panel:

- **U-Boot & `andr36oid` (`--profile`):** uses a device profile from `Panels/`, `Devices/`, or `Experimental/` (listed in `BOOT/andr36oid-profiles.txt`), copying `rk3326-r36s-android.dtb`, `rg351*-uboot.dtb`, `rg351*-kernel.dtb`, and resolution-matched `*.bmp` logos to the root of `BOOT`.
- **`Arch-R` (`--archr-dtb` + `--panel-dtbo`):** uses a base DTB under `BOOT/dtbs/` (`rk3326-gameconsole-r36s.dtb` for genuine R36S boards) plus a panel overlay at `BOOT/overlays/mipi-panel.dtbo` applied dynamically at boot via `fdt apply`.

> **Hardware compatibility:** Verified on a genuine **R36S V21** (2 GiB RAM, Panel 4 / `Experimental/R36S-V21`). All genuine R36S revisions (Panel 0–6, V21, V22, V30, Y02/Y07, R36S Plus) share the same `rg351mp` button GPIO wiring, so they work out of the box with their matching `--profile` and `mipi-panel.dtbo`.

### 1. Prepare DTB / overlay for your board

- **`andr36oid` profile (`--profile`):** pick your panel/board from `BOOT/andr36oid-profiles.txt`, for example:
  - `Panels/Panel0` … `Panels/Panel6` (genuine R36S panels 0–6)
  - `Panels/R36S-Plus` (720×720)
  - `Experimental/R36S-V21`, `Experimental/R36S-V22`, `Experimental/R36S-V30`, `Experimental/R36S-Y02-Y07`
- **`Arch-R` panel overlay (`mipi-panel.dtbo`):** generate from your console's stock `.dtb` using the official Arch-R overlay generator:
  - Online: https://arch-r.io/overlay-generator/
  - Offline (Python 3): https://arch-r.io/archr-dtbo-offline.zip
- **`Arch-R` base DTB (`--archr-dtb`):** keep `rk3326-gameconsole-r36s.dtb` for genuine R36S boards (other DTBs in `BOOT/dtbs/` include `rk3326-gameconsole-eeclone.dtb`, `rk3326-gameconsole-soysauce.dtb`, `rk3326-gameconsole-r33s.dtb`, `rk3326-magicx-xu10.dtb`, etc.).

### 2. Build with custom DTB/overlay flags

```bash
./build-multiboot.sh \
  --target /dev/sdX \
  --download \
  --profile Panels/Panel4 \
  --panel-dtbo /path/to/your/mipi-panel.dtbo \
  --archr-dtb rk3326-gameconsole-r36s.dtb
```

`build-multiboot.sh` runs an `fdtoverlay` dry-run check before writing anything to verify your base DTB and `.dtbo` apply cleanly together.

### 3. Swap DTB/overlay on an already-flashed card (no reflashing)

Mount the `BOOT` (FAT32) partition on any PC:

1. **For U-Boot & `andr36oid`:**
   - Open your chosen profile folder on `BOOT` (e.g., `Panels/Panel2/` or `Experimental/R36S-V22/`).
   - Copy `rk3326-r36s-android.dtb` and all `rg351*-*.dtb` files from that folder into the **root of `BOOT`**, overwriting existing files.
   - Update `BOOT/andr36oid-profile.txt` with the profile path (e.g., `Panels/Panel2`).
   - If the profile folder contains `pictures.txt` (e.g., `720x720`), copy `BOOT/Pictures/<resolution>/*.bmp` to the root of `BOOT`.
   - If the profile folder contains its own `boot.ini-android` (for custom kernel args such as `lcd_density`), copy it to `BOOT/boot.ini-android` and re-run `scripts/install-boot-ini.sh`.
2. **For `Arch-R`:**
   - Replace `BOOT/overlays/mipi-panel.dtbo` with your generated overlay.
   - If changing the base DTB (anything other than `rk3326-gameconsole-r36s.dtb`), regenerate `BOOT/boot.ini`:
     ```bash
     sudo ./scripts/install-boot-ini.sh /mnt/BOOT <your-archr-dtb>.dtb archr
     ```

### Note on Clones & Non-R36S Handhelds

- **RK3326 only & max 1024×768 in U-Boot:** `andr36oid` only supports RK3326 boards, and `andr36oid/uboot-mainline` configures `CONFIG_VIDEO_ROCKCHIP_MAX_XRES=1024` / `MAX_YRES=768` (displays wider than 1024 px or non-RK3326 SoCs are not supported).
- **EE clones (`hwrev=rg351v` — R36 Ultra X, K36, G80, V12 clones, R36 Max):** `boot/multiboot-header.ini` automatically detects `${hwrev}` and switches to the `GPIO3` button pinout (`A=d16`, `B=d17`, `X=d18`, `L1=d13`, `R1=d11`, `Select=d24`), and `build-multiboot.sh` automatically copies any profile-specific `boot.ini-android` (e.g. `Devices/R36-Ultra-X` with `lcd_density=304`). Use `--archr-dtb rk3326-gameconsole-eeclone.dtb` with your generated `mipi-panel.dtbo`, and verify that standalone `Arch-R` works on your clone first.
- **Other button layouts (e.g. Soy Sauce / non-standard clones):** if U-Boot menu buttons do not respond, adjust the GPIO pins in `boot/multiboot-header.ini` or switch the default OS via `BOOT/multiboot-default.txt` / `multiboot-select` inside Arch-R.

## OTA Updates & Troubleshooting

- **Arch-R OTA:** Updates via `Settings › System › Updates` replace `/flash/KERNEL` and `/flash/dtbs/` directly without touching `BOOT/boot.ini`. Your `overlays/mipi-panel.dtbo` continues to be applied at boot.
- **andr36oid OTA:** If an `andr36oid` update overwrites `BOOT/boot.ini`, restore the multiboot dispatcher in one command (with `BOOT` mounted):
  ```bash
  sudo ./scripts/install-boot-ini.sh /mnt/BOOT rk3326-gameconsole-r36s.dtb archr
  ```
- **U-Boot debug log:** Create an empty file named `uboot-log.txt` on the `BOOT` partition. `andr36oid`'s U-Boot automatically writes its full console log (including `hwrev`, `gpio input` values, and `fdt apply` output) to `BOOT/uboot-log.txt` on every boot.

## Repository Layout

- [`build-multiboot.sh`](build-multiboot.sh) — end-to-end GPT multiboot builder, SD flasher, and post-write auditor
- [`boot/multiboot-header.ini`](boot/multiboot-header.ini) — U-Boot 2026.10 interactive multiboot dispatcher
- [`boot/mount-storage.sh`](boot/mount-storage.sh) — Arch-R initramfs hook for `/storage` (bind from `p14`) and `/storage/roms` (`EASYROMS` `p7`)
- [`scripts/gpt_layout.py`](scripts/gpt_layout.py) — deterministic GPT planner/writer and full `andr36oid` layout auditor (`layout_audit` + `prepared_layout_valid`)
- [`scripts/install-boot-ini.sh`](scripts/install-boot-ini.sh) — installs/restores `BOOT/boot.ini` with `if`/`fi` balance verification
- [`scripts/multiboot-select`](scripts/multiboot-select) — switches default OS from inside Arch-R
- [`panels/r36s-v21/mipi-panel.dtbo`](panels/r36s-v21/mipi-panel.dtbo) — verified display overlay for R36S V21 (640×480, 29 MHz)
