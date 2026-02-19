# Dell PowerEdge R920 Recovery ISO

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![Debian](https://img.shields.io/badge/Debian-Bookworm-red.svg)](https://www.debian.org/)
[![Dell](https://img.shields.io/badge/Dell-PowerEdge-blue.svg)](https://www.dell.com/poweredge)

> **When your Dell server won't boot and you can't see the RAID status.**

A bootable Debian Bookworm live ISO tailored for Dell PowerEdge R920 servers with PERC H730P RAID controllers. Includes RAID management tools, comprehensive recovery utilities, and optional Claude Code AI assistant for interactive troubleshooting.

## What You Get

![R920 Recovery System Boot Screen](docs/images/boot-screen.png)

Boot the ISO and you're immediately at a root shell with quick-reference commands for:
- **RAID**: PERCCLI commands for H730P management
- **Claude**: AI assistant for guided troubleshooting  
- **Disks**: SMART and mdadm diagnostics
- **LVM/ZFS**: Storage recovery commands
- **Network**: SSH auto-started, password is `recovery`

## Why This Exists

During a RAID 10 upgrade (4x 600GB to 6x 1.2TB) on a Proxmox server, the system dropped to emergency mode due to stale `/etc/fstab` entries. Standard live ISOs lack the Dell RAID tools needed to diagnose and fix the issue. This ISO solves that by bundling everything needed for R920 recovery into a single bootable image.

## Features

- **PERC H730P RAID management** via PERCCLI (`perccli64`, `raid-status`)
- **Debian Bookworm** with kernel 6.1.x and full hardware support
- **R920-specific firmware**: `firmware-bnx2x` (Broadcom BCM57800 NICs), `megaraid_sas` auto-loaded
- **Recovery toolkit**: mdadm, LVM2, ZFS, smartmontools, testdisk, gddrescue, partclone, clonezilla, extundelete, foremost
- **Network tools**: SSH server (auto-started), NetworkManager (DHCP on all interfaces), nmap, ipmitool, tcpdump
- **Boot options**: UEFI + Legacy BIOS, serial console for iDRAC, `toram` (runs from RAM, USB removable after boot)
- **Auto-login** as root on tty1 (no keyboard needed for login prompt)
- **Claude Code** AI assistant pre-authenticated (optional)

## Quick Start

### Prerequisites

- Ubuntu 20.04+ or Debian-based build host (WSL2 works)
- ~10GB free disk space
- Root/sudo access
- Internet access

### Build

```bash
git clone https://github.com/YOUR_USERNAME/r920-recovery-iso.git
cd r920-recovery-iso

# Optional: download PERCCLI from Dell (requires license acceptance)
# https://www.dell.com/support/home/en-us/drivers/driversdetails?driverid=wd0r5
# Place the .tar.gz in ./downloads/

sudo ./build.sh --output ./r920-recovery.iso
```

### Build Options

```
sudo ./build.sh [OPTIONS]

Options:
  --output PATH        Output ISO path (default: ./r920-recovery.iso)
  --no-claude          Skip Claude Code installation
  --claude-binary PATH Path to Claude Code binary
  --claude-config PATH Path to ~/.claude.json
  --claude-creds PATH  Path to ~/.claude/ directory
```

### Write to USB

**Windows (Rufus)**:
1. Download [Rufus](https://rufus.ie/)
2. Select the `.iso` file
3. Choose **DD Image** mode (not ISO mode)
4. Write

**Linux**:
```bash
sudo dd if=r920-recovery.iso of=/dev/sdX bs=4M status=progress
```

### Boot on R920

1. Insert USB
2. Press **F11** during POST for Boot Manager
3. Select USB device (UEFI or Legacy)
4. System auto-logs in as root

## Usage

### Login

The system auto-logs in as root on tty1. If using SSH:

```
ssh root@<R920-IP>
```

Password: `recovery`

### RAID Management

```bash
# Quick status overview
raid-status

# PERCCLI commands
perccli64 /c0 show              # Controller overview
perccli64 /c0/vall show          # Virtual disks
perccli64 /c0/eall/sall show     # Physical disks
```

### Common Recovery Tasks

**Fix stale /etc/fstab (the original problem)**:
```bash
# Find and mount your Proxmox root filesystem
lsblk
vgscan && vgchange -ay && lvs
mount /dev/pve/root /mnt

# Check current UUIDs
blkid

# Edit fstab - fix or comment out stale entries
nano /mnt/etc/fstab

# Unmount and reboot
umount /mnt
reboot
```

**Inspect disks**:
```bash
smartctl -a /dev/sdX        # SMART data
mdadm --examine /dev/sdX    # Software RAID metadata
lsscsi                      # List SCSI devices
```

**LVM recovery**:
```bash
pvs && vgs && lvs            # List PVs, VGs, LVs
vgchange -ay                 # Activate all VGs
```

**ZFS import**:
```bash
zpool import                  # List available pools
zpool import -f <pool>        # Force import
```

**Network file transfer**:
```bash
# Start SSH (already running by default)
systemctl start ssh

# Copy files to/from the server
rsync -avP /mnt/important-data/ user@backup-server:/backup/
```

**AI-assisted troubleshooting**:
```bash
claude
```

### Boot Menu Options

| Entry | Description |
|-------|-------------|
| Normal | Quiet boot, loads into RAM |
| Verbose | Full boot messages visible |
| Serial Console - iDRAC | Output to serial + VGA, for iDRAC SOL |

All entries include `nomodeset` (NVIDIA GPU workaround) and `usbcore.autosuspend=-1` (USB stability).

### iDRAC Access

If the iDRAC virtual console keyboard doesn't work (known issue on some R920 firmware), use **Serial Over LAN** instead:

```bash
ssh root@<iDRAC-IP>
# Then at iDRAC prompt:
console com2
```

Or SSH directly to the recovery system from another machine on the network.

## Project Structure

```
r920-recovery-iso/
├── build.sh                          # Main build script
├── README.md
├── LICENSE
├── downloads/                        # Place PERCCLI .tar.gz here
│   └── .gitkeep
├── configs/
│   ├── grub/
│   │   └── grub.cfg                  # GRUB menu (UEFI+BIOS, serial)
│   ├── modprobe/
│   │   └── blacklist-nouveau.conf    # Disable NVIDIA nouveau driver
│   ├── modules-load/
│   │   ├── dell-raid.conf            # Auto-load megaraid_sas
│   │   └── usb-input.conf           # Auto-load USB HID modules
│   ├── initramfs/
│   │   └── modules                   # Modules baked into initramfs
│   ├── systemd/
│   │   └── usb-input-fix.service     # Force USB module loading at boot
│   ├── getty/
│   │   └── autologin.conf            # Root auto-login on tty1
│   ├── network/
│   │   └── 10-dhcp-all.conf          # NetworkManager DHCP config
│   └── ssh/
│       └── sshd_config.d-recovery.conf  # Permit root SSH login
├── scripts/
│   └── raid-status                   # RAID status convenience script
└── docs/
    ├── BUILD_NOTES.md                # Detailed build walkthrough
    └── HARDWARE.md                   # R920 hardware reference
```

## Hardware Compatibility

This ISO is specifically built for the **Dell PowerEdge R920** but should work on other Dell 13th-gen servers with similar hardware:

| Component | R920 Specifics | Module/Firmware |
|-----------|---------------|-----------------|
| RAID Controller | PERC H730P | `megaraid_sas`, PERCCLI |
| Network | Broadcom BCM57800 | `firmware-bnx2x` |
| GPU (if present) | Various NVIDIA | `nouveau` blacklisted |
| Management | iDRAC 7/8 | Serial console, SOL |
| USB | Intel C602J chipset | EHCI/xHCI modules in initramfs |

## Known Issues

| Issue | Workaround |
|-------|-----------|
| iDRAC virtual console keyboard unresponsive | SSH in or use Serial Over LAN (`ssh root@<iDRAC-IP>`, then `console com2`) |
| NVIDIA nouveau crash on boot | Fixed: `nouveau` blacklisted, `nomodeset` in all boot entries |
| USB keyboard not detected | Fixed: USB/HID modules force-loaded in initramfs and via systemd service |
| Claude Code auth token expired | Auto-refreshes if system has internet; rebuild ISO to embed fresh tokens |

## Rebuilding

To update credentials or packages without a full rebuild, the build script reuses the existing chroot if present. To force a clean build:

```bash
sudo rm -rf _build/chroot
sudo ./build.sh
```

## Security Notes

- Root password is `recovery` - change it or disable SSH if leaving the system accessible
- Claude Code credentials (if included) contain OAuth tokens - do not publish the ISO publicly with credentials embedded
- The `--no-claude` flag builds without any credentials

## Related Projects

- [dell-r920-nvidia-gpu-guide](https://github.com/bethington/dell-r920-nvidia-gpu-guide) — Guide for installing modern NVIDIA GPUs (RTX 30/40) on Dell R920 servers
- [ghidra-mcp](https://github.com/bethington/ghidra-mcp) — Production-grade Ghidra MCP Server for AI-powered reverse engineering

## Contributing

Issues and PRs welcome! If you've tested this on other Dell servers, please report compatibility.

## License

MIT
