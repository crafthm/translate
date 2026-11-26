<#
.SYNOPSIS
    Installs the /translate command for Claude Code on Windows.

.DESCRIPTION
    Native PowerShell counterpart of install.sh. It copies the translation
    backend to %USERPROFILE%\.claude\scripts\claude-translate\translate.sh,
    renders commands\translate.md with a per-machine random heredoc delimiter,
    and smoke-tests the script through Git Bash (the bash Claude Code uses on
    Windows).

    The installed command runs `bash "$HOME/..."`, so Git for Windows must be
    available at runtime. No elevated privileges are needed.

.PARAMETER Project
    Install the command into .\.claude\commands instead of the user-level
    directory. The script itself stays in the shared (global) location.

.PARAMETER Uninstall
    Remove the installed command and script.

.PARAMETER Purge
    With -Uninstall, also delete the translation cache.

.PARAMETER Help
    Show usage.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\install.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\install.ps1 -Project

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\install.ps1 -Uninstall -Purge

.NOTES
    Environment overrides: CLAUDE_COMMANDS_DIR, CLAUDE_TRANSLATE_DIR,
    TRANSLATE_CACHE_DIR.
#>
[CmdletBinding()]
param(
    [switch]$Project,
    [switch]$Uninstall,
    [switch]$Purge,
    [switch]$Help
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

# Literal placeholder as it appears in the command template. Single-quoted so
# PowerShell does not expand $HOME.
$DefaultScriptRef = '$HOME/.claude/scripts/claude-translate/translate.sh'
$DefaultDelim = '__CLAUDE_TRANSLATE_EOF_a91f__'

function Show-Usage {
    @"
Usage: powershell -File install.ps1 [-Project] [-Uninstall [-Purge]] [-Help]

  (default)      install the /translate command globally
                 (%USERPROFILE%\.claude\commands\translate.md)
                 and the script at
                 (%USERPROFILE%\.claude\scripts\claude-translate\translate.sh)
  -Project       install the command into .\.claude\commands
                 (the script stays global)
  -Uninstall     remove the installed command and script
  -Purge         with -Uninstall, also delete the translation cache
  -Help          show this help

Each install generates a random heredoc delimiter for the command template and
rewrites the script path. CRLF is stripped while copying.

Requirements: Git for Windows (bash) at runtime; jq or python3 for the
api/google/azure backends.

Environment overrides: CLAUDE_COMMANDS_DIR, CLAUDE_TRANSLATE_DIR,
                       TRANSLATE_CACHE_DIR
"@
}

function Write-Utf8NoBom {
    param([string]$Path, [string]$Text)
    $normalized = $Text.Replace("`r`n", "`n").Replace("`r", "`n")
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $normalized, $encoding)
}

function Read-LfText {
    param([string]$Path)
    $text = [System.IO.File]::ReadAllText($Path)
    return $text.Replace("`r`n", "`n").Replace("`r", "`n")
}

function ConvertTo-BashPath {
    # C:\Users\me\x -> /c/Users/me/x; POSIX paths pass through.
    param([string]$Path)
    if ($Path -match '^([A-Za-z]):[\\/](.*)$') {
        $drive = $Matches[1].ToLowerInvariant()
        $rest = $Matches[2] -replace '\\', '/'
        return "/$drive/$rest"
    }
    if ($Path -match '^\\\\') {
        # UNC share: \\server\share -> //server/share
        return ($Path -replace '\\', '/')
    }
    return ($Path -replace '\\', '/')
}

function Get-NormalizedPath {
    param([string]$Path)
    $p = $Path -replace '\\', '/'
    $p = $p -replace '/+', '/'
    return $p.TrimEnd('/').ToLowerInvariant()
}

