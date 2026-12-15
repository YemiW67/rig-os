#!/bin/bash
# rig-os build script: runs once inside the image build (see Containerfile).
#
# Two rules keep Secure Boot, the NVIDIA driver and Easy Anti-Cheat working:
#   1. Never install, replace or rebuild the kernel.
#   2. Never build or add kernel modules here (no akmods/dkms, no out-of-tree drivers).
# The kernel and NVIDIA modules must stay the ones Bazzite signed.

set -ouex pipefail

### 1. Overlay files: system_files/ -> /
cp -avf "/ctx/system_files"/. /

# Git on Windows can drop the executable bit, so set it explicitly.
chmod 0755 /usr/bin/rig-ai /usr/bin/rig-game /usr/bin/rig-setup
chmod 0755 /usr/lib/systemd/system-sleep/rig-ai-sleep

### 2. docker CLI + compose plugin, served by rootless Podman (no root daemon)
# Bazzite ships Podman. Each user's own podman.socket speaks the Docker API, so the
# familiar "docker" and "docker compose" commands work without a docker group, which
# would have been passwordless root. Docker's repo is added the way Bazzite's DX build
# does it: kept disabled, enabled only for this install.
dnf5 config-manager addrepo --from-repofile="https://download.docker.com/linux/fedora/docker-ce.repo"
dnf5 config-manager setopt docker-ce-stable.enabled=0
dnf5 install --enable-repo="docker-ce-stable" -y \
    docker-ce-cli \
    docker-compose-plugin

### 3. NVIDIA Container Toolkit (lets containers use the GPU)
if ! rpm -q nvidia-container-toolkit >/dev/null 2>&1; then
    curl -fsSL -o /etc/yum.repos.d/nvidia-container-toolkit.repo \
        https://nvidia.github.io/libnvidia-container/stable/rpm/nvidia-container-toolkit.repo
    dnf5 install -y nvidia-container-toolkit
    # Keep the repo file but disable it, like the Docker repo above.
    sed -i 's/^enabled=1/enabled=0/' /etc/yum.repos.d/nvidia-container-toolkit.repo
fi

### 4. Small tools used by rig-ai
dnf5 install -y jq nvtop

### 5. Require our cosign signature on rig-os updates
# The public key and registries.d file come from system_files/etc; this adds the
# matching policy.json entry. The PC turns enforcement on once with
# "bootc switch --enforce-container-sigpolicy" (SETUP.md, Phase 2).
# (build_files/ is mounted at /ctx during the build, see the Containerfile)
bash /ctx/sign-policy.sh /etc/containers/policy.json /etc/pki/containers/rig-os.pub ghcr.io/yemiw67/rig-os

### 6. Optional extras (uncomment to add, then push)
# Checked against Fedora 45 on 11 Dec 2026 (tests/check-upstream.sh --all re-checks them).
#
# Hyprland (tiling desktop): as of Dec 2026 it is NOT packaged for Fedora 45, neither in
# Fedora nor in the usual solopasha/hyprland COPR, so it is left out. Waybar and rofi are
# in Fedora 45 if you want them with another compositor:
# dnf5 install -y waybar rofi
#
# CoolerControl for fan curves (from its COPR). The board's fan chip may still
# need an out-of-tree driver, which rule 2 above forbids; BIOS fan curves are the fallback.
# dnf5 -y copr enable codifryed/CoolerControl
# dnf5 install -y coolercontrol
# dnf5 -y copr disable codifryed/CoolerControl
# systemctl enable coolercontrold.service

### 7. Services
# Every user gets a Podman API socket and a restart of their "unless-stopped" containers
# at login (or at boot, once rig-setup enables lingering for the user).
systemctl --global enable podman.socket podman-restart.service
