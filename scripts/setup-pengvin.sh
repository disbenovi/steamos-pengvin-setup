#!/usr/bin/env bash
# Core PengVIn 0.3.0 + SteamOS Patched RADV Mesa (FSR 4) Setup Script
# Strictly standalone: does NOT require or invoke rsync or tmux.
# Supports local execution on SteamOS (--local) or remote execution via SSH.

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"

# Defaults
GAME_DIR=""
LOCAL_MODE=0
HOST=""
USER_NAME="deck"
PORT="22"
IDENTITY_FILE=""
PASSWORD=""
PASSWORD_ENV=""
PROMPT_PASSWORD=0
PENGVIN_BIN=""
PROFILE=""
SKIP_MESA=0
DRY_RUN=0

AUTH_METHOD="ssh-default"
SECRET_PASSWORD=""
CTRL_PATH=""

usage() {
  cat <<EOF
Usage: ${SCRIPT_NAME} --game-dir <PATH> (--local | --host <HOST>) [OPTIONS]

Core PengVIn 0.3.0 + SteamOS Patched RADV Mesa (FSR 4) setup.
Runs standalone when user-owned files are already on the Steam Machine
(no rsync or tmux required).

Required Arguments:
  --game-dir <PATH>       Path to user-owned directory on the Steam Machine
                          (supports spaces and special characters)
  --local                 Run directly on the local SteamOS host
  --host <HOST>, --ip <IP>
                          Remote Steam Machine IP or hostname (e.g., 192.0.2.10)
                          (mutually exclusive with --local)

Target & PengVIn Options:
  --user <USER>           Remote SSH username (default: deck)
  --port <PORT>           Remote SSH port, 1..65535 (default: 22)
  --pengvin-bin <PATH>    Path to PengVIn 0.3.0 binary on target
                          (default: auto-discover ./pengvin then
                           \$HOME/.local/share/PengVIn/current/pengvin)
  --profile <NAME>        Optional PengVIn profile name for dry-run & Steam summary
  --skip-mesa             Skip Distrobox creation and RADV Mesa build/reconfigure
  --dry-run               Validate options, emit warnings, print planned commands
                          (with secrets [REDACTED]), and exit 0

Authentication Options (in order of preference):
  1. SSH Keys / Agent (PREFERRED):
     --identity <PATH>, --key <PATH>
                          Path to SSH private key (or use default ~/.ssh/* / agent)
  2. Interactive SSH Prompt (PREFERRED fallback):
     Native SSH prompt, or:
     --prompt-password    Read SSH password securely via hidden prompt (read -r -s)
  3. Environment Variable:
     --password-env <VAR> Read SSH password from named environment variable
  4. Explicit CLI Password (DISCOURAGED):
     --password <PASS>    Pass SSH password directly on CLI (triggers warning)

SECURITY WARNING:
  - Prefer SSH keys (--identity / ssh-copy-id) or interactive SSH prompts.
  - NEVER pass passwords on the CLI (--password) on shared systems: CLI arguments
    are visible in process listings (ps), shell history, and terminal logs.
  - NEVER commit passwords, private keys, or personal host details to git.

Help:
  -h, --help              Show this help message and exit 0

Examples:
  # Local execution on SteamOS:
  ${SCRIPT_NAME} --local --game-dir "/home/deck/Games/My Game"

  # Remote execution with SSH key (preferred):
  ${SCRIPT_NAME} --host 192.0.2.10 --identity ~/.ssh/id_ed25519 \\
    --game-dir "/home/deck/Games/My Game" --profile main

  # Remote execution with environment variable password:
  export STEAMOS_PASS='...'
  ${SCRIPT_NAME} --host 192.0.2.10 --password-env STEAMOS_PASS \\
    --game-dir "/home/deck/Games/My Game"
EOF
}

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

warn() {
  printf 'WARNING: %s\n' "$*" >&2
}

info() {
  printf 'INFO: %s\n' "$*" >&2
}

cleanup() {
  if [ -n "$CTRL_PATH" ] && [ -n "$HOST" ]; then
    ssh -o ControlPath="$CTRL_PATH" -O exit "${USER_NAME}@${HOST}" >/dev/null 2>&1 || true
    rm -f "$CTRL_PATH" 2>/dev/null || true
  fi
}
trap cleanup EXIT

require_arg() {
  if [ "$#" -lt 2 ] || [ -z "$2" ]; then
    die "Option '$1' requires a non-empty argument."
  fi
}

# Parse CLI flags
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --game-dir)
      require_arg "$1" "${2:-}"
      GAME_DIR="$2"
      shift 2
      ;;
    --local)
      LOCAL_MODE=1
      shift
      ;;
    --host|--ip)
      require_arg "$1" "${2:-}"
      HOST="$2"
      shift 2
      ;;
    --user)
      require_arg "$1" "${2:-}"
      USER_NAME="$2"
      shift 2
      ;;
    --port)
      require_arg "$1" "${2:-}"
      PORT="$2"
      shift 2
      ;;
    --identity|--key)
      require_arg "$1" "${2:-}"
      IDENTITY_FILE="$2"
      shift 2
      ;;
    --password)
      require_arg "$1" "${2:-}"
      PASSWORD="$2"
      shift 2
      ;;
    --password-env)
      require_arg "$1" "${2:-}"
      PASSWORD_ENV="$2"
      shift 2
      ;;
    --prompt-password)
      PROMPT_PASSWORD=1
      shift
      ;;
    --pengvin-bin)
      require_arg "$1" "${2:-}"
      PENGVIN_BIN="$2"
      shift 2
      ;;
    --profile)
      require_arg "$1" "${2:-}"
      PROFILE="$2"
      shift 2
      ;;
    --skip-mesa)
      SKIP_MESA=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --)
      shift
      break
      ;;
    -*)
      die "Unknown option: $1 (see --help)"
      ;;
    *)
      die "Unexpected positional argument: $1 (see --help)"
      ;;
  esac
done

if [ "$#" -gt 0 ]; then
  die "Unexpected extra arguments: $* (see --help)"
fi

# Validate required arguments
if [ -z "$GAME_DIR" ]; then
  die "--game-dir is required (see --help)."
fi

if [ "$LOCAL_MODE" -eq 1 ] && [ -n "$HOST" ]; then
  die "--local and --host/--ip are mutually exclusive."
fi

if [ "$LOCAL_MODE" -eq 0 ] && [ -z "$HOST" ]; then
  die "Either --local or --host <HOST> is required (see --help)."
fi

# Validate port (1..65535)
if ! printf '%s' "$PORT" | grep -Eq '^[0-9]+$' || [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
  die "Invalid --port '$PORT': must be an integer between 1 and 65535."
fi

# Validate authentication option combinations & precedence
pw_modes=0
[ -n "$PASSWORD" ] && pw_modes=$((pw_modes + 1))
[ -n "$PASSWORD_ENV" ] && pw_modes=$((pw_modes + 1))
[ "$PROMPT_PASSWORD" -eq 1 ] && pw_modes=$((pw_modes + 1))

if [ "$pw_modes" -gt 1 ]; then
  die "Specify at most one of --password, --password-env, or --prompt-password."
fi

if [ -n "$IDENTITY_FILE" ] && [ "$pw_modes" -gt 0 ]; then
  die "--identity/--key cannot be combined with password authentication flags."
fi

if [ -n "$IDENTITY_FILE" ]; then
  AUTH_METHOD="ssh-identity"
  if [ "$DRY_RUN" -eq 0 ] && [ ! -r "$IDENTITY_FILE" ]; then
    die "SSH identity file not found or unreadable: $IDENTITY_FILE"
  fi
elif [ "$PROMPT_PASSWORD" -eq 1 ]; then
  AUTH_METHOD="prompt-password"
  if [ "$DRY_RUN" -eq 0 ] && [ "$LOCAL_MODE" -eq 0 ]; then
    printf 'Enter SSH password for %s@%s: ' "$USER_NAME" "$HOST" >&2
    IFS= read -r -s SECRET_PASSWORD
    printf '\n' >&2
    if [ -z "$SECRET_PASSWORD" ]; then
      die "Empty password entered."
    fi
  fi
elif [ -n "$PASSWORD_ENV" ]; then
  AUTH_METHOD="password-env"
  if ! printf '%s' "$PASSWORD_ENV" | grep -Eq '^[A-Za-z_][A-Za-z0-9_]*$'; then
    die "Invalid environment variable name for --password-env: '$PASSWORD_ENV'"
  fi
  SECRET_PASSWORD="${!PASSWORD_ENV:-}"
  if [ -z "$SECRET_PASSWORD" ]; then
    die "Environment variable '$PASSWORD_ENV' is unset or empty."
  fi
  info "Using password from environment variable '$PASSWORD_ENV' (SSH keys are preferred)."
elif [ -n "$PASSWORD" ]; then
  AUTH_METHOD="cli-password"
  SECRET_PASSWORD="$PASSWORD"
  warn "SECURITY WARNING: Passing --password on the command line exposes credentials in process listings (ps), shell history, and logs. Prefer SSH keys (--identity) or interactive SSH prompts instead, and never commit credentials to git."
else
  AUTH_METHOD="ssh-default"
fi

# Cross-platform base64 encode (avoid GNU-only -w 0 vs macOS BSD differences)
GAME_DIR_B64="$(printf '%s' "$GAME_DIR" | base64 | tr -d '\n')"
PENGVIN_BIN_B64="$(printf '%s' "$PENGVIN_BIN" | base64 | tr -d '\n')"

# Build SSH option array for remote mode
build_ssh_opts() {
  SSH_OPTS=(-p "$PORT" -o ConnectTimeout=10)
  if [ -n "$CTRL_PATH" ]; then
    SSH_OPTS+=(-o ControlMaster=auto -o ControlPersist=60 -o "ControlPath=$CTRL_PATH")
  fi
  if [ -n "$IDENTITY_FILE" ]; then
    SSH_OPTS+=(-i "$IDENTITY_FILE" -o IdentitiesOnly=yes)
  fi
}

# Execute a bash -lc script on the target (local or remote)
run_on_target() {
  local script_body="$1"
  local remote_cmd
  local b64_script
  b64_script="$(printf '%s' "$script_body" | base64 | tr -d '\n')"
  remote_cmd="bash -lc 'eval \"\$(printf %s ${b64_script} | base64 -d)\"'"

  if [ "$LOCAL_MODE" -eq 1 ]; then
    bash -lc "$script_body"
  else
    if [ -n "$SECRET_PASSWORD" ]; then
      SSHPASS="$SECRET_PASSWORD" sshpass -e ssh "${SSH_OPTS[@]}" "${USER_NAME}@${HOST}" "$remote_cmd"
    else
      ssh "${SSH_OPTS[@]}" "${USER_NAME}@${HOST}" "$remote_cmd"
    fi
  fi
}

# Pre-flight SSH reachability & auth distinction (remote live mode)
remote_preflight_ssh() {
  command -v ssh >/dev/null 2>&1 || die "Required command 'ssh' not found locally."
  if [ -n "$SECRET_PASSWORD" ]; then
    command -v sshpass >/dev/null 2>&1 || die "Required command 'sshpass' not found locally (needed for password auth). Prefer SSH keys instead."
  fi

  CTRL_PATH="$(mktemp -u /tmp/pssh-XXXXXX)"
  build_ssh_opts

  local probe_opts=(-p "$PORT" -o ConnectTimeout=10 -o BatchMode=yes -o ControlMaster=auto -o ControlPersist=60 -o "ControlPath=$CTRL_PATH")
  if [ -n "$IDENTITY_FILE" ]; then
    probe_opts+=(-i "$IDENTITY_FILE" -o IdentitiesOnly=yes)
  fi

  local probe_err=""
  local probe_rc=0
  set +e
  probe_err="$(ssh "${probe_opts[@]}" "${USER_NAME}@${HOST}" "true" 2>&1)"
  probe_rc=$?
  set -e

  if [ "$probe_rc" -eq 0 ]; then
    info "SSH key/ControlMaster connection established to ${USER_NAME}@${HOST}:${PORT}."
    return 0
  fi

  # Distinguish TCP/network/sshd issues from authentication failures
  if printf '%s' "$probe_err" | grep -qiE 'Connection refused|timed out|No route to host|Could not resolve|Network is unreachable|Connection closed|Connection reset'; then
    printf 'ERROR: Cannot reach %s on port %s (%s).\n' "$HOST" "$PORT" "$probe_err" >&2
    printf 'SteamOS troubleshooting:\n' >&2
    printf '  1. Enable SSH on the Steam Machine: sudo systemctl enable --now sshd\n' >&2
    printf '  2. Verify port %s is reachable on your LAN.\n' "$PORT" >&2
    printf '  3. Note: SteamOS DHCP IPs can change across sleep/reboot unless given a static DHCP reservation.\n' >&2
    exit 1
  fi

  if printf '%s' "$probe_err" | grep -qi 'Host key verification failed'; then
    printf 'ERROR: SSH host key verification failed for %s:\n%s\n' "$HOST" "$probe_err" >&2
    exit 1
  fi

  # TCP port is reachable; authenticate via password or interactive SSH prompt
  local auth_rc=0
  if [ -n "$SECRET_PASSWORD" ]; then
    set +e
    SSHPASS="$SECRET_PASSWORD" sshpass -e ssh "${SSH_OPTS[@]}" "${USER_NAME}@${HOST}" "true"
    auth_rc=$?
    set -e
  else
    if [ "$AUTH_METHOD" = "ssh-identity" ]; then
      # Key may have a passphrase; allow interactive prompt once into ControlMaster
      set +e
      ssh "${SSH_OPTS[@]}" "${USER_NAME}@${HOST}" "true"
      auth_rc=$?
      set -e
    else
      info "SSH key auth unavailable; prompting interactively (cached via ControlMaster)..."
      set +e
      ssh "${SSH_OPTS[@]}" "${USER_NAME}@${HOST}" "true"
      auth_rc=$?
      set -e
    fi
  fi

  if [ "$auth_rc" -ne 0 ]; then
    printf 'ERROR: SSH authentication failed for %s@%s:%s (exit %d).\n' "$USER_NAME" "$HOST" "$PORT" "$auth_rc" >&2
    printf 'Verify username (--user), SSH key (--identity), or password.\n' >&2
    exit 1
  fi
}

print_steam_summary() {
  local profile_run="run"
  local profile_ld='LD_PRELOAD="" %command% run'
  if [ -n "$PROFILE" ]; then
    profile_run="run -p ${PROFILE}"
    profile_ld="LD_PRELOAD=\"\" %command% run -p ${PROFILE}"
  fi

  cat <<EOF

====================================================================
Steam / Game Mode Integration Summary
====================================================================
Add a Non-Steam Game with:
  Target:        \$HOME/.local/share/PengVIn/current/pengvin
  Start In:      \$HOME/.local/share/PengVIn/current
  Compatibility: Uncheck "Force the use of a specific Steam Play compatibility tool"

Launch Options (choose one):
  Standard:
    ${profile_run}
    run -p <profile>
    gui

  With Steam Overlay / LD_PRELOAD fix (recommended if game crashes in Game Mode):
    ${profile_ld}
    LD_PRELOAD="" %command% run -p <profile>
    LD_PRELOAD="" %command% gui

  For custom wrapper scripts:
    unset LD_PRELOAD

Key Paths on SteamOS:
  Config file:      ~/.config/PengVIn/config.toml
  Runtime & Mesa:   ~/.local/share/PengVIn/current/
  Mesa / ICD dir:   ~/.local/share/PengVIn/deps/mesa-inst/
  Saves / prefixes: ~/.local/share/PengVIn/
  Cache:            ~/.cache/PengVIn/
  Logs:             ~/.local/share/PengVIn/logs/
  Desktop shortcut: ~/.local/share/applications/
====================================================================
EOF
}

# Build target phase scripts
build_phase1_script() {
  cat <<'EOF'
set -euo pipefail
echo "=== [Phase 1] Pre-flight disk check ==="
df -h "$HOME"
EOF
}

build_phase2_script() {
  cat <<EOF
set -euo pipefail
echo "=== [Phase 2] PengVIn 0.3.0 Runtime & config.toml ==="

# 1. Check glibc >= 2.39 using sort -V
GLIBC_VER="\$(ldd --version 2>&1 | head -n1 | grep -oE '[0-9]+\.[0-9]+' | tail -n1 || true)"
if [ -z "\$GLIBC_VER" ]; then
  echo "ERROR: Unable to determine glibc version from 'ldd --version'." >&2
  exit 1
fi
echo "Detected glibc version: \$GLIBC_VER"
if [ "\$(printf '2.39\n%s\n' "\$GLIBC_VER" | sort -V | head -n1)" != "2.39" ]; then
  echo "ERROR: glibc >= 2.39 is required (found \$GLIBC_VER)." >&2
  exit 1
fi

# 2. Check AVX2 support
AVX2_FLAG="\$(grep -m1 -o 'avx2' /proc/cpuinfo || true)"
if [ "\$AVX2_FLAG" != "avx2" ]; then
  echo "ERROR: CPU does not advertise AVX2 in /proc/cpuinfo." >&2
  exit 1
fi
echo "AVX2 support verified."

# 3. Locate pengvin binary
PENGVIN_BIN_ARG="\$(printf '%s' '${PENGVIN_BIN_B64}' | base64 -d)"
if [ -n "\$PENGVIN_BIN_ARG" ]; then
  PENGVIN_PATH="\$PENGVIN_BIN_ARG"
elif [ -x "./pengvin" ] || [ -f "./pengvin" ]; then
  PENGVIN_PATH="./pengvin"
elif [ -e "\$HOME/.local/share/PengVIn/current/pengvin" ]; then
  PENGVIN_PATH="\$HOME/.local/share/PengVIn/current/pengvin"
else
  echo "ERROR: Could not find pengvin binary at ./pengvin or \$HOME/.local/share/PengVIn/current/pengvin. Pass --pengvin-bin <PATH>." >&2
  exit 1
fi

if [ ! -f "\$PENGVIN_PATH" ]; then
  echo "ERROR: PengVIn binary not found at: \$PENGVIN_PATH" >&2
  exit 1
fi

chmod +x "\$PENGVIN_PATH"
echo "Checking dynamic libraries for \$PENGVIN_PATH:"
ldd "\$PENGVIN_PATH"
if ldd "\$PENGVIN_PATH" | grep -q 'not found'; then
  echo "ERROR: Missing shared library dependencies for \$PENGVIN_PATH." >&2
  exit 1
fi

# 4. Run pengvin install (without passing game dir argument)
"\$PENGVIN_PATH" install

# 5. Safely write ~/.config/PengVIn/config.toml (handling spaces & special chars)
CFG_DIR="\$HOME/.config/PengVIn"
CFG_FILE="\$CFG_DIR/config.toml"
mkdir -p "\$CFG_DIR"

GAME_DIR_DECODED="\$(printf '%s' '${GAME_DIR_B64}' | base64 -d)"
GAME_DIR_ESCAPED="\${GAME_DIR_DECODED//\\\\/\\\\\\\\}"
GAME_DIR_ESCAPED="\${GAME_DIR_ESCAPED//\\"/\\\\\\"}"
TOML_GAME_LINE="game = \"\${GAME_DIR_ESCAPED}\""
export TOML_GAME_LINE

if [ -f "\$CFG_FILE" ]; then
  BACKUP_FILE="\${CFG_FILE}.bak.\$(date +%Y%m%d%H%M%S)"
  cp -p "\$CFG_FILE" "\$BACKUP_FILE"
  echo "Backed up existing config.toml to \$BACKUP_FILE"
  TMP_CFG="\$(mktemp "\${CFG_DIR}/config.toml.tmp.XXXXXX")"
  awk '
    BEGIN { in_root = 1; updated = 0; line = ENVIRON["TOML_GAME_LINE"] }
    in_root && /^[[:space:]]*\[/ {
      if (!updated) {
        print line
        updated = 1
      }
      in_root = 0
      print
      next
    }
    in_root && /^[[:space:]]*game[[:space:]]*=/ {
      if (!updated) {
        print line
        updated = 1
      }
      next
    }
    { print }
    END {
      if (!updated) {
        print line
      }
    }
  ' "\$CFG_FILE" > "\$TMP_CFG"
  mv "\$TMP_CFG" "\$CFG_FILE"
else
  printf '%s\n' "\$TOML_GAME_LINE" > "\$CFG_FILE"
fi
echo "Updated \$CFG_FILE with root-table game path."
EOF
}

build_phase3_script() {
  cat <<'EOF'
set -euo pipefail
echo "=== [Phase 3] Distrobox + Patched RADV Mesa 26.3.1 (FSR 4) ==="

if ! command -v distrobox >/dev/null 2>&1; then
  echo "ERROR: 'distrobox' is not installed on target SteamOS host." >&2
  exit 1
fi

if distrobox list --no-color | awk -F'|' 'NR>1 {gsub(/^[ \t]+|[ \t]+$/, "", $2); if ($2 == "pengvin") found=1} END {exit !found}'; then
  echo "Distrobox 'pengvin' already exists."
else
  echo "Creating Arch Linux Distrobox 'pengvin'..."
  distrobox create --yes --name pengvin --image docker.io/library/archlinux:latest --init-hooks "touch /etc/pengvin-installer-box"
fi

echo "Installing Mesa build dependencies inside 'pengvin' Distrobox..."
distrobox enter -n pengvin -- sudo pacman -Syu --needed --noconfirm \
  base-devel git meson ninja cmake python python-pip python-mako python-yaml \
  python-packaging llvm clang lld glslang spirv-tools spirv-llvm-translator \
  vulkan-headers vulkan-icd-loader libdrm wayland wayland-protocols libx11 \
  libxext libxfixes libxrandr libxshmfence libxxf86vm libva libelf zstd \
  lm_sensors pkgconf

echo "Running pengvin setup inside 'pengvin' Distrobox..."
distrobox enter -n pengvin -- "$HOME/.local/share/PengVIn/current/pengvin" setup

echo "Applying SteamOS libdisplay-info SONAME fix (-Ddisplay-info=disabled)..."
distrobox enter -n pengvin -- bash -lc '"$HOME/.local/share/PengVIn/deps/venv/bin/python3" -m mesonbuild.mesonmain configure "$HOME/.local/share/PengVIn/deps/mesa/build" -Ddisplay-info=disabled && ninja -C "$HOME/.local/share/PengVIn/deps/mesa/build" -j"$(nproc)" && ninja -C "$HOME/.local/share/PengVIn/deps/mesa/build" install'
EOF
}

build_phase4_script() {
  local run_args="run --dry-run"
  if [ -n "$PROFILE" ]; then
    run_args="run -p $(printf '%q' "$PROFILE") --dry-run"
  fi

  cat <<EOF
set -euo pipefail
echo "=== [Phase 4] SteamOS Host Verification ==="

ICD_JSON="\$HOME/.local/share/PengVIn/deps/mesa-inst/share/vulkan/icd.d/radeon_icd.x86_64.json"
if [ -f "\$ICD_JSON" ]; then
  RADEON_SO=""
  if command -v python3 >/dev/null 2>&1; then
    RADEON_SO="\$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("ICD",{}).get("library_path",""))' "\$ICD_JSON" 2>/dev/null || true)"
  fi
  if [ -z "\$RADEON_SO" ] || [ ! -f "\$RADEON_SO" ]; then
    RADEON_SO="\$(find "\$HOME/.local/share/PengVIn/deps/mesa-inst" -name 'libvulkan_radeon.so' -print -quit 2>/dev/null || true)"
  fi
  if [ -z "\$RADEON_SO" ] || [ ! -f "\$RADEON_SO" ]; then
    echo "ERROR: Could not locate libvulkan_radeon.so under \$HOME/.local/share/PengVIn/deps/mesa-inst" >&2
    exit 1
  fi
  echo "Checking ldd on \$RADEON_SO:"
  ldd "\$RADEON_SO"
  if ldd "\$RADEON_SO" | grep -q 'not found'; then
    echo "ERROR: Missing shared libraries detected in \$RADEON_SO." >&2
    exit 1
  fi
  if command -v vulkaninfo >/dev/null 2>&1; then
    VK_ICD_FILENAMES="\$ICD_JSON" vulkaninfo --summary
  else
    echo "WARN: vulkaninfo not found on host; skipping Vulkan ICD summary" >&2
  fi
else
  if [ "${SKIP_MESA}" -eq 1 ]; then
    echo "WARN: Mesa ICD not found at \$ICD_JSON (--skip-mesa was specified); skipping Vulkan ICD check." >&2
  else
    echo "ERROR: Expected Vulkan ICD not found at \$ICD_JSON" >&2
    exit 1
  fi
fi

echo "Running PengVIn dry-run verification..."
"\$HOME/.local/share/PengVIn/current/pengvin" ${run_args}
EOF
}

if [ "$DRY_RUN" -eq 1 ]; then
  if [ "$LOCAL_MODE" -eq 1 ]; then
    target_desc="local SteamOS host"
  else
    target_desc="${USER_NAME}@${HOST}:${PORT}"
  fi

  auth_desc="$AUTH_METHOD"
  if [ -n "$IDENTITY_FILE" ]; then
    auth_desc="SSH key (${IDENTITY_FILE})"
  elif [ "$AUTH_METHOD" = "cli-password" ] || [ "$AUTH_METHOD" = "password-env" ] || [ "$AUTH_METHOD" = "prompt-password" ]; then
    auth_desc="${AUTH_METHOD} (secret: [REDACTED], via sshpass -e + ControlMaster)"
  fi

  cat <<EOF
[DRY-RUN] PengVIn 0.3.0 + SteamOS Setup Plan (no connections or changes made)
  Target:         ${target_desc}
  Auth method:    ${auth_desc}
  Game directory: ${GAME_DIR}
  Game dir (b64): ${GAME_DIR_B64}
  Profile:        ${PROFILE:-<default>}
  Skip Mesa:      ${SKIP_MESA}

Planned Phase 1 (Pre-flight):
EOF
  if [ "$LOCAL_MODE" -eq 0 ]; then
    if [ -n "$SECRET_PASSWORD" ] || [ "$AUTH_METHOD" = "prompt-password" ]; then
      printf '  - SSH ControlMaster probe + sshpass -e (SSHPASS=[REDACTED]) to %s@%s:%s\n' "$USER_NAME" "$HOST" "$PORT"
    else
      printf '  - SSH ControlMaster connection to %s@%s:%s\n' "$USER_NAME" "$HOST" "$PORT"
    fi
  fi
  cat <<EOF
  - df -h "\$HOME"

Planned Phase 2 (PengVIn 0.3.0 & Safe ~/.config/PengVIn/config.toml):
  - Check glibc >= 2.39 via ldd --version + sort -V
  - Check AVX2 via grep -m1 -o avx2 /proc/cpuinfo
  - chmod +x <pengvin> && ldd <pengvin>
  - "<pengvin>" install  (no game-dir argument passed)
  - Decode base64 game path on target, escape for TOML, back up existing config.toml,
    and update/insert root-table key via awk: game = "<escaped game-dir>"
EOF

  if [ "$SKIP_MESA" -eq 0 ]; then
    cat <<'EOF'

Planned Phase 3 (Distrobox + Patched RADV Mesa 26.3.1 + FSR 4):
  - distrobox create --yes --name pengvin --image docker.io/library/archlinux:latest --init-hooks "touch /etc/pengvin-installer-box"
  - distrobox enter -n pengvin -- sudo pacman -Syu --needed --noconfirm base-devel git meson ninja cmake python python-pip python-mako python-yaml python-packaging llvm clang lld glslang spirv-tools spirv-llvm-translator vulkan-headers vulkan-icd-loader libdrm wayland wayland-protocols libx11 libxext libxfixes libxrandr libxshmfence libxxf86vm libva libelf zstd lm_sensors pkgconf
  - distrobox enter -n pengvin -- "$HOME/.local/share/PengVIn/current/pengvin" setup
  - distrobox enter -n pengvin -- bash -lc '"$HOME/.local/share/PengVIn/deps/venv/bin/python3" -m mesonbuild.mesonmain configure "$HOME/.local/share/PengVIn/deps/mesa/build" -Ddisplay-info=disabled && ninja -C "$HOME/.local/share/PengVIn/deps/mesa/build" -j"$(nproc)" && ninja -C "$HOME/.local/share/PengVIn/deps/mesa/build" install'
EOF
  else
    printf '\nPlanned Phase 3: Skipped (--skip-mesa)\n'
  fi

  local_run_preview='$HOME/.local/share/PengVIn/current/pengvin run --dry-run'
  if [ -n "$PROFILE" ]; then
    local_run_preview="\$HOME/.local/share/PengVIn/current/pengvin run -p ${PROFILE} --dry-run"
  fi
  cat <<EOF

Planned Phase 4 (Host Verification):
  - Verify \$HOME/.local/share/PengVIn/deps/mesa-inst/share/vulkan/icd.d/radeon_icd.x86_64.json and ldd libvulkan_radeon.so
  - Guarded vulkaninfo check:
    if command -v vulkaninfo >/dev/null 2>&1; then VK_ICD_FILENAMES="\$HOME/.local/share/PengVIn/deps/mesa-inst/share/vulkan/icd.d/radeon_icd.x86_64.json" vulkaninfo --summary; else echo "WARN: vulkaninfo not found on host; skipping Vulkan ICD summary" >&2; fi
  - ${local_run_preview}
EOF

  print_steam_summary
  exit 0
fi

# Live execution
if [ "$LOCAL_MODE" -eq 0 ]; then
  remote_preflight_ssh
fi

run_on_target "$(build_phase1_script)"
run_on_target "$(build_phase2_script)"

if [ "$SKIP_MESA" -eq 0 ]; then
  run_on_target "$(build_phase3_script)"
else
  info "Skipping Distrobox + Mesa setup (--skip-mesa)."
fi

run_on_target "$(build_phase4_script)"
print_steam_summary
