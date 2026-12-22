# Copy-Pasteable AI Setup Prompt

Use this prompt with any coding or terminal AI assistant to set up **PengVIn 0.3.0** + **patched RADV Mesa 26.3.1 (FSR 4)** on a **SteamOS / Steam Machine** for your **user-owned files**.

## How to Use

1. Copy the entire fenced prompt block below.
2. Replace the placeholders (`<GAME_DIR>`, `<PENGVIN_BIN>`, `<STEAM_MACHINE_IP>`, `<USER>`, `<LOCAL_SOURCE_DIR>`) with your own values before or during your chat.
3. If your game files are **already on the Steam Machine** (via USB, external drive, or existing local directory), tell your assistant to run the **Core Setup** only and skip the `[OPTIONAL MODULE]` transfer section.

````markdown
You are helping me set up PengVIn 0.3.0 (native Linux runtime + patched RADV Mesa 26.3.1 with FSR 4 via Distrobox) on a Valve Steam Machine running SteamOS (3.9.8+, Holo/Arch-based, AMD RDNA 3, glibc >= 2.39, AVX2) for my own legally owned files.

Follow these strict rules throughout:
- **Legal & Privacy Scope**: Work exclusively with my own locally owned files. Never reference, search for, or interact with pirated content, torrents, or unauthorized downloads. Never hardcode passwords, private keys, or credentials into commands saved to git.
- **Authentication Security**: Prefer SSH keys (`ssh-copy-id`, `~/.ssh/`, or `-i <IDENTITY_FILE>`) or interactive SSH password/passphrase prompts. Warn me clearly if a password is ever passed on a CLI argument (it leaks in `ps`, shell history, and logs), and never commit credentials or `.env`/key files to git.
- **Modularity**: The **Core PengVIn + SteamOS Setup** below is completely standalone if my files are already on the Steam Machine (e.g., via USB or external drive). Only run the **`[OPTIONAL MODULE]`** file-transfer steps if I ask to copy files over the LAN from another machine.

My environment placeholders (ask me to confirm or fill in any missing values before running destructive or remote commands):
- Steam Machine address (if working remotely): `<STEAM_MACHINE_IP>` (example documentation IP: `192.0.2.10`)
- SteamOS username: `<USER>` (default: `deck`)
- Path to user-owned game directory on SteamOS: `<GAME_DIR>` (e.g., `/home/deck/Games/Example Game`)
- Path to PengVIn 0.3.0 binary on SteamOS: `<PENGVIN_BIN>` (e.g., `./pengvin` or `~/.local/share/PengVIn/current/pengvin`)
- `[OPTIONAL MODULE only]` Local source directory to copy from: `<LOCAL_SOURCE_DIR>`

---

## Core PengVIn + SteamOS Setup (Standalone — Files Already on Steam Machine)

Execute or guide me through these verified SteamOS 3.9.8 phases step by step:

### Phase 1: Host & Optional SSH Pre-Flight
1. Check free space on `/home` on the Steam Machine:
   ```bash
   df -h /home
   ```
2. If I am connecting remotely from another PC over SSH:
   - Verify port 22 reachability. If connection is refused or times out, instruct me to enable SSH on the Steam Machine (Desktop Mode terminal):
     ```bash
     sudo systemctl enable --now sshd
     ```
   - Remind me that DHCP IP addresses can change across sleep/reboot unless I configure a static DHCP reservation on my router.

### Phase 2: PengVIn 0.3.0 Runtime Checks & Safe `config.toml`
1. Verify SteamOS runtime prerequisites (glibc >= 2.39 and AVX2 CPU support):
   ```bash
   ldd --version | head -n 1
   grep -m1 -o avx2 /proc/cpuinfo
   ```
2. Verify and initialize the PengVIn 0.3.0 binary:
   ```bash
   chmod +x "<PENGVIN_BIN>"
   ldd "<PENGVIN_BIN>"
   "<PENGVIN_BIN>" install
   ```
   (Important: `pengvin install` does NOT accept a game directory argument — do not pass `<GAME_DIR>` to `install`.)
