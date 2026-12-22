<#
.SYNOPSIS
    Optionally transfers user-owned files from Windows to a SteamOS / Steam Machine via WSL2 (tmux + rsync over SSH).

.DESCRIPTION
    Standalone, optional Windows PowerShell wrapper for scripts/transfer-files.sh.
    Runs a resumable rsync transfer inside a detached tmux session on WSL2 with SSH keepalives,
    transfer logging, EXIT_CODE capture, and post-transfer file/byte/delta verification.

    Core PengVIn setup (scripts/setup-pengvin.ps1) does NOT require this script; use this
    only when you want to copy user-owned files over LAN instead of using USB/external storage.

    Prerequisites (Windows 10/11 + WSL2):
      - Windows 10 (version 2004+) or Windows 11 with WSL2 enabled (wsl --install).
      - A WSL2 Linux distribution (e.g., Ubuntu) with `bash`, `openssh-client`, `rsync`, and `tmux`.
      - Optional: `sshpass` inside WSL2 ONLY if using automated password authentication
        (-Password, -PasswordEnv, or -PromptPassword). SSH keys (-IdentityFile) are strongly
        preferred because detached tmux sessions cannot receive interactive SSH prompts.

    Authentication Precedence & Security:
      1. SSH keys / agent (-IdentityFile or default ~/.ssh/* inside WSL2) [Preferred]
      2. Secure PowerShell prompt (-PromptPassword via Read-Host -AsSecureString)
      3. Environment variable (-PasswordEnv <VAR>)
      4. Explicit CLI password (-Password <PASS>) [Emits security warning]

    WARNING: Avoid passing passwords via -Password on the command line (visible in process
    listings, shell history, and logs) and never commit credentials to git.

.PARAMETER Source
    Required. Local Windows or WSL source path containing user-owned files (supports spaces and
    trailing-slash rsync semantics). Translated from Windows/UNC paths for WSL2.

.PARAMETER Dest
    Required. Remote destination path on the Steam Machine (kept verbatim as a SteamOS Linux path,
    e.g., "/home/deck/Games/My Game").

.PARAMETER HostAddress
    Required. Steam Machine IP address or hostname (aliases: -SteamIp, -Ip).

.PARAMETER User
    SSH username on the Steam Machine. Defaults to "deck".

.PARAMETER Port
    SSH port on the Steam Machine (1..65535). Defaults to 22.

.PARAMETER IdentityFile
    Path to an SSH private key file on Windows or WSL (alias: -Key). Windows drive paths
    (C:\...) and WSL UNC paths (\\wsl$\... or \\wsl.localhost\...) are translated for WSL2.

.PARAMETER Password
    Explicit SSH password. Not recommended; emits a security warning and bridges the secret
    to WSL2 transiently via PENGVIN_SSH_PASS + WSLENV instead of the wsl.exe command line.

.PARAMETER PasswordEnv
    Name of a Windows environment variable containing the SSH password. Bridged transiently to
    WSL2 via PENGVIN_SSH_PASS + WSLENV.

.PARAMETER PromptPassword
    Prompts securely in PowerShell using Read-Host -AsSecureString and bridges the password
    transiently to WSL2 via PENGVIN_SSH_PASS + WSLENV.

.PARAMETER Session
    Detached tmux session name inside WSL2 (^[A-Za-z0-9_.-]+$). Defaults to "pengvin-transfer".

.PARAMETER LogDir
    Directory for transfer log and EXIT_CODE status file (translated for WSL2 if specified).
    Defaults to ${XDG_STATE_HOME:-$HOME/.local/state}/steamos-pengvin-transfer inside WSL2.

.PARAMETER DryRun
    Validate parameters natively in PowerShell, emit applicable security warnings, and print the
    planned tmux + rsync + verification commands with secrets masked as [REDACTED], without
    requiring wsl.exe or starting a transfer.

.PARAMETER Help
    Display this help and usage summary and exit.

.EXAMPLE
    .\scripts\transfer-files.ps1 -Source "C:\Games\My Game\" -Dest "/home/deck/Games/My Game" -HostAddress 192.0.2.10 -IdentityFile "$env:USERPROFILE\.ssh\id_ed25519"

.EXAMPLE
    .\scripts\transfer-files.ps1 -Source "\\wsl$\Ubuntu\home\gamer\Games\My Game" -Dest "/home/deck/Games/My Game" -SteamIp "<STEAM_MACHINE_IP>" -PromptPassword

.EXAMPLE
    .\scripts\transfer-files.ps1 -Source "C:\Games\My Game" -Dest "/home/deck/Games/My Game" -HostAddress 192.0.2.10 -Session my-transfer -DryRun
#>
[CmdletBinding()]
param(
    [string]$Source,

    [string]$Dest,

    [Alias("SteamIp", "Ip")]
    [string]$HostAddress,

    [string]$User = "deck",

    [int]$Port = 22,

    [Alias("Key")]
    [string]$IdentityFile,

    [string]$Password,

    [string]$PasswordEnv,

    [switch]$PromptPassword,

    [string]$Session = "pengvin-transfer",

    [string]$LogDir,

    [switch]$DryRun,

    [switch]$Help
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Show-Usage {
    @"
transfer-files.ps1 - Optional Resumable LAN File Transfer (Windows / WSL2 + tmux + rsync)

USAGE:
  .\scripts\transfer-files.ps1 -Source <LOCAL_PATH> -Dest <REMOTE_PATH> -HostAddress <HOST_OR_IP> [OPTIONS]

PREREQUISITES (Windows 10/11 + WSL2):
  - Windows 10 (2004+) or Windows 11 with WSL2 enabled (wsl --install)
  - A WSL2 Linux distro with: bash, openssh-client, rsync, tmux
  - Optional: sshpass in WSL2 (ONLY if using -Password, -PasswordEnv, or -PromptPassword)
  - Note: Strictly optional. Core PengVIn setup (setup-pengvin.ps1) works without this script.

PARAMETERS:
  -Source <PATH>            Required. Local Windows/WSL path to user-owned files (trailing '/' preserved for rsync).
  -Dest <PATH>              Required. Remote SteamOS destination path (kept verbatim).
  -HostAddress <HOST>       Required. Steam Machine IP or hostname (aliases: -SteamIp, -Ip).
  -User <USER>              SSH username (default: deck).
  -Port <PORT>              SSH port, 1..65535 (default: 22).
  -IdentityFile <PATH>      SSH private key path (alias: -Key; Windows/UNC paths translated).
  -Password <PASS>          Explicit SSH password (NOT RECOMMENDED; emits security warning).
  -PasswordEnv <VAR>        Windows env var name holding SSH password.
  -PromptPassword           Prompt securely via Read-Host -AsSecureString.
  -Session <NAME>           Detached tmux session name (default: pengvin-transfer; ^[A-Za-z0-9_.-]+$).
  -LogDir <PATH>            Log & EXIT_CODE directory (Windows/UNC paths translated; optional).
  -DryRun                   Validate args and print planned tmux/rsync steps ([REDACTED] secrets); no wsl.exe needed.
  -Help                     Show this help message and exit.

AUTHENTICATION PRECEDENCE & SECURITY:
  1. SSH Keys / Agent (-IdentityFile or ~/.ssh/* in WSL2) [Preferred]
  2. Secure prompt (-PromptPassword) — note detached tmux panes cannot prompt interactively
  3. Environment variable (-PasswordEnv <VAR>)
  4. Explicit CLI password (-Password <PASS>) [Emits warning]

  WARNING: Never pass passwords on the CLI in shared/logged environments and never commit
  credentials or private keys to git.

MONITORING INSIDE WSL2:
  wsl tmux attach -t <SESSION>
  wsl tail -f <LOG_DIR>/<SESSION>.log
  wsl cat <LOG_DIR>/<SESSION>.exit_code

EXAMPLES:
  .\scripts\transfer-files.ps1 -Source "C:\Games\My Game\" -Dest "/home/deck/Games/My Game" -HostAddress 192.0.2.10 -IdentityFile "C:\Users\gamer\.ssh\id_ed25519"
  .\scripts\transfer-files.ps1 -Source "C:\Games\My Game" -Dest "/home/deck/Games/My Game" -SteamIp "<STEAM_MACHINE_IP>" -PromptPassword
  .\scripts\transfer-files.ps1 -Source "C:\Games\My Game" -Dest "/home/deck/Games/My Game" -HostAddress 192.0.2.10 -DryRun
"@ | Write-Output
}

function Convert-ToWslPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $Path
    }

    # Already a POSIX absolute path
    if ($Path.StartsWith("/")) {
        return $Path
    }

    # WSL UNC path: \\wsl$\<Distro>\... or \\wsl.localhost\<Distro>\...
    if ($Path -match '^(?:\\\\|//)(?:wsl\$|wsl\.localhost)[\\/]([^\\/]+)(?:[\\/](.*))?$') {
        $rest = if ($Matches.ContainsKey(2)) { $Matches[2] } else { "" }
        if ([string]::IsNullOrEmpty($rest)) {
            return "/"
        }
        return "/" + ($rest -replace '\\', '/')
    }

    # Windows drive path: C:\... or C:/...
    if ($Path -match '^([A-Za-z]):(?:[\\/](.*))?$') {
        $drive = $Matches[1].ToLowerInvariant()
        $rest = if ($Matches.ContainsKey(2)) { $Matches[2] } else { "" }
        if ([string]::IsNullOrEmpty($rest)) {
            return "/mnt/$drive"
        }
        return "/mnt/$drive/" + ($rest -replace '\\', '/')
    }

    # Relative Windows path: resolve against current working directory if Windows-rooted
    $hadTrailingSep = $Path.EndsWith("\") -or $Path.EndsWith("/")
    $cwd = (Get-Location).Path
    if ($cwd -match '^[A-Za-z]:' -or $cwd -match '^(?:\\\\|//)(?:wsl\$|wsl\.localhost)') {
        $combined = [System.IO.Path]::GetFullPath((Join-Path -Path $cwd -ChildPath $Path))
        if ($hadTrailingSep -and -not $combined.EndsWith("\") -and -not $combined.EndsWith("/")) {
            $combined += "\"
        }
        return Convert-ToWslPath -Path $combined
    }

    return ($Path -replace '\\', '/')
}

function ConvertTo-PosixSingleQuoted {
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Value
    )

    $escaped = $Value.Replace("'", "'\''")
    return "'" + $escaped + "'"
}

function ConvertTo-WindowsArgvToken {
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Value
    )

    if ($Value.Length -gt 0 -and $Value -notmatch '[\s"]') {
        return $Value
    }

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    $backslashCount = 0

    for ($i = 0; $i -lt $Value.Length; $i++) {
        $ch = $Value[$i]
        if ($ch -eq '\') {
            $backslashCount++
        }
        elseif ($ch -eq '"') {
            if ($backslashCount -gt 0) {
                [void]$sb.Append('\', $backslashCount * 2)
                $backslashCount = 0
            }
            [void]$sb.Append('\"')
        }
        else {
            if ($backslashCount -gt 0) {
                [void]$sb.Append('\', $backslashCount)
                $backslashCount = 0
            }
            [void]$sb.Append($ch)
        }
    }

    if ($backslashCount -gt 0) {
        [void]$sb.Append('\', $backslashCount * 2)
    }
    [void]$sb.Append('"')
    return $sb.ToString()
}

if ($Help) {
    Show-Usage
    exit 0
}

# Validate required parameters
if ([string]::IsNullOrWhiteSpace($Source)) {
    [Console]::Error.WriteLine("ERROR: Missing required parameter: -Source <LOCAL_PATH>. Run with -Help for usage.")
    exit 1
}

if ([string]::IsNullOrWhiteSpace($Dest)) {
    [Console]::Error.WriteLine("ERROR: Missing required parameter: -Dest <REMOTE_PATH>. Run with -Help for usage.")
    exit 1
}

if ([string]::IsNullOrWhiteSpace($HostAddress)) {
    [Console]::Error.WriteLine("ERROR: Missing required parameter: -HostAddress <HOST_OR_IP>. Run with -Help for usage.")
    exit 1
}

if ($Port -lt 1 -or $Port -gt 65535) {
    [Console]::Error.WriteLine("ERROR: Invalid -Port '$Port'. Must be an integer between 1 and 65535.")
    exit 1
}

if ([string]::IsNullOrWhiteSpace($User)) {
    [Console]::Error.WriteLine("ERROR: Invalid -User: username must not be empty.")
    exit 1
}

if ($Session -notmatch '^[A-Za-z0-9_.-]+$') {
    [Console]::Error.WriteLine("ERROR: Invalid -Session '$Session'. Allowed characters: A-Z, a-z, 0-9, underscore (_), dot (.), hyphen (-).")
    exit 1
}

# Validate authentication methods
$hasIdentity = -not [string]::IsNullOrWhiteSpace($IdentityFile)
if ($PSBoundParameters.ContainsKey("IdentityFile") -and -not $hasIdentity) {
    [Console]::Error.WriteLine("ERROR: -IdentityFile requires a non-empty path.")
    exit 1
}

$hasPassword = $PSBoundParameters.ContainsKey("Password")
$hasPasswordEnv = $PSBoundParameters.ContainsKey("PasswordEnv")
$hasPromptPassword = [bool]$PromptPassword

$passwordMethodCount = @($hasPassword, $hasPasswordEnv, $hasPromptPassword | Where-Object { $_ }).Count
if ($passwordMethodCount -gt 1) {
    [Console]::Error.WriteLine("ERROR: Specify at most one of -Password, -PasswordEnv, or -PromptPassword.")
    exit 1
}

if ($hasIdentity -and $passwordMethodCount -gt 0) {
    [Console]::Error.WriteLine("ERROR: -IdentityFile/-Key cannot be combined with -Password, -PasswordEnv, or -PromptPassword.")
    exit 1
}

if ($hasPassword) {
    if ([string]::IsNullOrEmpty($Password)) {
        [Console]::Error.WriteLine("ERROR: -Password was provided with an empty value.")
        exit 1
    }
    Write-Warning "Passing a password via -Password on the CLI exposes it in process listings, shell history, and logs. Prefer SSH keys (-IdentityFile) or -PromptPassword, and never commit credentials to git."
}

$resolvedPassword = $null
$usePasswordBridge = $false
$authSummary = "SSH key / agent (-IdentityFile or ~/.ssh/* in WSL2)"

if ($hasPassword) {
    $resolvedPassword = $Password
    $usePasswordBridge = $true
    $authSummary = "Explicit -Password (bridged via PENGVIN_SSH_PASS; secret=[REDACTED])"
}
elseif ($hasPasswordEnv) {
    if ([string]::IsNullOrWhiteSpace($PasswordEnv)) {
        [Console]::Error.WriteLine("ERROR: -PasswordEnv requires a non-empty environment variable name.")
        exit 1
    }
    Write-Host "INFO: Reading SSH password from environment variable '$PasswordEnv'. SSH keys (-IdentityFile) are preferred."
    $resolvedPassword = [Environment]::GetEnvironmentVariable($PasswordEnv)
    if ([string]::IsNullOrEmpty($resolvedPassword)) {
        [Console]::Error.WriteLine("ERROR: Environment variable '$PasswordEnv' is unset or empty.")
        exit 1
    }
    $usePasswordBridge = $true
    $authSummary = "Environment variable '$PasswordEnv' (bridged via PENGVIN_SSH_PASS; secret=[REDACTED])"
}
elseif ($hasPromptPassword) {
    $usePasswordBridge = $true
    $authSummary = "Secure interactive prompt (Read-Host -AsSecureString -> PENGVIN_SSH_PASS; secret=[REDACTED])"
}

$wslSource = Convert-ToWslPath -Path $Source
$wslIdentityFile = $null
if ($hasIdentity) {
    $wslIdentityFile = Convert-ToWslPath -Path $IdentityFile
    $authSummary = "SSH identity key '$wslIdentityFile'"
}

$wslLogDir = $null
if (-not [string]::IsNullOrWhiteSpace($LogDir)) {
    $wslLogDir = Convert-ToWslPath -Path $LogDir
}

$wslScriptDir = Convert-ToWslPath -Path $PSScriptRoot
$wslTransferScript = "$wslScriptDir/transfer-files.sh"

# Build argument list for transfer-files.sh (never placing secrets on argv)
$bashArgs = New-Object System.Collections.Generic.List[string]
[void]$bashArgs.Add($wslTransferScript)
[void]$bashArgs.Add("--source")
[void]$bashArgs.Add($wslSource)
[void]$bashArgs.Add("--dest")
[void]$bashArgs.Add($Dest)
[void]$bashArgs.Add("--host")
[void]$bashArgs.Add($HostAddress)
[void]$bashArgs.Add("--user")
[void]$bashArgs.Add($User)
[void]$bashArgs.Add("--port")
[void]$bashArgs.Add([string]$Port)
[void]$bashArgs.Add("--session")
[void]$bashArgs.Add($Session)

if (-not [string]::IsNullOrWhiteSpace($wslIdentityFile)) {
    [void]$bashArgs.Add("--identity")
    [void]$bashArgs.Add($wslIdentityFile)
}

if ($usePasswordBridge) {
    [void]$bashArgs.Add("--password-env")
    [void]$bashArgs.Add("PENGVIN_SSH_PASS")
}

if (-not [string]::IsNullOrWhiteSpace($wslLogDir)) {
    [void]$bashArgs.Add("--log-dir")
    [void]$bashArgs.Add($wslLogDir)
}

if ($DryRun) {
    [void]$bashArgs.Add("--dry-run")
}

$posixCmdParts = @("bash") + ($bashArgs | ForEach-Object { ConvertTo-PosixSingleQuoted -Value $_ })
$posixCmd = $posixCmdParts -join " "

if ($DryRun) {
    $effectiveLogDir = if (-not [string]::IsNullOrWhiteSpace($wslLogDir)) { $wslLogDir } else { '${XDG_STATE_HOME:-$HOME/.local/state}/steamos-pengvin-transfer' }
    Write-Output "=== DRY RUN: transfer-files.ps1 (Optional Resumable File Transfer) ==="
    Write-Output "Source (WSL)      : $wslSource"
    Write-Output "Dest (verbatim)   : $Dest"
    Write-Output "Target            : $User@${HostAddress}:$Port"
    Write-Output "tmux Session      : $Session"
    Write-Output "LogDir (WSL)      : $effectiveLogDir"
    if (-not [string]::IsNullOrWhiteSpace($wslIdentityFile)) {
        Write-Output "IdentityFile (WSL): $wslIdentityFile"
    }
    Write-Output "Auth              : $authSummary"
    if ($usePasswordBridge) {
        Write-Output "WSLENV Bridge     : PENGVIN_SSH_PASS=[REDACTED] via WSLENV=PENGVIN_SSH_PASS/u (preserved & restored)"
    }
    Write-Output "Planned WSL Call  : wsl.exe -- bash -lc $(ConvertTo-WindowsArgvToken -Value $posixCmd)"
    Write-Output "Planned Transfer Steps:"
    Write-Output "  1. Detached tmux: tmux new-session -d -s '$Session' <runner> ; set-option -t '$Session' remain-on-exit on"
    Write-Output "  2. Resumable rsync: rsync -avh --progress --partial -e 'ssh -p $Port -o ServerAliveInterval=30 -o ServerAliveCountMax=6' '$wslSource' '$User@${HostAddress}:<escaped-dest>'"
    Write-Output "  3. Status & log: write EXIT_CODE to '$effectiveLogDir/${Session}.exit_code' and stream '$effectiveLogDir/${Session}.log'"
    Write-Output "  4. Verification: local vs remote find -type f | wc -l, du -sb / apparent byte sum, and rsync -avhn --itemize-changes"
    exit 0
}

# Live execution pre-flight
if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) {
    [Console]::Error.WriteLine("ERROR: wsl.exe was not found. Install WSL2 on Windows 10/11 (run 'wsl --install') with bash, openssh-client, rsync, and tmux installed.")
    exit 1
}

$localBashScript = Join-Path -Path $PSScriptRoot -ChildPath "transfer-files.sh"
if (-not (Test-Path -LiteralPath $localBashScript -PathType Leaf)) {
    [Console]::Error.WriteLine("ERROR: Transfer script not found at '$localBashScript'.")
    exit 1
}

if (-not $Source.StartsWith("/") -and $Source -notmatch '^(?:\\\\|//)(?:wsl\$|wsl\.localhost)') {
    if (-not (Test-Path -LiteralPath $Source)) {
        [Console]::Error.WriteLine("ERROR: Source path not found: '$Source'.")
        exit 1
    }
}

if (-not [string]::IsNullOrWhiteSpace($IdentityFile) -and -not $IdentityFile.StartsWith("/") -and $IdentityFile -notmatch '^(?:\\\\|//)(?:wsl\$|wsl\.localhost)') {
    if (-not (Test-Path -LiteralPath $IdentityFile -PathType Leaf)) {
        [Console]::Error.WriteLine("ERROR: Identity file not found: '$IdentityFile'.")
        exit 1
    }
}

if ($hasPromptPassword) {
    $securePass = Read-Host -Prompt "Enter SSH password for $User@$HostAddress" -AsSecureString
    $bstr = [IntPtr]::Zero
    try {
        $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($securePass)
        $resolvedPassword = [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
    }
    finally {
        if ($bstr -ne [IntPtr]::Zero) {
            [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
        }
    }
    if ([string]::IsNullOrEmpty($resolvedPassword)) {
        [Console]::Error.WriteLine("ERROR: No password entered at prompt.")
        exit 1
    }
}

$hadPrevWslEnv = Test-Path Env:WSLENV
$prevWslEnv = if ($hadPrevWslEnv) { $env:WSLENV } else { $null }
$hadPrevPassEnv = Test-Path Env:PENGVIN_SSH_PASS
$prevPassEnv = if ($hadPrevPassEnv) { $env:PENGVIN_SSH_PASS } else { $null }

try {
    if ($usePasswordBridge) {
        $env:PENGVIN_SSH_PASS = $resolvedPassword
        $resolvedPassword = $null

        if ([string]::IsNullOrWhiteSpace($prevWslEnv)) {
            $env:WSLENV = "PENGVIN_SSH_PASS/u"
        }
        else {
            $existingTokens = @($prevWslEnv -split ':' | Where-Object { $_ -and ($_ -notmatch '^PENGVIN_SSH_PASS(/|$)') })
            $env:WSLENV = (($existingTokens + @("PENGVIN_SSH_PASS/u")) -join ':')
        }
    }

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "wsl.exe"
    $psi.Arguments = (@("--", "bash", "-lc", $posixCmd) | ForEach-Object { ConvertTo-WindowsArgvToken -Value $_ }) -join " "
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $false
    $psi.RedirectStandardOutput = $false
    $psi.RedirectStandardError = $false

    $proc = [System.Diagnostics.Process]::Start($psi)
    $proc.WaitForExit()
    exit $proc.ExitCode
}
finally {
    $resolvedPassword = $null
    if ($hadPrevPassEnv) {
        $env:PENGVIN_SSH_PASS = $prevPassEnv
    }
    else {
        Remove-Item Env:PENGVIN_SSH_PASS -ErrorAction SilentlyContinue
    }

    if ($hadPrevWslEnv) {
        $env:WSLENV = $prevWslEnv
    }
    else {
        Remove-Item Env:WSLENV -ErrorAction SilentlyContinue
    }
}
