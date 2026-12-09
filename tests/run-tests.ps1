# Automated tests for bin/claude-profile.ps1 (docs/requirements.md, section 4, method T),
# in the same way as tests/run-tests.sh: a temporary HOME and a replacement "claude".
# The real claude, ~/.claude, ~/.claude.json, and the credentials are never used.
#
#   pwsh -NoProfile -File tests/run-tests.ps1                 (macOS, Linux, Windows)
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\run-tests.ps1   (Windows PowerShell 5.1)
#
# The tool runs in a new process of the same PowerShell as this script. Set
# CLAUDE_PROFILE_TEST_SHELL to the path of another PowerShell to test that one
# (for example powershell.exe from pwsh).
# On Windows, the tests need the right to create symbolic links (Developer Mode
# or an elevated shell), because link mode needs it.

$ErrorActionPreference = 'Continue'
$OnWindows = ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT)
$Utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$Sep = [IO.Path]::PathSeparator
$KO = [string][char]0xD55C + [char]0xAE00   # two Korean letters (the file stays ASCII for Windows PowerShell 5.1)

$SelfDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ProjectDir = Split-Path -Parent $SelfDir
$Tool = [IO.Path]::Combine($ProjectDir, 'bin', 'claude-profile.ps1')
$PsExe = $env:CLAUDE_PROFILE_TEST_SHELL
if (-not $PsExe) { $PsExe = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName }
$OrigPath = $env:PATH
$OrigEnv = @{}
foreach ($v in @('HOME', 'USERPROFILE', 'PATH', 'CLAUDE_PROFILE_HOME', 'CLAUDE_PROFILE_BASE', 'CLAUDE_PROFILE_BIN', 'CLAUDE_CONFIG_DIR',
        'ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN', 'CLAUDE_CODE_OAUTH_TOKEN', 'STUB_LOG', 'XDG_CACHE_HOME', 'XDG_DATA_HOME', 'XDG_CONFIG_HOME')) {
    $OrigEnv[$v] = [Environment]::GetEnvironmentVariable($v)
}

# ------------------------------------------------------------ small helpers

