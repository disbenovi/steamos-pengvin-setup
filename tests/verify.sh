#!/usr/bin/env bash
set -euo pipefail

# Offline black-box verification suite for steamos-pengvin-setup (SPEC.md section 5).
# Safe to run completely offline; never connects to or modifies any live Steam Machine.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

PASS_COUNT=0
FAIL_COUNT=0
SKIP_COUNT=0

pass() {
  PASS_COUNT=$((PASS_COUNT + 1))
  printf '[PASS] %s\n' "$1"
}

fail() {
  FAIL_COUNT=$((FAIL_COUNT + 1))
  printf '[FAIL] %s\n' "$1" >&2
}

skip() {
  SKIP_COUNT=$((SKIP_COUNT + 1))
  printf '[SKIP] %s\n' "$1"
}

section() {
  printf '\n=== %s ===\n' "$1"
}

assert_contains() {
  local haystack="$1"
  local needle="$2"
  local desc="$3"
  if printf '%s' "$haystack" | grep -Fq -- "$needle"; then
    pass "$desc"
  else
    fail "$desc (missing: $needle)"
  fi
}

assert_icontains_regex() {
  local haystack="$1"
  local pattern="$2"
  local desc="$3"
  if printf '%s' "$haystack" | grep -Eiq -- "$pattern"; then
    pass "$desc"
  else
    fail "$desc (missing regex: $pattern)"
  fi
}

assert_not_contains() {
  local haystack="$1"
  local needle="$2"
  local desc="$3"
  if printf '%s' "$haystack" | grep -Fq -- "$needle"; then
    fail "$desc (unexpected secret/string leaked: $needle)"
  else
    pass "$desc"
  fi
}

run_capture() {
  local out_file="$1"
  local err_file="$2"
  shift 2
  local rc=0
  "$@" >"$out_file" 2>"$err_file" || rc=$?
  return "$rc"
}

# ---------------------------------------------------------------------------
# 1. Bash Syntax & Lint
# ---------------------------------------------------------------------------
section "1. Bash Syntax & Lint"

for req_sh in "scripts/setup-pengvin.sh" "scripts/transfer-files.sh"; do
  if [[ -f "$REPO_ROOT/$req_sh" ]]; then
    pass "exists: $req_sh"
  else
    fail "missing required Bash script: $req_sh"
  fi
done

sh_files=()
while IFS= read -r -d '' f; do
  sh_files+=("$f")
done < <(find "$REPO_ROOT" -path "$REPO_ROOT/.git" -prune -o -type f -name '*.sh' -print0 | sort -z)

if [[ "${#sh_files[@]}" -eq 0 ]]; then
  fail "no .sh files found under $REPO_ROOT"
else
  for f in "${sh_files[@]}"; do
    rel="${f#"$REPO_ROOT"/}"
    if bash -n "$f"; then
      pass "bash -n: $rel"
    else
      fail "bash -n failed: $rel"
    fi
  done

  if command -v shellcheck >/dev/null 2>&1; then
    for f in "${sh_files[@]}"; do
      rel="${f#"$REPO_ROOT"/}"
      if shellcheck "$f"; then
        pass "shellcheck: $rel"
      else
        fail "shellcheck failed: $rel"
      fi
    done
  else
    skip "shellcheck not installed on host (bash -n passed)"
  fi
fi

# ---------------------------------------------------------------------------
# 2. PowerShell Syntax & Structure
# ---------------------------------------------------------------------------
section "2. PowerShell Syntax & Structure"

ps_files=(
  "$REPO_ROOT/scripts/setup-pengvin.ps1"
  "$REPO_ROOT/scripts/transfer-files.ps1"
)

for f in "${ps_files[@]}"; do
  rel="${f#"$REPO_ROOT"/}"
  if [[ -f "$f" ]]; then
    pass "exists: $rel"
  else
    fail "missing required PowerShell script: $rel"
  fi
done

if command -v pwsh >/dev/null 2>&1; then
  for f in "${ps_files[@]}"; do
    [[ -f "$f" ]] || continue
    rel="${f#"$REPO_ROOT"/}"
    if pwsh -NoProfile -NonInteractive -Command '
      $tokens = $null
      $errors = $null
      [void][System.Management.Automation.Language.Parser]::ParseFile($args[0], [ref]$tokens, [ref]$errors)
      if ($errors -and $errors.Count -gt 0) {
        $errors | ForEach-Object { Write-Error $_.ToString() }
        exit 1
      }
    ' "$f"; then
      pass "pwsh AST parse: $rel"
    else
      fail "pwsh AST parse failed: $rel"
    fi
  done
else
  skip "pwsh not installed on host (running Python PowerShell structural check)"
fi

if python3 - "$REPO_ROOT" <<'PYEOF'
import re
import sys
from pathlib import Path

repo = Path(sys.argv[1])

