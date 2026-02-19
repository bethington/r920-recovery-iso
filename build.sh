#!/bin/bash
#
# Dell PowerEdge R920 Recovery ISO Builder
#
# Builds a bootable Debian Bookworm live ISO with:
#   - PERCCLI for PERC H730P RAID management
#   - Claude Code AI assistant (optional)
#   - Full recovery toolkit (mdadm, LVM, ZFS, testdisk, etc.)
#   - Dual UEFI + Legacy BIOS boot
#   - Serial console support for iDRAC
#
# Usage:
#   sudo ./build.sh [--no-claude] [--output /path/to/output.iso]
#
# Requirements:
#   - Ubuntu 20.04+ or Debian-based host
#   - ~10GB free disk space
#   - Root privileges
#   - PERCCLI .tar.gz in ./downloads/ (optional, download from Dell)
#   - Internet access (for debootstrap)
#
set -euo pipefail

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIR="${SCRIPT_DIR}/_build"
CHROOT="${BUILD_DIR}/chroot"
IMAGE="${BUILD_DIR}/image"
SCRATCH="${BUILD_DIR}/scratch"
OUTPUT=""
INCLUDE_CLAUDE=true
CLAUDE_BINARY=""
CLAUDE_CREDS_DIR=""
CLAUDE_CONFIG=""

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        --no-claude)
            INCLUDE_CLAUDE=false
            shift
            ;;
        --output)
            OUTPUT="$2"
            shift 2
            ;;
        --claude-binary)
            CLAUDE_BINARY="$2"
            shift 2
            ;;
        --claude-config)
            CLAUDE_CONFIG="$2"
            shift 2
            ;;
        --claude-creds)
            CLAUDE_CREDS_DIR="$2"
            shift 2
            ;;
        -h|--help)
            echo "Usage: sudo $0 [OPTIONS]"
            echo ""
            echo "Options:"
            echo "  --output PATH        Output ISO path (default: ./r920-recovery.iso)"
            echo "  --no-claude          Skip Claude Code installation"
            echo "  --claude-binary PATH Path to Claude Code binary"
            echo "  --claude-config PATH Path to ~/.claude.json"
            echo "  --claude-creds PATH  Path to ~/.claude/ directory"
            echo "  -h, --help           Show this help"
            exit 0
            ;;
        *)
            echo "Unknown option: $1"
            exit 1
            ;;
    esac
done

OUTPUT="${OUTPUT:-${SCRIPT_DIR}/r920-recovery.iso}"

# ---------------------------------------------------------------------------
# Preflight checks
# ---------------------------------------------------------------------------
if [[ $EUID -ne 0 ]]; then
    echo "ERROR: This script must be run as root (use sudo)."
    exit 1
fi

echo "=============================================="
echo "  R920 Recovery ISO Builder"
echo "=============================================="
echo "Build dir:  ${BUILD_DIR}"
echo "Output:     ${OUTPUT}"
echo "Claude:     ${INCLUDE_CLAUDE}"
echo ""

# ---------------------------------------------------------------------------
# Phase 1: Install build dependencies
# ---------------------------------------------------------------------------
phase() { echo -e "\n>>> PHASE: $1\n"; }

phase "1 - Installing build tools"
apt-get update -qq
apt-get install -y -qq \
    debootstrap squashfs-tools xorriso \
    grub-pc-bin grub-efi-amd64-bin grub-common \
    mtools dosfstools isolinux syslinux-common \
    wget 2>&1 | tail -3

# ---------------------------------------------------------------------------
# Phase 2: Bootstrap Debian Bookworm
# ---------------------------------------------------------------------------
phase "2 - Bootstrapping Debian Bookworm"
mkdir -p "${CHROOT}" "${IMAGE}/live" "${SCRATCH}" "${SCRIPT_DIR}/downloads"

if [[ -d "${CHROOT}/etc" ]]; then
    echo "Chroot already exists, skipping debootstrap."
    echo "Delete ${CHROOT} to force a fresh bootstrap."
else
    debootstrap --arch=amd64 --variant=minbase --no-check-gpg \
        bookworm "${CHROOT}" http://deb.debian.org/debian/