function Find-Bash {
    $candidates = @()
    $cmd = Get-Command bash.exe -ErrorAction SilentlyContinue
    if ($cmd) { $candidates += $cmd.Source }
    $programFiles = $env:ProgramFiles
    if ($programFiles) {
        $candidates += (Join-Path $programFiles 'Git\bin\bash.exe')
        $candidates += (Join-Path $programFiles 'Git\usr\bin\bash.exe')
    }
    $programFilesX86 = ${env:ProgramFiles(x86)}
    if ($programFilesX86) {
        $candidates += (Join-Path $programFilesX86 'Git\bin\bash.exe')
    }
    if ($env:LOCALAPPDATA) {
        $candidates += (Join-Path $env:LOCALAPPDATA 'Programs\Git\bin\bash.exe')
    }
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) { return $candidate }
    }
    return $null
}

function Random-Hex {
    $bytes = New-Object byte[] 8
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    return -join ($bytes | ForEach-Object { $_.ToString('x2') })
}

function Test-BashCommand {
    param([string]$Name)
    if (-not $script:Bash) { return $false }
    & $script:Bash -c "command -v $Name >/dev/null 2>&1" 2>$null | Out-Null
    return ($LASTEXITCODE -eq 0)
}

if ($Help) {
    Show-Usage
    exit 0
}

if ($Purge -and -not $Uninstall) {
    [Console]::Error.WriteLine('Error: -Purge can only be used with -Uninstall')
    exit 2
}

$Root = $PSScriptRoot
if (-not $Root) { $Root = Split-Path -Parent $MyInvocation.MyCommand.Path }
$script:Bash = $null

$homeDir = $HOME
if (-not $homeDir) { $homeDir = $env:USERPROFILE }
if (-not $homeDir) {
    [Console]::Error.WriteLine('Error: cannot determine the user home directory')
    exit 1
}
$defaultScripts = Join-Path $homeDir '.claude\scripts\claude-translate'

$CommandsDir = $env:CLAUDE_COMMANDS_DIR
if (-not $CommandsDir) { $CommandsDir = Join-Path $homeDir '.claude\commands' }
$ScriptsDir = $env:CLAUDE_TRANSLATE_DIR
if (-not $ScriptsDir) { $ScriptsDir = $defaultScripts }

$CacheDir = $env:TRANSLATE_CACHE_DIR
if (-not $CacheDir) {
    if ($env:XDG_CACHE_HOME) {
        $CacheDir = Join-Path $env:XDG_CACHE_HOME 'claude-translate'
    } else {
        $CacheDir = Join-Path $homeDir '.cache\claude-translate'
    }
}

if ($Project) {
    $CommandsDir = Join-Path (Get-Location).Path '.claude\commands'
}
$CommandFile = Join-Path $CommandsDir 'translate.md'
$ScriptFile = Join-Path $ScriptsDir 'translate.sh'

if ($Uninstall) {
    if (Test-Path -LiteralPath $CommandFile) {
        Remove-Item -LiteralPath $CommandFile -Force
    }
    $removedScript = $false
    # A project install shares the global script; leave it in place.
    if (-not $Project -and (Test-Path -LiteralPath $ScriptsDir)) {
        Remove-Item -LiteralPath $ScriptsDir -Recurse -Force
        $removedScript = $true
    }
    Write-Host 'uninstalled /translate'
    Write-Host "  command: $CommandFile"
    if ($Project) {
        Write-Host "  script : kept ($ScriptsDir; shared install)"
    } elseif ($removedScript) {
        Write-Host "  script : removed ($ScriptsDir)"
    }
    if ($Purge) {
        if (Test-Path -LiteralPath $CacheDir) {
            Remove-Item -LiteralPath $CacheDir -Recurse -Force -ErrorAction SilentlyContinue
            Write-Host "  cache  : removed ($CacheDir)"
        } else {
            Write-Host "  cache  : already absent ($CacheDir)"
        }
    }
    exit 0
}