def check_ps_balance(text: str, label: str) -> list[str]:
    errs = []
    n = len(text)
    pairs = {"(": ")", "{": "}", "[": "]"}
    closing = {")": "(", "}": "{", "]": "["}

    def scan(i: int, stop_on_paren: bool = False):
        stack = []
        paren_depth = 0
        while i < n:
            ch = text[i]
            # Line comment
            if ch == "#":
                nl = text.find("\n", i)
                if nl == -1:
                    return n, stack
                i = nl + 1
                continue
            # Block comment <# ... #>
            if text.startswith("<#", i):
                end = text.find("#>", i + 2)
                if end == -1:
                    errs.append(f"{label}: unclosed block comment <#")
                    return n, stack
                i = end + 2
                continue
            # Here-strings @" ... "@ or @' ... '@
            if text.startswith('@"', i) or text.startswith("@'", i):
                q = text[i + 1]
                j = i + 2
                while j < n and text[j] in (" ", "\t"):
                    j += 1
                if j < n and text[j] == "\r":
                    j += 1
                if j < n and text[j] == "\n":
                    i = j + 1
                    closed = False
                    while i < n:
                        line_end = text.find("\n", i)
                        if line_end == -1:
                            line = text[i:]
                            next_i = n
                        else:
                            line = text[i:line_end].rstrip("\r")
                            next_i = line_end + 1
                        if line.startswith(q + "@"):
                            i = next_i
                            closed = True
                            break
                        i = next_i
                    if not closed:
                        errs.append(f"{label}: unclosed here-string @{q}")
                    continue
            # Single-quoted string
            if ch == "'":
                i += 1
                closed = False
                while i < n:
                    if text[i] == "'":
                        if i + 1 < n and text[i + 1] == "'":
                            i += 2
                            continue
                        i += 1
                        closed = True
                        break
                    i += 1
                if not closed:
                    errs.append(f"{label}: unclosed single-quoted string")
                continue
            # Double-quoted string (supporting $(...) subexpressions and backtick escapes)
            if ch == '"':
                i += 1
                closed = False
                while i < n:
                    if text[i] == "`":
                        i += 2
                        continue
                    if text.startswith("$(", i):
                        i, sub_stack = scan(i + 2, stop_on_paren=True)
                        if sub_stack:
                            errs.append(f"{label}: unbalanced delimiters inside $() subexpression")
                        continue
                    if text[i] == '"':
                        if i + 1 < n and text[i + 1] == '"':
                            i += 2
                            continue
                        i += 1
                        closed = True
                        break
                    i += 1
                if not closed:
                    errs.append(f"{label}: unclosed double-quoted string")
                continue

            if stop_on_paren and ch == ")" and paren_depth == 0 and not stack:
                return i + 1, stack

            if ch in pairs:
                stack.append(ch)
                if ch == "(":
                    paren_depth += 1
            elif ch in closing:
                if not stack or stack[-1] != closing[ch]:
                    errs.append(f"{label}: unmatched closing delimiter {ch!r} at offset {i}")
                    return n, stack
                stack.pop()
                if ch == ")":
                    paren_depth -= 1
            i += 1
        return i, stack

    _, rem = scan(0, stop_on_paren=False)
    if rem:
        errs.append(f"{label}: unclosed delimiters at EOF: {rem}")
    return errs

specs = {
    "scripts/setup-pengvin.ps1": {
        "params": [
            "GameDir", "HostAddress", "SteamIp", "Ip", "User", "Port",
            "IdentityFile", "Key", "Password", "PasswordEnv",
            "PromptPassword", "PengvinBin", "Profile", "SkipMesa",
            "Local", "DryRun", "Help",
        ],
        "extra": ["WSL", "Write-Warning", "PENGVIN_SSH_PASS", "WSLENV"],
    },
    "scripts/transfer-files.ps1": {
        "params": [
            "Source", "Dest", "HostAddress", "SteamIp", "Ip", "User",
            "Port", "IdentityFile", "Key", "Password", "PasswordEnv",
            "PromptPassword", "Session", "LogDir", "DryRun", "Help",
        ],
        "extra": ["WSL", "Write-Warning", "PENGVIN_SSH_PASS", "WSLENV", "rsync", "tmux"],
    },
}

failures = []
for rel, cfg in specs.items():
    p = repo / rel
    if not p.is_file():
        failures.append(f"missing {rel}")
        continue
    text = p.read_text(encoding="utf-8")
    failures.extend(check_ps_balance(text, rel))

    for marker in ("[CmdletBinding()]", "param(", ".SYNOPSIS", ".DESCRIPTION", ".EXAMPLE"):
        if marker not in text:
            failures.append(f"{rel}: missing {marker}")

    for param_name in cfg["params"]:
        if not re.search(rf"\b{re.escape(param_name)}\b", text):
            failures.append(f"{rel}: missing parameter/alias {param_name}")

    for extra in cfg["extra"]:
        if extra.lower() not in text.lower():
            failures.append(f"{rel}: missing expected keyword/doc '{extra}'")

    if not re.search(r"ssh|openssh", text, re.IGNORECASE):
        failures.append(f"{rel}: missing SSH/openssh prerequisite documentation")

    has_auth_mutex = bool(
        re.search(
            r"if\s*\([^\n]*(?:IdentityFile|hasIdentity)[^\n]*(?:passwordMethodCount|hasPassword|usePassword|Password)[^\n]*\)",
            text,
            re.IGNORECASE,
        )
        or re.search(
            r"if\s*\([^\n]*(?:passwordMethodCount|hasPassword|usePassword|Password)[^\n]*(?:IdentityFile|hasIdentity)[^\n]*\)",
            text,
            re.IGNORECASE,
        )
    )
    if not has_auth_mutex:
        failures.append(f"{rel}: missing mutual-exclusion validation rejecting -IdentityFile with password flags")

if failures:
    for f in failures:
        print(f"ERROR: {f}", file=sys.stderr)
    sys.exit(1)
PYEOF
then
  pass "PowerShell structural, parameter, prerequisite & security checks"
else
  fail "PowerShell structural, parameter, prerequisite & security checks"
fi

