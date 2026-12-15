# rig-os

A custom [Bazzite](https://bazzite.gg) image for a gaming and local-AI PC (AMD Ryzen, NVIDIA RTX 50-series). It's built and signed every day by GitHub Actions from Universal Blue's [image-template](https://github.com/ublue-os/image-template).

- **Base:** `ghcr.io/ublue-os/bazzite-nvidia-open:stable` (KDE, NVIDIA open kernel modules)
- **Adds:** the docker CLI + compose running on rootless Podman (no root daemon), NVIDIA Container Toolkit, an Ollama-based local AI stack (`rig-ai`) with a **Local AI** app-menu entry, a Steam wrapper that frees the GPU for games (`rig-game`), and a suspend/resume fix for CUDA
- **Tested:** `bash tests/run-tests.sh` (mock Linux environment) and `bash tests/check-upstream.sh` (upstream availability); both run in GitHub Actions
- **Keeps:** Bazzite's signed kernel and NVIDIA modules, so Secure Boot and anti-cheat keep working

Install and usage: see [SETUP.md](SETUP.md).

Switch an installed Bazzite system to this image:

```bash
sudo bootc switch ghcr.io/yemiw67/rig-os:latest
```

Template parts (workflows, Justfile, disk configs) © Universal Blue, Apache-2.0; see [LICENSE](LICENSE).
