# rig-os: a custom Bazzite image for an AMD Ryzen + NVIDIA RTX 50-series gaming and local-AI PC.
# Built with Universal Blue's image-template (https://github.com/ublue-os/image-template).

# Build scripts and overlay files are mounted during the build, not copied into the final image.
FROM scratch AS ctx
COPY build_files /
COPY system_files /system_files

# Base image: Bazzite KDE desktop with NVIDIA's OPEN kernel modules.
# RTX 50-series (Blackwell) cards only work with the open modules.
# Do not switch to "bazzite-nvidia" (no "-open"): that is the nvidia-lts flavour pinned to an LTS kernel.
# GNOME instead of KDE:  FROM ghcr.io/ublue-os/bazzite-gnome-nvidia-open:stable
FROM ghcr.io/ublue-os/bazzite-nvidia-open:stable

### MODIFICATIONS
## All changes live in build_files/build.sh and system_files/.
RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/var/cache \
    --mount=type=cache,dst=/var/log \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build.sh

### LINTING
RUN bootc container lint