if command -v pwsh >/dev/null 2>&1; then
  for f in "${ps_files[@]}"; do
    [[ -f "$f" ]] || continue
    rel="${f#"$REPO_ROOT"/}"
    extra_args=()
    if [[ "$rel" == *"setup-pengvin.ps1" ]]; then
      extra_args=(-GameDir "/tmp/Test" -HostAddress "192.0.2.10")
    else
      extra_args=(-Source "/tmp/src" -Dest "/tmp/dst" -HostAddress "192.0.2.10")
    fi
    for bad_flag in "-Password dummy" "-PasswordEnv MY_TEST_PASS" "-PromptPassword"; do
      read -r -a bad_arr <<< "$bad_flag"
      if env MY_TEST_PASS="dummy" pwsh -NoProfile -NonInteractive -File "$f" "${extra_args[@]}" "${bad_arr[@]}" -IdentityFile "/tmp/k" -DryRun >"$TMP_DIR/ps_neg.out" 2>"$TMP_DIR/ps_neg.err"; then
        fail "$rel negative test (-IdentityFile + ${bad_arr[0]}) unexpectedly exited 0"
      else
        pass "$rel negative test (-IdentityFile + ${bad_arr[0]}) exits non-zero"
      fi
    done
  done
fi

# ---------------------------------------------------------------------------
# 3. CLI --help & --dry-run Matrix
# ---------------------------------------------------------------------------
section "3. CLI --help & --dry-run Matrix"

SETUP_SH="$REPO_ROOT/scripts/setup-pengvin.sh"
TRANSFER_SH="$REPO_ROOT/scripts/transfer-files.sh"

# 3a. setup-pengvin.sh --help
out="$TMP_DIR/setup_help.out"
err="$TMP_DIR/setup_help.err"
if run_capture "$out" "$err" bash "$SETUP_SH" --help; then
  pass "setup-pengvin.sh --help exits 0"
  combined="$(cat "$out" "$err")"
  assert_icontains_regex "$combined" "identity|ssh key|key" "setup-pengvin.sh --help mentions SSH key preference"
  assert_icontains_regex "$combined" "warn|avoid.*password|password.*cli|process|history" "setup-pengvin.sh --help includes password CLI security warning"
else
  fail "setup-pengvin.sh --help exited non-zero"
fi

# 3b. setup-pengvin.sh --local --game-dir with spaces/parens --profile main --dry-run
out="$TMP_DIR/setup_local.out"
err="$TMP_DIR/setup_local.err"
if run_capture "$out" "$err" bash "$SETUP_SH" --local --game-dir "/home/deck/Games/Test Game (1)" --profile main --dry-run; then
  pass "setup-pengvin.sh --local --dry-run exits 0"
  combined="$(cat "$out" "$err")"
  assert_contains "$combined" "config.toml" "setup-pengvin.sh --local --dry-run plans config.toml"
  assert_contains "$combined" "-Ddisplay-info=disabled" "setup-pengvin.sh --local --dry-run includes -Ddisplay-info=disabled"
  assert_contains "$combined" 'LD_PRELOAD="" %command%' "setup-pengvin.sh --local --dry-run includes Steam LD_PRELOAD summary"
  assert_contains "$combined" "main" "setup-pengvin.sh --local --dry-run includes profile 'main'"
  assert_not_contains "$combined" "rsync -" "setup-pengvin.sh --local --dry-run does not plan an rsync invocation"
  assert_not_contains "$combined" "tmux new-session" "setup-pengvin.sh --local --dry-run does not plan a tmux invocation"
else
  fail "setup-pengvin.sh --local --dry-run exited non-zero"
fi

