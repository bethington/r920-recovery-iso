# Build Notes

Detailed walkthrough of the ISO build process, including problems encountered and solutions applied.

## Build Environment

- **Host**: WSL2 Ubuntu 20.04 on Windows 11
- **Disk**: 227GB free on ext4
- **Target**: Dell PowerEdge R920, PERC H730P, Proxmox VE

## Approach: debootstrap + xorriso

We use `debootstrap` to create a minimal Debian Bookworm chroot, install packages into it, then package it as a squashfs inside a hybrid UEFI/BIOS bootable ISO using `xorriso`.

**Why not `live-build`?** Ubuntu 20.04's `live-build` package is too old to target Debian Bookworm. Manual assembly with debootstrap gives full control and avoids version conflicts.

## Build Process

### 1. Debootstrap

```bash
sudo debootstrap --arch=amd64 --variant=minbase --no-check-gpg \
    bookworm ./chroot http://deb.debian.org/debian/
```

`--no-check-gpg` is required because Ubuntu 20.04's `debian-archive-keyring` doesn't include Bookworm's signing key (key id `F8D2585B8783D481`).

`--variant=minbase` creates the smallest possible base system (~200MB), which we then build up with only the packages we need.

### 2. Package Installation

Packages are installed in groups inside the chroot. Key decisions:

- **`--no-install-recommends`** on kernel/firmware to keep size down
- **`firmware-bnx2x`** is critical - the R920 uses Broadcom BCM57800 quad-port NICs
- **`firmware-qlogic`** for optional QLogic HBAs some R920s have
- **`live-boot`** provides the initramfs hooks that make the squashfs mountable as a live root filesystem
- **`zfsutils-linux`** because Proxmox uses ZFS extensively
- **`gddrescue`** not `ddrescue` - the Debian package name differs from the upstream project name

### 3. Squashfs Creation

```bash
sudo mksquashfs ./chroot ./image/live/filesystem.squashfs -comp xz -e ./chroot/boot
```

**Critical**: Only exclude `/boot` from the squashfs. Earlier builds excluded `/proc`, `/sys`, `/dev`, and `/run` which removed the directories entirely. The `live-boot` init script needs these as empty mount points inside the root filesystem, or it panics:

```
mount: /root/sys: mount point does not exist.
mount: /root/proc: mount point does not exist.
Kernel panic - not syncing: Attempted to kill init!
```

### 4. GRUB Configuration

The ISO is hybrid-bootable (UEFI + Legacy BIOS) using two separate GRUB standalone images embedded in the ISO via xorriso's El Torito boot catalog.

**Serial console**: The R920's iDRAC supports Serial Over LAN at 115200 baud on ttyS0. The GRUB config enables both console and serial terminal I/O so the boot menu is accessible via iDRAC SOL.

**`toram`**: All boot entries include `toram` which copies the squashfs into RAM during boot. The R920 supports up to 1.5TB RAM, so this is always safe. It allows removing the USB drive after boot.

### 5. xorriso ISO Assembly

```bash
xorriso -as mkisofs \
    -iso-level 3 -full-iso9660-filenames \
    -volid "R920_RECOVERY" \
    -eltorito-boot boot/grub/bios.img \
        -no-emul-boot -boot-load-size 4 -boot-info-table \
        --eltorito-catalog boot/grub/boot.cat \
    --grub2-boot-info \
    --grub2-mbr /usr/lib/grub/i386-pc/boot_hybrid.img \
    -eltorito-alt-boot \
        -e EFI/efiboot.img -no-emul-boot \
    -append_partition 2 0xef ./scratch/efiboot.img \
    -output ./r920-recovery.iso \
    -graft-points \
        ./image \
        /boot/grub/bios.img=./scratch/bios.img \
        /EFI/efiboot.img=./scratch/efiboot.img
```

The `--grub2-mbr` flag writes a hybrid MBR so the ISO can be `dd`'d directly to a USB drive and boot on BIOS systems. The `-append_partition 2` creates a GPT partition entry for the EFI System Partition so UEFI firmware can find it.

## Problems Encountered and Fixes

### Problem 1: debootstrap GPG verification failure

```
E: Release signed by unknown key (key id F8D2585B8783D481)
```

**Cause**: Ubuntu 20.04's `debian-archive-keyring` doesn't include Debian Bookworm's release signing key.

**Fix**: Use `--no-check-gpg`. The packages are still verified individually during installation.

### Problem 2: NVIDIA nouveau driver crash

```
nouveau 0000:62:00.0: bar: one-time init failed, -12
nouveau: DRM-master:00000000:00000080: init failed with -12
```

**Cause**: The system had an NVIDIA GPU (GA106) installed. The `nouveau` open-source driver tried to initialize it but failed with ENOMEM (-12), blocking boot.

**Fix**:
1. Blacklisted `nouveau` in `/etc/modprobe.d/blacklist-nouveau.conf`
2. Added `nomodeset` to all GRUB boot entries
3. Rebuilt initramfs to include the blacklist

### Problem 3: Kernel panic - mount points missing

```
mount: /root/sys: mount point does not exist.
mount: /root/proc: mount point does not exist.
Kernel panic - not syncing: Attempted to kill init!
```

**Cause**: `mksquashfs -e boot proc sys dev run` excluded those directories entirely from the squashfs image. The `live-boot` init script expects `/proc`, `/sys`, `/dev`, and `/run` to exist as empty directories to use as mount points.

**Fix**: Changed squashfs build to only exclude `/boot` (which is copied separately as vmlinuz/initrd). The other directories are included as empty dirs since bind mounts were already unmounted.

### Problem 4: USB keyboard not working (iDRAC + local)

```
usb 1-1.2.1: unable to read config index 0 descriptor/start: -32
usb 1-1.2.1: can't read configurations, error -32
```

**Cause**: The `--variant=minbase` debootstrap and `--no-install-recommends` kernel installation resulted in USB HID modules not being auto-loaded. The R920's Intel C602J chipset USB controllers needed explicit module loading.

**Fix** (multi-layered):
1. Added USB/HID modules to `/etc/initramfs-tools/modules` for early boot loading
2. Added USB/HID modules to `/etc/modules-load.d/usb-input.conf` for runtime
3. Created `usb-input-fix.service` systemd unit that force-loads all modules and re-triggers udev
4. Added `usbcore.autosuspend=-1` kernel parameter to prevent USB power management issues
5. Configured auto-login on tty1 to bypass the login prompt entirely
6. Enabled SSH server so users can connect remotely if keyboard still fails

**Note**: As of the latest build, the USB keyboard issue may persist on some R920 configurations. SSH access is the reliable fallback.

## ISO Size Breakdown

| Component | Size |
|-----------|------|
| Squashfs (compressed root) | ~492 MB |
| Kernel (vmlinuz) | ~8 MB |
| Initramfs | ~57 MB |
| GRUB + EFI images | ~13 MB |
| **Total ISO** | **~580 MB** |

The largest contributor is the Claude Code binary at ~215 MB uncompressed (compresses well in squashfs). Without Claude Code (`--no-claude`), the ISO is ~400 MB.