fi

# ---------------------------------------------------------------------------
# Phase 3: Prepare chroot
# ---------------------------------------------------------------------------
phase "3 - Preparing chroot"

cleanup_mounts() {
    echo "Cleaning up chroot mounts..."
    umount "${CHROOT}/dev/pts" 2>/dev/null || true
    umount "${CHROOT}/dev" 2>/dev/null || true
    umount "${CHROOT}/proc" 2>/dev/null || true
    umount "${CHROOT}/sys" 2>/dev/null || true
}
trap cleanup_mounts EXIT

mount --bind /dev "${CHROOT}/dev"
mount --bind /dev/pts "${CHROOT}/dev/pts"
mount -t proc proc "${CHROOT}/proc"
mount -t sysfs sysfs "${CHROOT}/sys"

echo "r920-recovery" > "${CHROOT}/etc/hostname"

cat > "${CHROOT}/etc/apt/sources.list" << 'EOF'
deb http://deb.debian.org/debian bookworm main contrib non-free non-free-firmware
deb http://deb.debian.org/debian bookworm-updates main contrib non-free non-free-firmware
deb http://security.debian.org/debian-security bookworm-security main contrib non-free non-free-firmware
EOF

# ---------------------------------------------------------------------------
# Phase 4: Install packages
# ---------------------------------------------------------------------------
phase "4 - Installing packages (this takes a while)"

chroot "${CHROOT}" /bin/bash -c "
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq

echo '  [4.1] Kernel, live-boot, firmware...'
apt-get install -y -qq --no-install-recommends \
    linux-image-amd64 live-boot systemd-sysv \
    firmware-linux firmware-linux-nonfree firmware-misc-nonfree \
    firmware-bnx2 firmware-bnx2x firmware-qlogic 2>&1 | tail -1

echo '  [4.2] RAID, disk, storage tools...'
apt-get install -y -qq \
    mdadm lvm2 smartmontools parted gdisk fdisk \
    e2fsprogs xfsprogs btrfs-progs dosfstools ntfs-3g \
    cryptsetup dmsetup multipath-tools sg3-utils sdparm hdparm \
    nvme-cli lsscsi 2>&1 | tail -1

echo '  [4.3] File recovery and cloning...'
apt-get install -y -qq \
    testdisk gddrescue partclone clonezilla \
    extundelete foremost 2>&1 | tail -1

echo '  [4.4] ZFS...'
apt-get install -y -qq zfsutils-linux 2>&1 | tail -1

echo '  [4.5] Network tools...'
apt-get install -y -qq \
    openssh-client openssh-server rsync wget curl \
    net-tools iproute2 iputils-ping traceroute dnsutils \
    nfs-common cifs-utils iperf3 ethtool tcpdump nmap \
    netcat-openbsd ipmitool network-manager 2>&1 | tail -1

echo '  [4.6] Editors and utilities...'
apt-get install -y -qq \
    nano vim tmux screen htop iotop strace less file tree pv \
    pigz xz-utils unzip p7zip-full bash-completion man-db \
    pciutils usbutils dmidecode lshw hwinfo psmisc procps \
    sysstat dstat fio bc jq ca-certificates locales \
    console-setup kbd 2>&1 | tail -1
"

# ---------------------------------------------------------------------------
# Phase 5: Configure system
# ---------------------------------------------------------------------------
phase "5 - Configuring system"

# Root password
chroot "${CHROOT}" /bin/bash -c "echo 'root:recovery' | chpasswd"

# Locale
chroot "${CHROOT}" /bin/bash -c "
    sed -i 's/# en_US.UTF-8/en_US.UTF-8/' /etc/locale.gen
    locale-gen
" 2>&1 | tail -1

chroot "${CHROOT}" ln -sf /usr/share/zoneinfo/UTC /etc/localtime

# Copy config files from project
cp "${SCRIPT_DIR}/configs/modprobe/blacklist-nouveau.conf" "${CHROOT}/etc/modprobe.d/"
cp "${SCRIPT_DIR}/configs/modules-load/dell-raid.conf" "${CHROOT}/etc/modules-load.d/"
cp "${SCRIPT_DIR}/configs/modules-load/usb-input.conf" "${CHROOT}/etc/modules-load.d/"
cp "${SCRIPT_DIR}/configs/initramfs/modules" "${CHROOT}/etc/initramfs-tools/modules"

