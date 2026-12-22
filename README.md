# steamos-pengvin-setup

Setup guide, copy-pasteable AI assistant prompt, and modular cross-platform automation scripts for running **PengVIn 0.3.0** (native Linux runtime + patched RADV Mesa 26.3.1 with FSR 4 via Distrobox) on a **Valve Steam Machine / SteamOS** (3.9.8+, Holo/Arch-based, AMD RDNA 3, `glibc >= 2.39`, AVX2), with a strictly optional resumable LAN file-transfer module (`tmux` + `rsync` over SSH).

> **Legal & Scope Notice**: This repository provides generic tooling strictly for transferring and running **user-owned files**. It does not include, link to, or endorse any copyrighted game assets or unauthorized downloads.

---

## Architecture & Modularity

The workflow is split into two independent parts:

1. **Core PengVIn + SteamOS Setup (Standalone)**
   - Use this directly if your user-owned files are **already on the Steam Machine** (copied via USB, external SSD, SD card, or already present on disk).
   - Does **not** invoke or require `rsync` or `tmux`.
   - Covered by `scripts/setup-pengvin.sh`, `scripts/setup-pengvin.ps1`, and the Core Setup sections in `AI_SETUP_PROMPT.md` and this README.
2. **Optional File-Transfer Module (`tmux` + `rsync` over SSH)**
   - Strictly optional standalone module for safely copying user-owned files from another Linux, macOS, or Windows PC to the Steam Machine over the network with resume support, keepalives, logging, and parity verification.
   - Covered by `scripts/transfer-files.sh`, `scripts/transfer-files.ps1`, and the `[OPTIONAL MODULE]` sections in `AI_SETUP_PROMPT.md` and this README.

---

## Two Ways to Get Started

### Option 1: Copy-Pasteable AI Prompt (`AI_SETUP_PROMPT.md`)

If you prefer guiding an AI coding/terminal assistant interactively, open [`AI_SETUP_PROMPT.md`](./AI_SETUP_PROMPT.md) and paste the single fenced prompt block into your assistant. It contains:
- Standalone **Core PengVIn + SteamOS Setup** steps (default path)
- An explicitly labeled **`[OPTIONAL MODULE]`** for `tmux` + `rsync` file transfer
- An explicitly labeled **`[UNTESTED ALTERNATIVE]`** documenting the Bazzite / no-rebuild Distrobox wrapper

### Option 2: Modular Parameterized Scripts

After cloning this repository, either invoke Bash scripts with `bash scripts/...` or mark them executable first:

```bash
git clone https://github.com/disbenovi/steamos-pengvin-setup.git
cd steamos-pengvin-setup
chmod +x scripts/*.sh
```

*(Why? GitHub API pushes or Windows checkouts can leave `.sh` files without executable bits; `chmod +x scripts/*.sh` or invoking `bash scripts/<name>.sh` always works.)*

#### Repository Layout

```text
steamos-pengvin-setup/
├── .gitignore
├── LICENSE
├── README.md
├── AI_SETUP_PROMPT.md
├── scripts/
│   ├── setup-pengvin.sh      # Core PengVIn + SteamOS setup (Linux / macOS / WSL; local or over SSH)
│   ├── transfer-files.sh     # Optional resumable tmux + rsync transfer (Linux / macOS / WSL)
│   ├── setup-pengvin.ps1     # Windows PowerShell + WSL wrapper for setup-pengvin.sh
│   └── transfer-files.ps1    # Windows PowerShell + WSL wrapper for transfer-files.sh
└── tests/
    └── verify.sh             # Offline verification suite (syntax, CLI dry-runs, docs, sanitization)
```

#### Quick Examples — Core Setup Only (No `rsync`/`tmux` Required)

**Directly on the Steam Machine (SteamOS Desktop Mode terminal):**
```bash
bash scripts/setup-pengvin.sh \
  --local \
  --game-dir "/home/deck/Games/Example Game"
```