# The rendered path ends up inside a double-quoted bash command in the
# template, so shell-special characters must be refused rather than escaped.
$isDefault = ((Get-NormalizedPath $ScriptsDir) -eq (Get-NormalizedPath $defaultScripts))
if ($isDefault) {
    $RenderedPath = $DefaultScriptRef
} else {
    $RenderedPath = (ConvertTo-BashPath $ScriptsDir) + '/translate.sh'
    $bad = @(@('"', '$', '`', "`n") | Where-Object { $RenderedPath.Contains($_) })
    if ($bad.Count -gt 0) {
        [Console]::Error.WriteLine("Error: unsupported script directory: $ScriptsDir (shell-special characters)")
        exit 2
    }
}

$delim = '__CLAUDE_TRANSLATE_EOF_' + (Random-Hex) + '__'

New-Item -ItemType Directory -Force -Path $CommandsDir | Out-Null
New-Item -ItemType Directory -Force -Path $ScriptsDir | Out-Null

$sourceScript = Join-Path (Join-Path $Root 'scripts') 'translate.sh'
$sawCrlf = (Read-LfText $sourceScript) -ne [System.IO.File]::ReadAllText($sourceScript)
Write-Utf8NoBom -Path $ScriptFile -Text (Read-LfText $sourceScript)

$templatePath = Join-Path (Join-Path $Root 'commands') 'translate.md'
$template = Read-LfText $templatePath
if (-not $isDefault) {
    $template = $template.Replace($DefaultScriptRef, $RenderedPath)
}
$template = $template.Replace($DefaultDelim, $delim)
Write-Utf8NoBom -Path $CommandFile -Text $template

if (-not $template.Contains($delim) -or -not $template.Contains($RenderedPath)) {
    [Console]::Error.WriteLine('install: template rendering failed')
    exit 1
}
if ($template.Contains("`r")) {
    [Console]::Error.WriteLine("install: CRLF survived rendering in $CommandFile")
    exit 1
}

Write-Host 'installed /translate'
Write-Host "  command: $CommandFile"
Write-Host "  script : $ScriptFile"
Write-Host "  heredoc: $delim"
if ($sawCrlf) {
    Write-Host '  note   : stripped CRLF line endings from the source (core.autocrlf?)'
}

$script:Bash = Find-Bash
if ($script:Bash) {
    # bash needs a POSIX path (/c/Users/...), not C:\Users\...
    $bashScriptPath = ConvertTo-BashPath $ScriptFile
    $out = & $script:Bash '-c' 'printf %s "" | bash "$1"' 'install-self-check' $bashScriptPath 2>$null
    $text = ($out | Out-String)
    if ($text -match '(?m)^TRANSLATE_EMPTY') {
        Write-Host '  self-check: ok'
    } else {
        Write-Host '  self-check: FAILED (script did not return TRANSLATE_EMPTY on empty input)'
        exit 1
    }
} else {
    Write-Host '  self-check: skipped (Git Bash not found)'
    Write-Host '  warn: /translate needs Git for Windows (bash) at runtime' -ForegroundColor Yellow
}

$hashOk = (Test-BashCommand 'sha256sum') -or (Test-BashCommand 'shasum') -or (Test-BashCommand 'openssl')
if (-not $hashOk) {
    Write-Host '  warn: no sha256sum/shasum/openssl in bash; the cache and the amazon backend are disabled' -ForegroundColor Yellow
}
if (-not ((Test-BashCommand 'jq') -or (Test-BashCommand 'python3') -or (Test-BashCommand 'python'))) {
    Write-Host '  warn: neither jq nor python3 found; the api/google/azure backends need one' -ForegroundColor Yellow
}

@'

Next steps:
  1. Restart the Claude Code session (or start a new one) so the command is picked up.
  2. Try:  /translate 帮我重构这个函数的错误处理
  3. If translation fails, run with TRANSLATE_DEBUG=1 to see backend diagnostics
     (inside Git Bash):
       TRANSLATE_DEBUG=1 bash "$HOME/.claude/scripts/claude-translate/translate.sh" 你好
'@ | Write-Host