# 3c. Restricted PATH test (no rsync, no tmux) proving core setup modularity
RESTRICTED_BIN="$TMP_DIR/restricted_bin"
mkdir -p "$RESTRICTED_BIN"
for src_dir in /usr/local/bin /usr/bin /bin; do
  [[ -d "$src_dir" ]] || continue
  for tool in "$src_dir"/*; do
    [[ -e "$tool" && -x "$tool" ]] || continue
    base="$(basename "$tool")"
    case "$base" in
      rsync|tmux|sshpass) continue ;;
    esac
    if [[ ! -e "$RESTRICTED_BIN/$base" ]]; then
      ln -s "$tool" "$RESTRICTED_BIN/$base" 2>/dev/null || true
    fi
  done
done
out="$TMP_DIR/setup_restricted.out"
err="$TMP_DIR/setup_restricted.err"
if run_capture "$out" "$err" env PATH="$RESTRICTED_BIN" bash "$SETUP_SH" --local --game-dir "/tmp/Test Game" --dry-run; then
  pass "setup-pengvin.sh --local --dry-run succeeds without rsync/tmux in PATH"
else
  fail "setup-pengvin.sh --local --dry-run failed when rsync/tmux absent from PATH"
fi

# 3d. setup-pengvin.sh remote --skip-mesa --dry-run
out="$TMP_DIR/setup_remote.out"
err="$TMP_DIR/setup_remote.err"
if run_capture "$out" "$err" bash "$SETUP_SH" --host 192.0.2.10 --user deck --port 2222 --identity /tmp/fake_key --game-dir "/home/deck/Games/Space Dir" --skip-mesa --dry-run; then
  pass "setup-pengvin.sh remote --skip-mesa --dry-run exits 0"
  combined="$(cat "$out" "$err")"
  assert_contains "$combined" "192.0.2.10" "setup-pengvin.sh remote --dry-run targets 192.0.2.10"
  assert_contains "$combined" "2222" "setup-pengvin.sh remote --dry-run uses port 2222"
  assert_contains "$combined" "/tmp/fake_key" "setup-pengvin.sh remote --dry-run uses identity /tmp/fake_key"
else
  fail "setup-pengvin.sh remote --skip-mesa --dry-run exited non-zero"
fi

# 3e. setup-pengvin.sh --password warning + zero secret leak
out="$TMP_DIR/setup_pw.out"
err="$TMP_DIR/setup_pw.err"
if run_capture "$out" "$err" bash "$SETUP_SH" --host 192.0.2.10 --game-dir /home/deck/Games/Test --password "dummy-test-pass" --dry-run; then
  pass "setup-pengvin.sh --password --dry-run exits 0"
  assert_icontains_regex "$(cat "$err")" "warn|warning" "setup-pengvin.sh --password emits warning to stderr"
  assert_not_contains "$(cat "$out" "$err")" "dummy-test-pass" "setup-pengvin.sh --password does not leak secret"
else
  fail "setup-pengvin.sh --password --dry-run exited non-zero"
fi

# 3f. setup-pengvin.sh --password-env zero secret leak
out="$TMP_DIR/setup_pwenv.out"
err="$TMP_DIR/setup_pwenv.err"
if run_capture "$out" "$err" env MY_TEST_PASS="dummy-env-pass" bash "$SETUP_SH" --host 192.0.2.10 --game-dir /home/deck/Games/Test --password-env MY_TEST_PASS --dry-run; then
  pass "setup-pengvin.sh --password-env --dry-run exits 0"
  assert_not_contains "$(cat "$out" "$err")" "dummy-env-pass" "setup-pengvin.sh --password-env does not leak secret"
else
  fail "setup-pengvin.sh --password-env --dry-run exited non-zero"
fi

# 3g. setup-pengvin.sh negative tests
neg_setup_cases=(
  "missing --game-dir|--local --dry-run"
  "conflicting --local and --host|--local --host 192.0.2.10 --game-dir /tmp/Test --dry-run"
  "missing --local and --host|--game-dir /tmp/Test --dry-run"
  "invalid --port abc|--host 192.0.2.10 --port abc --game-dir /tmp/Test --dry-run"
  "invalid --port 99999|--host 192.0.2.10 --port 99999 --game-dir /tmp/Test --dry-run"
  "conflicting --identity and --password|--host 192.0.2.10 --game-dir /tmp/Test --identity /tmp/k --password dummy --dry-run"
  "conflicting --identity and --password-env|--host 192.0.2.10 --game-dir /tmp/Test --identity /tmp/k --password-env MY_TEST_PASS --dry-run"
  "conflicting --identity and --prompt-password|--host 192.0.2.10 --game-dir /tmp/Test --identity /tmp/k --prompt-password --dry-run"
)
for spec in "${neg_setup_cases[@]}"; do
  label="${spec%%|*}"
  args_str="${spec#*|}"
  read -r -a args_arr <<< "$args_str"
  if env MY_TEST_PASS="dummy-env-pass" bash "$SETUP_SH" "${args_arr[@]}" >"$TMP_DIR/neg.out" 2>"$TMP_DIR/neg.err"; then
    fail "setup-pengvin.sh negative test ($label) unexpectedly exited 0"
  else
    pass "setup-pengvin.sh negative test ($label) exits non-zero"
  fi
done

# 3h. transfer-files.sh --help
out="$TMP_DIR/tx_help.out"
err="$TMP_DIR/tx_help.err"
if run_capture "$out" "$err" bash "$TRANSFER_SH" --help; then
  pass "transfer-files.sh --help exits 0"
  combined="$(cat "$out" "$err")"
  assert_contains "$combined" "tmux" "transfer-files.sh --help mentions tmux"
  assert_contains "$combined" "rsync" "transfer-files.sh --help mentions rsync"
  assert_icontains_regex "$combined" "warn|avoid.*password|password.*cli|process|history" "transfer-files.sh --help includes password CLI security warning"
else
  fail "transfer-files.sh --help exited non-zero"
fi

# 3i. transfer-files.sh --dry-run full matrix
out="$TMP_DIR/tx_dry.out"
err="$TMP_DIR/tx_dry.err"
if run_capture "$out" "$err" bash "$TRANSFER_SH" --source "/tmp/My Source" --dest "/home/deck/Games/My Dest" --host 192.0.2.10 --session test-sess --dry-run; then
  pass "transfer-files.sh --dry-run exits 0"
  combined="$(cat "$out" "$err")"
  assert_contains "$combined" "remain-on-exit on" "transfer-files.sh --dry-run includes remain-on-exit on"
  assert_contains "$combined" "ServerAliveInterval=30" "transfer-files.sh --dry-run includes ServerAliveInterval=30"
  assert_contains "$combined" "ServerAliveCountMax=6" "transfer-files.sh --dry-run includes ServerAliveCountMax=6"
  assert_contains "$combined" "EXIT_CODE" "transfer-files.sh --dry-run captures EXIT_CODE"
  assert_contains "$combined" "find" "transfer-files.sh --dry-run includes find verification"
  assert_icontains_regex "$combined" "du -sb|st_size|byte" "transfer-files.sh --dry-run includes byte-count verification"
  assert_contains "$combined" "rsync -avhn --itemize-changes" "transfer-files.sh --dry-run includes rsync -avhn --itemize-changes"
else
  fail "transfer-files.sh --dry-run exited non-zero"
fi

# 3j. transfer-files.sh --password warning + zero secret leak
out="$TMP_DIR/tx_pw.out"
err="$TMP_DIR/tx_pw.err"
if run_capture "$out" "$err" bash "$TRANSFER_SH" --source /tmp/src --dest /tmp/dst --host 192.0.2.10 --password "dummy-test-pass" --dry-run; then
  pass "transfer-files.sh --password --dry-run exits 0"
  assert_icontains_regex "$(cat "$err")" "warn|warning" "transfer-files.sh --password emits warning to stderr"
  assert_not_contains "$(cat "$out" "$err")" "dummy-test-pass" "transfer-files.sh --password does not leak secret"
else
  fail "transfer-files.sh --password --dry-run exited non-zero"
fi

# 3k. transfer-files.sh negative tests
if bash "$TRANSFER_SH" --dest /tmp/dst --host 192.0.2.10 --dry-run >"$TMP_DIR/neg.out" 2>"$TMP_DIR/neg.err"; then
  fail "transfer-files.sh negative test (missing --source) unexpectedly exited 0"
else
  pass "transfer-files.sh negative test (missing --source) exits non-zero"
fi

if bash "$TRANSFER_SH" --source /tmp/src --host 192.0.2.10 --dry-run >"$TMP_DIR/neg.out" 2>"$TMP_DIR/neg.err"; then
  fail "transfer-files.sh negative test (missing --dest) unexpectedly exited 0"
else
  pass "transfer-files.sh negative test (missing --dest) exits non-zero"
fi

if bash "$TRANSFER_SH" --source /tmp/src --dest /tmp/dst --dry-run >"$TMP_DIR/neg.out" 2>"$TMP_DIR/neg.err"; then
  fail "transfer-files.sh negative test (missing --host) unexpectedly exited 0"
else
  pass "transfer-files.sh negative test (missing --host) exits non-zero"
fi

if bash "$TRANSFER_SH" --source /tmp/src --dest /tmp/dst --host 192.0.2.10 --session "bad name" --dry-run >"$TMP_DIR/neg.out" 2>"$TMP_DIR/neg.err"; then
  fail "transfer-files.sh negative test (invalid --session) unexpectedly exited 0"
else
  pass "transfer-files.sh negative test (invalid --session) exits non-zero"
fi

if bash "$TRANSFER_SH" --source /tmp/src --dest /tmp/dst --host 192.0.2.10 --port 0 --dry-run >"$TMP_DIR/neg.out" 2>"$TMP_DIR/neg.err"; then
  fail "transfer-files.sh negative test (invalid --port 0) unexpectedly exited 0"
else
  pass "transfer-files.sh negative test (invalid --port 0) exits non-zero"
fi

if bash "$TRANSFER_SH" --source /tmp/src --dest /tmp/dst --host 192.0.2.10 --identity /tmp/k --password dummy --dry-run >"$TMP_DIR/neg.out" 2>"$TMP_DIR/neg.err"; then
  fail "transfer-files.sh negative test (conflicting --identity and --password) unexpectedly exited 0"
else
  pass "transfer-files.sh negative test (conflicting --identity and --password) exits non-zero"
fi

if env MY_TEST_PASS="dummy-env-pass" bash "$TRANSFER_SH" --source /tmp/src --dest /tmp/dst --host 192.0.2.10 --identity /tmp/k --password-env MY_TEST_PASS --dry-run >"$TMP_DIR/neg.out" 2>"$TMP_DIR/neg.err"; then
  fail "transfer-files.sh negative test (conflicting --identity and --password-env) unexpectedly exited 0"
else
  pass "transfer-files.sh negative test (conflicting --identity and --password-env) exits non-zero"
fi

if bash "$TRANSFER_SH" --source /tmp/src --dest /tmp/dst --host 192.0.2.10 --identity /tmp/k --prompt-password --dry-run >"$TMP_DIR/neg.out" 2>"$TMP_DIR/neg.err"; then
  fail "transfer-files.sh negative test (conflicting --identity and --prompt-password) unexpectedly exited 0"
else
  pass "transfer-files.sh negative test (conflicting --identity and --prompt-password) exits non-zero"
fi

# 3l. Regression: transfer-files.sh mocked ssh/tmux + real rsync quoting & byte-parity fallback
if command -v rsync >/dev/null 2>&1; then
  TX_REG_DIR="$TMP_DIR/tx_reg"
  TX_STUB_BIN="$TX_REG_DIR/stub_bin"
  TX_SRC_PARENT="$TX_REG_DIR/src"
  TX_SRC="$TX_SRC_PARENT/My 'Game' (1)"
  TX_DST="$TX_REG_DIR/dst/Dest 'Dir' (1)"
  TX_LOG="$TX_REG_DIR/logs"
  TX_KEY="$TX_REG_DIR/my key (1).pem"

  mkdir -p "$TX_STUB_BIN" "$TX_SRC/sub dir" "$TX_REG_DIR/dst" "$TX_LOG"
  printf 'hello world\n' > "$TX_SRC/readme.txt"
  printf 'payload bytes 1234567890!\n' > "$TX_SRC/sub dir/file '1' (a).bin"
  printf 'dummy-key\n' > "$TX_KEY"
  chmod 600 "$TX_KEY"

  cat > "$TX_STUB_BIN/ssh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
seen_identity=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -i) seen_identity="${2:-}"; shift 2 ;;
    -p|-o|-l|-F|-c|-b|-E|-I|-J|-L|-m|-O|-Q|-R|-S|-W|-w) shift 2 ;;
    -*) shift ;;
    *) break ;;
  esac
done
if [ -n "${EXPECTED_IDENTITY:-}" ] && [ -n "$seen_identity" ] && [ "$seen_identity" != "$EXPECTED_IDENTITY" ]; then
  echo "STUB_SSH_ERR: identity mismatch: got '$seen_identity' expected '$EXPECTED_IDENTITY'" >&2
  exit 99
fi
[ "$#" -ge 1 ] && shift
cmd="$*"
exec bash -c "$cmd"
EOF
  chmod +x "$TX_STUB_BIN/ssh"

  cat > "$TX_STUB_BIN/tmux" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
sub="${1:-}"
shift || true
case "$sub" in
  has-session)
    exit 1
    ;;
  new-session)
    runner=""
    saw_remain=0
    while [ "$#" -gt 0 ]; do
      case "$1" in
        -d) shift ;;
        -s) shift 2 ;;
        ';'|set-option|-t) shift ;;
        remain-on-exit)
          [ "${2:-}" = "on" ] && saw_remain=1
          shift 2
          ;;
        *)
          if [ -z "$runner" ] && [ -f "$1" ]; then
            runner="$1"
          fi
          shift
          ;;
      esac
    done
    [ "$saw_remain" -eq 1 ] || { echo "STUB_TMUX_ERR: remain-on-exit on missing" >&2; exit 97; }
    [ -n "$runner" ] || { echo "STUB_TMUX_ERR: runner script not found" >&2; exit 98; }
    bash -n "$runner"
    bash "$runner"
    ;;
  *)
    echo "STUB_TMUX_ERR: unexpected subcommand '$sub'" >&2
    exit 96
    ;;
esac
EOF
  chmod +x "$TX_STUB_BIN/tmux"

  out="$TMP_DIR/tx_reg.out"
  err="$TMP_DIR/tx_reg.err"
  if run_capture "$out" "$err" env EXPECTED_IDENTITY="$TX_KEY" PATH="$TX_STUB_BIN:$PATH" \
      bash "$TRANSFER_SH" --source "$TX_SRC" --dest "$TX_DST" --host 192.0.2.10 --identity "$TX_KEY" --session reg-test --log-dir "$TX_LOG"; then
    pass "transfer-files.sh mocked ssh/tmux + real rsync special-char quoting exits 0"
    copied_a="$TX_DST/My 'Game' (1)/readme.txt"
    copied_b="$TX_DST/My 'Game' (1)/sub dir/file '1' (a).bin"
    if [[ -f "$copied_a" && -f "$copied_b" ]] && cmp -s "$TX_SRC/readme.txt" "$copied_a" && cmp -s "$TX_SRC/sub dir/file '1' (a).bin" "$copied_b"; then
      pass "transfer-files.sh copied exact files into Dest 'Dir' (1) without double-escaping"
    else
      fail "transfer-files.sh destination files missing or mismatched under $TX_DST"
    fi
    if [[ -f "$TX_LOG/reg-test.exit_code" ]] && [[ "$(tr -d '[:space:]' < "$TX_LOG/reg-test.exit_code")" == "0" ]]; then
      pass "transfer-files.sh wrote EXIT_CODE=0"
    else
      fail "transfer-files.sh did not record EXIT_CODE=0"
    fi
    log_txt="$(cat "$TX_LOG/reg-test.log" 2>/dev/null || true)"
    assert_contains "$log_txt" "File count parity: local=2, remote=2" "transfer-files.sh logged matching file count parity"
    assert_contains "$log_txt" "Delta check exit code: 0" "transfer-files.sh logged Delta check exit code: 0"
  else
    fail "transfer-files.sh mocked ssh/tmux + real rsync regression failed (stderr: $(tr '\n' ' ' < "$err"))"
  fi

  # Sub-test: force awk byte-parity fallback (du -sb fails, python3 absent from PATH)
  TX_AWK_BIN="$TX_REG_DIR/awk_bin"
  mkdir -p "$TX_AWK_BIN"
  for src_dir in /usr/local/bin /usr/bin /bin; do
    [[ -d "$src_dir" ]] || continue
    for tool in "$src_dir"/*; do
      [[ -e "$tool" && -x "$tool" ]] || continue
      base="$(basename "$tool")"
      case "$base" in
        python3|python|du|ssh|tmux) continue ;;
      esac
      [[ ! -e "$TX_AWK_BIN/$base" ]] && ln -s "$tool" "$TX_AWK_BIN/$base" 2>/dev/null || true
    done
  done
  ln -s "$TX_STUB_BIN/ssh" "$TX_AWK_BIN/ssh"
  ln -s "$TX_STUB_BIN/tmux" "$TX_AWK_BIN/tmux"
  cat > "$TX_AWK_BIN/du" <<'EOF'
#!/usr/bin/env bash
for arg in "$@"; do
  if [ "$arg" = "-sb" ]; then
    exit 1
  fi
done
exec /usr/bin/du "$@"
EOF
  chmod +x "$TX_AWK_BIN/du"

  TX_DST_AWK="$TX_REG_DIR/dst/Dest 'Awk' (2)"
  out="$TMP_DIR/tx_awk.out"
  err="$TMP_DIR/tx_awk.err"
  if run_capture "$out" "$err" env EXPECTED_IDENTITY="$TX_KEY" PATH="$TX_AWK_BIN" \
      bash "$TRANSFER_SH" --source "$TX_SRC" --dest "$TX_DST_AWK" --host 192.0.2.10 --identity "$TX_KEY" --session reg-awk --log-dir "$TX_LOG"; then
    pass "transfer-files.sh awk byte-parity fallback exits 0 (no unbound \$1)"
    expected_bytes="$(( $(wc -c < "$TX_SRC/readme.txt") + $(wc -c < "$TX_SRC/sub dir/file '1' (a).bin") ))"
    awk_log="$(cat "$TX_LOG/reg-awk.log" 2>/dev/null || true)"
    assert_contains "$awk_log" "Byte parity (apparent regular-file sum): local=${expected_bytes}, remote=${expected_bytes}" "transfer-files.sh awk fallback matched local=${expected_bytes}, remote=${expected_bytes}"
  else
    fail "transfer-files.sh awk byte-parity fallback crashed (stderr: $(tr '\n' ' ' < "$err"))"
  fi
else
  skip "rsync not installed on host; skipping mocked transfer-files.sh regression"
fi

# 3m. Regression: setup-pengvin.sh --pengvin-bin special chars ($X, ", spaces)
SETUP_REG_DIR="$TMP_DIR/setup_reg"
SETUP_FAKE_HOME="$SETUP_REG_DIR/home"
SETUP_STUB_BIN="$SETUP_REG_DIR/bin"
SPECIAL_BIN_DIR="$SETUP_REG_DIR/pengvin dir \$X \"q\""
SPECIAL_PENGVIN="$SPECIAL_BIN_DIR/pengvin"
SPECIAL_GAME_DIR="$SETUP_REG_DIR/My 'Game' \"Quoted\" \$Var (1)"

mkdir -p "$SETUP_FAKE_HOME" "$SETUP_STUB_BIN" "$SPECIAL_BIN_DIR"

cat > "$SETUP_STUB_BIN/ldd" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "--version" ]; then
  echo "ldd (GNU libc) 2.39"
  exit 0
fi
echo "	linux-vdso.so.1 (0x00007fff00000000)"
EOF
chmod +x "$SETUP_STUB_BIN/ldd"

cat > "$SETUP_STUB_BIN/df" <<'EOF'
#!/usr/bin/env bash
echo "Filesystem      Size  Used Avail Use% Mounted on"
echo "/dev/nvme0n1p1  500G  100G  400G  20% /home"
EOF
chmod +x "$SETUP_STUB_BIN/df"

cat > "$SETUP_STUB_BIN/grep" <<'EOF'
#!/usr/bin/env bash
for arg in "$@"; do
  if [ "$arg" = "/proc/cpuinfo" ]; then
    echo "avx2"
    exit 0
  fi
done
exec /usr/bin/grep "$@"
EOF
chmod +x "$SETUP_STUB_BIN/grep"

cat > "$SPECIAL_PENGVIN" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
  install)
    [ "$#" -eq 1 ] || { echo "install received unexpected args: $*" >&2; exit 2; }
    mkdir -p "$HOME/.local/share/PengVIn/current"
    cp "$0" "$HOME/.local/share/PengVIn/current/pengvin"
    chmod +x "$HOME/.local/share/PengVIn/current/pengvin"
    ;;
  run)
    exit 0
    ;;
  *)
    echo "unexpected pengvin args: $*" >&2
    exit 3
    ;;
esac
EOF
chmod +x "$SPECIAL_PENGVIN"

out="$TMP_DIR/setup_reg.out"
err="$TMP_DIR/setup_reg.err"
if run_capture "$out" "$err" env HOME="$SETUP_FAKE_HOME" PATH="$SETUP_STUB_BIN:$PATH" \
    bash "$SETUP_SH" --local --skip-mesa --pengvin-bin "$SPECIAL_PENGVIN" --game-dir "$SPECIAL_GAME_DIR"; then
  pass "setup-pengvin.sh --pengvin-bin special chars (\$X, \", spaces) exits 0"
  cfg_path="$SETUP_FAKE_HOME/.config/PengVIn/config.toml"
  if [[ -f "$cfg_path" ]] && python3 - "$cfg_path" "$SPECIAL_GAME_DIR" <<'PYEOF'
import sys, tomllib
cfg = tomllib.loads(open(sys.argv[1], "rb").read().decode("utf-8"))
assert cfg.get("game") == sys.argv[2], f"expected {sys.argv[2]!r}, got {cfg.get('game')!r}"
PYEOF
  then
    pass "setup-pengvin.sh wrote valid config.toml matching special-char game-dir"
  else
    fail "setup-pengvin.sh failed to write valid config.toml"
  fi
else
  fail "setup-pengvin.sh --pengvin-bin special chars regression failed (stderr: $(tr '\n' ' ' < "$err"))"
fi

# ---------------------------------------------------------------------------
# 4. Documentation Completeness Check
# ---------------------------------------------------------------------------
section "4. Documentation Completeness Check"

for meta_file in "LICENSE" ".gitignore" "README.md" "AI_SETUP_PROMPT.md"; do
  if [[ -s "$REPO_ROOT/$meta_file" ]]; then
    pass "exists and non-empty: $meta_file"
  else
    fail "missing or empty: $meta_file"
  fi
done

if python3 - "$REPO_ROOT" <<'PYEOF'
import re
import sys
from pathlib import Path

repo = Path(sys.argv[1])
docs = ["README.md", "AI_SETUP_PROMPT.md"]
required_literals = [
    "poeticjuju",
    "e331db2ecacd0a66d728c01c61f6c19ab6c08efb",
    "rad:z2K8fticzSEZb5PF9YDFk2GHY3V3b",
    "https://radicle.network/nodes/oak.radicle.garden/rad%3Az2K8fticzSEZb5PF9YDFk2GHY3V3b/issues/e331db2ecacd0a66d728c01c61f6c19ab6c08efb",
    "-Ddisplay-info=disabled",
    'LD_PRELOAD="" %command%',
    "unset LD_PRELOAD",
    "RLIMIT_NOFILE",
    "524288",
    "podman update",
]

failures = []
for rel in docs:
    p = repo / rel
    if not p.is_file():
        failures.append(f"missing {rel}")
        continue
    text = p.read_text(encoding="utf-8")
    for lit in required_literals:
        if lit not in text:
            failures.append(f"{rel}: missing required string {lit!r}")

    if not re.search(r"untested", text, re.IGNORECASE):
        failures.append(f"{rel}: missing explicit untested disclaimer")

    # Verify markdown comparison table covers all 6 required dimensions
    table_lines = [ln for ln in text.splitlines() if ln.strip().startswith("|")]
    table_blob = "\n".join(table_lines)
    if len(table_lines) < 3:
        failures.append(f"{rel}: missing markdown comparison table")
    else:
        dim_checks = [
            ("runtime overhead", r"overhead|native.*container|runtime"),
            ("RLIMIT_NOFILE", r"RLIMIT_NOFILE"),
            ("surviving pengvin setup mesa reruns", r"setup\s+mesa|rerun"),
            ("libdisplay-info / EDID support", r"libdisplay-info|EDID"),
            ("LD_PRELOAD handling", r"LD_PRELOAD"),
            ("tested/untested status", r"tested"),
        ]
        for dim_name, pat in dim_checks:
            if not re.search(pat, table_blob, re.IGNORECASE):
                failures.append(f"{rel}: comparison table missing dimension '{dim_name}'")

ai_prompt = repo / "AI_SETUP_PROMPT.md"
if ai_prompt.is_file():
    ap_text = ai_prompt.read_text(encoding="utf-8")
    if "```" not in ap_text:
        failures.append("AI_SETUP_PROMPT.md: missing fenced code block for copy-paste prompt")
    if "[OPTIONAL MODULE]" not in ap_text:
        failures.append("AI_SETUP_PROMPT.md: missing [OPTIONAL MODULE] label")
    if "[UNTESTED ALTERNATIVE]" not in ap_text:
        failures.append("AI_SETUP_PROMPT.md: missing [UNTESTED ALTERNATIVE] label")

if failures:
    for f in failures:
        print(f"ERROR: {f}", file=sys.stderr)
    sys.exit(1)
PYEOF
then
  pass "Documentation completeness (README.md & AI_SETUP_PROMPT.md)"
else
  fail "Documentation completeness (README.md & AI_SETUP_PROMPT.md)"
fi

# ---------------------------------------------------------------------------
# 5. Sanitization Scan (Working Tree + Git History)
# ---------------------------------------------------------------------------
section "5. Sanitization Scan (Working Tree + Git History)"

if python3 - "$REPO_ROOT" <<'PYEOF'
import re
import subprocess
import sys
from pathlib import Path

repo = Path(sys.argv[1])
allowed_40hex = {"e331db2ecacd0a66d728c01c61f6c19ab6c08efb"}

# Patterns constructed to avoid triggering self-matches in tests/verify.sh
rfc1918_re = re.compile(
    r"\b(?:10\.\d{1,3}|192\." + r"168\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01])\.\d{1,3})\.\d{1,3}\b"
)
mac_re = re.compile(r"\b(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}\b")
privkey_re = re.compile("BE" + "GIN" + r"\s+.*" + "PRI" + "VATE" + r"\s+KEY")
personal_id_re = re.compile(r"\b(?:" + "sn" + "avk|" + "navi" + "-desktop)\b", re.IGNORECASE)
magnet_re = re.compile("mag" + r"net:\?", re.IGNORECASE)
torrent_re = re.compile(r"\." + "tor" + r"rent\b", re.IGNORECASE)
hex40_re = re.compile(r"\b[0-9a-fA-F]{40}\b")

checks = [
    ("RFC1918 private IP", rfc1918_re),
    ("MAC address", mac_re),
    ("Private key block", privkey_re),
    ("Personal identifier", personal_id_re),
    ("Magnet link", magnet_re),
    ("Torrent file ref", torrent_re),
]

findings = []

def scan_lines(source_label: str, text: str, is_git_log: bool = False) -> None:
    for lineno, line in enumerate(text.splitlines(), 1):
        if is_git_log:
            if re.match(r"^(?:commit|From) [0-9a-f]{40}\b", line):
                continue
            if re.match(r"^index [0-9a-f]+\.\.[0-9a-f]+", line):
                continue
        for name, rx in checks:
            if rx.search(line):
                findings.append(f"{source_label}:{lineno}: matched {name}")
        for m in hex40_re.finditer(line):
            val = m.group(0).lower()
            if val not in allowed_40hex:
                findings.append(f"{source_label}:{lineno}: unexpected 40-hex string {val}")

# Scan all working-tree files (excluding .git)
for path in sorted(repo.rglob("*")):
    if ".git" in path.parts or not path.is_file():
        continue
    rel = path.relative_to(repo).as_posix()
    try:
        content = path.read_text(encoding="utf-8")
    except UnicodeDecodeError:
        continue
    scan_lines(rel, content, is_git_log=False)

# Scan full git history if inside a git repository
if (repo / ".git").exists():
    proc = subprocess.run(
        ["git", "-C", str(repo), "log", "-p", "--all"],
        capture_output=True,
        text=True,
        errors="replace",
        check=False,
    )
    if proc.returncode == 0 and proc.stdout:
        scan_lines("git-log", proc.stdout, is_git_log=True)

if findings:
    for item in findings[:50]:
        print(f"SANITIZATION VIOLATION: {item}", file=sys.stderr)
    if len(findings) > 50:
        print(f"... and {len(findings) - 50} more", file=sys.stderr)
    sys.exit(1)
PYEOF
then
  pass "Sanitization scan (0 violations in working tree and git history)"
else
  fail "Sanitization scan detected violations"
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
printf '\nSummary: %d passed, %d failed, %d skipped\n' "$PASS_COUNT" "$FAIL_COUNT" "$SKIP_COUNT"
if [[ "$FAIL_COUNT" -ne 0 ]]; then
  exit 1
fi
exit 0