# NetworkManager
mkdir -p "${CHROOT}/etc/NetworkManager/conf.d"
cp "${SCRIPT_DIR}/configs/network/10-dhcp-all.conf" "${CHROOT}/etc/NetworkManager/conf.d/"

# SSH - enable root login
mkdir -p "${CHROOT}/etc/ssh/sshd_config.d"
cp "${SCRIPT_DIR}/configs/ssh/sshd_config.d-recovery.conf" "${CHROOT}/etc/ssh/sshd_config.d/recovery.conf"
chroot "${CHROOT}" systemctl enable ssh 2>/dev/null || true

# USB input fix service
cp "${SCRIPT_DIR}/configs/systemd/usb-input-fix.service" "${CHROOT}/etc/systemd/system/"
chroot "${CHROOT}" systemctl enable usb-input-fix.service 2>/dev/null || true

# Auto-login on tty1
mkdir -p "${CHROOT}/etc/systemd/system/getty@tty1.service.d"
cp "${SCRIPT_DIR}/configs/getty/autologin.conf" "${CHROOT}/etc/systemd/system/getty@tty1.service.d/"

# Serial console for iDRAC
chroot "${CHROOT}" systemctl enable serial-getty@ttyS0.service 2>/dev/null || true
chroot "${CHROOT}" systemctl enable serial-getty@ttyS1.service 2>/dev/null || true

# MOTD
cat > "${CHROOT}/etc/motd" << 'MOTD'
================================================================================
  Dell PowerEdge R920 Recovery System
  PERC H730P RAID Management + Claude Code AI Assistant
================================================================================
  RAID:    perccli64 /c0 show | /c0/vall show | /c0/eall/sall show
           raid-status
  Claude:  claude
  Disks:   smartctl -a /dev/sdX | mdadm --examine /dev/sdX
  LVM:     lvs / vgs / pvs
  ZFS:     zpool import
  Network: nmtui | systemctl start ssh
  Root password: recovery
================================================================================
MOTD

# Convenience scripts
cp "${SCRIPT_DIR}/scripts/raid-status" "${CHROOT}/usr/local/bin/raid-status"
chmod +x "${CHROOT}/usr/local/bin/raid-status"

# ---------------------------------------------------------------------------
# Phase 6: Install PERCCLI (if available)
# ---------------------------------------------------------------------------
phase "6 - Installing PERCCLI"

PERCCLI_TAR=$(find "${SCRIPT_DIR}/downloads" -name "PERCCLI_*_Linux.tar.gz" -print -quit 2>/dev/null)
if [[ -n "${PERCCLI_TAR}" ]]; then
    echo "Found PERCCLI: ${PERCCLI_TAR}"
    TMPDIR=$(mktemp -d)
    tar xzf "${PERCCLI_TAR}" -C "${TMPDIR}"
    PERCCLI_DEB=$(find "${TMPDIR}" -name "perccli_*.deb" -print -quit)
    if [[ -n "${PERCCLI_DEB}" ]]; then
        cp "${PERCCLI_DEB}" "${CHROOT}/tmp/perccli.deb"
        chroot "${CHROOT}" /bin/bash -c "
            dpkg -i /tmp/perccli.deb
            ln -sf /opt/MegaRAID/perccli/perccli64 /usr/local/bin/perccli64
            ln -sf /opt/MegaRAID/perccli/perccli64 /usr/local/bin/perccli
            rm /tmp/perccli.deb
        "
        echo "PERCCLI installed."
    else
        # Try RPM with alien
        PERCCLI_RPM=$(find "${TMPDIR}" -name "perccli-*.rpm" -print -quit)
        if [[ -n "${PERCCLI_RPM}" ]]; then
            apt-get install -y -qq alien 2>&1 | tail -1
            PERCCLI_DEB_CONV=$(cd "${TMPDIR}" && alien -k "${PERCCLI_RPM}" 2>&1 | grep ".deb" | awk '{print $NF}')
            cp "${TMPDIR}/${PERCCLI_DEB_CONV}" "${CHROOT}/tmp/perccli.deb"
            chroot "${CHROOT}" /bin/bash -c "
                dpkg -i /tmp/perccli.deb
                ln -sf /opt/MegaRAID/perccli/perccli64 /usr/local/bin/perccli64
                ln -sf /opt/MegaRAID/perccli/perccli64 /usr/local/bin/perccli
                rm /tmp/perccli.deb
            "
            echo "PERCCLI installed (converted from RPM)."
        fi
    fi
    rm -rf "${TMPDIR}"