**From Linux / macOS / WSL over SSH (using SSH key auth):**
```bash
bash scripts/setup-pengvin.sh \
  --host 192.0.2.10 \
  --user deck \
  --identity ~/.ssh/id_ed25519 \
  --game-dir "/home/deck/Games/Example Game"
```
*(Replace `192.0.2.10` with your `<STEAM_MACHINE_IP>`.)*

**From Windows PowerShell (via WSL2):**
```powershell
.\scripts\setup-pengvin.ps1 `
  -HostAddress 192.0.2.10 `
  -User deck `
  -IdentityFile "$env:USERPROFILE\.ssh\id_ed25519" `
  -GameDir "/home/deck/Games/Example Game"
```

#### Quick Examples — Optional File Transfer (`tmux` + `rsync`)

**From Linux / macOS / WSL:**
```bash
bash scripts/transfer-files.sh \
  --source "/path/to/Example Game/" \
  --dest "/home/deck/Games/Example Game/" \
  --host 192.0.2.10 \
  --user deck \
  --identity ~/.ssh/id_ed25519
```

**From Windows PowerShell (via WSL2):**
```powershell
.\scripts\transfer-files.ps1 `
  -Source "C:\Games\Example Game\" `
  -Dest "/home/deck/Games/Example Game/" `
  -HostAddress 192.0.2.10 `
  -User deck `
  -IdentityFile "$env:USERPROFILE\.ssh\id_ed25519"
```

Always preview any command safely with `--dry-run` (Bash) or `-DryRun` (PowerShell) before running against a live Steam Machine.

---

## Windows / WSL2 Prerequisites

The PowerShell entrypoints (`scripts/setup-pengvin.ps1` and `scripts/transfer-files.ps1`) validate arguments and run `-Help` / `-DryRun` natively in PowerShell, and delegate live execution to the Bash scripts inside **WSL2**.

1. **Windows 10/11 with WSL2** and an installed Linux distribution (for example, Ubuntu: `wsl --install`).
2. **Packages inside your WSL distro**:
   - Required for Core Setup: `bash`, `openssh-client`
   - Required only for Optional File Transfer: `rsync`, `tmux`
   - Required only if using automated password auth (`-Password`, `-PasswordEnv`, `-PromptPassword`): `sshpass`
   ```bash
   sudo apt-get update && sudo apt-get install -y bash openssh-client rsync tmux sshpass
   ```
3. **Path Translation**: The `.ps1` wrappers automatically translate local Windows paths (`C:\Games\Example Game` -> `/mnt/c/Games/Example Game` and `\\wsl$\<distro>\...` / `\\wsl.localhost\<distro>\...` -> `/...`) for `-IdentityFile`, `-Source`, and `-LogDir`, while passing remote SteamOS paths (`-GameDir`, `-Dest`, `-PengvinBin`) verbatim.

---

## Authentication & Security Guidance

All four scripts share the same authentication precedence and credential protections:

| Priority | Mechanism | Bash Flag | PowerShell Parameter | Notes |
|---|---|---|---|---|
| 1 (Preferred) | SSH key / `ssh-agent` | `--identity <PATH>` / `--key <PATH>` (or default `~/.ssh/*`) | `-IdentityFile <PATH>` (alias `-Key`) | Safest option; works seamlessly with unattended `tmux` transfers |
| 2 (Preferred fallback) | Interactive SSH prompt | Native prompt or `--prompt-password` | Native prompt or `-PromptPassword` | Hidden prompt (`read -r -s` / `Read-Host -AsSecureString`) |
| 3 | Environment variable | `--password-env <VAR>` | `-PasswordEnv <VAR>` | Avoids exposing secrets in process `argv` or shell history |
| 4 (Discouraged) | Explicit CLI password | `--password <PASS>` | `-Password <PASS>` | **Emits a security warning**: exposed in `ps`, shell history, and logs |

