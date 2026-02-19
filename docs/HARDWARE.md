# Dell PowerEdge R920 Hardware Reference

Quick reference for R920-specific hardware details relevant to recovery operations.

## System Overview

| Spec | Details |
|------|---------|
| Generation | Dell 12th Gen |
| Processors | Up to 4x Intel Xeon E7-4800/8800 v2 |
| Max RAM | 1.5 TB DDR3 (96 DIMM slots) |
| Chipset | Intel C602J |
| BIOS Key | F2 (Setup), F11 (Boot Manager), F12 (PXE) |
| Management | iDRAC 7 Enterprise |

## Storage

### PERC H730P RAID Controller

| Detail | Value |
|--------|-------|
| Chipset | LSI SAS3108 |
| Kernel Module | `megaraid_sas` |
| Management Tool | PERCCLI (`perccli64`) |
| Cache | 2GB NV (battery-backed) |
| Supported RAID | 0, 1, 5, 6, 10, 50, 60 |
| Max Drives | 32 per controller |

### PERCCLI Quick Reference

```bash
# Controller overview
perccli64 /c0 show

# Virtual disks (RAID arrays)
perccli64 /c0/vall show

# Physical disks
perccli64 /c0/eall/sall show

# Detailed physical disk info
perccli64 /c0/e32/s0 show all      # Enclosure 32, Slot 0

# Check rebuild progress
perccli64 /c0/vall show rebuild

# Start rebuild on degraded array
perccli64 /c0/v0 start rebuild

# Set drive as hotspare
perccli64 /c0/e32/s6 add hotsparedrive

# Create RAID 10 from 6 drives (3 mirror pairs)
perccli64 /c0 add vd type=raid10 drives=32:0-5 pdperarray=2

# Delete virtual disk (DESTRUCTIVE)
perccli64 /c0/v0 del force

# Import foreign config (drives from another controller)
perccli64 /c0 /fall import
```

### Drive Bays

The R920 has 24 front-accessible 2.5" hot-swap drive bays (or 12x 3.5" depending on chassis configuration). Drive numbering in PERCCLI uses enclosure:slot format, typically `32:0` through `32:23`.

## Network

### Broadcom BCM57800

| Detail | Value |
|--------|-------|
| Type | Quad-port 1GbE + 2x 10GbE |
| Kernel Module | `bnx2x` |
| Firmware Package | `firmware-bnx2x` |

The BCM57800 is an integrated NIC on the R920 motherboard. Without `firmware-bnx2x`, no network interfaces will appear. Check with:

```bash
dmesg | grep bnx2x
ip link show
ethtool ethX
```

## iDRAC 7 Enterprise

### Access Methods

| Method | Usage |
|--------|-------|
| Web UI | `https://<iDRAC-IP>` (default: `root`/`calvin`) |
| Virtual Console | Java or HTML5 viewer from web UI |
| Serial Over LAN | `ssh root@<iDRAC-IP>`, then `console com2` |
| IPMI | `ipmitool -I lanplus -H <iDRAC-IP> -U root -P calvin ...` |

### Serial Console Settings

For serial console access via iDRAC SOL:
- Baud rate: 115200
- Serial port: ttyS0 (COM1)
- Flow control: None
- Terminal type: VT100

Boot the ISO with the "Serial Console - iDRAC" GRUB option, which adds:
```
console=tty0 console=ttyS0,115200n8
```

### Virtual Console Keyboard Issues

Some R920 iDRAC firmware versions have issues with the virtual console keyboard not registering keystrokes. Workarounds:

1. Use **HTML5** console instead of Java (iDRAC Settings > Virtual Console > Plugin Type)
2. Use **Serial Over LAN**: `ssh root@<iDRAC-IP>`, then `console com2`
3. **SSH** directly to the recovery system from another machine

### Useful ipmitool Commands

```bash
# System power control
ipmitool -I lanplus -H <iDRAC-IP> -U root -P calvin power status
ipmitool -I lanplus -H <iDRAC-IP> -U root -P calvin power cycle

# Sensor readings (temps, fans, voltages)
ipmitool -I lanplus -H <iDRAC-IP> -U root -P calvin sensor list

# System event log
ipmitool -I lanplus -H <iDRAC-IP> -U root -P calvin sel list

# Boot to USB next reboot
ipmitool -I lanplus -H <iDRAC-IP> -U root -P calvin chassis bootdev disk
```

## Proxmox-Specific Recovery

### Typical Proxmox Disk Layout (ZFS)

```
/dev/sda (RAID virtual disk)
├── sda1  - EFI System Partition (512MB, FAT32)
├── sda2  - BIOS boot partition (1MB)
└── sda3  - ZFS pool "rpool" (remaining space)
    ├── rpool/ROOT/pve-1   (mounted at /)
    └── rpool/data          (VM storage)
```

### Typical Proxmox Disk Layout (LVM)

```
/dev/sda (RAID virtual disk)
├── sda1  - EFI System Partition (512MB, FAT32)
├── sda2  - /boot (1GB, ext4)
└── sda3  - LVM PV
    └── VG: pve
        ├── LV: root   (mounted at /)
        ├── LV: swap
        └── LV: data   (thin pool for VMs)
```

### Recovery Steps

```bash
# 1. Activate storage
vgscan && vgchange -ay        # For LVM
zpool import -f rpool         # For ZFS

# 2. Mount root
mount /dev/pve/root /mnt      # LVM
# or
mount -t zfs rpool/ROOT/pve-1 /mnt  # ZFS (after import)

# 3. Fix the issue
nano /mnt/etc/fstab            # Fix stale entries
blkid                          # Find correct UUIDs

# 4. Chroot for deeper fixes
mount --bind /dev /mnt/dev
mount --bind /dev/pts /mnt/dev/pts
mount -t proc proc /mnt/proc
mount -t sysfs sysfs /mnt/sys
chroot /mnt /bin/bash
# ... fix things inside the Proxmox system ...
exit
umount /mnt/dev/pts /mnt/dev /mnt/proc /mnt/sys

# 5. Unmount and reboot
umount /mnt
reboot
```