else
    echo "WARNING: No PERCCLI tarball found in ./downloads/"
    echo "Download from: https://www.dell.com/support/home/en-us/drivers/driversdetails?driverid=wd0r5"
    echo "Place the .tar.gz in: ${SCRIPT_DIR}/downloads/"
    echo "Continuing without PERCCLI..."
fi

# ---------------------------------------------------------------------------
# Phase 7: Install Claude Code (optional)
# ---------------------------------------------------------------------------
phase "7 - Claude Code"

if [[ "${INCLUDE_CLAUDE}" == true ]]; then
    # Auto-detect Claude binary location
    if [[ -z "${CLAUDE_BINARY}" ]]; then
        # Check common locations
        for candidate in \
            "${HOME}/.local/share/claude/versions"/* \
            /home/*/.local/share/claude/versions/*; do
            if [[ -f "${candidate}" && -x "${candidate}" ]]; then
                CLAUDE_BINARY="${candidate}"
                break
            fi
        done
    fi

    if [[ -z "${CLAUDE_BINARY}" || ! -f "${CLAUDE_BINARY}" ]]; then
        echo "WARNING: Claude Code binary not found. Skipping."
        echo "Use --claude-binary to specify the path."
    else
        echo "Installing Claude Code from: ${CLAUDE_BINARY}"
        CLAUDE_VERSION=$(basename "${CLAUDE_BINARY}")

        mkdir -p "${CHROOT}/root/.local/share/claude/versions"
        mkdir -p "${CHROOT}/root/.local/bin"
        mkdir -p "${CHROOT}/root/.claude"

        cp "${CLAUDE_BINARY}" "${CHROOT}/root/.local/share/claude/versions/${CLAUDE_VERSION}"
        chmod 755 "${CHROOT}/root/.local/share/claude/versions/${CLAUDE_VERSION}"

        ln -sf "/root/.local/share/claude/versions/${CLAUDE_VERSION}" "${CHROOT}/usr/local/bin/claude"
        ln -sf "/root/.local/share/claude/versions/${CLAUDE_VERSION}" "${CHROOT}/root/.local/bin/claude"

        # Copy credentials if available
        CREDS_DIR="${CLAUDE_CREDS_DIR:-${HOME}/.claude}"
        CONFIG_FILE="${CLAUDE_CONFIG:-${HOME}/.claude.json}"

        if [[ -f "${CREDS_DIR}/.credentials.json" ]]; then
            cp -p "${CREDS_DIR}/.credentials.json" "${CHROOT}/root/.claude/.credentials.json"
            chmod 600 "${CHROOT}/root/.claude/.credentials.json"
            echo "  Credentials copied."
        fi
        if [[ -f "${CONFIG_FILE}" ]]; then
            cp -p "${CONFIG_FILE}" "${CHROOT}/root/.claude.json"
            chmod 600 "${CHROOT}/root/.claude.json"
            echo "  Config copied."
        fi
        if [[ -f "${CREDS_DIR}/settings.json" ]]; then
            cp -p "${CREDS_DIR}/settings.json" "${CHROOT}/root/.claude/settings.json"
        fi

        # Add to PATH
        if ! grep -q '/root/.local/bin' "${CHROOT}/root/.bashrc" 2>/dev/null; then
            echo 'export PATH="/root/.local/bin:/usr/local/bin:$PATH"' >> "${CHROOT}/root/.bashrc"
        fi

        echo "Claude Code ${CLAUDE_VERSION} installed."
    fi
else
    echo "Skipping Claude Code installation (--no-claude)."
fi

# ---------------------------------------------------------------------------
# Phase 8: Rebuild initramfs and clean up chroot
# ---------------------------------------------------------------------------
phase "8 - Rebuilding initramfs and cleaning up"

chroot "${CHROOT}" /bin/bash -c "
    export DEBIAN_FRONTEND=noninteractive
    update-initramfs -u -k all
    apt-get clean
    rm -rf /var/lib/apt/lists/* /tmp/*
" 2>&1 | tail -3

# ---------------------------------------------------------------------------
# Phase 9: Build filesystem image
# ---------------------------------------------------------------------------
phase "9 - Building squashfs (this takes a few minutes)"

cleanup_mounts
trap - EXIT

rm -f "${IMAGE}/live/filesystem.squashfs"

mksquashfs "${CHROOT}" "${IMAGE}/live/filesystem.squashfs" \
    -comp xz -e "${CHROOT}/boot"

# Copy kernel and initramfs
KVER=$(ls "${CHROOT}"/boot/vmlinuz-* | head -1 | sed 's/.*vmlinuz-//')
cp "${CHROOT}/boot/vmlinuz-${KVER}" "${IMAGE}/vmlinuz"
cp "${CHROOT}/boot/initrd.img-${KVER}" "${IMAGE}/initrd"
touch "${IMAGE}/R920_RECOVERY"

echo "Kernel: ${KVER}"
echo "Squashfs: $(du -h "${IMAGE}/live/filesystem.squashfs" | cut -f1)"

# ---------------------------------------------------------------------------
# Phase 10: Build GRUB bootloaders
# ---------------------------------------------------------------------------
phase "10 - Building GRUB (UEFI + BIOS)"

cp "${SCRIPT_DIR}/configs/grub/grub.cfg" "${SCRATCH}/grub.cfg"

# UEFI
grub-mkstandalone --format=x86_64-efi \
    --output="${SCRATCH}/bootx64.efi" \
    --locales="" --fonts="" \
    "boot/grub/grub.cfg=${SCRATCH}/grub.cfg"

dd if=/dev/zero of="${SCRATCH}/efiboot.img" bs=1M count=10 2>/dev/null
mkfs.vfat "${SCRATCH}/efiboot.img" >/dev/null
mmd -i "${SCRATCH}/efiboot.img" efi efi/boot
mcopy -i "${SCRATCH}/efiboot.img" "${SCRATCH}/bootx64.efi" ::efi/boot/

# BIOS
grub-mkstandalone --format=i386-pc \
    --output="${SCRATCH}/core.img" \
    --install-modules="linux normal iso9660 biosdisk memdisk search tar ls" \
    --modules="linux normal iso9660 biosdisk search" \
    --locales="" --fonts="" \
    "boot/grub/grub.cfg=${SCRATCH}/grub.cfg"

cat /usr/lib/grub/i386-pc/cdboot.img "${SCRATCH}/core.img" \
    > "${SCRATCH}/bios.img"

# ---------------------------------------------------------------------------
# Phase 11: Build ISO
# ---------------------------------------------------------------------------
phase "11 - Building ISO"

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
    -append_partition 2 0xef "${SCRATCH}/efiboot.img" \
    -output "${OUTPUT}" \
    -graft-points \
        "${IMAGE}" \
        "/boot/grub/bios.img=${SCRATCH}/bios.img" \
        "/EFI/efiboot.img=${SCRATCH}/efiboot.img"

# ---------------------------------------------------------------------------
# Done
# ---------------------------------------------------------------------------
echo ""
echo "=============================================="
echo "  BUILD COMPLETE"
echo "=============================================="
echo "ISO:    ${OUTPUT}"
echo "Size:   $(du -h "${OUTPUT}" | cut -f1)"
echo ""
echo "Write to USB with Rufus (DD Image mode) or:"
echo "  dd if=${OUTPUT} of=/dev/sdX bs=4M status=progress"
echo ""
echo "Boot: F11 on R920 for Boot Manager"
echo "Login: root / recovery (auto-login on tty1)"
echo "SSH:   ssh root@<ip>  (password: recovery)"
echo "=============================================="