**Security Rules**:
- **Avoid passing passwords on the CLI (`--password` / `-Password`)** whenever possible. Use SSH keys (`ssh-copy-id deck@<STEAM_MACHINE_IP>`) or interactive prompts instead.
- **Never commit credentials, SSH keys, `.env` files, or transfer logs to git.** The included [`.gitignore`](./.gitignore) ignores `*.log`, `*.exit_code`, `.env*`, `*.pem`, `*.key`, `id_rsa*`, `id_ed25519*`, `*passfile*`, and `secrets/` by default.
- In `--dry-run` / `-DryRun` mode, any password is masked as `[REDACTED]` and never printed.

---

## Script Reference

### `scripts/setup-pengvin.sh` / `scripts/setup-pengvin.ps1` (Core Setup)

| Bash Flag | PowerShell Parameter | Default | Description |
|---|---|---|---|
| `--game-dir <PATH>` | `-GameDir <PATH>` | *(required)* | User-owned game directory on the Steam Machine (supports spaces) |
| `--local` | `-Local` | `false` | Run directly on local SteamOS host (mutually exclusive with `--host`) |
| `--host <HOST>` / `--ip <IP>` | `-HostAddress` (`-SteamIp`, `-Ip`) | *(required unless local)* | Steam Machine IP or hostname |
| `--user <USER>` | `-User` | `deck` | Remote SSH username |
| `--port <PORT>` | `-Port` | `22` | Remote SSH port (`1..65535`) |
| `--identity <PATH>` / `--key <PATH>` | `-IdentityFile` (`-Key`) | *(auto)* | SSH private key path |
| `--password <PASS>` | `-Password` | *(none)* | Explicit SSH password (triggers security warning) |
| `--password-env <VAR>` | `-PasswordEnv` | *(none)* | Environment variable holding SSH password |
| `--prompt-password` | `-PromptPassword` | `false` | Prompt securely for SSH password |
| `--pengvin-bin <PATH>` | `-PengvinBin` | `./pengvin` or `~/.local/share/PengVIn/current/pengvin` | Path to PengVIn 0.3.0 binary on target |
| `--profile <NAME>` | `-Profile` | *(none)* | Optional PengVIn profile (`run -p <NAME>`) |
| `--skip-mesa` | `-SkipMesa` | `false` | Skip Distrobox creation and RADV Mesa build/reconfigure |
| `--dry-run` | `-DryRun` | `false` | Validate inputs, print planned commands, exit `0` without changes |
| `-h`, `--help` | `-Help` | `false` | Show usage, auth precedence, and security warnings |

### `scripts/transfer-files.sh` / `scripts/transfer-files.ps1` (Optional Transfer)

| Bash Flag | PowerShell Parameter | Default | Description |
|---|---|---|---|
| `--source <PATH>` | `-Source <PATH>` | *(required)* | Local source directory or file (trailing `/` copies contents) |
| `--dest <PATH>` | `-Dest <PATH>` | *(required)* | Destination path on Steam Machine |
| `--host <HOST>` / `--ip <IP>` | `-HostAddress` (`-SteamIp`, `-Ip`) | *(required)* | Steam Machine IP or hostname |
| `--user <USER>` | `-User` | `deck` | Remote SSH username |
| `--port <PORT>` | `-Port` | `22` | Remote SSH port (`1..65535`) |
| `--identity <PATH>` / `--key <PATH>` | `-IdentityFile` (`-Key`) | *(auto)* | SSH private key path |
| `--password <PASS>` | `-Password` | *(none)* | Explicit SSH password (triggers security warning) |
| `--password-env <VAR>` | `-PasswordEnv` | *(none)* | Environment variable holding SSH password |
| `--prompt-password` | `-PromptPassword` | `false` | Prompt securely for SSH password |
| `--session <NAME>` | `-Session` | `pengvin-transfer` | Detached `tmux` session name (`[A-Za-z0-9_.-]+`) |
| `--log-dir <PATH>` | `-LogDir` | `${XDG_STATE_HOME:-~/.local/state}/steamos-pengvin-transfer` | Directory for transfer log and `.exit_code` file |
| `--dry-run` | `-DryRun` | `false` | Validate inputs, print planned `tmux` + `rsync` + verify commands |
| `-h`, `--help` | `-Help` | `false` | Show usage, `tmux` attach instructions, and security warnings |

---

