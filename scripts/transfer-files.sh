#!/usr/bin/env bash
# Optional Resumable File-Transfer Script (tmux + rsync over SSH)
# Strictly standalone and optional: not required if user-owned files are
# already on the Steam Machine (e.g., via USB or external drive).

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"

# Defaults
SOURCE=""
DEST=""
HOST=""
USER_NAME="deck"
PORT="22"
IDENTITY_FILE=""
PASSWORD=""
PASSWORD_ENV=""
PROMPT_PASSWORD=0
SESSION="pengvin-transfer"
LOG_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/steamos-pengvin-transfer"
DRY_RUN=0

AUTH_METHOD="ssh-key"
SECRET_PASSWORD=""
PASSFILE=""
RUNNER_SCRIPT=""
LAUNCHED=0

usage() {
  cat <<EOF
Usage: ${SCRIPT_NAME} --source <PATH> --dest <PATH> --host <HOST> [OPTIONS]

Optional, standalone resumable file-transfer module using rsync inside a
detached tmux session with SSH keepalives and post-transfer verification.
(Skip this script if your user-owned files are already on the Steam Machine.)

Required Arguments:
  --source <PATH>         Local source file or directory (supports spaces)
                          Trailing '/' semantics (standard rsync):
                            /path/dir/  -> copies CONTENTS of dir into --dest
                            /path/dir   -> copies 'dir' itself into --dest
  --dest <PATH>           Remote destination path on Steam Machine (supports spaces)
  --host <HOST>, --ip <IP>
                          Steam Machine IP or hostname (e.g., 192.0.2.10)

Transfer & Session Options:
  --user <USER>           Remote SSH username (default: deck)
  --port <PORT>           Remote SSH port, 1..65535 (default: 22)
  --session <NAME>        Detached tmux session name (default: pengvin-transfer)
                          Allowed characters: [A-Za-z0-9_.-]+
  --log-dir <PATH>        Directory for transfer log and EXIT_CODE status file
                          (default: \${XDG_STATE_HOME:-\$HOME/.local/state}/steamos-pengvin-transfer)
  --dry-run               Validate options, emit warnings, print planned tmux,
                          rsync, and verification commands (secrets [REDACTED]),
                          and exit 0

Authentication Options (in order of preference):
  1. SSH Keys / Agent (PREFERRED):
     --identity <PATH>, --key <PATH>
                          Path to SSH private key (or use default ~/.ssh/* / agent)
     NOTE: Detached tmux panes cannot receive interactive SSH prompts. Configure
           SSH keys (ssh-copy-id) or use --prompt-password / --password-env.
  2. Hidden Password Prompt (PREFERRED password fallback):
     --prompt-password    Read SSH password securely via hidden prompt (read -r -s)
  3. Environment Variable:
     --password-env <VAR> Read SSH password from named environment variable
  4. Explicit CLI Password (DISCOURAGED):
     --password <PASS>    Pass SSH password directly on CLI (triggers warning)

SECURITY WARNING:
  - Prefer SSH keys (--identity / ssh-copy-id) over passwords.
  - NEVER pass passwords on the CLI (--password) on shared systems: CLI arguments
    are visible in process listings (ps), shell history, and terminal logs.
  - NEVER commit passwords, private keys, or personal host details to git.

Monitoring After Launch:
  tmux attach -t <SESSION>
  cat "<LOG_DIR>/<SESSION>.exit_code"
  tail -f "<LOG_DIR>/<SESSION>.log"

Help:
  -h, --help              Show this help message and exit 0

Examples:
  # Resumable transfer with SSH key (preferred):
  ${SCRIPT_NAME} --source "/path/to/My Game/" --dest "/home/deck/Games/My Game" \\
    --host 192.0.2.10 --identity ~/.ssh/id_ed25519

  # Resumable transfer with hidden password prompt:
  ${SCRIPT_NAME} --source "/path/to/My Game" --dest "/home/deck/Games" \\
    --host 192.0.2.10 --prompt-password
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

q() {
  printf '%q' "$1"
}

q_sq() {
  case "$1" in
    *[!A-Za-z0-9_./:=+-]*|'')
      printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
      ;;
    *)
      printf '%s' "$1"
      ;;
  esac
}

cleanup_parent() {
  if [ "$LAUNCHED" -eq 0 ]; then
    [ -n "$PASSFILE" ] && rm -f "$PASSFILE" 2>/dev/null || true
    [ -n "$RUNNER_SCRIPT" ] && rm -f "$RUNNER_SCRIPT" 2>/dev/null || true
  fi
}
trap cleanup_parent EXIT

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
    --source)
      require_arg "$1" "${2:-}"
      SOURCE="$2"
      shift 2
      ;;
    --dest)
      require_arg "$1" "${2:-}"
      DEST="$2"
      shift 2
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
    --session)
      require_arg "$1" "${2:-}"
      SESSION="$2"
      shift 2
      ;;
    --log-dir)
      require_arg "$1" "${2:-}"
      LOG_DIR="$2"
      shift 2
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

# Validate required parameters
[ -n "$SOURCE" ] || die "--source is required (see --help)."
[ -n "$DEST" ] || die "--dest is required (see --help)."
[ -n "$HOST" ] || die "--host/--ip is required (see --help)."

# Validate port (1..65535)
if ! printf '%s' "$PORT" | grep -Eq '^[0-9]+$' || [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
  die "Invalid --port '$PORT': must be an integer between 1 and 65535."
fi

# Validate tmux session name
if ! printf '%s' "$SESSION" | grep -Eq '^[A-Za-z0-9_.-]+$'; then
  die "Invalid --session '$SESSION': must match ^[A-Za-z0-9_.-]+$."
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

USE_PASSWORD=0
if [ -n "$IDENTITY_FILE" ]; then
  AUTH_METHOD="ssh-identity"
  if [ "$DRY_RUN" -eq 0 ] && [ ! -r "$IDENTITY_FILE" ]; then
    die "SSH identity file not found or unreadable: $IDENTITY_FILE"
  fi
elif [ "$PROMPT_PASSWORD" -eq 1 ]; then
  AUTH_METHOD="prompt-password"
  USE_PASSWORD=1
  if [ "$DRY_RUN" -eq 0 ]; then
    printf 'Enter SSH password for %s@%s: ' "$USER_NAME" "$HOST" >&2
    IFS= read -r -s SECRET_PASSWORD
    printf '\n' >&2
    if [ -z "$SECRET_PASSWORD" ]; then
      die "Empty password entered."
    fi
  fi
elif [ -n "$PASSWORD_ENV" ]; then
  AUTH_METHOD="password-env"
  USE_PASSWORD=1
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
  USE_PASSWORD=1
  SECRET_PASSWORD="$PASSWORD"
  warn "SECURITY WARNING: Passing --password on the command line exposes credentials in process listings (ps), shell history, and logs. Prefer SSH keys (--identity) or interactive hidden prompts (--prompt-password) instead, and never commit credentials to git."
else
  AUTH_METHOD="ssh-key"
fi

# Detect whether local rsync supports --old-args (rsync >= 3.2.4 defaults to
# --secluded-args, which would double-escape printf '%q' remote paths otherwise)
RSYNC_OLD_ARGS=""
if command -v rsync >/dev/null 2>&1 && rsync --help 2>&1 | grep -q -- '--old-args'; then
  RSYNC_OLD_ARGS="--old-args"
fi

# Trailing-slash semantics & escaping for remote --dest (no --protect-args)
DEST_MKDIR="${DEST%/}"
if [ -z "$DEST_MKDIR" ]; then
  DEST_MKDIR="/"
fi
ESCAPED_DEST="$(q "$DEST")"
ESCAPED_DEST_MKDIR="$(q "$DEST_MKDIR")"

# Determine remote verification path matching rsync trailing-slash semantics
SRC_NO_SLASH="${SOURCE%/}"
if [ -z "$SRC_NO_SLASH" ]; then
  SRC_NO_SLASH="/"
fi
SRC_BASENAME="$(basename "$SRC_NO_SLASH")"

if [ "${SOURCE%/}" != "$SOURCE" ]; then
  TRAILING_SLASH_NOTE="Trailing '/' present on --source: rsync copies directory CONTENTS into --dest."
  REMOTE_VERIFY_TARGET="$DEST_MKDIR"
else
  TRAILING_SLASH_NOTE="No trailing '/' on --source: rsync copies '${SRC_BASENAME}' into --dest."
  REMOTE_VERIFY_TARGET="${DEST_MKDIR%/}/${SRC_BASENAME}"
fi
ESCAPED_REMOTE_VERIFY="$(q "$REMOTE_VERIFY_TARGET")"

# Build SSH transport string (used by rsync -e and ssh)
SSH_CMD_PARTS=(ssh -p "$PORT" -o ServerAliveInterval=30 -o ServerAliveCountMax=6)
if [ -n "$IDENTITY_FILE" ]; then
  SSH_CMD_PARTS+=(-i "$IDENTITY_FILE" -o IdentitiesOnly=yes)
fi
if [ "$USE_PASSWORD" -eq 0 ]; then
  SSH_CMD_PARTS+=(-o BatchMode=yes)
fi

SSH_RSH=""
SSH_CMD_SERIALIZED=""
for part in "${SSH_CMD_PARTS[@]}"; do
  q_part="$(q "$part")"
  sq_part="$(q_sq "$part")"
  if [ -z "$SSH_RSH" ]; then
    SSH_RSH="$sq_part"
    SSH_CMD_SERIALIZED="$q_part"
  else
    SSH_RSH="${SSH_RSH} ${sq_part}"
    SSH_CMD_SERIALIZED="${SSH_CMD_SERIALIZED} ${q_part}"
  fi
done

LOG_FILE="${LOG_DIR%/}/${SESSION}.log"
EXIT_CODE_FILE="${LOG_DIR%/}/${SESSION}.exit_code"

if [ "$DRY_RUN" -eq 1 ]; then
  auth_desc="$AUTH_METHOD"
  if [ -n "$IDENTITY_FILE" ]; then
    auth_desc="SSH key (${IDENTITY_FILE})"
  elif [ "$USE_PASSWORD" -eq 1 ]; then
    auth_desc="${AUTH_METHOD} (secret: [REDACTED], via 0600 temp file -> sshpass -e inside tmux runner)"
  fi

  rsync_prefix=""
  ssh_prefix=""
  if [ "$USE_PASSWORD" -eq 1 ]; then
    rsync_prefix="SSHPASS=[REDACTED] sshpass -e "
    ssh_prefix="SSHPASS=[REDACTED] sshpass -e "
  fi

  Q_SOURCE="$(q "$SOURCE")"
  Q_LOG_FILE="$(q "$LOG_FILE")"
  Q_EXIT_CODE_FILE="$(q "$EXIT_CODE_FILE")"
  Q_SSH_RSH="$(q "$SSH_RSH")"
  rsync_old_args_str=""
  if [ -n "$RSYNC_OLD_ARGS" ]; then
    rsync_old_args_str=" ${RSYNC_OLD_ARGS}"
  fi

  cat <<EOF
[DRY-RUN] Optional Resumable Transfer Plan (no tmux session or connections started)
  Source:         ${SOURCE}
  Destination:    ${USER_NAME}@${HOST}:${DEST}
  Trailing-slash: ${TRAILING_SLASH_NOTE}
  Remote verify:  ${REMOTE_VERIFY_TARGET}
  Port:           ${PORT}
  Auth method:    ${auth_desc}
  tmux session:   ${SESSION}
  Log file:       ${LOG_FILE}
  Exit code file: ${EXIT_CODE_FILE}

Planned tmux Launch (atomic remain-on-exit):
  tmux new-session -d -s ${SESSION} <runner-script> \; set-option -t ${SESSION} remain-on-exit on

Planned Remote Destination Prep (inside tmux runner):
  ${ssh_prefix}${SSH_RSH} ${USER_NAME}@${HOST} "mkdir -p ${ESCAPED_DEST_MKDIR}"

Planned Resumable Transfer (inside tmux runner):
  set +e
  ${rsync_prefix}rsync -avh --progress --partial${rsync_old_args_str} -e ${Q_SSH_RSH} ${Q_SOURCE} ${USER_NAME}@${HOST}:${ESCAPED_DEST} 2>&1 | tee -a ${Q_LOG_FILE}
  EXIT_CODE=\${PIPESTATUS[0]}
  set -e
  printf '%s\n' "\$EXIT_CODE" > ${Q_EXIT_CODE_FILE}

Planned Post-Transfer Verification (when EXIT_CODE == 0):
  1. File count:   find <local> -type f | wc -l  vs  remote find ${ESCAPED_REMOTE_VERIFY} -type f | wc -l
  2. Byte parity:  du -sb (when supported on both sides) OR regular-file st_size sum on both sides
  3. Delta check:  ${rsync_prefix}rsync -avhn --itemize-changes${rsync_old_args_str} -e ${Q_SSH_RSH} ${Q_SOURCE} ${USER_NAME}@${HOST}:${ESCAPED_DEST}

Monitor Commands:
  tmux attach -t ${SESSION}
  cat ${Q_EXIT_CODE_FILE}
  tail -f ${Q_LOG_FILE}
EOF
  exit 0
fi

# --- Live Execution Pre-flight ---
[ -e "$SOURCE" ] || die "Local --source does not exist: $SOURCE"

command -v ssh >/dev/null 2>&1 || die "Required command 'ssh' not found."
command -v rsync >/dev/null 2>&1 || die "Required command 'rsync' not found."
if ! command -v tmux >/dev/null 2>&1; then
  die "Required command 'tmux' not found. Install tmux (or run rsync manually inside GNU 'screen')."
fi

if [ "$USE_PASSWORD" -eq 1 ]; then
  command -v sshpass >/dev/null 2>&1 || die "Required command 'sshpass' not found (needed for password auth). Prefer SSH keys instead."
fi

if tmux has-session -t "$SESSION" 2>/dev/null; then
  die "tmux session '$SESSION' is already active. Attach with 'tmux attach -t $SESSION' or pass a different --session name."
fi

# Detached tmux panes cannot receive interactive keyboard prompts:
# verify BatchMode SSH key auth if no password option was supplied.
if [ "$USE_PASSWORD" -eq 0 ]; then
  probe_opts=(-p "$PORT" -o ConnectTimeout=10 -o BatchMode=yes -o ServerAliveInterval=30 -o ServerAliveCountMax=6)
  if [ -n "$IDENTITY_FILE" ]; then
    probe_opts+=(-i "$IDENTITY_FILE" -o IdentitiesOnly=yes)
  fi
  probe_err=""
  probe_rc=0
  set +e
  probe_err="$(ssh "${probe_opts[@]}" "${USER_NAME}@${HOST}" "true" 2>&1)"
  probe_rc=$?
  set -e
  if [ "$probe_rc" -ne 0 ]; then
    if printf '%s' "$probe_err" | grep -qiE 'Connection refused|timed out|No route to host|Could not resolve|Network is unreachable|Connection closed|Connection reset'; then
      printf 'ERROR: Cannot reach %s on port %s (%s).\n' "$HOST" "$PORT" "$probe_err" >&2
      printf 'Verify sshd is running on SteamOS (sudo systemctl enable --now sshd) and check the IP.\n' >&2
      exit 1
    fi
    printf 'ERROR: SSH key authentication failed for %s@%s:%s (%s).\n' "$USER_NAME" "$HOST" "$PORT" "$probe_err" >&2
    printf 'Detached tmux panes cannot handle interactive SSH password prompts.\n' >&2
    printf 'Either configure SSH keys (e.g., ssh-copy-id -p %s %s@%s) or pass --prompt-password.\n' "$PORT" "$USER_NAME" "$HOST" >&2
    exit 1
  fi
fi

mkdir -p "$LOG_DIR"

# Write secret to 0600 temp file if password auth is active
if [ "$USE_PASSWORD" -eq 1 ]; then
  PASSFILE="$(umask 077 && mktemp "${TMPDIR:-/tmp}/pengvin-pw.XXXXXX")"
  printf '%s' "$SECRET_PASSWORD" > "$PASSFILE"
  SECRET_PASSWORD=""
fi

RUNNER_SCRIPT="$(umask 077 && mktemp "${TMPDIR:-/tmp}/pengvin-transfer-runner.XXXXXX")"

cat > "$RUNNER_SCRIPT" <<EOF
#!/usr/bin/env bash
set -euo pipefail

PASSFILE=$(q "$PASSFILE")
RUNNER_SELF=$(q "$RUNNER_SCRIPT")
cleanup_runner() {
  [ -n "\$PASSFILE" ] && rm -f "\$PASSFILE" 2>/dev/null || true
  [ -n "\$RUNNER_SELF" ] && rm -f "\$RUNNER_SELF" 2>/dev/null || true
}
trap cleanup_runner EXIT

if [ -n "\$PASSFILE" ] && [ -f "\$PASSFILE" ]; then
  SSHPASS="\$(cat "\$PASSFILE")"
  export SSHPASS
  rm -f "\$PASSFILE"
  PASSFILE=""
fi

SOURCE=$(q "$SOURCE")
DEST_REMOTE=$(q "${USER_NAME}@${HOST}:${ESCAPED_DEST}")
USER_HOST=$(q "${USER_NAME}@${HOST}")
ESCAPED_DEST_MKDIR=$(q "$ESCAPED_DEST_MKDIR")
ESCAPED_REMOTE_VERIFY=$(q "$ESCAPED_REMOTE_VERIFY")
LOG_FILE=$(q "$LOG_FILE")
EXIT_CODE_FILE=$(q "$EXIT_CODE_FILE")
USE_PASSWORD=${USE_PASSWORD}
SSH_RSH=$(q "$SSH_RSH")
RSYNC_OLD_ARGS_FLAG=$(q "$RSYNC_OLD_ARGS")

SSH_CMD=(${SSH_CMD_SERIALIZED})

run_ssh() {
  if [ "\$USE_PASSWORD" -eq 1 ]; then
    sshpass -e "\${SSH_CMD[@]}" "\$USER_HOST" "\$1"
  else
    "\${SSH_CMD[@]}" "\$USER_HOST" "\$1"
  fi
}

run_rsync() {
  if [ -n "\$RSYNC_OLD_ARGS_FLAG" ]; then
    set -- "\$RSYNC_OLD_ARGS_FLAG" "\$@"
  fi
  if [ "\$USE_PASSWORD" -eq 1 ]; then
    sshpass -e rsync "\$@"
  else
    rsync "\$@"
  fi
}

{
  echo "===================================================================="
  echo "PengVIn Optional File Transfer Started: \$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  echo "Source: \$SOURCE"
  echo "Dest:   \$DEST_REMOTE"
  echo "===================================================================="
} | tee -a "\$LOG_FILE"

# 1. Ensure remote destination directory exists
run_ssh "mkdir -p \$ESCAPED_DEST_MKDIR" 2>&1 | tee -a "\$LOG_FILE"

# 2. Resumable rsync transfer (capture exit code cleanly under set -euo pipefail)
set +e
run_rsync -avh --progress --partial -e "\$SSH_RSH" "\$SOURCE" "\$DEST_REMOTE" 2>&1 | tee -a "\$LOG_FILE"
EXIT_CODE=\${PIPESTATUS[0]}
set -e

printf '%s\n' "\$EXIT_CODE" > "\$EXIT_CODE_FILE"
echo "Transfer finished with EXIT_CODE=\$EXIT_CODE" | tee -a "\$LOG_FILE"

# 3. Post-transfer verification when EXIT_CODE == 0
if [ "\$EXIT_CODE" -eq 0 ]; then
  echo "--- Post-Transfer Verification ---" | tee -a "\$LOG_FILE"

  # 3a. File count parity
  if [ -d "\$SOURCE" ]; then
    LOCAL_FILES="\$(find "\$SOURCE" -type f | wc -l | tr -d ' ')"
    REMOTE_FILES="\$(run_ssh "find \$ESCAPED_REMOTE_VERIFY -type f | wc -l" | tr -d ' ')"
  else
    LOCAL_FILES="1"
    REMOTE_FILES="\$(run_ssh "test -f \$ESCAPED_REMOTE_VERIFY && echo 1 || echo 0")"
  fi
  echo "File count parity: local=\${LOCAL_FILES}, remote=\${REMOTE_FILES}" | tee -a "\$LOG_FILE"

  # 3b. Byte-count parity (du -sb on both sides if supported, else regular-file st_size sum on both sides)
  if du -sb "\$SOURCE" >/dev/null 2>&1 && run_ssh "du -sb \$ESCAPED_REMOTE_VERIFY >/dev/null 2>&1"; then
    LOCAL_BYTES="\$(du -sb "\$SOURCE" | awk '{print \$1}')"
    REMOTE_BYTES="\$(run_ssh "du -sb \$ESCAPED_REMOTE_VERIFY" | awk '{print \$1}')"
    echo "Byte parity (du -sb): local=\${LOCAL_BYTES}, remote=\${REMOTE_BYTES}" | tee -a "\$LOG_FILE"
  else
    if command -v python3 >/dev/null 2>&1 && run_ssh "command -v python3 >/dev/null 2>&1"; then
      LOCAL_BYTES="\$(python3 -c '
import os, sys
p = sys.argv[1]
if os.path.isfile(p):
    print(os.lstat(p).st_size)
else:
    total = 0
    for root, _, files in os.walk(p):
        for f in files:
            fp = os.path.join(root, f)
            if not os.path.islink(fp):
                total += os.lstat(fp).st_size
    print(total)
' "\$SOURCE")"
      REMOTE_BYTES="\$(run_ssh "python3 -c '
import os, sys
p = sys.argv[1]
if os.path.isfile(p):
    print(os.lstat(p).st_size)
else:
    total = 0
    for root, _, files in os.walk(p):
        for f in files:
            fp = os.path.join(root, f)
            if not os.path.islink(fp):
                total += os.lstat(fp).st_size
    print(total)
' \$ESCAPED_REMOTE_VERIFY")"
    else
      LOCAL_BYTES="\$(find "\$SOURCE" -type f -exec wc -c {} \; 2>/dev/null | awk '{t += \$1} END {print t + 0}')"
      REMOTE_BYTES="\$(run_ssh "find \$ESCAPED_REMOTE_VERIFY -type f -exec wc -c {} \; 2>/dev/null | awk '{t += \\\$1} END {print t + 0}'")"
    fi
    echo "Byte parity (apparent regular-file sum): local=\${LOCAL_BYTES}, remote=\${REMOTE_BYTES}" | tee -a "\$LOG_FILE"
  fi

  # 3c. Dry-run delta check
  echo "Running rsync -avhn --itemize-changes delta check..." | tee -a "\$LOG_FILE"
  set +e
  run_rsync -avhn --itemize-changes -e "\$SSH_RSH" "\$SOURCE" "\$DEST_REMOTE" 2>&1 | tee -a "\$LOG_FILE"
  DELTA_RC=\${PIPESTATUS[0]}
  set -e
  echo "Delta check exit code: \$DELTA_RC" | tee -a "\$LOG_FILE"
fi

echo "Runner complete. Press Ctrl-b d to detach or exit tmux pane."
EOF

chmod +x "$RUNNER_SCRIPT"

# Launch detached tmux session atomically with remain-on-exit on
tmux new-session -d -s "$SESSION" "$(q "$RUNNER_SCRIPT")" \; set-option -t "$SESSION" remain-on-exit on
LAUNCHED=1

cat <<EOF
Transfer started in detached tmux session '${SESSION}'.

Monitor & verify with:
  tmux attach -t ${SESSION}
  cat $(q "$EXIT_CODE_FILE")
  tail -f $(q "$LOG_FILE")
EOF