function P { return [IO.Path]::Combine([string[]]$args) }
function Attr([string]$p) { try { return [IO.File]::GetAttributes($p) } catch { return $null } }
function Exists([string]$p) { return ($null -ne (Attr $p)) }
function IsLink([string]$p) { $a = Attr $p; return ($null -ne $a -and (($a -band [IO.FileAttributes]::ReparsePoint) -ne 0)) }
function IsDir([string]$p) { return [IO.Directory]::Exists($p) }
function IsFile([string]$p) { return [IO.File]::Exists($p) }
function SetEnv([string]$n, $v) {
    # [NullString]::Value removes the variable; PowerShell would pass $null as "".
    if ($null -eq $v) { [Environment]::SetEnvironmentVariable($n, [NullString]::Value) } else { [Environment]::SetEnvironmentVariable($n, [string]$v) }
}
function WF([string]$p, [string]$text) { [IO.File]::WriteAllText($p, $text, $Utf8NoBom) }
function RF([string]$p) { if (IsFile $p) { return [IO.File]::ReadAllText($p).Replace("`r`n", "`n").TrimEnd("`n") } return $null }
function MkDirs { foreach ($d in $args) { [void][IO.Directory]::CreateDirectory([string]$d) } }
function JS([string]$s) { return '"' + $s.Replace('\', '\\').Replace('"', '\"') + '"' }
function Has([string]$text, [string]$frag) { return ($null -ne $text -and $text.Contains($frag)) }
function LsA([string]$d) {
    if (-not (IsDir $d)) { return '' }
    $n = @([IO.Directory]::GetFileSystemEntries($d) | ForEach-Object { [IO.Path]::GetFileName($_) })
    [Array]::Sort($n, [StringComparer]::Ordinal)
    return ($n -join "`n")
}

function ReadLink([string]$p) {
    if (-not (IsLink $p)) { return $null }
    $fi = [IO.FileInfo]::new($p)
    if ($fi.PSObject.Properties['LinkTarget']) { $t = $fi.LinkTarget }
    else { $t = @((Get-Item -LiteralPath $p -Force).Target)[0] }
    if ($t -and $t.StartsWith('\??\')) { $t = $t.Substring(4) }
    return $t
}

function RealPath([string]$p) {
    if (-not $OnWindows) {
        $r = & (Get-Command realpath -CommandType Application | Select-Object -First 1).Source $p 2>$null
        if ($LASTEXITCODE -ne 0) { return $null }
        return $r
    }
    $item = Get-Item -LiteralPath $p -Force
    if (IsLink $p) {
        $t = $item.ResolveLinkTarget($true)
        return $t.FullName
    }
    return $item.FullName
}

# A symbolic link for test setup (dir: a directory link).
function NewLink([string]$path, [string]$target, [bool]$dir) {
    if (-not $OnWindows) {
        & ln -s $target $path
        return
    }
    if ($dir) { $null = cmd /c mklink /D "$path" "$target" 2>&1 } else { $null = cmd /c mklink "$path" "$target" 2>&1 }
    if (-not (IsLink $path)) { throw "cannot create the test link $path" }
}

function NewJunction([string]$path, [string]$target) {
    $null = cmd /c mklink /J "$path" "$target" 2>&1
    if (-not (IsLink $path)) { throw "cannot create the test junction $path" }
}

# Delete a test tree without following links.
function RmTree([string]$p) {
    $a = Attr $p
    if ($null -eq $a) { return }
    $isDir = (($a -band [IO.FileAttributes]::Directory) -ne 0)
    if (($a -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        if ($isDir -and $OnWindows) { [IO.Directory]::Delete($p, $false) } else { [IO.File]::Delete($p) }
        return
    }
    if ($isDir) {
        foreach ($c in [IO.DirectoryInfo]::new($p).GetFileSystemInfos()) { RmTree $c.FullName }
        [IO.Directory]::Delete($p, $false)
    } else {
        if (($a -band [IO.FileAttributes]::ReadOnly) -ne 0) { [IO.File]::SetAttributes($p, [IO.FileAttributes]::Normal) }
        [IO.File]::Delete($p)
    }
}

$Sha = [Security.Cryptography.SHA256]::Create()
function FileSum([string]$p) { return [BitConverter]::ToString($Sha.ComputeHash([IO.File]::ReadAllBytes($p))) }

function TreeSum([string]$root) {
    $lines = [System.Collections.Generic.List[string]]::new()
    $walk = {
        param([string]$dir, [string]$rel)
        foreach ($c in [IO.DirectoryInfo]::new($dir).GetFileSystemInfos()) {
            $r = "$rel/$($c.Name)"
            if (IsLink $c.FullName) { $lines.Add("L $r $(ReadLink $c.FullName)") }
            elseif (($c.Attributes -band [IO.FileAttributes]::Directory) -ne 0) { $lines.Add("D $r"); & $walk $c.FullName $r }
            else { $lines.Add("F $r $(FileSum $c.FullName)") }
        }
    }
    if (IsDir $root) { & $walk $root '.' }
    $arr = $lines.ToArray()
    [Array]::Sort($arr, [StringComparer]::Ordinal)
    return ($arr -join "`n")
}

function FindName([string]$root, [string]$name) {
    if (-not (IsDir $root)) { return @() }
    $found = @()
    foreach ($c in [IO.DirectoryInfo]::new($root).GetFileSystemInfos()) {
        if ($c.Name -ceq $name) { $found += $c.FullName }
        if (-not (IsLink $c.FullName) -and (($c.Attributes -band [IO.FileAttributes]::Directory) -ne 0)) { $found += @(FindName $c.FullName $name) }
    }
    return $found
}

function ModeOf([string]$p) { return [Convert]::ToString([int][IO.File]::GetUnixFileMode($p), 8) }
$CanCheckMode = (-not $OnWindows) -and ($null -ne [IO.File].GetMethod('GetUnixFileMode', [type[]]@([string])))

function HasBom([string]$p) {
    $b = [IO.File]::ReadAllBytes($p)
    return ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF)
}

# ------------------------------------------------------------ results

$script:Pass = 0
$script:Fail = 0
function Res([string]$id, [string]$desc, $cond) {
    if ($cond) { $script:Pass++; [Console]::Out.WriteLine("ok $id $desc") }
    else { $script:Fail++; [Console]::Out.WriteLine("not ok $id $desc") }
}
function Skip([string]$id, [string]$desc) { [Console]::Out.WriteLine("skip $id $desc") }

# ------------------------------------------------------------ temporary directory

$tmpBase = [IO.Path]::GetTempPath()
$T = [IO.Path]::Combine($tmpBase, 'claude-profile-test.' + [Guid]::NewGuid().ToString('N').Substring(0, 10))
[void][IO.Directory]::CreateDirectory($T)
if (-not $OnWindows) { $T = (& /bin/sh -c 'cd "$1" && pwd -P' sh $T) } else { $T = (Get-Item -LiteralPath $T).FullName }
if ($T -notmatch 'claude-profile-test\.[0-9a-f]{10}$') {
    [Console]::Error.WriteLine("unexpected temporary directory: $T")
    exit 1
}

function Restore-Environment {
    foreach ($k in $OrigEnv.Keys) { SetEnv $k $OrigEnv[$k] }
}

try {

    # From here on, HOME is inside the temporary directory.
    SetEnv 'HOME' (P $T 'home0')
    SetEnv 'USERPROFILE' (P $T 'home0')
    MkDirs (P $T 'home0')
    foreach ($v in @('CLAUDE_CONFIG_DIR', 'ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN', 'CLAUDE_CODE_OAUTH_TOKEN')) { SetEnv $v $null }

    $IO = P $T 'io'
    $StubBin = P $T 'stubbin'
    $CpWrap = P $T 'cpwrap'
    MkDirs $IO $StubBin $CpWrap
    # pwsh writes below $HOME/.cache and $HOME/.local/share on Unix; keep that out of the test HOME directories.
    if (-not $OnWindows) {
        SetEnv 'XDG_CACHE_HOME' (P $T 'xdg-cache')
        SetEnv 'XDG_DATA_HOME' (P $T 'xdg-data')
        SetEnv 'XDG_CONFIG_HOME' (P $T 'xdg-config')
    }

    # -------------------------------------------------------- replacement claude
    if (-not $OnWindows) {
        WF (P $StubBin 'claude') @'
#!/bin/bash
cfg=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
{
  printf 'CALL'
  for a in "$@"; do printf ' [%s]' "$a"; done
  printf '\n'
  if [ -n "${CLAUDE_CONFIG_DIR+x}" ]; then
    printf 'ENV CLAUDE_CONFIG_DIR=%s\n' "$CLAUDE_CONFIG_DIR"
  else
    printf 'ENV CLAUDE_CONFIG_DIR=<unset>\n'
  fi
  printf 'HOME=%s\n' "$HOME"
} >>"${STUB_LOG:?}"
probe() {
  local l=0 d=0
  if [ -n "${STUB_PROBE_LAUNCHER:-}" ] && [ -e "$STUB_PROBE_LAUNCHER" ]; then l=1; fi
  if [ -n "${STUB_PROBE_DIR:-}" ] && [ -e "$STUB_PROBE_DIR" ]; then d=1; fi
  printf 'PROBE launcher=%s dir=%s\n' "$l" "$d" >>"$STUB_LOG"
}
case "${1:-} ${2:-}" in
  "auth login")
    probe
    if [ "${STUB_LOGIN_FAIL:-}" = 1 ]; then exit 4; fi
    mkdir -p "$cfg"
    : >"$cfg/.stub-login"
    exit 0
    ;;
  "auth logout")
    probe
    rm -f "$cfg/.stub-login"
    if [ "${STUB_LOGOUT_FAIL:-}" = 1 ]; then exit 3; fi
    exit 0
    ;;
  "auth status")
    if [ "${STUB_STATUS_GARBAGE:-}" = 1 ]; then
      echo "this is not json"
      exit 0
    fi
    if [ -e "$cfg/.stub-login" ]; then
      echo '{"loggedIn":true,"email":"user@example.com","subscriptionType":"team"}'
      exit 0
    fi
    echo '{"loggedIn":false}'
    exit 1
    ;;
  "mcp add-json")
    in=$(cat)
    printf 'STDIN %s\n' "$in" >>"$STUB_LOG"
    if [ "${STUB_MCP_FAIL:-}" = 1 ]; then exit 5; fi
    exit 0
    ;;
esac
exit 0
'@
        & chmod 0755 (P $StubBin 'claude')

        # A replacement cp: CP_MODE=fail fails; CP_MODE=partial leaves an incomplete copy and fails.
        WF (P $CpWrap 'cp') @'
#!/bin/bash
echo "$*" >>"${CP_LOG:-/dev/null}"
last="${!#}"
if [ "${CP_MODE:-}" = partial ]; then
  mkdir -p "$last"
  : >"$last/partial"
  echo "cp: forced failure" >&2
  exit 1
fi
if [ "${CP_MODE:-}" = fail ]; then
  echo "cp: forced failure" >&2
  exit 1
fi
exec /bin/cp "$@"
'@
        & chmod 0755 (P $CpWrap 'cp')
    } else {
        WF (P $StubBin 'claude-stub.ps1') @'
$log = $env:STUB_LOG
if ($null -ne $env:CLAUDE_CONFIG_DIR) { $cfg = $env:CLAUDE_CONFIG_DIR } else { $cfg = [IO.Path]::Combine($env:USERPROFILE, '.claude') }
$line = 'CALL' + (-join @($args | ForEach-Object { " [$_]" }))
if ($null -ne $env:CLAUDE_CONFIG_DIR) { $e = "ENV CLAUDE_CONFIG_DIR=$($env:CLAUDE_CONFIG_DIR)" } else { $e = 'ENV CLAUDE_CONFIG_DIR=<unset>' }
[IO.File]::AppendAllText($log, "$line`n$e`nHOME=$($env:USERPROFILE)`n")
function Probe {
    $l = 0; $d = 0
    if ($env:STUB_PROBE_LAUNCHER -and [IO.File]::Exists($env:STUB_PROBE_LAUNCHER)) { $l = 1 }
    if ($env:STUB_PROBE_DIR -and [IO.Directory]::Exists($env:STUB_PROBE_DIR)) { $d = 1 }
    [IO.File]::AppendAllText($log, "PROBE launcher=$l dir=$d`n")
}
$k = "$($args[0]) $($args[1])"
if ($k -ceq 'auth login') {
    Probe
    if ($env:STUB_LOGIN_FAIL -eq '1') { exit 4 }
    [void][IO.Directory]::CreateDirectory($cfg)
    [IO.File]::WriteAllText([IO.Path]::Combine($cfg, '.stub-login'), '')
    exit 0
}
if ($k -ceq 'auth logout') {
    Probe
    $f = [IO.Path]::Combine($cfg, '.stub-login')
    if ([IO.File]::Exists($f)) { [IO.File]::Delete($f) }
    if ($env:STUB_LOGOUT_FAIL -eq '1') { exit 3 }
    exit 0
}
if ($k -ceq 'auth status') {
    if ($env:STUB_STATUS_GARBAGE -eq '1') { [Console]::Out.WriteLine('this is not json'); exit 0 }
    if ([IO.File]::Exists([IO.Path]::Combine($cfg, '.stub-login'))) {
        [Console]::Out.WriteLine('{"loggedIn":true,"email":"user@example.com","subscriptionType":"team"}')
        exit 0
    }
    [Console]::Out.WriteLine('{"loggedIn":false}')
    exit 1
}
if ($k -ceq 'mcp add-json') {
    $in = [Console]::In.ReadToEnd().TrimEnd("`r", "`n")
    [IO.File]::AppendAllText($log, "STDIN $in`n")
    if ($env:STUB_MCP_FAIL -eq '1') { exit 5 }
    exit 0
}
exit 0
'@
        WF (P $StubBin 'claude.cmd') ("@echo off`r`n`"$PsExe`" -NoProfile -ExecutionPolicy Bypass -File `"%~dp0claude-stub.ps1`" %*`r`nexit /b %ERRORLEVEL%`r`n")
        # A replacement robocopy: CP_MODE=fail fails; CP_MODE=partial leaves an incomplete copy and fails.
        WF (P $CpWrap 'robocopy.cmd') ("@echo off`r`n" +
            "if `"%CP_LOG%`"==`"`" goto run`r`n" +
            "echo %* >> `"%CP_LOG%`"`r`n" +
            ":run`r`n" +
            "if `"%CP_MODE%`"==`"partial`" (mkdir `"%~2`" 2>nul & echo x> `"%~2\partial`" & exit /b 16)`r`n" +
            "if `"%CP_MODE%`"==`"fail`" exit /b 16`r`n" +
            "`"%SystemRoot%\System32\robocopy.exe`" %*`r`n" +
            "exit /b %ERRORLEVEL%`r`n")
    }

    SetEnv 'PATH' ($StubBin + $Sep + $OrigPath)
    $found = Get-Command claude -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $found -or -not (Has $found.Source $StubBin)) {
        [Console]::Error.WriteLine('the replacement claude is not first on PATH; stopping')
        exit 1
    }

    # A PATH without claude (FR-005).
    $TbNoClaude = P $T 'tb-noclaude'
    MkDirs $TbNoClaude

    # On Windows, link mode needs the right to create symbolic links.
    if ($OnWindows) {
        $probeT = P $T 'probe-target.txt'
        WF $probeT 'x'
        $probeL = P $T 'probe-link.txt'
        $null = cmd /c mklink "$probeL" "$probeT" 2>&1
        if (-not (IsLink $probeL)) {
            [Console]::Error.WriteLine('These tests need the right to create symbolic links on Windows (Developer Mode or an elevated shell), because link mode needs it.')
            exit 1
        }
        RmTree $probeL
    }

    # -------------------------------------------------------- tool calls

    $script:RC = 0
    $script:OUT = ''
    $script:ERR = ''

    function Quote-Arg([string]$a) {
        if ($a -eq '') { return '""' }
        if ($a -notmatch '[\s"]') { return $a }
        $r = [regex]::Replace($a, '(\\*)"', { param($m) $m.Groups[1].Value + $m.Groups[1].Value + '\"' })
        $r = [regex]::Replace($r, '(\\+)$', { param($m) $m.Groups[1].Value + $m.Groups[1].Value })
        return '"' + $r + '"'
    }

    # Run the tool: -E environment overrides (a $null value removes the variable), -In standard input.
    function Invoke-Tool {
        param([hashtable]$E = @{}, [string]$In = '', [string[]]$A = @())
        $saved = @{}
        foreach ($k in $E.Keys) { $saved[$k] = [Environment]::GetEnvironmentVariable($k); SetEnv $k $E[$k] }
        try {
            $all = @('-NoProfile', '-NonInteractive')
            if ($OnWindows) { $all += @('-ExecutionPolicy', 'Bypass') }
            $all += @('-File', $Tool) + $A
            $psi = [Diagnostics.ProcessStartInfo]::new($PsExe)
            if ($psi.PSObject.Properties['ArgumentList']) {
                foreach ($x in $all) { $psi.ArgumentList.Add($x) }
            } else {
                $psi.Arguments = (($all | ForEach-Object { Quote-Arg $_ }) -join ' ')
            }
            $psi.UseShellExecute = $false
            $psi.RedirectStandardInput = $true
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $psi.StandardOutputEncoding = $Utf8NoBom
            $psi.StandardErrorEncoding = $Utf8NoBom
            $p = [Diagnostics.Process]::Start($psi)
            $o = $p.StandardOutput.ReadToEndAsync()
            $e2 = $p.StandardError.ReadToEndAsync()
            if ($In) { $p.StandardInput.Write($In) }
            $p.StandardInput.Close()
            $p.WaitForExit()
            $script:RC = $p.ExitCode
            $script:OUT = $o.Result.Replace("`r`n", "`n").TrimEnd("`n")
            $script:ERR = $e2.Result.Replace("`r`n", "`n").TrimEnd("`n")
        } finally {
            foreach ($k in $saved.Keys) { SetEnv $k $saved[$k] }
        }
    }
    function tool { Invoke-Tool -A ([string[]]$args) }
    function toolE([hashtable]$envs) { Invoke-Tool -E $envs -A ([string[]]$args) }
    function toolIn([string]$text) { Invoke-Tool -In ($text + "`n") -A ([string[]]$args) }
    function Lines { return (($args | ForEach-Object { "$_" }) -join "`n") }

    function StubLines([string]$prefix) {
        $f = $env:STUB_LOG
        if (-not (IsFile $f)) { return '' }
        return ((@([IO.File]::ReadAllLines($f)) | Where-Object { $_.StartsWith($prefix) }) -join "`n")
    }
    function Calls { return (StubLines 'CALL') }
    function EnvLines { return (StubLines 'ENV') }
    function ClearLog { WF $env:STUB_LOG '' }
    function CountLines([string]$text, [string]$frag) { return @(($text -split "`n") | Where-Object { $_ -and $_.Contains($frag) }).Count }
    function MGet([string]$metaFile, [string]$key) {
        if (-not (IsFile $metaFile)) { return $null }
        foreach ($l in [IO.File]::ReadAllLines($metaFile)) { if ($l.StartsWith("$key=")) { return $l.Substring($key.Length + 1) } }
        return $null
    }
    function Meta([string]$name, [string]$key) { return (MGet (P $ROOT $name '.claude-profile' 'meta') $key) }
    function L([string]$name) { return (P $BIN "claude-$name.cmd") }

    $script:NEnv = 0
    function NewEnv {
        $script:NEnv++
        $script:E = P $T "e$($script:NEnv)"
        $h = P $script:E 'home'
        MkDirs $h (P $script:E 'bin')
        SetEnv 'HOME' $h
        SetEnv 'USERPROFILE' $h
        SetEnv 'CLAUDE_PROFILE_HOME' (P $script:E 'profiles')
        SetEnv 'CLAUDE_PROFILE_BASE' (P $h '.claude')
        SetEnv 'CLAUDE_PROFILE_BIN' (P $script:E 'bin')
        SetEnv 'STUB_LOG' (P $T "stub-$($script:NEnv).log")
        WF $env:STUB_LOG ''
        foreach ($v in @('STUB_LOGIN_FAIL', 'STUB_LOGOUT_FAIL', 'STUB_MCP_FAIL', 'STUB_STATUS_GARBAGE', 'STUB_PROBE_LAUNCHER', 'STUB_PROBE_DIR',
                'CP_MODE', 'CP_LOG', 'CLAUDE_CONFIG_DIR', 'ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN', 'CLAUDE_CODE_OAUTH_TOKEN')) { SetEnv $v $null }
        SetEnv 'PATH' ($StubBin + $Sep + $OrigPath)
        $script:HOMEDIR = $h
        $script:ROOT = $env:CLAUDE_PROFILE_HOME
        $script:BIN = $env:CLAUDE_PROFILE_BIN
        $script:BASE = $env:CLAUDE_PROFILE_BASE
    }

    $MCP_JSON = '{"projects":{"/example":{"history":[]}},"mcpServers":{"alpha":{"type":"stdio","command":"npx","args":["-y","pkg"],"env":{"TOKEN":"SECRET-VALUE-123"}},"beta":{"type":"http","url":"https://example.com/mcp"}}}'
    $MCP_ALPHA = '{"type":"stdio","command":"npx","args":["-y","pkg"],"env":{"TOKEN":"SECRET-VALUE-123"}}'
    $MCP_BETA = '{"type":"http","url":"https://example.com/mcp"}'
    $ACCOUNT_STATE = @('.claude.json', '.credentials.json', 'history.jsonl', 'remote-settings.json', 'policy-limits.json', 'projects', 'sessions', 'backups')

    # A base directory with setting items, plugins, and account state.
    function MkBase {
        $b = $env:CLAUDE_PROFILE_BASE
        MkDirs (P $b 'commands') (P $b 'skills' 's1') (P $b 'plugins' 'cache' 'p1') (P $b 'plugins' 'synced') (P $b 'plugins' '.trash') (P $b 'projects' 'p') (P $b 'sessions') (P $b 'backups')
        WF (P $b 'settings.json') "{`"model`":`"opus`"}`n"
        WF (P $b 'CLAUDE.md') "# memory`n"
        WF (P $b 'keybindings.json') "{}`n"
        WF (P $b 'commands' 'c.md') "cmd`n"
        WF (P $b 'skills' 's1' 'SKILL.md') "skill`n"
        $script:PFROM = RealPath (P $b 'plugins')
        WF (P $b 'plugins' 'installed_plugins.json') ('{"version":2,"plugins":{"p1@m":[{"installPath":' + (JS (P $script:PFROM 'cache' 'p1')) + ',"version":"1"}]}}' + "`n")
        WF (P $b 'plugins' 'known_marketplaces.json') ('{"m":{"installLocation":' + (JS (P $script:PFROM 'marketplaces' 'm')) + ',"source":{"source":"github"}}}' + "`n")
        WF (P $b 'plugins' 'cache' 'p1' 'file.txt') "payload`n"
        WF (P $b 'plugins' 'synced' 's.txt') "synced`n"
        WF (P $b 'plugins' '.trash' 't.txt') "trash`n"
        WF (P $b '.claude.json') "$MCP_JSON`n"
        WF (P $b '.credentials.json') "SECRET-STATE-1`n"
        WF (P $b 'history.jsonl') "h`n"
        WF (P $b 'remote-settings.json') "r`n"
        WF (P $b 'policy-limits.json') "p`n"
        WF (P $b 'projects' 'p' 'x') "x`n"
        WF (P $b 'sessions' 's') "s`n"
        WF (P $b 'backups' 'b') "b`n"
    }

    function JGet([string]$file, [scriptblock]$sel) {
        $o = [IO.File]::ReadAllText($file) | ConvertFrom-Json
        return (& $sel $o)
    }

    # ============================================================== FR-001

    NewEnv
    MkBase
    foreach ($n in @('a', 'work-1', 'a_b', '0x', 'abcdefghijklmnopqrstuvwxyz012345')) {
        tool add $n --empty --no-login
        Res FR-001 "valid name accepted: $n" ($RC -eq 0 -and (IsDir (P $ROOT $n)))
    }
    $before = (LsA $ROOT) + '|' + (LsA $BIN)
    foreach ($n in @('Work', '_a', 'a.b', 'a b', 'a/b', 'abcdefghijklmnopqrstuvwxyz0123456', '..', 'default', 'profile', "a`n")) {
        tool add $n --empty --no-login
        $after = (LsA $ROOT) + '|' + (LsA $BIN)
        Res FR-001 "invalid name refused with status 2 and no file: '$($n.Replace("`n", '\n'))'" ($RC -eq 2 -and $before -eq $after -and $ERR)
    }
    tool add y --from default --no-login
    Res FR-001 'default accepted as argument of --from' ($RC -eq 0)
    tool login default; $r1 = $RC
    tool logout default; $r2 = $RC
    tool run default; $r3 = $RC
    tool path default; $r4 = $RC
    Res FR-001 'default accepted for login, logout, run, path' ($r1 -eq 0 -and $r2 -eq 0 -and $r3 -eq 0 -and $r4 -eq 0)
    tool sync default; $r1 = $RC
    tool remove default --yes; $r2 = $RC
    Res FR-001 'default refused for sync and remove (status 2)' ($r1 -eq 2 -and $r2 -eq 2)
    tool path profile
    Res FR-001 "name 'profile' refused for path" ($RC -eq 2)

    # ============================================================== FR-002

    NewEnv
    tool add x --empty --no-login
    tool path x
    $p = $OUT
    Res FR-002 'environment variables replace the profile root and the launcher directory' ($p -eq (P $ROOT 'x') -and (IsDir (P $ROOT 'x')) -and (IsFile (L 'x')))
    MkBase
    tool path default
    Res FR-002 'CLAUDE_PROFILE_BASE replaces the base directory' ($OUT -eq $BASE)
    Res FR-002 'all paths of a test are below the temporary directory' ($p.StartsWith($T) -and $ROOT.StartsWith($T) -and $BIN.StartsWith($T))
    toolE @{ CLAUDE_PROFILE_HOME = $null; CLAUDE_PROFILE_BASE = $null; CLAUDE_PROFILE_BIN = $null } add d1 --empty --no-login
    Res FR-002 'defaults are HOME\.claude-profiles and HOME\.local\bin' ($RC -eq 0 -and (IsDir (P $HOMEDIR '.claude-profiles' 'd1')) -and (IsFile (P $HOMEDIR '.local' 'bin' 'claude-d1.cmd')))
    toolE @{ CLAUDE_PROFILE_HOME = ''; CLAUDE_PROFILE_BIN = ''; CLAUDE_PROFILE_BASE = $null } add d2 --empty --no-login
    $r1 = $RC
    toolE @{ CLAUDE_PROFILE_HOME = ''; CLAUDE_PROFILE_BIN = ''; CLAUDE_PROFILE_BASE = $null } path default
    Res FR-002 'an empty variable is treated as not set' ($r1 -eq 0 -and (IsDir (P $HOMEDIR '.claude-profiles' 'd2')) -and (IsFile (P $HOMEDIR '.local' 'bin' 'claude-d2.cmd')) -and $OUT -eq (P $HOMEDIR '.claude'))

    # ============================================================== FR-003

    NewEnv
    tool add x --empty --no-login
    $evil = P $T 'evil'
    ClearLog
    toolE @{ CLAUDE_CONFIG_DIR = $evil } run x a
    Res FR-003 'run sets CLAUDE_CONFIG_DIR to the profile directory; a caller value is ignored' ((EnvLines) -eq "ENV CLAUDE_CONFIG_DIR=$(P $ROOT 'x')")
    ClearLog
    toolE @{ CLAUDE_CONFIG_DIR = $evil } run default a
    Res FR-003 'default: variable removed when the base is HOME\.claude (caller value ignored)' ((EnvLines) -eq 'ENV CLAUDE_CONFIG_DIR=<unset>')
    ClearLog
    toolE @{ CLAUDE_PROFILE_BASE = (P $E 'otherbase'); CLAUDE_CONFIG_DIR = $evil } run default a
    Res FR-003 'default: variable set to the base directory when the base is not HOME\.claude' ((EnvLines) -eq "ENV CLAUDE_CONFIG_DIR=$(P $E 'otherbase')")
    ClearLog
    toolE @{ CLAUDE_CONFIG_DIR = $evil } login x
    toolE @{ CLAUDE_CONFIG_DIR = $evil } logout x
    toolE @{ CLAUDE_CONFIG_DIR = $evil } list
    $el = @((EnvLines) -split "`n")
    $bad = @($el | Where-Object { $_ -ne "ENV CLAUDE_CONFIG_DIR=$(P $ROOT 'x')" -and $_ -ne 'ENV CLAUDE_CONFIG_DIR=<unset>' }).Count
    $good = @($el | Where-Object { $_ -eq "ENV CLAUDE_CONFIG_DIR=$(P $ROOT 'x')" }).Count
    Res FR-003 'login, logout, list also use the profile directory' ($bad -eq 0 -and $good -ge 3)

    # ============================================================== FR-004

    function ExpectUsage([string]$d) {
        Invoke-Tool -A ([string[]]$args)
        Res FR-004 "usage error gives status 2, message on stderr: $d" ($RC -eq 2 -and $ERR -and -not $OUT)
    }
    NewEnv
    ExpectUsage 'unknown command' bogus
    ExpectUsage 'add without name' add
    ExpectUsage 'unknown option' add x --bogus
    ExpectUsage 'option in upper case' add x --LINK
    ExpectUsage 'missing option argument --from' add x --from
    ExpectUsage 'missing option argument --except' add x --except
    ExpectUsage 'missing option argument --email' add x --email
    ExpectUsage 'option argument that is an option' add x --from --copy
    ExpectUsage 'invalid name' add Bad
    ExpectUsage 'options that exclude each other' add x --link --copy
    ExpectUsage 'empty with --from' add x --empty --from default
    ExpectUsage 'empty with --except' add x --empty --except skills
    ExpectUsage 'unknown --except item' add x --except nosuch
    ExpectUsage 'sync without name' sync
    ExpectUsage 'sync unknown option' sync x --bogus
    ExpectUsage 'sync with --empty' sync x --empty
    ExpectUsage 'list with argument' list extra
    ExpectUsage 'login without name' login
    ExpectUsage 'logout without name' logout
    ExpectUsage 'run without name' run
    ExpectUsage 'path without name' path
    ExpectUsage 'path with two names' path a b
    ExpectUsage 'remove without name' remove
    ExpectUsage 'remove unknown option' remove x --bogus
    ExpectUsage 'login with a stray argument' login x y
    ExpectUsage 'help with an argument' help x
    tool path nosuch
    Res FR-004 'runtime failure gives status 1, message on stderr' ($RC -eq 1 -and $ERR -and -not $OUT)
    tool add x --empty --no-login
    Res FR-004 'success gives status 0' ($RC -eq 0)

    # ============================================================== FR-005

    NewEnv
    MkBase
    toolE @{ PATH = $TbNoClaude } add x --no-login
    Res FR-005 'PATH without claude: status 1, claude named, no file created' ($RC -eq 1 -and (Has $ERR 'claude') -and -not (Exists $ROOT) -and -not (LsA $BIN))
    foreach ($c in @('list', 'path default', 'login default', 'logout default', 'run default', 'sync x', 'remove x --yes', 'menu')) {
        Invoke-Tool -E @{ PATH = $TbNoClaude } -A ([string[]]($c -split ' '))
        Res FR-005 "command '$c' needs claude" ($RC -eq 1 -and (Has $ERR 'claude'))
    }
    toolE @{ PATH = $TbNoClaude } help; $r1 = $RC
    toolE @{ PATH = $TbNoClaude } version; $r2 = $RC
    Res FR-005 'help and version work without claude' ($r1 -eq 0 -and $r2 -eq 0)

    # ============================================================== FR-006

    foreach ($v in @('ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN', 'CLAUDE_CODE_OAUTH_TOKEN')) {
        NewEnv
        tool add x --empty --no-login
        SetEnv $v 'SECRET-VALUE-ENV'
        $ok = $true
        tool add y --empty --no-login
        if (-not (Has $ERR $v) -or (Has "$ERR$OUT" 'SECRET-VALUE-ENV')) { $ok = $false }
        foreach ($c in @('list', 'login x', 'run x')) {
            Invoke-Tool -A ([string[]]($c -split ' '))
            if (-not (Has $ERR $v) -or (Has "$ERR$OUT" 'SECRET-VALUE-ENV')) { $ok = $false }
        }
        SetEnv $v $null
        Res FR-006 "warning names $v and not its value (add, list, login, run)" $ok
    }
    NewEnv
    tool add x --empty --no-login
    tool list
    Res FR-006 'no warning when no override is set' (-not (Has $ERR 'warning'))
    NewEnv
    MkBase
    WF (P $BASE 'settings.json') '{"apiKeyHelper":"/bin/SECRET-VALUE-HELPER","env":{"ANTHROPIC_API_KEY":"SECRET-VALUE-KEY","ANTHROPIC_AUTH_TOKEN":"SECRET-VALUE-TOK","OTHER":"1"}}'
    tool add x --no-login
    Res FR-006 'add: warning for settings.json keys, names only' ($RC -eq 0 -and (Has $ERR 'apiKeyHelper') -and (Has $ERR 'ANTHROPIC_API_KEY') -and (Has $ERR 'ANTHROPIC_AUTH_TOKEN') -and -not (Has "$ERR$OUT" 'SECRET-VALUE'))
    tool sync x
    Res FR-006 'sync: warning for settings.json keys, names only' ($RC -eq 0 -and (Has $ERR 'apiKeyHelper') -and (Has $ERR 'ANTHROPIC_API_KEY') -and -not (Has "$ERR$OUT" 'SECRET-VALUE'))
    tool add z --no-login --except settings.json
    Res FR-006 'no settings warning when settings.json is not applied' (-not (Has $ERR 'apiKeyHelper'))
    tool add w --empty --no-login
    Res FR-006 'no settings warning in empty mode' (-not (Has $ERR 'apiKeyHelper'))
    WF (P $BASE 'settings.json') '{"apikeyhelper":"x","env":{"anthropic_api_key":"y"}}'
    tool add v --no-login
    Res FR-006 'key names are compared with case (no warning for other spellings)' ($RC -eq 0 -and -not (Has $ERR 'warning'))

    # ============================================================== FR-010 FR-019 NFR-008 NFR-010

    NewEnv
    MkBase
    toolE @{ STUB_PROBE_LAUNCHER = (L 'w') } add w --with-mcp --email user@example.com
    $exp = Lines 'CALL [mcp] [add-json] [--scope] [user] [alpha] [-]' 'CALL [mcp] [add-json] [--scope] [user] [beta] [-]' 'CALL [auth] [login] [--email] [user@example.com]'
    Res FR-010 'sequence of claude calls: mcp servers, then sign-in' ($RC -eq 0 -and (Calls) -eq $exp)
    Res FR-010 'resulting files: directory, metadata, links, plugins, launcher' ((IsDir (P $ROOT 'w')) -and (IsFile (P $ROOT 'w' '.claude-profile' 'meta')) -and (IsLink (P $ROOT 'w' 'settings.json')) -and (IsFile (L 'w')) -and (IsDir (P $ROOT 'w' 'plugins')))
    Res FR-010 'the launcher exists before the sign-in starts' (Has (StubLines 'PROBE') 'PROBE launcher=1')
    $u = @((EnvLines) -split "`n" | Sort-Object -Unique)
    Res FR-010 'all calls use the new profile directory' ($u.Count -eq 1 -and $u[0] -eq "ENV CLAUDE_CONFIG_DIR=$(P $ROOT 'w')")
    $hl = @((StubLines 'HOME=') -split "`n" | Sort-Object -Unique)
    Res NFR-008 'the tool runs with HOME set to the temporary directory; claude sees the same HOME' ($hl.Count -eq 1 -and $hl[0] -eq "HOME=$HOMEDIR" -and $HOMEDIR.StartsWith($T))
    Res NFR-010 'messages after add: launcher name and start command (English)' ((Has $OUT 'claude-w') -and (Has $OUT 'Start it with: claude-w'))
    $stdin = StubLines 'STDIN'
    Res FR-019 'one call per server, definition on standard input' ((CountLines (Calls) 'mcp') -eq 2 -and $stdin -eq (Lines "STDIN $MCP_ALPHA" "STDIN $MCP_BETA"))
    $fr019 = (Has $OUT 'alpha') -and (Has $OUT 'beta') -and -not (Has "$OUT$ERR" 'SECRET-VALUE-123') -and -not (Has "$OUT$ERR" 'https://example.com/mcp') -and -not (Has "$OUT$ERR" '"command"')
    Res FR-019 'names only in the output; no definition, no secret value' $fr019
    Res NFR-002 'a secret value of a test server definition is absent from the output' $fr019
    Res FR-019 'the definition reaches claude only on standard input; no other global key is copied' ((Has $stdin 'SECRET-VALUE-123') -and -not (Exists (P $ROOT 'w' '.claude.json')))
    ClearLog
    tool add nomcp --no-login
    Res FR-019 'without --with-mcp: no mcp call' ($RC -eq 0 -and (CountLines (Calls) 'mcp') -eq 0)
    # HOME fallback for the default source
    NewEnv
    MkBase
    RmTree (P $BASE '.claude.json')
    WF (P $HOMEDIR '.claude.json') "$MCP_JSON`n"
    tool add h1 --with-mcp --no-login
    Res FR-019 'default source: HOME\.claude.json is used when the base has no .claude.json' ($RC -eq 0 -and (CountLines (Calls) 'mcp') -eq 2)
    # a named profile as the source
    NewEnv
    MkBase
    tool add src --empty --no-login
    WF (P $ROOT 'src' '.claude.json') '{"mcpServers":{"gamma":{"type":"http","url":"https://example.com/g"}}}'
    ClearLog
    tool add m2 --from src --with-mcp --no-login
    Res FR-019 'named source: servers come from <profile>\.claude.json' ($RC -eq 0 -and (Calls) -eq 'CALL [mcp] [add-json] [--scope] [user] [gamma] [-]' -and (Has $OUT 'gamma'))
    ClearLog
    tool add m3 --empty --with-mcp --no-login
    Res FR-019 'empty mode with --with-mcp reads the default source' ($RC -eq 0 -and (CountLines (Calls) 'mcp') -eq 2)
    # formatting, order, non-ASCII, and keys that differ only in case stay as they are
    WF (P $ROOT 'src' '.claude.json') "{`n  `"projects`": {`"C:/a`": {}, `"c:/a`": {}},`n  `"mcpServers`": {`n    `"zeta`": { `"url`": `"https://example.com/z?a=1&b=<2>`", `"n`": 1.50, `"t`": `"2025-01-02T03:04:05.000Z`" },`n    `"Eta`": {`"name`": `"\u00e9t\u00e9 $KO`"}`n  }`n}`n"
    ClearLog
    tool add m4 --from src --with-mcp --no-login
    Res FR-019 'servers in sorted order; definitions compact with the original values' ($RC -eq 0 -and (Calls) -eq (Lines 'CALL [mcp] [add-json] [--scope] [user] [Eta] [-]' 'CALL [mcp] [add-json] [--scope] [user] [zeta] [-]') -and (StubLines 'STDIN') -eq (Lines ('STDIN {"name":"\u00e9t\u00e9 ' + $KO + '"}') 'STDIN {"url":"https://example.com/z?a=1&b=<2>","n":1.50,"t":"2025-01-02T03:04:05.000Z"}'))
    WF (P $ROOT 'src' '.claude.json') '{"mcpServers":{"bad":{"a":1,}}}'
    tool add m5 --from src --with-mcp --no-login
    Res FR-019 'invalid JSON in the global configuration file: status 1, nothing created' ($RC -eq 1 -and -not (Exists (P $ROOT 'm5')) -and -not (Exists (L 'm5')))

    # ============================================================== FR-011

    NewEnv
    MkBase
    tool add p --no-login
    $s1 = TreeSum $E
    tool add p --no-login
    Res FR-011 'profile directory exists: message, nothing changed' ($RC -eq 1 -and $ERR -and $s1 -eq (TreeSum $E))
    NewEnv
    MkBase
    WF (L 'f') "@echo off`r`necho mine`r`n"
    $s1 = TreeSum $E
    tool add f --no-login
    Res FR-011 'foreign launcher: message, nothing changed' ($RC -eq 1 -and $ERR -and $s1 -eq (TreeSum $E) -and -not (Exists $ROOT))
    Res FR-020 'a foreign file at the launcher path is not replaced' ((RF (L 'f')) -eq "@echo off`necho mine")
    tool add stale --empty --no-login
    RmTree (P $ROOT 'stale')
    tool add stale --empty --no-login
    Res FR-011 'a launcher of this tool at the launcher path is accepted' ($RC -eq 0 -and (IsDir (P $ROOT 'stale')))
    foreach ($spec in @('add q --link --copy', 'add q --empty --from default', 'add q --empty --except skills', 'add q --except nosuch', 'add q --from nosuch', 'add Bad')) {
        $s1 = TreeSum $E
        Invoke-Tool -A ([string[]](($spec -split ' ') + '--no-login'))
        Res FR-011 "false precondition ($spec): message, nothing changed" (($RC -eq 2 -or $RC -eq 1) -and $ERR -and $s1 -eq (TreeSum $E))
    }
    RmTree $BASE
    tool add q --no-login
    Res FR-011 'missing source directory: message, nothing created' ($RC -eq 1 -and -not (Exists (P $ROOT 'q')))
    tool add q --empty --no-login
    Res FR-011 'empty mode needs no source' ($RC -eq 0)
    $s1 = TreeSum $E
    ClearLog
    tool add q2 --email user@example.com --no-login
    Res FR-011 '--email together with --no-login: status 2, message, nothing changed' ($RC -eq 2 -and $ERR -and $s1 -eq (TreeSum $E) -and -not (Calls))
    tool add q3 --empty --except none --no-login; $r1 = $RC
    tool add q4 --empty --except 'none,plugins' --no-login
    Res FR-011 '--empty with --except none is a usage error' ($r1 -eq 2 -and $RC -eq 2 -and -not (Exists (P $ROOT 'q3')) -and -not (Exists (P $ROOT 'q4')))

    # ============================================================== FR-012 FR-018 NFR-003

    NewEnv
    MkBase
    MkDirs (P $E 'real-skills' 'rs')
    WF (P $E 'real-skills' 'rs' 'SKILL.md') "real`n"
    RmTree (P $BASE 'skills')
    NewLink (P $BASE 'skills') (P $E 'real-skills') $true
    WF (P $E 'real-claude.md') "real claude md`n"
    NewLink (P $E 'lnk1') (P $E 'real-claude.md') $false
    RmTree (P $BASE 'CLAUDE.md')
    NewLink (P $BASE 'CLAUDE.md') (P $E 'lnk1') $false
    $sumBefore = TreeSum $BASE
    $jsonBefore = FileSum (P $BASE '.claude.json')
    tool add l1 --no-login
    $ok = ($RC -eq 0)
    foreach ($item in @('settings.json', 'CLAUDE.md', 'keybindings.json', 'commands', 'skills')) {
        $tgt = ReadLink (P $ROOT 'l1' $item)
        if (-not $tgt -or $tgt -ne (RealPath (P $BASE $item)) -or (IsLink $tgt)) { $ok = $false }
    }
    Res FR-012 'links point to real paths (links in the source are resolved, no chain)' $ok
    Res FR-012 'a source item that is a link gives a link to the final target' ((ReadLink (P $ROOT 'l1' 'skills')) -eq (P $E 'real-skills') -and (ReadLink (P $ROOT 'l1' 'CLAUDE.md')) -eq (P $E 'real-claude.md'))
    Res FR-012 'items that the source does not have are absent' (-not (Exists (P $ROOT 'l1' 'agents')) -and -not (Exists (P $ROOT 'l1' 'rules')) -and -not (Exists (P $ROOT 'l1' 'themes')))
    Res FR-012 'plugins is never a link' ((IsDir (P $ROOT 'l1' 'plugins')) -and -not (IsLink (P $ROOT 'l1' 'plugins')))
    $ok = $true
    foreach ($a in $ACCOUNT_STATE) { if (Exists (P $ROOT 'l1' $a)) { $ok = $false } }
    Res FR-018 'account state entries of the source are absent from the profile (link mode)' $ok
    tool add c1 --copy --no-login
    $ok = $true
    foreach ($a in $ACCOUNT_STATE) { if (Exists (P $ROOT 'c1' $a)) { $ok = $false } }
    Res FR-018 'account state entries of the source are absent from the profile (copy mode)' $ok
    tool remove l1 --yes; $r1 = $RC
    tool remove c1 --yes; $r2 = $RC
    Res NFR-003 'checksums of the source are unchanged after add (link, copy) and remove' ($r1 -eq 0 -and $r2 -eq 0 -and $sumBefore -eq (TreeSum $BASE) -and $jsonBefore -eq (FileSum (P $BASE '.claude.json')))
    Res FR-052 'the source files stay after the removal of a link-mode profile' ((IsFile (P $E 'real-skills' 'rs' 'SKILL.md')) -and (IsFile (P $E 'real-claude.md')) -and $sumBefore -eq (TreeSum $BASE))

    # ============================================================== FR-013

    tool add c2 --copy --no-login
    $ok = ($RC -eq 0)
    foreach ($item in @('settings.json', 'CLAUDE.md', 'keybindings.json', 'commands', 'skills')) {
        if (-not (Exists (P $ROOT 'c2' $item)) -or (IsLink (P $ROOT 'c2' $item))) { $ok = $false }
    }
    if ((RF (P $ROOT 'c2' 'CLAUDE.md')) -ne 'real claude md') { $ok = $false }
    if (-not (IsDir (P $ROOT 'c2' 'skills' 'rs')) -or (IsLink (P $ROOT 'c2' 'skills'))) { $ok = $false }
    Res FR-013 'copies are not links; a source item that is a link is copied as file or directory' $ok
    $sumBefore = TreeSum $BASE
    $sumReal = FileSum (P $E 'real-claude.md')
    [IO.File]::AppendAllText((P $ROOT 'c2' 'settings.json'), "changed`n")
    [IO.File]::AppendAllText((P $ROOT 'c2' 'CLAUDE.md'), "changed`n")
    WF (P $ROOT 'c2' 'skills' 'rs' 'new.txt') "new`n"
    Res FR-013 'a change of the copy does not change the source' ($sumBefore -eq (TreeSum $BASE) -and $sumReal -eq (FileSum (P $E 'real-claude.md')) -and -not (Exists (P $E 'real-skills' 'rs' 'new.txt')))
    toolE @{ PATH = ($CpWrap + $Sep + $env:PATH); CP_MODE = 'partial' } add c3 --copy --no-login
    Res FR-013 'a failed copy: the incomplete copy is deleted, nothing is left (no clone step on Windows)' ($RC -eq 1 -and -not (Exists (P $ROOT 'c3')) -and @(FindName $ROOT 'partial').Count -eq 0 -and -not (Exists (L 'c3')))

    NewEnv
    MkBase
    MkDirs (P $E 'outside')
    WF (P $E 'outside' 'o.txt') "out`n"
    NewLink (P $BASE 'skills' 'x') (P $E 'outside') $true
    tool add il --copy --no-login
    Res FR-013 'a symbolic link inside a source directory stays a link with the same target in the copy' ($RC -eq 0 -and (IsDir (P $ROOT 'il' 'skills')) -and -not (IsLink (P $ROOT 'il' 'skills')) -and (IsLink (P $ROOT 'il' 'skills' 'x')) -and (ReadLink (P $ROOT 'il' 'skills' 'x')) -eq (P $E 'outside'))

    # ============================================================== FR-014

    NewEnv
    MkBase
    tool add e --empty --no-login
    Res FR-014 'no setting item and no plugins in the profile' ($RC -eq 0 -and (LsA (P $ROOT 'e')) -eq '.claude-profile')
    Res FR-014 'empty mode is recorded' ((Meta 'e' 'mode') -eq 'empty')

    # ============================================================== FR-015

    NewEnv
    MkBase
    $sumBefore = TreeSum (P $BASE 'plugins')
    foreach ($mode in @('link', 'copy')) {
        tool add "p$mode" "--$mode" --no-login
        $pd = P $ROOT "p$mode" 'plugins'
        Res FR-015 "plugins is a directory, not a link ($mode mode)" ((IsDir $pd) -and -not (IsLink $pd) -and (IsFile (P $pd 'cache' 'p1' 'file.txt')))
        Res FR-015 "synced and .trash are absent ($mode mode)" (-not (Exists (P $pd 'synced')) -and -not (Exists (P $pd '.trash')))
        $ok = $true
        foreach ($f in @('installed_plugins.json', 'known_marketplaces.json')) {
            $txt = [IO.File]::ReadAllText((P $pd $f))
            if ($txt.Contains($PFROM.Replace('\', '\\'))) { $ok = $false }
            if (-not $txt.Contains($pd.Replace('\', '\\'))) { $ok = $false }
            if (HasBom (P $pd $f)) { $ok = $false }
        }
        if ((JGet (P $pd 'installed_plugins.json') { $args[0].plugins.'p1@m'[0].installPath }) -ne (P $pd 'cache' 'p1')) { $ok = $false }
        if ((JGet (P $pd 'installed_plugins.json') { $args[0].version }) -ne 2) { $ok = $false }
        if ((JGet (P $pd 'known_marketplaces.json') { $args[0].m.installLocation }) -ne (P $pd 'marketplaces' 'm')) { $ok = $false }
        if ((JGet (P $pd 'known_marketplaces.json') { $args[0].m.source.source }) -ne 'github') { $ok = $false }
        Res FR-015 "no path of the source remains in the two JSON files; the rest is unchanged, no BOM ($mode mode)" $ok
    }
    Res FR-015 'the source plugins directory is unchanged' ($sumBefore -eq (TreeSum (P $BASE 'plugins')) -and (IsDir (P $BASE 'plugins' 'synced')))
    tool add noplug --except plugins --no-login
    Res FR-015 '--except plugins leaves out the plugin item' (-not (Exists (P $ROOT 'noplug' 'plugins')) -and (IsLink (P $ROOT 'noplug' 'settings.json')))

    # FR-015 (round 2): exact path match, both forms of the source path
    NewEnv
    MkBase
    [IO.Directory]::Move($BASE, (P $E 'realbase'))
    NewLink (P $E 'linkbase') (P $E 'realbase') $true
    SetEnv 'CLAUDE_PROFILE_BASE' (P $E 'linkbase')
    $BASE = $env:CLAUDE_PROFILE_BASE
    $REAL = RealPath (P $E 'realbase' 'plugins')
    $LOGI = P $E 'linkbase' 'plugins'
    $ds = [IO.Path]::DirectorySeparatorChar
    $ij0 = '{"a":' + (JS $REAL) + ',"b":' + (JS "$REAL${ds}x${ds}y") + ',"c":' + (JS "${REAL}2${ds}x") + ',"d":' + (JS $LOGI) + ',"e":' + (JS "$LOGI${ds}z") +
    ',"f":[' + (JS $REAL) + ',{"g":' + (JS "$LOGI${ds}w") + '}],"h":' + (JS "$LOGI-other") + ',"n":1}'
    if ($OnWindows) {
        $ij0 = $ij0.TrimEnd('}') + ',"i":' + (JS ($REAL.ToUpperInvariant().Replace('\', '/') + '/q')) + ',"j":' + (JS ($LOGI.ToLowerInvariant())) + '}'
    }
    WF (P $E 'realbase' 'plugins' 'installed_plugins.json') "$ij0`n"
    WF (P $E 'realbase' 'plugins' 'known_marketplaces.json') ('{"m":{"installLocation":' + (JS "$REAL${ds}marketplaces${ds}m") + ',"alt":' + (JS "$LOGI${ds}marketplaces${ds}m") + '}}' + "`n")
    tool add pl --copy --no-login
    $pd = P $ROOT 'pl' 'plugins'
    $ij = P $pd 'installed_plugins.json'
    $o = [IO.File]::ReadAllText($ij) | ConvertFrom-Json
    Res FR-015 'a value equal to the source plugins path (real or logical) becomes the profile path' ($RC -eq 0 -and $o.a -eq $pd -and $o.d -eq $pd)
    Res FR-015 'values that start with the source path and a separator are rewritten (nested too)' ($o.b -eq "$pd${ds}x${ds}y" -and $o.e -eq "$pd${ds}z" -and $o.f[0] -eq $pd -and $o.f[1].g -eq "$pd${ds}w" -and $o.n -eq 1)
    Res FR-015 'a value that only shares the prefix stays unchanged' ($o.c -eq "${REAL}2${ds}x" -and $o.h -eq "$LOGI-other")
    # The number of string values that are, or start with, one of the source paths.
    function LeftPaths([string]$file, [string[]]$prefixes) {
        $n = 0
        foreach ($m in [regex]::Matches([IO.File]::ReadAllText($file), '"((?:[^"\\]|\\.)*)"')) {
            $v = $m.Groups[1].Value.Replace('\\', '\')
            foreach ($a in $prefixes) { if ($v -ceq $a -or $v.StartsWith($a + $ds)) { $n++ } }
        }
        return $n
    }
    $km = [IO.File]::ReadAllText((P $pd 'known_marketplaces.json')) | ConvertFrom-Json
    Res FR-015 'base reached through a symbolic link: no value of either form remains' ($km.m.installLocation -eq "$pd${ds}marketplaces${ds}m" -and $km.m.alt -eq "$pd${ds}marketplaces${ds}m" -and (LeftPaths $ij @($REAL, $LOGI)) -eq 0 -and (LeftPaths (P $pd 'known_marketplaces.json') @($REAL, $LOGI)) -eq 0)
    if ($OnWindows) {
        Res FR-015 'Windows: the comparison ignores case and accepts / as a separator' ($o.i -eq "$pd/q" -and $o.j -eq $pd)
    }
    # The text outside the replaced values stays byte for byte.
    $fmt = "{`n  `"version`" : 2,`n  `"when`": `"2025-01-02T03:04:05.000Z`", `"t`": `"\u00e9 $KO <&>`",`n  `"p`": [ " + (JS "$REAL${ds}cache") + ", 1.50, true, null ]`n}`n"
    WF (P $E 'realbase' 'plugins' 'installed_plugins.json') $fmt
    tool add pf --copy --no-login
    $want = $fmt.Replace((JS "$REAL${ds}cache"), (JS (P $ROOT 'pf' 'plugins' 'cache')))
    Res FR-015 'the rest of the JSON text stays unchanged (spaces, dates, numbers, escapes)' ($RC -eq 0 -and [IO.File]::ReadAllText((P $ROOT 'pf' 'plugins' 'installed_plugins.json')) -ceq $want)
    WF (P $E 'realbase' 'plugins' 'installed_plugins.json') '{"a": [1, 2'
    tool add pg --copy --no-login
    Res FR-015 'an invalid JSON file stops the add (status 1, nothing left)' ($RC -eq 1 -and (Has $ERR 'installed_plugins.json') -and -not (Exists (P $ROOT 'pg')))

    # ============================================================== FR-016

    NewEnv
    MkBase
    tool add a --no-login
    tool add b --from a --no-login
    Res FR-016 '--from another profile, link mode (target is the real path of the final file)' ($RC -eq 0 -and (ReadLink (P $ROOT 'b' 'settings.json')) -eq (RealPath (P $BASE 'settings.json')) -and (Meta 'b' 'source') -eq 'a')
    Res FR-016 'plugins of the other profile are copied with paths of the new profile' ((IsDir (P $ROOT 'b' 'plugins')) -and (JGet (P $ROOT 'b' 'plugins' 'installed_plugins.json') { $args[0].plugins.'p1@m'[0].installPath }) -eq (P $ROOT 'b' 'plugins' 'cache' 'p1'))
    tool add c --from a --copy --no-login
    Res FR-016 '--from another profile, copy mode' ($RC -eq 0 -and -not (IsLink (P $ROOT 'c' 'settings.json')) -and (RF (P $ROOT 'c' 'settings.json')) -eq (RF (P $BASE 'settings.json')) -and (Meta 'c' 'source') -eq 'a')
    tool add d --no-login
    Res FR-016 'the default source is default' ((Meta 'd' 'source') -eq 'default')
    tool add e --from nosuch --no-login
    Res FR-016 'a source that does not exist is refused' ($RC -eq 1 -and -not (Exists (P $ROOT 'e')))

    # ============================================================== FR-017

    NewEnv
    MkBase
    tool add x --except 'settings.json,skills,plugins' --no-login
    Res FR-017 'excluded items are absent (link mode)' ($RC -eq 0 -and -not (Exists (P $ROOT 'x' 'settings.json')) -and -not (Exists (P $ROOT 'x' 'skills')) -and -not (Exists (P $ROOT 'x' 'plugins')) -and (IsLink (P $ROOT 'x' 'CLAUDE.md')) -and (IsLink (P $ROOT 'x' 'commands')))
    tool add y --copy --except 'CLAUDE.md,plugins' --no-login
    Res FR-017 'excluded items are absent (copy mode)' ($RC -eq 0 -and -not (Exists (P $ROOT 'y' 'CLAUDE.md')) -and -not (Exists (P $ROOT 'y' 'plugins')) -and (IsFile (P $ROOT 'y' 'settings.json')))
    $s1 = TreeSum $E
    tool add z --except 'settings.json,nosuch' --no-login
    Res FR-017 'an unknown item name gives status 2 and creates nothing' ($RC -eq 2 -and $s1 -eq (TreeSum $E))
    tool add z --except 'Settings.json' --no-login
    Res FR-017 'item names are compared with case' ($RC -eq 2)
    tool sync x --except nosuch
    Res FR-017 'sync: unknown item name gives status 2' ($RC -eq 2)
    Res FR-017 'exclusions are recorded in the metadata' ((Meta 'x' 'except') -eq 'settings.json,skills,plugins')

    NewEnv
    MkBase
    tool add nx --except settings.json --no-login
    Res FR-017 'setup: profile made with --except settings.json' ($RC -eq 0 -and -not (Exists (P $ROOT 'nx' 'settings.json')) -and (Meta 'nx' 'except') -eq 'settings.json')
    tool sync nx --except none
    Res FR-017 'sync --except none applies settings.json and writes an empty except' ($RC -eq 0 -and (IsLink (P $ROOT 'nx' 'settings.json')) -and (Meta 'nx' 'except') -eq '')
    tool add n2 --except none --no-login
    Res FR-017 'add --except none excludes nothing; except is empty in the metadata' ($RC -eq 0 -and (IsLink (P $ROOT 'n2' 'settings.json')) -and (IsDir (P $ROOT 'n2' 'plugins')) -and (Meta 'n2' 'except') -eq '')
    $s1 = TreeSum $E
    tool add n3 --except 'none,plugins' --no-login; $r1 = $RC
    tool sync nx --except 'none,plugins'; $r2 = $RC
    tool add n4 --except 'plugins,none' --no-login
    Res FR-017 'none is valid only as the whole value (none,plugins is a usage error, nothing changed)' ($r1 -eq 2 -and $r2 -eq 2 -and $RC -eq 2 -and $s1 -eq (TreeSum $E))

    # ============================================================== FR-020 FR-021

    NewEnv
    MkBase
    tool add x --empty --no-login
    $lt = RF (L 'x')
    $ll = @($lt -split "`n")
    Res FR-020 'launcher is claude-<name>.cmd with the marker line' ((IsFile (L 'x')) -and ($ll -ccontains 'rem claude-profile launcher') -and $ll[0] -ceq '@echo off')
    Res FR-020 'launcher sets CLAUDE_CONFIG_DIR in a local environment and passes all arguments' (($ll -ccontains "set `"CLAUDE_CONFIG_DIR=$(P $ROOT 'x')`"") -and ($ll -ccontains 'claude %*') -and (@($ll | Where-Object { $_ -like 'setlocal*' }).Count -eq 1))
    Res FR-020 'launcher has CRLF line ends and no BOM' ([IO.File]::ReadAllText((L 'x')).Contains("`r`n") -and -not (HasBom (L 'x')))
    if ($CanCheckMode) { Res FR-020 'launcher mode is 0755' ((ModeOf (L 'x')) -eq '755') }
    $ODD = P $E 'we ird%dir'
    toolE @{ CLAUDE_PROFILE_HOME = $ODD } add odd --empty --no-login
    Res FR-020 'a percent sign in the profile path is doubled in the launcher' ($RC -eq 0 -and (@((RF (L 'odd')) -split "`n") -ccontains ('set "CLAUDE_CONFIG_DIR=' + (P $ODD 'odd').Replace('%', '%%') + '"')))
    if ($OnWindows) {
        ClearLog
        $null = & cmd /c "`"$(L 'x')`" `"a b`" -- --flag"
        Res FR-020 'Windows: CLAUDE_CONFIG_DIR and arguments reach claude through the launcher' ((Calls) -eq 'CALL [a b] [--] [--flag]' -and (EnvLines) -eq "ENV CLAUDE_CONFIG_DIR=$(P $ROOT 'x')")
        ClearLog
        $null = & cmd /c "`"$(L 'odd')`" arg"
        Res FR-020 'Windows: a profile path with a space and a percent sign reaches claude unchanged' ((EnvLines) -eq "ENV CLAUDE_CONFIG_DIR=$(P $ODD 'odd')" -and (Calls) -eq 'CALL [arg]')
        SetEnv 'STUB_LOGIN_FAIL' '1'
        $null = & cmd /c "`"$(L 'x')`" auth login"
        $lrc = $LASTEXITCODE
        SetEnv 'STUB_LOGIN_FAIL' $null
        Res FR-020 'Windows: the exit status of claude is the exit status of the launcher' ($lrc -eq 4)
        $null = & cmd /c "set CLAUDE_CONFIG_DIR=& call `"$(L 'x')`" & if defined CLAUDE_CONFIG_DIR (exit /b 7) else (exit /b 0)"
        Res FR-020 'Windows: the launcher does not leave CLAUDE_CONFIG_DIR in the calling cmd' ($LASTEXITCODE -eq 0)
        $up = P $HOMEDIR '.local' 'bin' 'claude-d9.cmd'
        toolE @{ CLAUDE_PROFILE_HOME = $null; CLAUDE_PROFILE_BIN = $null } add d9 --empty --no-login
        Res FR-020 'Windows: a profile below USERPROFILE is written with %USERPROFILE%' ((@((RF $up) -split "`n") -ccontains 'set "CLAUDE_CONFIG_DIR=%USERPROFILE%\.claude-profiles\d9"'))
    } else {
        Skip FR-020 'running the .cmd launcher needs Windows'
    }
    NewEnv
    tool add n1 --empty --no-login
    Res FR-021 'notice with the command that adds the launcher directory to PATH' ($RC -eq 0 -and (Has $OUT 'not in PATH') -and (Has $OUT $BIN))
    if ($OnWindows) { Res FR-021 'Windows: the notice gives the PowerShell command for the user PATH' (Has $OUT "[Environment]::SetEnvironmentVariable('Path'") }
    toolE @{ PATH = ($BIN + $Sep + $env:PATH) } add n2 --empty --no-login
    Res FR-021 'no notice when the launcher directory is on PATH' (-not (Has "$OUT$ERR" 'not in PATH'))
    toolE @{ PATH = ($BIN + [IO.Path]::DirectorySeparatorChar + $Sep + $env:PATH) } add n4 --empty --no-login
    Res FR-021 'a PATH entry with a trailing separator counts' (-not (Has "$OUT$ERR" 'not in PATH'))
    RmTree $BIN
    tool add n3 --empty --no-login
    Res FR-020 'the launcher directory is created when it does not exist' ($RC -eq 0 -and (IsFile (L 'n3')))

    # ============================================================== FR-022

    NewEnv
    MkBase
    tool add s1 --no-login
    Res FR-022 '--no-login: no sign-in call' ($RC -eq 0 -and -not (Has (Calls) 'auth'))
    ClearLog
    tool add s2 --email user@example.com
    Res FR-022 'auth login is called with --email' ($RC -eq 0 -and (Calls) -eq 'CALL [auth] [login] [--email] [user@example.com]' -and (IsFile (P $ROOT 's2' '.stub-login')))
    ClearLog
    tool add s3
    Res FR-022 'auth login is called without --email when none is given' ((Calls) -eq 'CALL [auth] [login]')
    toolE @{ STUB_LOGIN_FAIL = '1' } add s4
    Res FR-022 'a failed sign-in keeps the profile, prints the command, and gives status 0' ($RC -eq 0 -and (IsDir (P $ROOT 's4')) -and (IsFile (L 's4')) -and (Has "$OUT$ERR" 'claude-profile login s4'))

    # ============================================================== FR-023

    NewEnv
    MkBase
    tool add keep --no-login
    ClearLog
    toolE @{ PATH = ($CpWrap + $Sep + $env:PATH); CP_MODE = 'fail' } add r1
    Res FR-023 'forced failure in step 3: directory and launcher absent, status 1' ($RC -eq 1 -and -not (Exists (P $ROOT 'r1')) -and -not (Exists (L 'r1')) -and -not (Has (Calls) 'auth login'))
    ClearLog
    toolE @{ STUB_MCP_FAIL = '1' } add r2 --with-mcp
    Res FR-023 'forced failure in step 4: directory and launcher absent, status 1' ($RC -eq 1 -and -not (Exists (P $ROOT 'r2')) -and -not (Exists (L 'r2')) -and -not (Has (Calls) 'auth login'))
    Res FR-019 'failure text names the server and gives the cause as one known cause, not as a fact' ((Has $ERR 'One known cause') -and (Has $ERR 'inside a Claude Code session') -and (Has $ERR 'Run the command in a terminal') -and (Has $ERR "failed for server 'alpha'"))
    Res NFR-002 'a failed mcp call does not print the secret value' (-not (Has "$OUT$ERR" 'SECRET-VALUE-123'))
    WF (P $E 'binfile') "file`n"
    ClearLog
    toolE @{ CLAUDE_PROFILE_BIN = (P $E 'binfile') } add r3
    Res FR-023 'forced failure in step 5: directory and launcher absent, status 1' ($RC -eq 1 -and -not (Exists (P $ROOT 'r3')) -and -not (Has (Calls) 'auth login'))
    Res FR-023 'the rollback does not touch other profiles' ((IsDir (P $ROOT 'keep')) -and (IsFile (L 'keep')))
    Res FR-023 'the rollback of a link-mode profile keeps the source' ((IsFile (P $BASE 'settings.json')) -and (IsDir (P $BASE 'skills' 's1')) -and (IsFile (P $BASE 'plugins' 'cache' 'p1' 'file.txt')))

    # ============================================================== FR-024 NFR-005

    NewEnv
    MkBase
    tool add m1 --copy --from default --except 'skills,rules' --no-login
    $meta = P $ROOT 'm1' '.claude-profile' 'meta'
    $ok = ((MGet $meta 'mode') -eq 'copy') -and ((MGet $meta 'source') -eq 'default') -and ((MGet $meta 'except') -eq 'skills,rules') -and
    ((MGet $meta 'created') -cmatch '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(Z|[+-][0-9]{2}:?[0-9]{2})$') -and
    ((MGet $meta 'tool_version') -eq '0.1.0') -and (@([IO.File]::ReadAllLines($meta) | Where-Object { $_ }).Count -eq 5) -and -not (HasBom $meta)
    Res FR-024 'keys and values of the metadata file (copy mode)' $ok
    tool add m2 --no-login
    Res FR-024 'metadata of a link-mode profile (except is empty)' ((Meta 'm2' 'mode') -eq 'link' -and (Meta 'm2' 'source') -eq 'default' -and (Meta 'm2' 'except') -eq '')
    if ($CanCheckMode) {
        Res NFR-005 'modes of the profile root, the profile directory, and .claude-profile are 0700' ((ModeOf $ROOT) -eq '700' -and (ModeOf (P $ROOT 'm1')) -eq '700' -and (ModeOf (P $ROOT 'm1' '.claude-profile')) -eq '700')
    } else {
        Skip NFR-005 'Unix modes do not apply on Windows; the directories keep the access rules of the user profile'
    }

    # ============================================================== FR-030 FR-031 FR-032 NFR-003

    NewEnv
    MkBase
    tool add s1 --no-login
    MkDirs (P $BASE 'agents')
    WF (P $BASE 'agents' 'a.md') "agent`n"
    tool sync s1
    Res FR-030 'a changed source is applied (new item linked)' ($RC -eq 0 -and (IsLink (P $ROOT 's1' 'agents')) -and (ReadLink (P $ROOT 's1' 'agents')) -eq (RealPath (P $BASE 'agents')))
    Res FR-030 'mode from the metadata when no option is given' ((Meta 's1' 'mode') -eq 'link')
    tool sync s1 --copy
    Res FR-030 'a changed mode is applied and written to the metadata' ($RC -eq 0 -and (IsFile (P $ROOT 's1' 'settings.json')) -and -not (IsLink (P $ROOT 's1' 'settings.json')) -and (Meta 's1' 'mode') -eq 'copy')
    WF (P $BASE 'settings.json') "{`"model`":`"sonnet`"}`n"
    tool sync s1 --except 'rules,agents'
    Res FR-030 'mode and source come from the metadata; --except is written to the metadata' ($RC -eq 0 -and -not (IsLink (P $ROOT 's1' 'settings.json')) -and (Has (RF (P $ROOT 's1' 'settings.json')) 'sonnet') -and (Meta 's1' 'mode') -eq 'copy' -and (Meta 's1' 'except') -eq 'rules,agents')
    Res FR-030 'metadata keeps created and tool_version' ((Meta 's1' 'created') -and (Meta 's1' 'tool_version') -eq '0.1.0')
    tool add e1 --empty --no-login
    tool sync e1
    Res FR-030 'empty mode gives status 2 with a reason' ($RC -eq 2 -and $ERR)
    tool sync e1 --link
    Res FR-030 'an option changes the empty mode to link' ($RC -eq 0 -and (IsLink (P $ROOT 'e1' 'settings.json')) -and (Meta 'e1' 'mode') -eq 'link')
    tool sync s1 --from s1
    Res FR-030 'a profile cannot be its own source (status 2)' ($RC -eq 2)

    NewEnv
    MkBase
    tool add c1 --copy
    WF (P $ROOT 'c1' 'settings.json') "LOCAL EDIT`n"
    WF (P $ROOT 'c1' 'skills' 'local.txt') "local`n"
    MkDirs (P $ROOT 'c1' 'rules')
    WF (P $ROOT 'c1' 'rules' 'r.md') "mine`n"
    WF (P $ROOT 'c1' '.claude.json') "{`"profile`":`"state`"}`n"
    WF (P $ROOT 'c1' '.credentials.json') "SECRET-STATE-2`n"
    MkDirs (P $ROOT 'c1' 'projects')
    WF (P $ROOT 'c1' 'projects' 'c.jsonl') "convo`n"
    $stateFiles = @('.claude.json', '.credentials.json', '.stub-login', (P 'projects' 'c.jsonl'))
    $stateBefore = ($stateFiles | ForEach-Object { "$_ $(FileSum (P $ROOT 'c1' $_))" }) -join "`n"
    $baseBefore = TreeSum $BASE
    ClearLog
    tool sync c1
    $bd = @([IO.Directory]::GetDirectories((P $ROOT 'c1' '.claude-profile' 'backup')))[0]
    Res FR-031 'a replaced file and a replaced directory are in the backup directory' ($RC -eq 0 -and $bd -and (RF (P $bd 'settings.json')) -eq 'LOCAL EDIT' -and (IsFile (P $bd 'skills' 'local.txt')))
    Res FR-031 'backup directory is named YYYYMMDD-HHMMSS and is printed' (([IO.Path]::GetFileName($bd) -cmatch '^[0-9]{8}-[0-9]{6}(-[0-9]+)?$') -and (Has $OUT $bd))
    Res FR-031 'the profile entries are replaced by the source entries' ((RF (P $ROOT 'c1' 'settings.json')) -eq (RF (P $BASE 'settings.json')) -and -not (Exists (P $ROOT 'c1' 'skills' 'local.txt')))
    Res FR-031 'an entry that the source does not have stays' ((RF (P $ROOT 'c1' 'rules' 'r.md')) -eq 'mine')
    $stateAfter = ($stateFiles | ForEach-Object { "$_ $(FileSum (P $ROOT 'c1' $_))" }) -join "`n"
    Res FR-032 'the login marker and .claude.json are unchanged after sync; no auth call' ($stateBefore -eq $stateAfter -and -not (Calls))
    Res NFR-003 'checksums of the source are unchanged after sync' ($baseBefore -eq (TreeSum $BASE))
    tool add l1 --except plugins --no-login
    RmTree (P $ROOT 'l1' 'settings.json')
    NewLink (P $ROOT 'l1' 'settings.json') (P $E 'nowhere') $false
    tool sync l1
    Res FR-031 'a symbolic link is replaced without a backup (nothing printed)' ($RC -eq 0 -and -not (Exists (P $ROOT 'l1' '.claude-profile' 'backup')) -and (ReadLink (P $ROOT 'l1' 'settings.json')) -eq (RealPath (P $BASE 'settings.json')) -and -not (Has $OUT 'backup'))
    tool add l2 --no-login
    tool sync l2
    Res FR-031 'link-mode sync without --plugins: links replaced without backup, plugins untouched, no backup' ($RC -eq 0 -and -not (Exists (P $ROOT 'l2' '.claude-profile' 'backup')) -and (IsDir (P $ROOT 'l2' 'plugins')) -and -not (IsLink (P $ROOT 'l2' 'plugins')) -and (IsLink (P $ROOT 'l2' 'settings.json')))
    tool sync l2 --plugins
    $bp = @(FindName (P $ROOT 'l2' '.claude-profile' 'backup') 'plugins')
    Res FR-031 'sync --plugins: the old plugins directory is in the backup' ($RC -eq 0 -and $bp.Count -eq 1 -and (LsA ([IO.Path]::GetDirectoryName($bp[0]))) -eq 'plugins' -and (IsDir (P $ROOT 'l2' 'plugins')) -and -not (IsLink (P $ROOT 'l2' 'plugins')))
    tool sync l2 --plugins
    Res FR-031 'a second sync in the same second gets its own backup directory' ($RC -eq 0 -and @([IO.Directory]::GetDirectories((P $ROOT 'l2' '.claude-profile' 'backup'))).Count -eq 2)

    # ============================================================== FR-033

    NewEnv
    MkBase
    tool add g1 --copy --no-login
    WF (P $ROOT 'g1' 'plugins' 'local.txt') "profile-only`n"
    WF (P $BASE 'plugins' 'cache' 'p1' 'file.txt') "changed`n"
    WF (P $BASE 'plugins' 'cache' 'p1' 'new.txt') "new`n"
    $plugBefore = TreeSum (P $ROOT 'g1' 'plugins')
    tool sync g1
    Res FR-033 'without --plugins: the plugins entry is unchanged and there is no backup of it' ($RC -eq 0 -and $plugBefore -eq (TreeSum (P $ROOT 'g1' 'plugins')) -and @(FindName (P $ROOT 'g1' '.claude-profile') 'plugins').Count -eq 0 -and (IsFile (P $ROOT 'g1' 'plugins' 'local.txt')))
    tool sync g1 --plugins
    $bp = @(FindName (P $ROOT 'g1' '.claude-profile' 'backup') 'plugins')
    Res FR-033 'with --plugins: FR-015 is applied and the old directory is in the backup' ($RC -eq 0 -and $bp.Count -eq 1 -and (IsFile (P $bp[0] 'local.txt')) -and -not (Exists (P $ROOT 'g1' 'plugins' 'local.txt')) -and (RF (P $ROOT 'g1' 'plugins' 'cache' 'p1' 'file.txt')) -eq 'changed' -and (IsFile (P $ROOT 'g1' 'plugins' 'cache' 'p1' 'new.txt')))
    Res FR-033 'with --plugins: synced removed and paths replaced' (-not (Exists (P $ROOT 'g1' 'plugins' 'synced')) -and (JGet (P $ROOT 'g1' 'plugins' 'installed_plugins.json') { $args[0].plugins.'p1@m'[0].installPath }) -eq (P $ROOT 'g1' 'plugins' 'cache' 'p1'))
    $s1 = TreeSum $E
    tool sync g1 --plugins --except plugins; $r1 = $RC
    tool sync g1 --except 'skills,plugins' --plugins
    Res FR-033 '--plugins with --except naming plugins: status 2, nothing changed' ($r1 -eq 2 -and $RC -eq 2 -and $s1 -eq (TreeSum $E))
    tool sync g1 --plugins --except skills
    Res FR-033 '--plugins with --except that does not name plugins is accepted' ($RC -eq 0)
    NewEnv
    MkBase
    tool add g2 --except plugins --no-login
    Res FR-033 'setup: profile made with --except plugins' (-not (Exists (P $ROOT 'g2' 'plugins')) -and (Meta 'g2' 'except') -eq 'plugins')
    tool sync g2
    Res FR-033 'without --plugins and plugins in the metadata exclusions: plugins stays absent, exclusions unchanged' ($RC -eq 0 -and -not (Exists (P $ROOT 'g2' 'plugins')) -and (Meta 'g2' 'except') -eq 'plugins')
    tool sync g2 --plugins
    Res FR-033 '--plugins with plugins in the metadata exclusions: FR-015 applied, plugins removed from the metadata' ($RC -eq 0 -and (IsDir (P $ROOT 'g2' 'plugins')) -and -not (IsLink (P $ROOT 'g2' 'plugins')) -and (Meta 'g2' 'except') -eq '')
    tool add g3 --except 'skills,plugins,rules' --no-login
    tool sync g3 --plugins
    Res FR-033 'only plugins is removed from the metadata exclusions' ($RC -eq 0 -and (IsDir (P $ROOT 'g3' 'plugins')) -and (Meta 'g3' 'except') -eq 'skills,rules')
    tool sync --plugins
    Res FR-033 'sync --plugins without a name is a usage error' ($RC -eq 2)
    tool add g5 --empty --no-login
    tool sync g5 --plugins
    Res FR-033 'sync --plugins in empty mode still gives status 2' ($RC -eq 2)
    tool help
    Res FR-033 'the usage text names --plugins and --except none' ((Has $OUT '--plugins') -and (Has $OUT '--except none'))

    # ============================================================== FR-040 FR-041

    NewEnv
    tool add x --empty --no-login
    ClearLog
    tool login x '--' --email a@b.example --sso
    Res FR-040 'login passes the arguments after -- unchanged' ($RC -eq 0 -and (Calls) -eq 'CALL [auth] [login] [--email] [a@b.example] [--sso]' -and (EnvLines) -eq "ENV CLAUDE_CONFIG_DIR=$(P $ROOT 'x')")
    ClearLog
    tool login x
    Res FR-040 'login without options' ((Calls) -eq 'CALL [auth] [login]')
    toolE @{ STUB_LOGIN_FAIL = '1' } login x
    Res FR-040 'the exit status is the exit status of the call' ($RC -eq 4)
    ClearLog
    tool logout x
    Res FR-041 'logout calls auth logout for the profile' ($RC -eq 0 -and (Calls) -eq 'CALL [auth] [logout]' -and (EnvLines) -eq "ENV CLAUDE_CONFIG_DIR=$(P $ROOT 'x')")
    toolE @{ STUB_LOGOUT_FAIL = '1' } logout x
    Res FR-041 'the exit status is the exit status of the call' ($RC -eq 3)

    # ============================================================== FR-042

    NewEnv
    MkBase
    tool add b --no-login
    tool add a
    MkDirs (P $ROOT 'c')
    WF (L 'c') "@echo off`r`n"
    WF (P $HOMEDIR '.claude' '.stub-login') ''
    tool list
    $norm = [regex]::Replace($OUT, ' +', ' ')
    $exp = Lines 'NAME MODE SOURCE LOGIN PLAN LAUNCHER' 'default base - user@example.com team claude' 'a link default user@example.com team claude-a' 'b link default - - claude-b' 'c ? - - - -'
    Res FR-042 'header, line order, and columns for signed-in, signed-out, and no-metadata profiles' ($RC -eq 0 -and $norm -eq $exp)
    toolE @{ STUB_STATUS_GARBAGE = '1' } list
    $l2 = [regex]::Replace(@($OUT -split "`n")[1], ' +', ' ')
    Res FR-042 'LOGIN is ? when the status cannot be read' ($l2 -eq 'default base - ? - claude')

    # ============================================================== FR-043 FR-044

    NewEnv
    tool add x --empty --no-login
    ClearLog
    if ($OnWindows) {
        # A double quote inside an argument cannot pass through the .cmd replacement claude.
        tool run x 'a b' --flag '--' 'q r'
        Res FR-043 'run passes the arguments without change; CLAUDE_CONFIG_DIR is set' ($RC -eq 0 -and (Calls) -eq 'CALL [a b] [--flag] [--] [q r]' -and (EnvLines) -eq "ENV CLAUDE_CONFIG_DIR=$(P $ROOT 'x')")
    } else {
        tool run x 'a b' --flag '--' 'q"r' ''
        Res FR-043 'run passes the arguments without change; CLAUDE_CONFIG_DIR is set' ($RC -eq 0 -and (Calls) -eq 'CALL [a b] [--flag] [--] [q"r] []' -and (EnvLines) -eq "ENV CLAUDE_CONFIG_DIR=$(P $ROOT 'x')")
    }
    ClearLog
    tool run x
    Res FR-043 'run without arguments' ((Calls) -eq 'CALL')
    toolE @{ STUB_LOGIN_FAIL = '1' } run x auth login
    Res FR-043 'run gives the exit status of claude' ($RC -eq 4)
    tool path x
    Res FR-044 'path prints the absolute configuration directory' ($RC -eq 0 -and $OUT -eq (P $ROOT 'x') -and [IO.Path]::IsPathRooted($OUT))
    tool path default
    Res FR-044 'path default prints the base directory' ($OUT -eq $BASE)

    # ============================================================== FR-045

    NewEnv
    ClearLog
    foreach ($c in @('sync', 'login', 'logout', 'run', 'path', 'remove')) {
        if ($c -eq 'remove') { tool remove nosuch --yes } else { Invoke-Tool -A @($c, 'nosuch') }
        Res FR-045 "unknown profile: $c gives status 1 with a reason" ($RC -eq 1 -and $ERR)
    }
    Res FR-045 'no claude call for an unknown profile' (-not (Calls))

    # ============================================================== FR-050 FR-051 FR-052

    NewEnv
    MkBase
    tool add x --no-login
    ClearLog
    toolIn 'wrong' remove x
    Res FR-050 'a wrong line: nothing changes, status 1' ($RC -eq 1 -and (IsDir (P $ROOT 'x')) -and (IsFile (L 'x')) -and -not (Calls))
    Res FR-050 'the warning names the conversation history and the memory' ((Has "$OUT$ERR" 'history') -and (Has "$OUT$ERR" 'memory'))
    tool remove x
    Res FR-050 'end of input without a line: nothing changes, status 1' ($RC -eq 1 -and (IsDir (P $ROOT 'x')))
    toolIn 'x ' remove x
    Res FR-050 'a line that differs only by a space does not confirm' ($RC -eq 1 -and (IsDir (P $ROOT 'x')))
    toolIn 'X' remove x
    Res FR-050 'a line that differs only by case does not confirm' ($RC -eq 1 -and (IsDir (P $ROOT 'x')))
    toolIn 'x' remove x
    Res FR-050 'the correct line removes the profile and the launcher' ($RC -eq 0 -and -not (Exists (P $ROOT 'x')) -and -not (Exists (L 'x')))
    tool add y --no-login
    tool remove y --yes
    Res FR-050 '--yes removes without a question' ($RC -eq 0 -and -not (Exists (P $ROOT 'y')) -and -not (Exists (L 'y')))

    NewEnv
    MkBase
    tool add y --no-login
    ClearLog
    toolE @{ STUB_PROBE_DIR = (P $ROOT 'y'); STUB_PROBE_LAUNCHER = (L 'y') } remove y --yes
    Res FR-051 'auth logout is called first (profile and launcher still exist), then both are deleted' ($RC -eq 0 -and (Calls) -eq 'CALL [auth] [logout]' -and (Has (StubLines 'PROBE') 'PROBE launcher=1 dir=1') -and -not (Exists (P $ROOT 'y')) -and -not (Exists (L 'y')))
    Res FR-051 'auth logout is called for the profile' ((EnvLines) -eq "ENV CLAUDE_CONFIG_DIR=$(P $ROOT 'y')")
    tool add z --no-login
    toolE @{ STUB_LOGOUT_FAIL = '1' } remove z --yes
    Res FR-051 'a failed sign-out does not stop the removal' ($RC -eq 0 -and -not (Exists (P $ROOT 'z')) -and -not (Exists (L 'z')))
    tool add w --no-login
    WF (L 'w') "@echo off`r`necho foreign`r`n"
    tool remove w --yes
    Res FR-051 'a foreign launcher stays' ($RC -eq 0 -and -not (Exists (P $ROOT 'w')) -and (RF (L 'w')) -eq "@echo off`necho foreign")

    NewEnv
    MkBase
    $baseBefore = TreeSum $BASE
    tool add l --no-login
    tool add c --copy --no-login
    MkDirs (P $E 'external')
    WF (P $E 'external' 'f.txt') "keep`n"
    NewLink (P $ROOT 'l' 'ext-link') (P $E 'external') $true
    if ($OnWindows) {
        MkDirs (P $E 'external2' 'sub')
        WF (P $E 'external2' 'sub' 'g.txt') "keep`n"
        NewJunction (P $ROOT 'l' 'ext-junction') (P $E 'external2')
        NewJunction (P $ROOT 'c' 'deep-junction') $BASE
    }
    tool remove l --yes
    Res FR-052 'links inside a profile are removed, not followed; the source stays' ($RC -eq 0 -and -not (Exists (P $ROOT 'l')) -and (IsFile (P $E 'external' 'f.txt')) -and $baseBefore -eq (TreeSum $BASE))
    if ($OnWindows) {
        Res FR-052 'Windows: a junction inside a profile is removed, its target stays' ((IsFile (P $E 'external2' 'sub' 'g.txt')))
    }
    tool remove default --yes
    Res FR-052 'the name default is refused' ($RC -eq 2 -and $baseBefore -eq (TreeSum $BASE))
    MkDirs (P $E 'victim')
    WF (P $E 'victim' 'f.txt') "victim`n"
    NewLink (P $ROOT 'sl') (P $E 'victim') $true
    MkDirs (P $E 'victim' '.claude-profile')
    WF (P $E 'victim' '.claude-profile' 'meta') "mode=empty`n"
    tool remove sl --yes
    Res FR-052 'a profile directory that is a symbolic link is refused' ($RC -eq 1 -and (IsLink (P $ROOT 'sl')) -and (IsFile (P $E 'victim' 'f.txt')))
    if ($OnWindows) {
        NewJunction (P $ROOT 'sj') (P $E 'victim')
        tool remove sj --yes
        Res FR-052 'Windows: a profile directory that is a junction is refused' ($RC -eq 1 -and (IsLink (P $ROOT 'sj')) -and (IsFile (P $E 'victim' 'f.txt')))
    }
    tool remove ../victim --yes
    Res FR-052 'a name with a path component is refused' ($RC -eq 2 -and (IsFile (P $E 'victim' 'f.txt')))
    tool remove '..\victim' --yes
    Res FR-052 'a name with a backslash path component is refused' ($RC -eq 2 -and (IsFile (P $E 'victim' 'f.txt')))
    tool remove /tmp --yes
    Res FR-052 'an absolute path as the name is refused' ($RC -eq 2)
    tool remove c --yes
    Res FR-052 'a direct child of the profile root is removed' ($RC -eq 0 -and -not (Exists (P $ROOT 'c')) -and $baseBefore -eq (TreeSum $BASE))

    NewEnv
    MkBase
    MkDirs (P $ROOT 'nometa' 'sub')
    WF (P $ROOT 'nometa' 'sub' 'f') "data`n"
    MkDirs $BIN
    WF (L 'nometa') "@echo off`r`nrem claude-profile launcher`r`nclaude %*`r`n"
    ClearLog
    $s1 = TreeSum $E
    tool remove nometa --yes
    Res FR-052 'a directory without .claude-profile/meta: status 1, directory and launcher stay, no claude call' ($RC -eq 1 -and $ERR -and (IsDir (P $ROOT 'nometa')) -and (IsFile (L 'nometa')) -and -not (Calls) -and $s1 -eq (TreeSum $E))
    toolIn 'nometa' remove nometa
    Res FR-052 'the metadata check comes before the confirmation prompt and before auth logout' ($RC -eq 1 -and (IsDir (P $ROOT 'nometa')) -and -not (Calls) -and -not (Has $OUT 'Type the profile name'))
    MkDirs (P $ROOT 'nometa2' '.claude-profile' 'meta')
    tool remove nometa2 --yes
    Res FR-052 'a meta that is a directory, not a regular file, is refused' ($RC -eq 1 -and (IsDir (P $ROOT 'nometa2')))
    tool add withmeta --no-login
    tool remove withmeta --yes
    Res FR-052 'a directory with the metadata file is removed' ($RC -eq 0 -and -not (Exists (P $ROOT 'withmeta')))
    tool add ro --copy --no-login
    $rof = P $ROOT 'ro' 'skills' 's1' 'SKILL.md'
    [IO.File]::SetAttributes($rof, [IO.FileAttributes]::ReadOnly)
    tool remove ro --yes
    Res FR-052 'a read-only file in a profile does not stop the removal' ($RC -eq 0 -and -not (Exists (P $ROOT 'ro')))

    # ============================================================== FR-060

    NewEnv
    $ok = $true
    foreach ($a in @('help', '--help', '-h')) {
        tool $a
        if (-not ($RC -eq 0 -and (Has $OUT 'Usage:') -and -not $ERR)) { $ok = $false }
    }
    Res FR-060 'help, --help, -h: usage on standard output, status 0' $ok
    $ok = $true
    foreach ($a in @('version', '--version')) {
        tool $a
        if (-not ($RC -eq 0 -and (Has $OUT '0.1.0') -and -not $ERR)) { $ok = $false }
    }
    Res FR-060 'version, --version: tool version on standard output, status 0' $ok
    tool
    Res FR-060 'no command: usage on standard error, status 2' ($RC -eq 2 -and -not $OUT -and (Has $ERR 'Usage:'))

    # ============================================================== FR-061

    NewEnv
    MkBase
    tool menu extra
    Res FR-061 'menu with an argument: status 2' ($RC -eq 2)
    tool menu
    Res FR-061 'menu at end of input: status 0, nothing created' ($RC -eq 0 -and (Has $OUT 'Add a profile') -and -not (Exists $ROOT))
    toolIn (Lines 2 'Bad!' m1 2 1 foo 'skills,plugins' n n y 9) menu
    Res FR-061 'menu add asks step by step and runs add with the given values' ($RC -eq 0 -and (Has $OUT 'Invalid name') -and (Has $OUT "Unknown item: 'foo'") -and
        (Has $OUT 'Command: claude-profile add m1 --copy --except skills,plugins --no-login') -and (Meta 'm1' 'mode') -eq 'copy' -and
        (Meta 'm1' 'except') -eq 'skills,plugins' -and (IsFile (L 'm1')) -and -not (Calls))
    toolIn (Lines 2 m2 1 1 '' n n n 9) menu
    Res FR-061 'menu add: answer n to the confirmation runs nothing' ($RC -eq 0 -and (Has $OUT 'Cancelled.') -and -not (Exists (P $ROOT 'm2')))
    toolIn (Lines 0 x 2 m1 '' 9) menu
    Res FR-061 'invalid answers are asked again; an existing name is refused' ($RC -eq 0 -and (Has $OUT 'Give a number from 1 to 9.') -and (Has $OUT "Profile 'm1' already exists."))
    ClearLog
    toolIn (Lines 4 2 9) menu
    Res FR-061 'menu sign-in uses the profile that the user chose' ($RC -eq 0 -and (Calls) -eq 'CALL [auth] [login]' -and (EnvLines) -eq "ENV CLAUDE_CONFIG_DIR=$(P $ROOT 'm1')")
    toolIn (Lines 7 1 9) menu
    Res FR-061 'menu path of default' ($RC -eq 0 -and (Has $OUT $BASE))
    toolIn (Lines 3 1 3 y y 9) menu
    Res FR-061 'menu sync shows the command and runs it' ($RC -eq 0 -and (Has $OUT 'Command: claude-profile sync m1 --copy --plugins') -and (Has $OUT "Synced profile 'm1'"))
    toolIn (Lines 8 1 wrong 9) menu
    Res FR-061 'menu remove keeps the typed confirmation of remove' ($RC -eq 0 -and (IsDir (P $ROOT 'm1')) -and (Has $ERR 'confirmation does not match'))
    toolIn (Lines 8 1 m1 9) menu
    Res FR-061 'menu remove with the typed name removes the profile' ($RC -eq 0 -and -not (Exists (P $ROOT 'm1')))

    # ============================================================== in-process call

    NewEnv
    MkBase
    $sw = [IO.StringWriter]::new()
    $oldOut = [Console]::Out
    $oldErr = [Console]::Error
    [Console]::SetOut($sw)
    [Console]::SetError($sw)
    try {
        & $Tool add ip --no-login --except skills,plugins
        $ipRc = $LASTEXITCODE
    } finally {
        [Console]::SetOut($oldOut)
        [Console]::SetError($oldErr)
    }
    Res FR-017 'a call inside a PowerShell session: an unquoted list for --except is read as one value' ($ipRc -eq 0 -and (Meta 'ip' 'except') -eq 'skills,plugins')

    # ============================================================== NFR-003 (add, sync, remove together)

    NewEnv
    MkBase
    $sumBefore = TreeSum $BASE
    $jsonBefore = FileSum (P $BASE '.claude.json')
    tool add n1 --with-mcp --no-login
    tool add n2 --copy --no-login
    tool sync n1 --copy
    tool sync n2 --link
    tool remove n1 --yes
    tool remove n2 --yes
    Res NFR-003 'checksums of the source before and after add, sync, remove (with --with-mcp)' ($sumBefore -eq (TreeSum $BASE) -and $jsonBefore -eq (FileSum (P $BASE '.claude.json')))

    # ============================================================== NFR-002 NFR-007 (inspection)

    $src = [IO.File]::ReadAllText($Tool)
    Res NFR-002 'the script reads no credentials directly (.credentials.json, cmdkey, CredentialManager, security)' (-not ($src -match '\.credentials\.json|cmdkey|CredentialManager|(^|[\s;&|(])security\s'))
    $tokens = $null
    $perr = $null
    $null = [Management.Automation.Language.Parser]::ParseFile($Tool, [ref]$tokens, [ref]$perr)
    Res NFR-007 'the PowerShell script parses without errors' (@($perr).Count -eq 0)
    $cmdShim = P $ProjectDir 'bin' 'claude-profile.cmd'
    $shim = RF $cmdShim
    Res NFR-007 'the .cmd shim starts the script with powershell.exe -File and returns its exit status' ((IsFile $cmdShim) -and (Has $shim 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0claude-profile.ps1" %*') -and (Has $shim 'exit /b'))
    if ($OnWindows) {
        $null = & cmd /c "`"$cmdShim`" version"
        Res NFR-007 'Windows: the .cmd shim runs the tool' ($LASTEXITCODE -eq 0)
        $null = & cmd /c "`"$cmdShim`" bogus 2>nul"
        Res NFR-007 'Windows: the .cmd shim returns the exit status' ($LASTEXITCODE -eq 2)
    }
    if (Get-Command Invoke-ScriptAnalyzer -ErrorAction SilentlyContinue) {
        $findings = @(Invoke-ScriptAnalyzer -Path $Tool -Severity Warning, Error -ExcludeRule PSAvoidUsingWriteHost, PSUseApprovedVerbs, PSUseShouldProcessForStateChangingFunctions, PSUseSingularNouns)
        foreach ($f in $findings) { [Console]::Out.WriteLine("# $($f.RuleName) line $($f.Line): $($f.Message)") }
        Res NFR-007 'PSScriptAnalyzer reports no warning or error for the script' ($findings.Count -eq 0)
    } else {
        Skip NFR-007 'PSScriptAnalyzer is not installed'
    }

    # ============================================================== NFR-004

    $startup = @('.zshrc', '.zshenv', '.zprofile', '.zlogin', '.bash_profile', '.bashrc', '.bash_login', '.profile', 'profile.ps1', 'Microsoft.PowerShell_profile.ps1')
    $foundStartup = @()
    foreach ($n in $startup) { $foundStartup += @(FindName $T $n) }
    Res NFR-004 'no shell startup file exists below the test HOME after all tests' ($foundStartup.Count -eq 0)

} finally {
    Restore-Environment
    try { RmTree $T } catch { [Console]::Error.WriteLine("could not delete $T") }
}

# ------------------------------------------------------------------ summary

[Console]::Out.WriteLine("Summary: $($script:Pass) passed, $($script:Fail) failed")
if ($script:Fail -gt 0 -or $script:Pass -eq 0) { exit 1 }
exit 0