## Core PengVIn + SteamOS 3.9.8 Setup (Manual Reference)

Verified end-to-end on a **Valve Steam Machine** running **SteamOS 3.9.8** (Holo/Arch-based, AMD RDNA 3, `glibc >= 2.39`, AVX2) with **PengVIn 0.3.0** and **patched RADV Mesa 26.3.1 (FSR 4)**.

### 1. Host & Optional SSH Pre-Flight

Check free space on `/home`:
```bash
df -h /home
```

If connecting over SSH from another machine:
- If port `22` is unreachable (connection refused or timed out), enable `sshd` in Desktop Mode on the Steam Machine:
  ```bash
  sudo systemctl enable --now sshd
  ```
- **DHCP Note**: Unless you assign a static DHCP reservation on your router, your Steam Machine's LAN IP may change across sleep or reboot.

### 2. PengVIn 0.3.0 Native Linux Runtime & Safe `config.toml`

Verify `glibc >= 2.39` and AVX2 support:
```bash
ldd --version | head -n 1
grep -o avx2 /proc/cpuinfo | head -1
```

Prepare the `pengvin` binary and initialize it:
```bash
chmod +x ./pengvin
ldd ./pengvin
./pengvin install
```
> **Note**: `./pengvin install` does **not** accept a game path argument.

Configure `~/.config/PengVIn/config.toml` with your user-owned game path (`game = "<GAME_DIR>"`), escaping `\` and `"` safely if the path contains spaces or special characters:
```toml
game = "/home/deck/Games/Example Game"
```
*(If `config.toml` already exists, back it up first and update or insert `game = "..."` in the root TOML table before any `[section]` header.)*

### 3. Patched RADV Mesa 26.3.1 + FSR 4 via Distrobox + SteamOS SONAME Fix

Create the Arch Linux Distrobox container:
```bash
distrobox create --yes --name pengvin --image docker.io/library/archlinux:latest --init-hooks "touch /etc/pengvin-installer-box"
```

Install the required Mesa build dependencies inside the `pengvin` Distrobox:
```bash
distrobox enter -n pengvin -- sudo pacman -Syu --needed --noconfirm \
  base-devel git meson ninja cmake python python-pip python-mako python-yaml python-packaging \
  llvm clang lld glslang spirv-tools spirv-llvm-translator vulkan-headers vulkan-icd-loader \
  libdrm wayland wayland-protocols libx11 libxext libxfixes libxrandr libxshmfence \
  libxxf86vm libva libelf zstd lm_sensors pkgconf
```

Run PengVIn's Mesa setup inside the Distrobox:
```bash
distrobox enter -n pengvin -- ~/.local/share/PengVIn/current/pengvin setup
```

Apply the **critical SteamOS `libdisplay-info` SONAME compatibility fix** inside the `pengvin` Distrobox:
```bash
distrobox enter -n pengvin -- bash -lc '"$HOME/.local/share/PengVIn/deps/venv/bin/python3" -m mesonbuild.mesonmain configure "$HOME/.local/share/PengVIn/deps/mesa/build" -Ddisplay-info=disabled && ninja -C "$HOME/.local/share/PengVIn/deps/mesa/build" -j"$(nproc)" && ninja -C "$HOME/.local/share/PengVIn/deps/mesa/build" install'
```
*(Why? Arch Linux inside Distrobox links `libvulkan_radeon.so` against `libdisplay-info.so.4`, while the SteamOS host provides `libdisplay-info.so.3`. Without `-Ddisplay-info=disabled`, Vulkan initialization on the native host fails with `vkCreateInstance failed with VkResult(-9)`.)*

### 4. Host Verification

Run on the SteamOS host:
```bash
ldd ~/.local/share/PengVIn/deps/mesa-inst/lib/libvulkan_radeon.so
VK_ICD_FILENAMES=~/.local/share/PengVIn/deps/mesa-inst/share/vulkan/icd.d/radeon_icd.x86_64.json vulkaninfo --summary
~/.local/share/PengVIn/current/pengvin run --dry-run
```
*(Confirm `ldd` reports zero `not found` lines and `vulkaninfo --summary` lists the patched RADV device.)*

