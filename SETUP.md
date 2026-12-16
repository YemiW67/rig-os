# rig-os: setup guide

rig-os is your own Linux build: Bazzite (KDE, NVIDIA open driver) plus a local AI stack, built as a signed image by GitHub Actions from the files in this folder. You install stock Bazzite once, then switch it to your image. After that, every change you push becomes an OS update you can roll back.

**Target PC:** an AMD Ryzen desktop with an NVIDIA RTX 50-series card (16 GB), dual-booting with Windows 11 on the same NVMe drive.

## What's in this folder

| Path | What it does |
|---|---|
| `Containerfile` | Starts from `ghcr.io/ublue-os/bazzite-nvidia-open:stable` (open NVIDIA modules, needed for RTX 50) and runs the build script |
| `build_files/build.sh` | Adds the docker CLI + compose (served by each user's rootless Podman, no root daemon), the NVIDIA Container Toolkit (if the base lacks it), `jq` and `nvtop`, and the rule that rig-os updates must carry your cosign signature; optional CoolerControl block |
| `image-template.env` | Image name (`rig-os`) and your GitHub username |
| `system_files/usr/bin/rig-ai` | Start/stop/pause the AI stack, pull models, open the assistant, show status |
| `system_files/usr/bin/rig-game` | Steam wrapper: pauses the AI stack while games run |
| `system_files/usr/bin/rig-setup` | One-time setup after switching (starts your container service, checks) |
| `system_files/usr/share/applications/rig-ai.desktop` | **Local AI** in the app menu: click to open the assistant; right-click for Start / Pause / Resume / Status (results show as notifications) |
| `system_files/usr/share/rig-os/ai/compose.yaml` | Ollama on the GPU (+ optional Kokoro voice) |
| `system_files/usr/share/rig-os/ai/odysseus.override.yaml` | Connects the Odysseus assistant to Ollama automatically |
| `system_files/usr/lib/systemd/system-sleep/rig-ai-sleep` | Keeps the AI stack on the GPU after suspend/resume |
| `system_files/usr/lib/environment.d/60-rig-docker-host.conf` | Points the `docker` command at your own Podman socket |
| `system_files/etc/pki/containers/rig-os.pub`, `system_files/etc/containers/registries.d/rig-os.yaml`, `build_files/sign-policy.sh` | Your public signing key and the policy that makes the PC verify every rig-os update against it |
| `tests/` | Test suite (mock Linux environment) and upstream checks; see "Testing" below |
| `.github/workflows/test.yml` | Runs the tests on GitHub on every push and daily |
| `windows/phase0-check.ps1` | Read-only readiness check in Windows |
| `windows/backup-windows-image.ps1` | Full Windows system-image backup (C: + EFI + recovery) onto an external drive, with Windows's own tool |
| `windows/shrink-c.ps1` | Shrinks C: to leave unallocated space for Linux, as far as Windows allows |
| `windows/write-usb.ps1` | Writes the Bazzite installer to a USB stick and verifies it byte for byte (no third-party tool needed) |

Bazzite already provides NTSYNC (`ntsync-autoload`), GameMode, the `sched_ext` schedulers and the NVIDIA container CDI service, so rig-os doesn't add them again.

**Two rules that keep Secure Boot, the NVIDIA driver and anti-cheat working:** never install or rebuild a kernel in `build.sh`, and never add kernel modules there. Customize everything above the kernel.

---

## Phase 0 — Prepare Windows and the BIOS

Run the check (it changes nothing):

```powershell
powershell -ExecutionPolicy Bypass -File .\windows\phase0-check.ps1
```

It reports firmware mode, Secure Boot, BitLocker, Fast Startup, RAM speed, free space and the size of the Windows EFI partition. Then:

1. **Full backup** of the drive to an external disk (an image backup, not just files). Plug in an external drive with at least 1.2 times the space C: uses and run `.\windows\backup-windows-image.ps1 -TargetDrive E` (an NTFS drive with room) or `-FormatDisk <number>` (an empty disk to wipe and format first; `Get-Disk` shows the numbers). It asks for administrator rights once and takes one to four hours; Windows recovery media can restore the result to a blank disk.
2. **Enable EXPO** in the BIOS if the check shows the RAM running below its rated speed. Slow RAM also slows any AI model that spills into system RAM. Stress-test memory in Windows afterwards.
3. **In the BIOS, also:** set IOMMU to *Enabled* (Easy Anti-Cheat on Linux needs it), and leave Secure Boot *on*. Plug your monitors into the NVIDIA card. Leave the iGPU on for now; if you get a black screen at Linux boot, disable it (*Integrated Graphics*).
4. **Shrink C:** to leave *unallocated* space for Linux: `.\windows\shrink-c.ps1 -LinuxTB 2.5` (asks for administrator rights once; keeps every file; frees as much as Windows allows if unmovable files limit it). Give Linux at least 300 GB, more if you keep many models and games. By hand: `diskmgmt.msc` → right-click C: → *Shrink Volume*.
5. **Optional, clock:** Linux keeps the hardware clock in UTC and Windows in local time, so one of them shows the wrong time after switching. To fix it on the Windows side, run this once in an Administrator PowerShell:

   ```powershell
   reg add "HKLM\System\CurrentControlSet\Control\TimeZoneInformation" /v RealTimeIsUniversal /t REG_DWORD /d 1 /f
   ```

Windows usually makes a 100 MB EFI partition, too small to share. If the check reports one under 500 MB, create a separate EFI partition for Linux in Phase 2.

## Phase 1 — Push your image repository to GitHub

This folder is already a git repository on branch `main`: Universal Blue's official image-template (as of 29 Nov 2026) with the rig-os files merged in. The scripts are marked executable and line endings are Linux-style. Run the commands below in PowerShell, inside this folder.

1. **Create an empty repository** on GitHub named `rig-os`, with no README, license or .gitignore. Public is simplest.
2. **Your GitHub username** (`yemiw67`) is already filled in: `image-template.env`, `README.md`, `disk_config/iso-kde.toml`, `disk_config/iso-gnome.toml` and the commands in this guide.
3. **Signing key.** Download `cosign-windows-amd64.exe` from https://github.com/sigstore/cosign/releases, rename it `cosign.exe`, put it in this folder (it is about 190 MB; `.gitignore` keeps it out of the commit), and run:

   ```powershell
   .\cosign.exe generate-key-pair
   ```

   Press Enter twice to leave the password empty. This creates `cosign.key` (private, already in `.gitignore`, **never commit it**) and `cosign.pub` (public, commit it). Keep a copy of `cosign.key` somewhere safe.
4. **Add the secret before the first push**, or the first build fails at the signing step. In the new repo, open **Settings → Secrets and variables → Actions → New repository secret**, name it `SIGNING_SECRET`, and paste the whole contents of `cosign.key`.
5. **Commit as yourself.** The first commit carries a placeholder author; this folds your changes into it under your name. Copy your private noreply address exactly as GitHub shows it under **Settings → Emails** (newer accounts use the form `12345678+name@users.noreply.github.com`).

   ```powershell
   git config user.name "Your Name"
   git config user.email "PASTE_YOUR_NOREPLY_ADDRESS"
   git add -A
   git commit --amend --reset-author --no-edit
   ```

6. **Push:**

   ```powershell
   git remote add origin https://github.com/yemiw67/rig-os.git
   git push -u origin main
   ```

   The repo's **Actions** tab should finish with a green check; the first build takes a while.
7. **Make the image public** so the PC can pull it without logging in: your GitHub profile → **Packages** → `rig-os` → **Package settings** → **Change visibility → Public**. The image holds nothing private; the signing key stays in the secret.

The image rebuilds every day (10:05 UTC), so Bazzite's updates flow into it automatically.

## Phase 2 — Install Bazzite, then switch to rig-os

1. Download the installer, check it, and write it to a USB stick of 16 GB or more (the stick is wiped). In PowerShell, inside this folder:

   ```powershell
   curl.exe -L -o "$env:USERPROFILE\Downloads\bazzite-nvidia-open-stable-amd64.iso" https://download.bazzite.gg/bazzite-nvidia-open-stable-amd64.iso
   curl.exe -L -o "$env:USERPROFILE\Downloads\bazzite-nvidia-open-stable-amd64.iso-CHECKSUM" https://download.bazzite.gg/bazzite-nvidia-open-stable-amd64.iso-CHECKSUM
   Get-FileHash "$env:USERPROFILE\Downloads\bazzite-nvidia-open-stable-amd64.iso"   # must equal the hash in the -CHECKSUM file
   Get-Disk | Where-Object BusType -eq USB                                         # note the stick's disk number
   .\windows\write-usb.ps1 -DiskNumber <number> -Image "$env:USERPROFILE\Downloads\bazzite-nvidia-open-stable-amd64.iso"
   ```

   The image is about 7.5 GB. The script asks Windows for administrator rights once, refuses any disk that is not on the USB bus, and reads the stick back afterwards to prove it matches. If Windows then offers to format the stick, click Cancel. (Fedora Media Writer or Rufus in DD mode do the same job if you prefer a graphical tool.)
2. Boot the stick from the firmware boot menu (**F11** on MSI boards, **F8** on ASUS, **F12** on Gigabyte). Secure Boot stays on.
3. In the installer, under **Installation Destination**, choose the NVMe drive that holds Windows and **custom/advanced partitioning**. **Don't touch the Windows partitions.** In the free space create:
   - `/boot/efi`: 1 GiB, EFI System Partition (a new one, not the Windows one)
   - `/boot`: 2 GiB, ext4
   - `/`: the rest, btrfs

   Bazzite's dual-boot guide at https://docs.bazzite.gg has screenshots of these screens.
4. After the first boot, enroll the NVIDIA signing key: `ujust enroll-secure-boot-key`. Reboot, choose **Enroll MOK** in the blue MokManager screen, and enter the password `universalblue`. Then `nvidia-smi` should show your card.

   If MokManager never appears, the usual workaround is to turn Secure Boot off, enroll, and turn it back on. Turning Secure Boot off trips BitLocker, so if BitLocker is on, have the recovery key ready first.
5. Switch to your image:

   ```bash
   sudo bootc switch ghcr.io/yemiw67/rig-os:latest
   systemctl reboot
   ```

   `sudo bootc status` should now show `rig-os`. To start Windows, use the firmware boot menu or the BIOS boot order.
6. **Turn on signature checking.** Stock Bazzite accepts any image from ghcr.io, so the first switch above was not verified. Your image carries your public key and a policy saying rig-os must be signed with it; once you are booted into rig-os, make bootc enforce that for every later update:

   ```bash
   jq '.transports.docker["ghcr.io/yemiw67/rig-os"]' /etc/containers/policy.json   # must not print null
   sudo bootc switch --enforce-container-sigpolicy ghcr.io/yemiw67/rig-os:latest
   sudo bootc status --format=json | jq -r .spec.image.signature                   # containerPolicy
   ```

   No reboot is needed if nothing new was pulled. From now on `bootc upgrade` (and Bazzite's automatic updater) refuses an image that is unsigned or signed with another key: the error says "A signature was required" or "signature verification failed", and the running system is left untouched. If that ever happens, fix the signing step in GitHub Actions and push again; `sudo bootc rollback` also works as usual.

## Phase 3 — One-time setup and the AI runtime

```bash
rig-setup                     # starts your container service + checks (asks for sudo)
rig-ai up                     # start Ollama on the GPU
rig-ai pull gpt-oss:20b       # daily model, ~14 GB: fills the card
rig-ai pull qwen3:14b         # alternative daily model
rig-ai pull qwen2.5:7b        # small model that can stay loaded beside light games
rig-ai pull nomic-embed-text  # embeddings for the assistant's document memory
rig-ai status
```

`rig-ai status` gives a four-line summary:

```
Local AI    running
Model       gpt-oss:20b, 13.9 GB in VRAM
GPU         NVIDIA GeForce RTX 50xx, 14.5 of 15.9 GB used
Assistant   running at http://localhost:7011
```

Quick test: `docker exec -it ollama ollama run qwen2.5:7b "Say hi"`. Containers run in your own rootless Podman: the `docker` command talks to it through a per-user socket (set for new logins by `/usr/lib/environment.d`; `rig-ai` sets it itself). If plain `docker` commands say the daemon is unreachable in the session where you ran `rig-setup`, log out and back in once.

## Phase 4 — The assistant (Odysseus)

```bash
rig-ai odysseus-setup         # downloads Odysseus to ~/odysseus and connects it to Ollama
rig-ai open                   # starts it (and Ollama if needed) and opens the browser
cd ~/odysseus && docker compose logs odysseus   # first admin password
```

After that, **Local AI** in the app menu does the same as `rig-ai open`. Right-click it for Start, Pause, Resume and Status.

The override file sets `LLM_HOST=ollama` and `OLLAMA_BASE_URL=http://ollama:11434/v1` for Odysseus, so your downloaded models show up without manual provider setup. Keep login on (`AUTH_ENABLED=true` and `LOCALHOST_BYPASS=false` are Odysseus's defaults), because its agents can run shell commands and read email. For voice output, `rig-ai up --voice` starts Kokoro at `http://kokoro:8880/v1`.

## Phase 5 — Gaming

- Steam is preinstalled. For GPU-heavy games, set **Properties → Launch Options** to `rig-game %command%`. It unloads the models and stops the AI containers while the game runs, then restarts them.
  - Several games at once are fine: the last one to exit brings the AI back.
  - If you paused or stopped the AI yourself, a game won't restart it.
  - You can also use `rig-ai pause` / `rig-ai resume` (or the menu) by hand.
- Add GE-Proton with the Proton manager Bazzite offers (ProtonPlus or ProtonUp-Qt).
- Check anti-cheat games at https://areweanticheatyet.com. Kernel-level and Secure-Boot-mandatory titles (e.g. Battlefield 6) stay on Windows.
- Optional CPU scheduler: Bazzite ships the `sched_ext` schedulers with `scx_loader` turned off. To try LAVD, see `scxctl --help` (for example `scxctl start --sched lavd --mode gaming`); turn it off again with `scxctl stop`.

## Phase 6 — Verify, update, roll back

Check that:

- [ ] `mokutil --sb-state` says Secure Boot is enabled.
- [ ] Windows still boots from the boot menu.
- [ ] `nvidia-smi` shows the 620-series driver, and `rig-ai status` shows the model in VRAM.
- [ ] After suspend and resume, `rig-ai status` still shows GPU use (not CPU).
- [ ] Launching a game with `rig-game` frees the GPU (`nvidia-smi` in another terminal).
- [ ] `sudo bootc status --format=json | jq -r .spec.image.signature` prints `containerPolicy` (updates are signature-checked).
- [ ] Rolling back works: `sudo bootc rollback && systemctl reboot`, then switch forward again with `sudo bootc upgrade` (or pick the older entry in the boot menu).

**Changing your OS:** edit `build.sh` or `system_files/`, push, wait for the green build, then `sudo bootc upgrade && systemctl reboot` (Bazzite also updates on its own).

## Testing

Two scripts check the project without a Linux machine. On GitHub they run automatically (`.github/workflows/test.yml`). To run them locally you need bash, curl, jq and Node.js:

```bash
bash tests/run-tests.sh        # static checks + behaviour tests in a mock Linux environment
bash tests/check-upstream.sh   # is everything the build downloads still there?
```

- **`run-tests.sh`** runs the real `rig-ai`, `rig-game`, `rig-setup` and suspend-hook scripts against a mock `docker`/`podman` CLI, a mock Ollama/Odysseus HTTP server, and mock `nvidia-smi`, `systemctl`, `usermod`, `mokutil` and so on. It also:
  - checks every YAML file
  - validates the compose files against the official Compose schema
  - merges the override onto Odysseus's real compose file
  - runs every menu entry
  - checks file permissions, line endings, ShellCheck and the Containerfile wiring
- **`check-upstream.sh`** confirms that these still exist:
  - the base image and the Fedora 45 packages
  - the Docker CE and NVIDIA repos
  - the Ollama and Kokoro images and the models named here
  - Odysseus's compose layout

  Add `--all` to also check the optional extras.

What the tests can't cover: the real image build (GitHub Actions does that on every push), the real driver and GPU, and Secure Boot. Phase 6 covers those on the PC.

## Not verified yet

- Rootless containers on the real PC: the GPU hand-off relies on Podman 6 reading the NVIDIA toolkit's CDI spec (`nvidia-ctk cdi list` should show `nvidia.com/gpu=all`). If `rig-ai up` starts Ollama on the CPU, check that first; `systemctl restart nvidia-cdi-refresh.service` regenerates the spec.
- Signature enforcement end to end (Phase 2, step 6): the policy files are tested, but the first real `bootc switch --enforce-container-sigpolicy` happens on your PC.
- Whether Easy Anti-Cheat Linux v2 trusts an image *derived* from Bazzite. The kernel is unchanged, so it should, but nobody has confirmed it.
- The full image build has only been checked piece by piece: each package, repo and base image is confirmed to exist for Fedora 45, but the first real build runs on GitHub after you push.
- Hyprland isn't packaged for Fedora 45 (neither in Fedora nor the usual COPR as of Dec 2026), so it's left out.
- Fan control: the board's fan chip likely needs an out-of-tree driver, which conflicts with Secure Boot. Use BIOS fan curves.
