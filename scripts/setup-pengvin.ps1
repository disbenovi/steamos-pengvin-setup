<#
.SYNOPSIS
    Sets up PengVIn 0.3.0 and patched RADV Mesa (FSR 4) on a SteamOS / Steam Machine via WSL2.

.DESCRIPTION
    Windows PowerShell wrapper for scripts/setup-pengvin.sh that runs the standalone core
    PengVIn + SteamOS setup workflow without requiring file-transfer tools (no rsync or tmux).

    Prerequisites (Windows 10/11 + WSL2):
      - Windows 10 (version 2004+) or Windows 11 with WSL2 enabled (wsl --install).
      - A WSL2 Linux distribution (e.g., Ubuntu) with `bash` and `openssh-client` installed.
      - Optional: `sshpass` inside WSL2 ONLY if using automated password authentication
        (-Password, -PasswordEnv, or -PromptPassword). SSH keys (-IdentityFile) or native
        interactive SSH prompts are strongly preferred.

    Authentication Precedence & Security:
      1. SSH keys / agent (-IdentityFile or default ~/.ssh/* inside WSL2) [Preferred]
      2. Interactive SSH prompt or -PromptPassword (Read-Host -AsSecureString)
      3. Environment variable (-PasswordEnv <VAR>)
      4. Explicit CLI password (-Password <PASS>) [Emits security warning]

    WARNING: Avoid passing passwords via -Password on the command line (visible in process
    listings, shell history, and logs) and never commit credentials to git.

.PARAMETER GameDir
    Required. Path to the user-owned game directory on the Steam Machine (kept verbatim as a
    remote SteamOS Linux path, e.g., "/home/deck/Games/My Game"). Supports spaces and quotes.

.PARAMETER HostAddress
    Steam Machine IP address or hostname (aliases: -SteamIp, -Ip). Required unless -Local is set.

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

.PARAMETER PengvinBin
    Path to the PengVIn 0.3.0 binary on the target Steam Machine (kept verbatim as a Linux path).

.PARAMETER Profile
    Optional PengVIn profile name (passed as run -p <Profile> in verification and Steam summary).

.PARAMETER SkipMesa
    Skip Distrobox creation and patched RADV Mesa build/reconfigure steps.

.PARAMETER Local
    Execute setup locally inside the WSL environment (mutually exclusive with -HostAddress).

.PARAMETER DryRun
    Validate parameters natively in PowerShell, emit applicable security warnings, and print the
    planned WSL/setup actions with secrets masked as [REDACTED], without requiring wsl.exe.

.PARAMETER Help
    Display this help and usage summary and exit.

.EXAMPLE
    .\scripts\setup-pengvin.ps1 -HostAddress 192.0.2.10 -GameDir "/home/deck/Games/My Game" -IdentityFile "$env:USERPROFILE\.ssh\id_ed25519"

.EXAMPLE
    .\scripts\setup-pengvin.ps1 -SteamIp "<STEAM_MACHINE_IP>" -User deck -GameDir "/home/deck/Games/Example Game" -PromptPassword

.EXAMPLE
    .\scripts\setup-pengvin.ps1 -HostAddress 192.0.2.10 -GameDir "/home/deck/Games/My Game" -Profile main -DryRun
#>
[CmdletBinding()]
param(
    [string]$GameDir,

    [Alias("SteamIp", "Ip")]
    [string]$HostAddress,

    [string]$User = "deck",

    [int]$Port = 22,

    [Alias("Key")]
    [string]$IdentityFile,

    [string]$Password,

    [string]$PasswordEnv,

    [switch]$PromptPassword,

    [string]$PengvinBin,

    [string]$Profile,

    [switch]$SkipMesa,

    [switch]$Local,

    [switch]$DryRun,

    [switch]$Help
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Show-Usage {
    @"
setup-pengvin.ps1 - Core SteamOS + PengVIn 0.3.0 + Patched RADV Mesa Setup (Windows / WSL2)

USAGE:
  .\scripts\setup-pengvin.ps1 -GameDir <PATH> (-HostAddress <HOST_OR_IP> | -Local) [OPTIONS]

PREREQUISITES (Windows 10/11 + WSL2):
  - Windows 10 (2004+) or Windows 11 with WSL2 enabled (wsl --install)
  - A WSL2 Linux distro with: bash, openssh-client
  - Optional: sshpass in WSL2 (ONLY if using -Password, -PasswordEnv, or -PromptPassword)
  - Note: Core setup is completely standalone and does NOT require rsync or tmux.

PARAMETERS:
  -GameDir <PATH>           Required. Remote SteamOS path to user-owned game directory.
  -HostAddress <HOST>       Steam Machine IP or hostname (aliases: -SteamIp, -Ip).
  -Local                    Run against the local host inside WSL (mutually exclusive with -HostAddress).
  -User <USER>              SSH username (default: deck).
  -Port <PORT>              SSH port, 1..65535 (default: 22).
  -IdentityFile <PATH>      SSH private key path (alias: -Key; Windows/UNC paths translated).
  -Password <PASS>          Explicit SSH password (NOT RECOMMENDED; emits security warning).
  -PasswordEnv <VAR>        Windows env var name holding SSH password.
  -PromptPassword           Prompt securely via Read-Host -AsSecureString.
  -PengvinBin <PATH>        Remote path to PengVIn 0.3.0 binary (optional).
  -Profile <NAME>           Optional PengVIn profile name.
  -SkipMesa                 Skip Distrobox + patched RADV Mesa build/reconfigure steps.
  -DryRun                   Validate args and print planned steps ([REDACTED] secrets); no wsl.exe needed.
  -Help                     Show this help message and exit.

AUTHENTICATION PRECEDENCE & SECURITY:
  1. SSH Keys / Agent (-IdentityFile or ~/.ssh/* in WSL2) [Preferred]
  2. Interactive SSH prompt or -PromptPassword
  3. Environment variable (-PasswordEnv <VAR>)
  4. Explicit CLI password (-Password <PASS>) [Emits warning]

  WARNING: Never pass passwords on the CLI in shared/logged environments and never commit
  credentials or private keys to git.

EXAMPLES:
  .\scripts\setup-pengvin.ps1 -HostAddress 192.0.2.10 -GameDir "/home/deck/Games/My Game" -IdentityFile "C:\Users\gamer\.ssh\id_ed25519"
  .\scripts\setup-pengvin.ps1 -SteamIp "<STEAM_MACHINE_IP>" -GameDir "/home/deck/Games/Example Game" -PromptPassword
  .\scripts\setup-pengvin.ps1 -HostAddress 192.0.2.10 -GameDir "/home/deck/Games/My Game" -DryRun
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

# Validate core required parameters
if ([string]::IsNullOrWhiteSpace($GameDir)) {
    [Console]::Error.WriteLine("ERROR: Missing required parameter: -GameDir <PATH>. Run with -Help for usage.")
    exit 1
}

if ($Local -and -not [string]::IsNullOrWhiteSpace($HostAddress)) {
    [Console]::Error.WriteLine("ERROR: Conflicting parameters: -Local and -HostAddress cannot be used together.")
    exit 1
}

if (-not $Local -and [string]::IsNullOrWhiteSpace($HostAddress)) {
    [Console]::Error.WriteLine("ERROR: Missing target: specify -HostAddress <HOST_OR_IP> (or -Local for local WSL execution).")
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
    Write-Warning "Passing a password via -Password on the CLI exposes it in process listings, shell history, and logs. Prefer SSH keys (-IdentityFile) or interactive prompts (-PromptPassword / native ssh prompt), and never commit credentials to git."
}

$resolvedPassword = $null
$usePasswordBridge = $false
$authSummary = "SSH key / agent or interactive SSH prompt"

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

$wslIdentityFile = $null
if ($hasIdentity) {
    $wslIdentityFile = Convert-ToWslPath -Path $IdentityFile
    $authSummary = "SSH identity key '$wslIdentityFile'"
}

$wslScriptDir = Convert-ToWslPath -Path $PSScriptRoot
$wslSetupScript = "$wslScriptDir/setup-pengvin.sh"

# Build argument list for setup-pengvin.sh (never placing secrets on argv)
$bashArgs = New-Object System.Collections.Generic.List[string]
[void]$bashArgs.Add($wslSetupScript)
[void]$bashArgs.Add("--game-dir")
[void]$bashArgs.Add($GameDir)

if ($Local) {
    [void]$bashArgs.Add("--local")
}
else {
    [void]$bashArgs.Add("--host")
    [void]$bashArgs.Add($HostAddress)
    [void]$bashArgs.Add("--user")
    [void]$bashArgs.Add($User)
    [void]$bashArgs.Add("--port")
    [void]$bashArgs.Add([string]$Port)
}

if (-not [string]::IsNullOrWhiteSpace($wslIdentityFile)) {
    [void]$bashArgs.Add("--identity")
    [void]$bashArgs.Add($wslIdentityFile)
}

if ($usePasswordBridge) {
    [void]$bashArgs.Add("--password-env")
    [void]$bashArgs.Add("PENGVIN_SSH_PASS")
}

if (-not [string]::IsNullOrWhiteSpace($PengvinBin)) {
    [void]$bashArgs.Add("--pengvin-bin")
    [void]$bashArgs.Add($PengvinBin)
}

if (-not [string]::IsNullOrWhiteSpace($Profile)) {
    [void]$bashArgs.Add("--profile")
    [void]$bashArgs.Add($Profile)
}

if ($SkipMesa) {
    [void]$bashArgs.Add("--skip-mesa")
}

if ($DryRun) {
    [void]$bashArgs.Add("--dry-run")
}

$posixCmdParts = @("bash") + ($bashArgs | ForEach-Object { ConvertTo-PosixSingleQuoted -Value $_ })
$posixCmd = $posixCmdParts -join " "

if ($DryRun) {
    Write-Output "=== DRY RUN: setup-pengvin.ps1 (Core PengVIn + SteamOS Setup) ==="
    Write-Output "Target mode       : $(if ($Local) { 'Local WSL host' } else { "Remote SSH ($User@${HostAddress}:$Port)" })"
    Write-Output "GameDir (verbatim): $GameDir"
    if (-not [string]::IsNullOrWhiteSpace($wslIdentityFile)) {
        Write-Output "IdentityFile (WSL): $wslIdentityFile"
    }
    if (-not [string]::IsNullOrWhiteSpace($PengvinBin)) {
        Write-Output "PengvinBin        : $PengvinBin"
    }
    if (-not [string]::IsNullOrWhiteSpace($Profile)) {
        Write-Output "Profile           : $Profile"
    }
    Write-Output "SkipMesa          : $SkipMesa"
    Write-Output "Auth              : $authSummary"
    if ($usePasswordBridge) {
        Write-Output "WSLENV Bridge     : PENGVIN_SSH_PASS=[REDACTED] via WSLENV=PENGVIN_SSH_PASS/u (preserved & restored)"
    }
    Write-Output "Planned WSL Call  : wsl.exe -- bash -lc $(ConvertTo-WindowsArgvToken -Value $posixCmd)"
    Write-Output "Planned Core Steps:"
    Write-Output "  1. Pre-flight: disk space (df -h `$HOME) and SSH reachability check"
    Write-Output "  2. PengVIn 0.3.0: glibc >= 2.39, AVX2, chmod +x, ldd, pengvin install, safe ~/.config/PengVIn/config.toml"
    if (-not $SkipMesa) {
        Write-Output "  3. Distrobox + Patched RADV Mesa 26.3.1 (FSR 4): archlinux box, build deps, pengvin setup, meson -Ddisplay-info=disabled reconfigure/build/install"
    }
    else {
        Write-Output "  3. Distrobox + Patched RADV Mesa: SKIPPED (-SkipMesa)"
    }
    Write-Output "  4. Host verification: ldd libvulkan_radeon.so, vulkaninfo --summary (if present), pengvin run --dry-run"
    Write-Output "  5. Steam / Game Mode summary (including LD_PRELOAD=`"`" %command% and unset LD_PRELOAD)"
    exit 0
}

# Live execution pre-flight
if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) {
    [Console]::Error.WriteLine("ERROR: wsl.exe was not found. Install WSL2 on Windows 10/11 (run 'wsl --install') with bash and openssh-client installed.")
    exit 1
}

$localBashScript = Join-Path -Path $PSScriptRoot -ChildPath "setup-pengvin.sh"
if (-not (Test-Path -LiteralPath $localBashScript -PathType Leaf)) {
    [Console]::Error.WriteLine("ERROR: Core setup script not found at '$localBashScript'.")
    exit 1
}

if (-not [string]::IsNullOrWhiteSpace($IdentityFile) -and -not $IdentityFile.StartsWith("/") -and $IdentityFile -notmatch '^(?:\\\\|//)(?:wsl\$|wsl\.localhost)') {
    if (-not (Test-Path -LiteralPath $IdentityFile -PathType Leaf)) {
        [Console]::Error.WriteLine("ERROR: Identity file not found: '$IdentityFile'.")
        exit 1
    }
}

if ($hasPromptPassword) {
    $promptTarget = if ($Local) { "local sudo/SSH" } else { "$User@$HostAddress" }
    $securePass = Read-Host -Prompt "Enter SSH password for $promptTarget" -AsSecureString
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