### 5. Steam / Game Mode Integration

In Steam Desktop Mode (**Games -> Add a Non-Steam Game to My Library**):

- **Target**: `/home/deck/.local/share/PengVIn/current/pengvin`
- **Start In**: `/home/deck/.local/share/PengVIn/current`
- **Compatibility**: Keep **"Force the use of a specific Steam Play compatibility tool" UNCHECKED** (PengVIn runs natively on Linux)
- **Launch Options** (choose one):
  - `run`
  - `run -p <profile>`
  - `gui`
- **Steam Overlay / `LD_PRELOAD` Tip**: If Steam's overlay `LD_PRELOAD` causes launch issues or library conflicts, clear `LD_PRELOAD` in Steam Launch Options:
  - `LD_PRELOAD="" %command% run`
  - `LD_PRELOAD="" %command% run -p <profile>`
  - `LD_PRELOAD="" %command% gui`
  - Or add `unset LD_PRELOAD` inside any custom wrapper script before `exec`.

**Key SteamOS Paths**:
- **Config**: `~/.config/PengVIn/config.toml`
- **Runtime & Patched RADV Mesa**: `~/.local/share/PengVIn/current/`, `~/.local/share/PengVIn/deps/mesa-inst/`
- **Saves / Cache / Logs**: `~/.local/share/PengVIn/`, `~/.cache/PengVIn/` (plus game-specific files under `<GAME_DIR>`)
- **Desktop / Steam Shortcuts**: `~/.local/share/applications/` and `~/Desktop/`

---

## Optional File-Transfer Module (`tmux` + `rsync` over SSH)

Use this **only** if you need to copy user-owned files from another computer to the Steam Machine over your network. `scripts/transfer-files.sh` and `scripts/transfer-files.ps1` automate all steps below.

1. **Pre-flight**: Ensure `rsync`, `ssh`, and `tmux` (or `screen` as a manual alternative) are installed locally, and configure SSH keys (`ssh-copy-id deck@<STEAM_MACHINE_IP>`).
2. **Resumable detached `tmux` + `rsync`**:
   - Uses `rsync -avh --progress --partial` so interrupted transfers resume cleanly.
   - Uses SSH keepalives (`-o ServerAliveInterval=30 -o ServerAliveCountMax=6`) to tolerate transient pauses.
   - Launches inside a detached `tmux` session with `remain-on-exit on` so the pane remains inspectable after completion or failure, teeing output to a `.log` file and writing the `rsync` exit status to an `EXIT_CODE` status file (`.exit_code`).
   - Attach anytime with `tmux attach -t pengvin-transfer` (detach with `Ctrl-b d`) or follow the log with `tail -f <LOG_FILE>`.
3. **Post-Transfer Verification**:
   - File count parity: `find "<SOURCE>" -type f | wc -l` vs remote `find "<DEST>" -type f | wc -l`
   - Byte total parity: `du -sb "<SOURCE>"` vs remote `du -sb "<DEST>"` (on macOS where BSD `du` lacks `-sb`, sum regular-file byte sizes identically on both sides)
   - Zero-delta check: `rsync -avhn --itemize-changes`

---

## Untested Bazzite / No-Rebuild Alternative