3. Safely configure `~/.config/PengVIn/config.toml` with `game = "<GAME_DIR>"` (escaping `\` and `"` properly for TOML so spaces and special characters never break quoting; back up any existing `config.toml` first and update/insert `game = ...` in the root TOML table before any `[section]` header):
   ```bash
   mkdir -p "$HOME/.config/PengVIn"
   ```
   Example `~/.config/PengVIn/config.toml` entry:
   ```toml
   game = "/home/deck/Games/Example Game"
   ```

### Phase 3: Patched RADV Mesa 26.3.1 + FSR 4 via Distrobox + SONAME Fix
1. Create the `pengvin` Arch Linux Distrobox container (skip creation if `pengvin` already exists in `distrobox list --no-color`):
   ```bash
   distrobox create --yes --name pengvin --image docker.io/library/archlinux:latest --init-hooks "touch /etc/pengvin-installer-box"
   ```
2. Install the required Arch Linux Mesa build dependencies inside the `pengvin` Distrobox:
   ```bash
   distrobox enter -n pengvin -- sudo pacman -Syu --needed --noconfirm \
     base-devel git meson ninja cmake python python-pip python-mako python-yaml python-packaging \
     llvm clang lld glslang spirv-tools spirv-llvm-translator vulkan-headers vulkan-icd-loader \
     libdrm wayland wayland-protocols libx11 libxext libxfixes libxrandr libxshmfence \
     libxxf86vm libva libelf zstd lm_sensors pkgconf
   ```
3. Run PengVIn's Mesa setup inside the Distrobox:
   ```bash
   distrobox enter -n pengvin -- "$HOME/.local/share/PengVIn/current/pengvin" setup
   ```
4. Apply the critical SteamOS `libdisplay-info` SONAME compatibility fix inside the `pengvin` Distrobox (Arch Distrobox links `libdisplay-info.so.4`, whereas SteamOS host provides `libdisplay-info.so.3`, which otherwise causes `vkCreateInstance failed with VkResult(-9)` on the native host):
   ```bash
   distrobox enter -n pengvin -- bash -lc '"$HOME/.local/share/PengVIn/deps/venv/bin/python3" -m mesonbuild.mesonmain configure "$HOME/.local/share/PengVIn/deps/mesa/build" -Ddisplay-info=disabled && ninja -C "$HOME/.local/share/PengVIn/deps/mesa/build" -j"$(nproc)" && ninja -C "$HOME/.local/share/PengVIn/deps/mesa/build" install'
   ```

### Phase 4: SteamOS Host Verification
Run these checks directly on the SteamOS host (outside Distrobox):
```bash
ldd ~/.local/share/PengVIn/deps/mesa-inst/lib/libvulkan_radeon.so | grep "not found" || echo "All shared libraries resolved"
VK_ICD_FILENAMES=~/.local/share/PengVIn/deps/mesa-inst/share/vulkan/icd.d/radeon_icd.x86_64.json vulkaninfo --summary
~/.local/share/PengVIn/current/pengvin run --dry-run
```
(If using a profile, test `~/.local/share/PengVIn/current/pengvin run -p <profile> --dry-run`.)

### Phase 5: Steam / Game Mode Integration
Guide me to add PengVIn as a Non-Steam Game in Steam (Desktop Mode -> Games -> Add a Non-Steam Game to My Library):
- **Target**: `/home/<USER>/.local/share/PengVIn/current/pengvin`
- **Start In**: `/home/<USER>/.local/share/PengVIn/current`
- **Compatibility**: Keep **"Force the use of a specific Steam Play compatibility tool" UNCHECKED** (PengVIn is a native Linux binary).
- **Launch Options** (choose one):
  - `run`
  - `run -p <profile>`
  - `gui`
  - **Steam Overlay / `LD_PRELOAD` Tip**: If Steam's overlay `LD_PRELOAD` interferes with launch, clear it in Launch Options:
    - `LD_PRELOAD="" %command% run`
    - `LD_PRELOAD="" %command% run -p <profile>`
    - `LD_PRELOAD="" %command% gui`
    - (Or `unset LD_PRELOAD` when launching from a shell wrapper script.)
- **Key SteamOS Paths**:
  - Config: `~/.config/PengVIn/config.toml`
  - Runtime & Patched Mesa: `~/.local/share/PengVIn/current/`, `~/.local/share/PengVIn/deps/mesa-inst/`
  - Saves / Cache / Logs: check `~/.local/share/PengVIn/` and `~/.cache/PengVIn/` (plus any game-specific paths inside `<GAME_DIR>`)
  - Steam Desktop Shortcuts: `~/.local/share/applications/` and `~/Desktop/`

---

## `[OPTIONAL MODULE]` Resumable LAN File Transfer (`tmux` + `rsync` over SSH)

Only run this section if I need to transfer user-owned files from another computer to `<STEAM_MACHINE_IP>` over the network.

1. **Local pre-flight**: Verify `rsync`, `ssh`, and `tmux` (or `screen` as a manual fallback) are installed locally, and verify `<LOCAL_SOURCE_DIR>` exists.
2. **SSH authentication**: Prefer SSH keys (`ssh-copy-id <USER>@<STEAM_MACHINE_IP>`) or an interactive SSH prompt. Do not embed plaintext passwords in scripts or git.
3. **Detached resumable transfer**:
   - Create remote destination directory first (`mkdir -p <DEST_DIR>`).
   - Start a detached `tmux` session with `remain-on-exit on` so the pane stays inspectable if the command finishes or errors, running `rsync -avh --progress --partial` with SSH keepalives (`-o ServerAliveInterval=30 -o ServerAliveCountMax=6`), teeing output to a log file, and writing the `rsync` exit status to an `EXIT_CODE` status file:
     ```bash
     tmux new-session -d -s pengvin-transfer "bash -lc 'set +e; rsync -avh --progress --partial -e \"ssh -p 22 -o ServerAliveInterval=30 -o ServerAliveCountMax=6\" \"<LOCAL_SOURCE_DIR>/\" \"<USER>@<STEAM_MACHINE_IP>:<DEST_DIR>/\" 2>&1 | tee -a pengvin-transfer.log; EXIT_CODE=\${PIPESTATUS[0]}; echo \"\$EXIT_CODE\" > pengvin-transfer.exit_code; exit \"\$EXIT_CODE\"'" \; set-option -t pengvin-transfer remain-on-exit on
     ```
   - Monitor progress via `tmux attach -t pengvin-transfer` (detach with `Ctrl-b d`) or `tail -f pengvin-transfer.log`.
4. **Post-transfer verification** (after `pengvin-transfer.exit_code` is `0`):
   - File count parity: `find "<LOCAL_SOURCE_DIR>" -type f | wc -l` vs remote `find "<DEST_DIR>" -type f | wc -l`
   - Byte size parity: `du -sb "<LOCAL_SOURCE_DIR>"` vs remote `du -sb "<DEST_DIR>"` (on macOS where BSD `du` lacks `-sb`, sum regular-file byte sizes on both sides)
   - Delta check: `rsync -avhn --itemize-changes -e "ssh -p 22 -o ServerAliveInterval=30 -o ServerAliveCountMax=6" "<LOCAL_SOURCE_DIR>/" "<USER>@<STEAM_MACHINE_IP>:<DEST_DIR>/"`

---

## `[UNTESTED ALTERNATIVE]` Bazzite / No-Rebuild Distrobox Wrapper

> **WARNING — UNTESTED BY US**: This alternative has **NOT** been tested by us. It is documented for Bazzite or SteamOS users who prefer not to rebuild Mesa with `-Ddisplay-info=disabled`.
> Credit: `poeticjuju`, Radicle issue `e331db2ecacd0a66d728c01c61f6c19ab6c08efb` in `rad:z2K8fticzSEZb5PF9YDFk2GHY3V3b` (`https://radicle.network/nodes/oak.radicle.garden/rad%3Az2K8fticzSEZb5PF9YDFk2GHY3V3b/issues/e331db2ecacd0a66d728c01c61f6c19ab6c08efb`).

**Shared Root Cause**: Arch Linux Distrobox's patched RADV links `libdisplay-info.so.4`, while Bazzite and SteamOS hosts provide `libdisplay-info.so.3`, causing `vkCreateInstance failed with VkResult(-9)` on the host. Instead of rebuilding Mesa with `-Ddisplay-info=disabled`, this approach runs PengVIn inside the `pengvin` Distrobox container:

1. **Wrapper script** (`~/.local/bin/pengvin-steam.sh`, `chmod +x ~/.local/bin/pengvin-steam.sh`):
   ```bash
   #!/usr/bin/env bash
   unset LD_PRELOAD
   exec /usr/bin/distrobox enter -n pengvin -- "$HOME/.local/share/PengVIn/current/pengvin" run
   ```
   (Replace `run` with `gui` to open the launcher, or `run -p <profile>` for a profile.)
2. **Steam shortcut configuration**:
   - **Target**: `/usr/bin/bash`
   - **Start In**: `$HOME` (your home directory, e.g. `/home/deck`)
   - **Launch Options**: `/home/<USER>/.local/bin/pengvin-steam.sh` (absolute path to the wrapper script)
   - **Compatibility**: `Steam-Play-None` / Proton unchecked
3. **Gaming Mode `RLIMIT_NOFILE` fix**:
   Gaming Mode has a lower `RLIMIT_NOFILE` hard limit (`524288`) than Desktop Mode (`1048576`), which can cause `Error: crun: setrlimit RLIMIT_NOFILE: Operation not permitted: OCI permission denied` when entering the container from Gaming Mode. Update the container's ulimit and restart it:
   ```bash
   podman update --ulimit nofile=524288:524288 pengvin && podman stop pengvin && podman start pengvin
   ```

### Comparison: Primary SteamOS `-Ddisplay-info=disabled` vs. Untested Bazzite Wrapper

| Dimension | Primary SteamOS Fix (`-Ddisplay-info=disabled`) | Untested Bazzite Alternative (`distrobox enter` wrapper) |
|---|---|---|
| **Runtime overhead (native vs container)** | Native SteamOS host execution (zero container runtime overhead) | Runs inside `pengvin` Distrobox / Podman container |
| **`RLIMIT_NOFILE` Gaming Mode limit** | Not affected (no container `crun` `setrlimit`) | Requires `podman update --ulimit nofile=524288:524288 pengvin` (524288 vs Desktop 1048576) |
| **Surviving `pengvin setup mesa` reruns** | Re-applying `-Ddisplay-info=disabled` meson configure + ninja build/install is needed after rerunning `pengvin setup` | Survives `pengvin setup mesa` reruns without rebuilding Mesa |
| **`libdisplay-info` / EDID support** | Disabled (`-Ddisplay-info=disabled`) to match SteamOS host library compatibility | Keeps `libdisplay-info.so.4` enabled inside the Arch container |
| **`LD_PRELOAD` handling** | Steam Launch Options `LD_PRELOAD="" %command% run` (or `unset LD_PRELOAD` in custom scripts) | Wrapper script runs `unset LD_PRELOAD` before `exec /usr/bin/distrobox enter ...` |
| **Tested / untested status** | **Verified** on Valve Steam Machine (SteamOS 3.9.8, RDNA 3) | **UNTESTED BY US** (community-reported for Bazzite by `poeticjuju`) |
````