> **IMPORTANT — UNTESTED BY US**: We have **NOT** tested this approach ourselves. It is documented here as a community alternative for Bazzite (or SteamOS) users who want to avoid rebuilding Mesa with `-Ddisplay-info=disabled`.
>
> **Attribution**: Reported by **`poeticjuju`** in Radicle issue `e331db2ecacd0a66d728c01c61f6c19ab6c08efb` (`# [FIX] Bazzite Gaming Mode — Distrobox integration and RLIMIT_NOFILE`) in repository `rad:z2K8fticzSEZb5PF9YDFk2GHY3V3b`:
> [`https://radicle.network/nodes/oak.radicle.garden/rad%3Az2K8fticzSEZb5PF9YDFk2GHY3V3b/issues/e331db2ecacd0a66d728c01c61f6c19ab6c08efb`](https://radicle.network/nodes/oak.radicle.garden/rad%3Az2K8fticzSEZb5PF9YDFk2GHY3V3b/issues/e331db2ecacd0a66d728c01c61f6c19ab6c08efb)

### Shared Root Cause

Arch Linux inside the `pengvin` Distrobox links the patched RADV driver against `libdisplay-info.so.4`, while both SteamOS and Bazzite hosts ship `libdisplay-info.so.3`. Running the patched driver directly on the host fails with `vkCreateInstance failed with VkResult(-9)`. Instead of disabling `display-info` and rebuilding Mesa, this alternative executes PengVIn *inside* the `pengvin` Distrobox container.

### 1. Wrapper Script (`~/.local/bin/pengvin-steam.sh`)

Create `~/.local/bin/pengvin-steam.sh` and make it executable (`chmod +x ~/.local/bin/pengvin-steam.sh`):

```bash
#!/usr/bin/env bash
unset LD_PRELOAD
exec /usr/bin/distrobox enter -n pengvin -- "$HOME/.local/share/PengVIn/current/pengvin" run
```
*(Use `gui` instead of `run` to open the launcher, or `run -p <profile>` for a specific profile.)*

### 2. Steam Shortcut Configuration

- **Target**: `/usr/bin/bash`
- **Start In**: `$HOME` (your home directory, e.g., `/home/deck`)
- **Launch Options**: `/home/<USER>/.local/bin/pengvin-steam.sh` *(absolute path to the wrapper script)*
- **Compatibility**: `Steam-Play-None` (Proton unchecked)

### 3. Gaming Mode `RLIMIT_NOFILE` Fix

Desktop Mode typically runs with a `RLIMIT_NOFILE` hard limit of `1048576`, whereas Gaming Mode enforces `524288`. Entering an existing Podman/Distrobox container configured for `1048576` from Gaming Mode can fail with:

```text
Error: crun: setrlimit RLIMIT_NOFILE: Operation not permitted: OCI permission denied
```

Lower the container's `nofile` ulimit to `524288:524288` and restart it:

```bash
podman update --ulimit nofile=524288:524288 pengvin && podman stop pengvin && podman start pengvin
```

### Comparison: Primary SteamOS Fix vs. Untested Bazzite Alternative

| Dimension | Primary SteamOS Fix (`-Ddisplay-info=disabled`) | Untested Bazzite Alternative (`distrobox enter` wrapper) |
|---|---|---|
| **Runtime overhead (native vs container)** | Native execution on SteamOS host (no container runtime overhead) | Runs inside the `pengvin` Distrobox / Podman container |
| **`RLIMIT_NOFILE` Gaming Mode limit** | Not affected (no `crun` container `setrlimit` call) | Requires `podman update --ulimit nofile=524288:524288 pengvin && podman stop pengvin && podman start pengvin` (Desktop `1048576` vs Gaming Mode `524288`) |
| **Surviving `pengvin setup mesa` reruns** | Must re-apply `-Ddisplay-info=disabled` meson configure + ninja build/install after rerunning `pengvin setup` | Survives `pengvin setup mesa` reruns without rebuilding Mesa |
| **`libdisplay-info` / EDID support** | Disabled (`-Ddisplay-info=disabled`) so `libvulkan_radeon.so` loads cleanly on SteamOS host | Preserved (`libdisplay-info.so.4` remains available inside the Arch container) |
| **`LD_PRELOAD` handling** | Steam Launch Options `LD_PRELOAD="" %command% run` (or `unset LD_PRELOAD` in custom scripts) | Wrapper script runs `unset LD_PRELOAD` prior to `exec /usr/bin/distrobox enter ...` |
| **Tested / untested status** | **Verified** on Valve Steam Machine (SteamOS 3.9.8, AMD RDNA 3) | **UNTESTED BY US** (community fix by `poeticjuju` on Bazzite) |

---

## Offline Verification

Run the included offline test suite (no live Steam Machine required):

```bash
bash tests/verify.sh
```

## License

[MIT](./LICENSE)