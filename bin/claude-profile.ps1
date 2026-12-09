# claude-profile - keep several Claude Code accounts on one Windows machine.
# Native PowerShell port of bin/claude-profile (Bash). Requirements: docs/requirements.md.
# Runs with Windows PowerShell 5.1 and PowerShell 7+. No module and no jq is needed.
#
# Start it with bin\claude-profile.cmd (cmd and PowerShell), or:
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File claude-profile.ps1 <command> [arguments]

$ErrorActionPreference = 'Stop'
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$script:Version = '0.1.0'
$script:Prog = 'claude-profile'
$script:LauncherMarker = 'rem claude-profile launcher'
$script:NameRe = '^[a-z0-9][a-z0-9_-]{0,31}\z'
$script:SettingItems = @('settings.json', 'CLAUDE.md', 'keybindings.json', 'commands', 'skills', 'agents', 'output-styles', 'rules', 'workflows', 'themes')
$script:OnWindows = ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT)
$script:Utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$script:ExitMarker = 'claude-profile-exit'

# The command-line arguments. Arrays (from a call inside a PowerShell session, such
# as `--except skills,plugins`) are joined with commas again.
$script:Argv = @(foreach ($a in $args) {
        if ($a -is [array]) { ($a | ForEach-Object { "$_" }) -join ',' } else { "$a" }
    })

# ---------------------------------------------------------------- messages

function Write-Out([string]$Text) { [Console]::Out.WriteLine($Text) }
function Write-Err([string]$Text) { [Console]::Error.WriteLine("${script:Prog}: error: $Text") }
function Write-Warn([string]$Text) { [Console]::Error.WriteLine("${script:Prog}: warning: $Text") }

# Ends the current command with an exit status. Main and the menu catch it.
function Exit-Tool([int]$Code) {
    $e = [System.Exception]::new($script:ExitMarker)
    $e.Data['ExitCode'] = $Code
    throw $e
}

function Test-ExitException($ErrorRecord) {
    $ex = $ErrorRecord.Exception
    return ($null -ne $ex -and $ex.Message -ceq $script:ExitMarker -and $ex.Data.Contains('ExitCode'))
}

function Stop-Failure([string]$Text) {
    Write-Err $Text
    Exit-Tool 1
}

function Stop-Usage([string]$Text) {
    Write-Err $Text
    [Console]::Error.WriteLine("Try '$($script:Prog) help' for the usage.")
    Exit-Tool 2
}

function Get-UsageText {
    if ($script:OnWindows) { $h = '%USERPROFILE%' } else { $h = '$HOME' }
    $sep = [IO.Path]::DirectorySeparatorChar
    $items = $script:SettingItems -join ' '
    $p = $script:Prog
    return @"
Usage: $p <command> [arguments]

Commands:
  add <name> [--link | --copy | --empty] [--from <profile>]
             [--except <item>[,<item>...] | --except none] [--with-mcp] [--no-login]
             [--email <address>]
                         Create a profile, apply settings, create the launcher,
                         start the sign-in
  sync <name> [--link | --copy] [--from <profile>]
             [--except <item>[,<item>...] | --except none] [--plugins]
                         Apply the settings of the source to a profile again.
                         The plugins directory is copied only with --plugins
  list                   Show all profiles with their login state
  login <name> [-- <options>]
                         Sign in to a profile
  logout <name>          Sign out of a profile
  run <name> [arguments...]
                         Start Claude Code with a profile
  path <name>            Print the configuration directory of a profile
  remove <name> [--yes]  Delete a profile and its launcher
  menu                   Ask for a command and its values step by step.
                         Without a command, a terminal starts the menu
  help, --help, -h       Show this usage
  version, --version     Show the version

The name "default" refers to the base directory. It is allowed for --from,
login, logout, run, and path.

Setting items: $items
Use "plugins" in --except to leave out the plugin directory.
Use "--except none" for an empty list of exclusions (only as the whole value).
In a PowerShell session, write the separator of login as '--' (with quotes).

Environment variables (a non-empty value replaces the default):
  CLAUDE_PROFILE_HOME    profile root          (default: $h$sep.claude-profiles)
  CLAUDE_PROFILE_BASE    base directory        (default: $h$sep.claude)
  CLAUDE_PROFILE_BIN     launcher directory    (default: $h$sep.local${sep}bin)
"@
}

# ------------------------------------------------------------------- paths

function Get-PathComparison {
    if ($script:OnWindows) { return [StringComparison]::OrdinalIgnoreCase }
    return [StringComparison]::Ordinal
}

function Test-SamePath([string]$A, [string]$B) {
    return [string]::Equals((Remove-TrailingSeparator $A), (Remove-TrailingSeparator $B), (Get-PathComparison))
}

function Remove-TrailingSeparator([string]$P) {
    if ([string]::IsNullOrEmpty($P)) { return $P }
    $root = ''
    try { $root = [IO.Path]::GetPathRoot($P) } catch { $root = '' }
    while ($P.Length -gt 1 -and $P.Length -gt $root.Length -and ($P.EndsWith('\') -or $P.EndsWith('/'))) {
        $P = $P.Substring(0, $P.Length - 1)
    }
    return $P
}

# Make a path absolute (without resolving links) and remove trailing separators.
function ConvertTo-AbsolutePath([string]$P) {
    if (-not [IO.Path]::IsPathRooted($P)) {
        $cwd = $ExecutionContext.SessionState.Path.CurrentFileSystemLocation.ProviderPath
        $P = [IO.Path]::Combine($cwd, $P)
    }
    $P = [IO.Path]::GetFullPath($P)
    return (Remove-TrailingSeparator $P)
}

function Get-HomeDir {
    $h = $null
    if ($script:OnWindows) { $h = $env:USERPROFILE }
    if ([string]::IsNullOrEmpty($h)) { $h = $env:HOME }
    return $h
}

function Initialize-Paths {
    $h = Get-HomeDir
    if ([string]::IsNullOrEmpty($h)) {
        if ($script:OnWindows) { Stop-Failure 'USERPROFILE is not set' }
        Stop-Failure 'HOME is not set'
    }
    $script:HomeDir = ConvertTo-AbsolutePath $h
    $v = $env:CLAUDE_PROFILE_HOME
    if ([string]::IsNullOrEmpty($v)) { $v = [IO.Path]::Combine($script:HomeDir, '.claude-profiles') }
    $script:ProfileRoot = ConvertTo-AbsolutePath $v
    $v = $env:CLAUDE_PROFILE_BASE
    if ([string]::IsNullOrEmpty($v)) { $v = [IO.Path]::Combine($script:HomeDir, '.claude') }
    $script:BaseDir = ConvertTo-AbsolutePath $v
    $v = $env:CLAUDE_PROFILE_BIN
    if ([string]::IsNullOrEmpty($v)) { $v = [IO.Path]::Combine($script:HomeDir, '.local', 'bin') }
    $script:BinDir = ConvertTo-AbsolutePath $v
}

function Get-ProfileDir([string]$Name) { return [IO.Path]::Combine($script:ProfileRoot, $Name) }
function Get-LauncherPath([string]$Name) { return [IO.Path]::Combine($script:BinDir, "claude-$Name.cmd") }

# The configuration directory of a profile or of "default".
function Get-ConfigDir([string]$Name) {
    if ($Name -ceq 'default') { return $script:BaseDir }
    return (Get-ProfileDir $Name)
}

# ------------------------------------------------------- file system helpers

# The attributes of an entry without following a link; $null if there is no entry.
function Get-EntryAttributes([string]$P) {
    try {
        return [IO.File]::GetAttributes($P)
    } catch {
        return $null
    }
}

function Test-Entry([string]$P) { return ($null -ne (Get-EntryAttributes $P)) }

# A link is any entry with a reparse point: symbolic link, junction (and other
# reparse points, which this tool never enters or follows).
function Test-Link([string]$P) {
    $a = Get-EntryAttributes $P
    return ($null -ne $a -and (($a -band [IO.FileAttributes]::ReparsePoint) -ne 0))
}

function Test-Directory([string]$P) {
    # Follows links, as [ -d ] does.
    return [IO.Directory]::Exists($P)
}

function Test-PlainDirectory([string]$P) {
    $a = Get-EntryAttributes $P
    return ($null -ne $a -and (($a -band [IO.FileAttributes]::Directory) -ne 0) -and (($a -band [IO.FileAttributes]::ReparsePoint) -eq 0))
}

function Test-PlainFile([string]$P) {
    $a = Get-EntryAttributes $P
    return ($null -ne $a -and (($a -band [IO.FileAttributes]::Directory) -eq 0) -and (($a -band [IO.FileAttributes]::ReparsePoint) -eq 0))
}

function Remove-PathPrefix([string]$T) {
    if ($T.StartsWith('\\?\UNC\')) { return '\\' + $T.Substring(8) }
    if ($T.StartsWith('\\?\') -or $T.StartsWith('\??\')) { return $T.Substring(4) }
    return $T
}

# The raw target of a symbolic link or junction; $null for other entries.
function Get-LinkTarget([string]$P) {
    if (-not (Test-Link $P)) { return $null }
    $t = $null
    $fi = [IO.FileInfo]::new($P)
    if ($fi.PSObject.Properties['LinkTarget']) {
        # .NET 6 and later (PowerShell 7.2+); no cmdlet module needs to load
        $t = $fi.LinkTarget
        if (-not $t) { return $null }
        return (Remove-PathPrefix ([string]$t))
    }
    $item = $null
    try { $item = Get-Item -LiteralPath $P -Force -ErrorAction Stop } catch { return $null }
    if ($item.PSObject.Properties['Target']) {
        $all = @($item.Target)
        if ($all.Count -gt 0 -and $all[0]) { $t = [string]$all[0] }
    }
    if (-not $t) { return $null }
    return (Remove-PathPrefix $t)
}

function Split-PathParts([string]$P) {
    return @($P -split '[\\/]' | Where-Object { $_ -ne '' })
}

# The real path of an existing entry, with all symbolic links and junctions resolved
# in every component (like realpath). Throws if the path does not exist.
function Resolve-RealPath([string]$P) {
    $full = ConvertTo-AbsolutePath $P
    $root = [IO.Path]::GetPathRoot($full)
    $queue = [System.Collections.Generic.List[string]]::new()
    foreach ($c in (Split-PathParts $full.Substring($root.Length))) { $queue.Add($c) }
    $cur = $root
    $hops = 0
    while ($queue.Count -gt 0) {
        $c = $queue[0]
        $queue.RemoveAt(0)
        if ($c -eq '.') { continue }
        if ($c -eq '..') {
            $parent = [IO.Path]::GetDirectoryName($cur)
            if ($parent) { $cur = $parent }
            continue
        }
        $next = [IO.Path]::Combine($cur, $c)
        if (-not (Test-Entry $next)) { throw "no such file or directory: $next" }
        $t = Get-LinkTarget $next
        if ($null -eq $t) {
            $cur = $next
            continue
        }
        $hops++
        if ($hops -gt 40) { throw "too many levels of links: $P" }
        if ([IO.Path]::IsPathRooted($t)) {
            $troot = [IO.Path]::GetPathRoot($t)
            if ($troot -eq '\' -or $troot -eq '/') {
                # rooted without a drive: the drive of the link
                $troot = [IO.Path]::GetPathRoot($cur)
                $rest = $t
            } else {
                $rest = $t.Substring($troot.Length)
            }
            $cur = $troot
        } else {
            $rest = $t
        }
        $parts = Split-PathParts $rest
        for ($i = $parts.Count - 1; $i -ge 0; $i--) { $queue.Insert(0, $parts[$i]) }
    }
    return (Remove-TrailingSeparator $cur)
}

function Set-UnixMode([string]$P, [int]$Mode) {
    if ($script:OnWindows) { return }
    $m = [IO.File].GetMethod('SetUnixFileMode', [type[]]@([string], [IO.UnixFileMode]))
    if ($m) {
        [IO.File]::SetUnixFileMode($P, [IO.UnixFileMode]$Mode)
    } else {
        & chmod ([Convert]::ToString($Mode, 8)) $P
        if ($LASTEXITCODE -ne 0) { throw "chmod failed: $P" }
    }
}

# Create a directory that does not exist yet with mode 0700 (NFR-005; Unix only).
function New-PrivateDirectory([string]$P) {
    if (Test-Entry $P) { throw "already exists: $P" }
    [void][IO.Directory]::CreateDirectory($P)
    Set-UnixMode $P 448
}

# Delete an entry. A link (symbolic link or junction) is deleted itself; the
# tool never enters it. A real directory is emptied entry by entry first.
function Remove-TreeSafe([string]$P) {
    $a = Get-EntryAttributes $P
    if ($null -eq $a) { return }
    $isDir = (($a -band [IO.FileAttributes]::Directory) -ne 0)
    $isLink = (($a -band [IO.FileAttributes]::ReparsePoint) -ne 0)
    if ($isLink) {
        if ($isDir -and $script:OnWindows) {
            [IO.Directory]::Delete($P, $false)
        } else {
            [IO.File]::Delete($P)
        }
        return
    }
    if ($isDir) {
        $di = [IO.DirectoryInfo]::new($P)
        foreach ($child in $di.GetFileSystemInfos()) {
            Remove-TreeSafe $child.FullName
        }
        if ($script:OnWindows -and (($a -band [IO.FileAttributes]::ReadOnly) -ne 0)) {
            [IO.File]::SetAttributes($P, ($a -band (-bnot [IO.FileAttributes]::ReadOnly)))
        }
        [IO.Directory]::Delete($P, $false)
        return
    }
    if (($a -band [IO.FileAttributes]::ReadOnly) -ne 0) {
        [IO.File]::SetAttributes($P, ($a -band (-bnot [IO.FileAttributes]::ReadOnly)))
    }
    [IO.File]::Delete($P)
}

function Write-TextFile([string]$P, [string]$Text) {
    [IO.File]::WriteAllText($P, $Text, $script:Utf8NoBom)
}

# Move a new file over an existing one (or to a new name).
function Move-FileReplace([string]$From, [string]$To) {
    if (Test-Entry $To) {
        [IO.File]::Replace($From, $To, [NullString]::Value)
    } else {
        [IO.File]::Move($From, $To)
    }
}

# ------------------------------------------------------------- name checks

function Test-ValidName([string]$Name) { return ($Name -cmatch $script:NameRe) }

# Usage error when the name is invalid. -AllowDefault accepts "default".
function Assert-Name([string]$Name, [switch]$AllowDefault) {
    if ($Name -ceq 'default') {
        if ($AllowDefault) { return }
        Stop-Usage "the name 'default' is not allowed here"
    }
    if (-not (Test-ValidName $Name)) {
        Stop-Usage "invalid profile name '$Name' (use 1 to 32 characters of a-z, 0-9, '_' and '-'; the first one is a-z or 0-9)"
    }
    if ($Name -ceq 'profile') {
        Stop-Usage "the name 'profile' is reserved"
    }
}

function Test-SettingItem([string]$Item) { return ($script:SettingItems -ccontains $Item) }

function Test-Excepted([string]$Item, [string]$Csv) {
    if ([string]::IsNullOrEmpty($Csv)) { return $false }
    return (@($Csv.Split(',')) -ccontains $Item)
}

function Remove-CsvItem([string]$Csv, [string]$Item) {
    if ([string]::IsNullOrEmpty($Csv)) { return '' }
    return ((@($Csv.Split(',')) | Where-Object { $_ -cne $Item }) -join ',')
}

# Validate the value of --except and give the normalized list.
function ConvertFrom-ExceptOption([string]$Csv) {
    if ($Csv -ceq 'none') { return '' }
    if ($Csv -eq '' -or $Csv.StartsWith(',') -or $Csv.EndsWith(',') -or $Csv.Contains(',,')) {
        Stop-Usage "invalid --except list '$Csv'"
    }
    foreach ($it in $Csv.Split(',')) {
        if ($it -cne 'plugins' -and -not (Test-SettingItem $it)) {
            Stop-Usage "unknown item '$it' in --except (setting items: $($script:SettingItems -join ' '), plugins; or the whole value 'none')"
        }
    }
    return $Csv
}

# The value of an option at index $I of $List (usage error if there is none).
function Get-OptionValue([string]$Option, [string[]]$List, [int]$I) {
    if ($I + 1 -ge $List.Count) { Stop-Usage "option $Option needs an argument" }
    $v = $List[$I + 1]
    if ($v -eq '' -or $v.StartsWith('-')) { Stop-Usage "option $Option needs an argument" }
    return $v
}

# -------------------------------------------------------------------- JSON

# A small JSON reader that keeps the text: it splits the text into tokens and
# checks the grammar. It avoids ConvertFrom-Json, which differs between
# PowerShell 5.1 and 7 (dates, keys that differ only in case, size limits).

$script:JsonTokenRe = [regex]::new('"(?:[^"\\\x00-\x1f]|\\.)*"|[{}\[\]:,]|[^\s{}\[\]:,"]+')
$script:JsonLiteralRe = '^(?:true|false|null|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)\z'

# Returns @{ Text; Tok; Pos } or $null when the text is not valid JSON.
function Read-JsonDocument([string]$Text) {
    $ms = $script:JsonTokenRe.Matches($Text)
    $n = $ms.Count
    $tok = [string[]]::new($n)
    $pos = [int[]]::new($n)
    $last = 0
    $k = 0
    foreach ($m in $ms) {
        if ($m.Index -gt $last) {
            if ($Text.Substring($last, $m.Index - $last) -notmatch '^[ \t\r\n]*\z') { return $null }
        }
        $tok[$k] = $m.Value
        $pos[$k] = $m.Index
        $last = $m.Index + $m.Length
        $k++
    }
    if ($last -lt $Text.Length -and $Text.Substring($last) -notmatch '^[ \t\r\n]*\z') { return $null }
    if ($n -eq 0) { return $null }

    # Grammar check with a stack.
    $stack = [System.Collections.Generic.List[string]]::new()
    $expect = 'value'
    for ($i = 0; $i -lt $n; $i++) {
        $t = $tok[$i]
        $closes = $false
        switch -CaseSensitive ($expect) {
            { $_ -eq 'value' -or $_ -eq 'valueOrEnd' } {
                if ($expect -eq 'valueOrEnd' -and $t -eq ']') {
                    $stack.RemoveAt($stack.Count - 1); $closes = $true
                } elseif ($t -eq '{') {
                    $stack.Add('{'); $expect = 'keyOrEnd'
                } elseif ($t -eq '[') {
                    $stack.Add('['); $expect = 'valueOrEnd'
                } elseif ($t.StartsWith('"') -or $t -cmatch $script:JsonLiteralRe) {
                    $closes = $true
                } else { return $null }
                break
            }
            { $_ -eq 'key' -or $_ -eq 'keyOrEnd' } {
                if ($expect -eq 'keyOrEnd' -and $t -eq '}') {
                    $stack.RemoveAt($stack.Count - 1); $closes = $true
                } elseif ($t.StartsWith('"')) {
                    $expect = 'colon'
                } else { return $null }
                break
            }
            'colon' {
                if ($t -ne ':') { return $null }
                $expect = 'value'
                break
            }
            'commaOrEnd' {
                $top = $stack[$stack.Count - 1]
                if ($t -eq ',') {
                    if ($top -eq '{') { $expect = 'key' } else { $expect = 'value' }
                } elseif (($t -eq '}' -and $top -eq '{') -or ($t -eq ']' -and $top -eq '[')) {
                    $stack.RemoveAt($stack.Count - 1); $closes = $true
                } else { return $null }
                break
            }
            default { return $null }
        }
        if ($closes) {
            if ($stack.Count -eq 0) { $expect = 'done' } else { $expect = 'commaOrEnd' }
        }
    }
    if ($expect -ne 'done') { return $null }
    return @{ Text = $Text; Tok = $tok; Pos = $pos }
}

function ConvertFrom-JsonString([string]$Token) {
    $inner = $Token.Substring(1, $Token.Length - 2)
    if (-not $inner.Contains('\')) { return $inner }
    return [regex]::Replace($inner, '\\(u[0-9a-fA-F]{4}|.)', {
            param($m)
            $c = $m.Groups[1].Value
            switch -CaseSensitive ($c) {
                'b' { return [string][char]8 }
                'f' { return [string][char]12 }
                'n' { return "`n" }
                'r' { return "`r" }
                't' { return "`t" }
                default {
                    if ($c.Length -eq 5) { return [string][char][Convert]::ToInt32($c.Substring(1), 16) }
                    return $c
                }
            }
        })
}

function ConvertTo-JsonString([string]$S) {
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.Append('"')
    foreach ($ch in $S.ToCharArray()) {
        $code = [int]$ch
        if ($ch -eq '"') { [void]$sb.Append('\"') }
        elseif ($ch -eq '\') { [void]$sb.Append('\\') }
        elseif ($code -eq 10) { [void]$sb.Append('\n') }
        elseif ($code -eq 13) { [void]$sb.Append('\r') }
        elseif ($code -eq 9) { [void]$sb.Append('\t') }
        elseif ($code -lt 32) { [void]$sb.Append(('\u{0:x4}' -f $code)) }
        else { [void]$sb.Append($ch) }
    }
    [void]$sb.Append('"')
    return $sb.ToString()
}

# The index of the last token of the value that starts at token $I.
function Get-JsonValueEnd($Doc, [int]$I) {
    $tok = $Doc.Tok
    $t = $tok[$I]
    if ($t -ne '{' -and $t -ne '[') { return $I }
    $depth = 0
    for ($j = $I; $j -lt $tok.Count; $j++) {
        $x = $tok[$j]
        if ($x -eq '{' -or $x -eq '[') { $depth++ }
        elseif ($x -eq '}' -or $x -eq ']') {
            $depth--
            if ($depth -eq 0) { return $j }
        }
    }
    throw 'unbalanced JSON'
}

# The members of the object that starts at token $I, in order: @{ Key; Start; End }.
function Get-JsonMembers($Doc, [int]$I) {
    $out = [System.Collections.Generic.List[object]]::new()
    $tok = $Doc.Tok
    if ($tok[$I] -ne '{') { return , $out }
    $j = $I + 1
    while ($tok[$j] -ne '}') {
        $key = ConvertFrom-JsonString $tok[$j]
        $s = $j + 2
        $e = Get-JsonValueEnd $Doc $s
        $out.Add(@{ Key = $key; Start = $s; End = $e })
        $j = $e + 1
        if ($tok[$j] -eq ',') { $j++ }
    }
    return , $out
}

# The member with this exact key (the last one, as jq does); $null if absent.
function Find-JsonMember($Members, [string]$Key) {
    $found = $null
    foreach ($m in $Members) { if ($m.Key -ceq $Key) { $found = $m } }
    return $found
}

# Compact text of the tokens from $S to $E (like jq -c, but with the original tokens).
function Get-JsonCompact($Doc, [int]$S, [int]$E) {
    $sb = [System.Text.StringBuilder]::new()
    for ($i = $S; $i -le $E; $i++) { [void]$sb.Append($Doc.Tok[$i]) }
    return $sb.ToString()
}

function Read-JsonFile([string]$P) {
    $text = [IO.File]::ReadAllText($P, $script:Utf8NoBom)
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
    return (Read-JsonDocument $text)
}

# -------------------------------------------------------- environment, claude

function Assert-Programs {
    if (-not (Get-Command claude -CommandType Application -ErrorAction SilentlyContinue)) {
        Write-Err 'required program not found on PATH: claude'
        Exit-Tool 1
    }
}

# Set CLAUDE_CONFIG_DIR for a call of claude for a profile (FR-003); returns the old value.
# Set or remove (for $null or an empty value) an environment variable of this process.
# [NullString]::Value is needed: PowerShell passes $null to a string parameter as "".
function Set-ProcessEnv([string]$Name, $Value) {
    if ($null -eq $Value -or [string]$Value -eq '') {
        [Environment]::SetEnvironmentVariable($Name, [NullString]::Value)
    } else {
        [Environment]::SetEnvironmentVariable($Name, [string]$Value)
    }
}

function Enter-ProfileEnv([string]$Name) {
    $old = [Environment]::GetEnvironmentVariable('CLAUDE_CONFIG_DIR')
    if ($Name -ceq 'default') {
        if (Test-SamePath $script:BaseDir ([IO.Path]::Combine($script:HomeDir, '.claude'))) {
            Set-ProcessEnv 'CLAUDE_CONFIG_DIR' $null
        } else {
            Set-ProcessEnv 'CLAUDE_CONFIG_DIR' $script:BaseDir
        }
    } else {
        Set-ProcessEnv 'CLAUDE_CONFIG_DIR' (Get-ProfileDir $Name)
    }
    return $old
}

function Exit-ProfileEnv($Old) {
    Set-ProcessEnv 'CLAUDE_CONFIG_DIR' $Old
}

# Call claude for a profile with the console of the caller. The exit status is in
# $script:ClaudeRc. Do not assign the result of this function: the output of claude
# goes straight to the console.
function Invoke-ClaudeFor([string]$Name, [string[]]$ClaudeArgs) {
    $ErrorActionPreference = 'Continue'
    $old = Enter-ProfileEnv $Name
    try {
        $global:LASTEXITCODE = 0
        if ($ClaudeArgs -and $ClaudeArgs.Count -gt 0) {
            & claude @ClaudeArgs
        } else {
            & claude
        }
        $script:ClaudeRc = $LASTEXITCODE
    } catch {
        Write-Err "cannot start claude: $($_.Exception.Message)"
        $script:ClaudeRc = 1
    } finally {
        Exit-ProfileEnv $old
    }
}

# Call claude for a profile, capture standard output (standard error discarded),
# no standard input. Returns @{ Rc; Out }.
function Invoke-ClaudeCapture([string]$Name, [string[]]$ClaudeArgs, [string]$InputText) {
    $ErrorActionPreference = 'Continue'
    $old = Enter-ProfileEnv $Name
    try {
        $global:LASTEXITCODE = 0
        if ($PSBoundParameters.ContainsKey('InputText')) {
            $lines = @($InputText | & claude @ClaudeArgs 2>$null)
        } else {
            $lines = @(@() | & claude @ClaudeArgs 2>$null)
        }
        $rc = $LASTEXITCODE
        return @{ Rc = $rc; Out = (($lines | ForEach-Object { "$_" }) -join "`n") }
    } catch {
        return @{ Rc = 1; Out = '' }
    } finally {
        Exit-ProfileEnv $old
    }
}

function Write-LoginEnvWarning {
    foreach ($v in @('ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN', 'CLAUDE_CODE_OAUTH_TOKEN')) {
        if ($null -ne [Environment]::GetEnvironmentVariable($v)) {
            Write-Warn "environment variable $v is set; it overrides the login that a profile stores"
        }
    }
}

function Write-SettingsOverrideWarning([string]$SettingsFile) {
    if (-not ([IO.File]::Exists($SettingsFile))) { return }
    $doc = $null
    try { $doc = Read-JsonFile $SettingsFile } catch { $doc = $null }
    if ($null -eq $doc -or $doc.Tok[0] -ne '{') { return }
    $members = Get-JsonMembers $doc 0
    if (Find-JsonMember $members 'apiKeyHelper') {
        Write-Warn "settings.json of the source contains 'apiKeyHelper'; it overrides the login that a profile stores"
    }
    $envm = Find-JsonMember $members 'env'
    if ($envm -and $doc.Tok[$envm.Start] -eq '{') {
        $em = Get-JsonMembers $doc $envm.Start
        foreach ($k in @('ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN')) {
            if (Find-JsonMember $em $k) {
                Write-Warn "settings.json of the source contains 'env.$k'; it overrides the login that a profile stores"
            }
        }
    }
}

# ---------------------------------------------------------------- launchers

# A regular file (not a link) with the marker line.
function Test-Launcher([string]$P) {
    if (-not (Test-PlainFile $P)) { return $false }
    try {
        foreach ($line in [IO.File]::ReadAllLines($P)) {
            if ($line.TrimEnd("`r") -ceq $script:LauncherMarker) { return $true }
        }
    } catch {
        return $false
    }
    return $false
}

# The bytes of a launcher. cmd.exe reads a batch file in the OEM code page.
function Get-LauncherEncoding([string]$Text) {
    if ($Text -cmatch '^[\x00-\x7f]*\z') { return [Text.Encoding]::ASCII }
    if (-not $script:OnWindows) { return $script:Utf8NoBom }
    $cp = 0
    try {
        $cp = [int](Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Nls\CodePage' -Name OEMCP -ErrorAction Stop).OEMCP
    } catch {
        $cp = [Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage
    }
    $enc = [Text.Encoding]::GetEncoding($cp)
    if ($enc.GetString($enc.GetBytes($Text)) -cne $Text) {
        throw 'the profile path has characters that cmd.exe cannot read in this code page; set CLAUDE_PROFILE_HOME to another directory'
    }
    return $enc
}

function Write-Launcher([string]$Name) {
    $path = Get-LauncherPath $Name
    $dir = Get-ProfileDir $Name
    $value = $dir
    if ($script:OnWindows) {
        # %USERPROFILE% keeps a user name with non-ASCII characters readable for cmd.exe.
        $up = $env:USERPROFILE
        if ($up -and $dir.Length -gt $up.Length -and $dir.StartsWith($up + '\', [StringComparison]::OrdinalIgnoreCase)) {
            $value = '%USERPROFILE%' + $dir.Substring($up.Length).Replace('%', '%%')
        } else {
            $value = $dir.Replace('%', '%%')
        }
    } else {
        $value = $dir.Replace('%', '%%')
    }
    $text = "@echo off`r`n" +
    "$($script:LauncherMarker)`r`n" +
    "setlocal DisableDelayedExpansion`r`n" +
    "set `"CLAUDE_CONFIG_DIR=$value`"`r`n" +
    "claude %*`r`n" +
    "exit /b %ERRORLEVEL%`r`n"
    $enc = Get-LauncherEncoding $text
    [void][IO.Directory]::CreateDirectory($script:BinDir)
    $tmp = "$path.tmp.$PID"
    try {
        [IO.File]::WriteAllText($tmp, $text, $enc)
        Set-UnixMode $tmp 493
        Move-FileReplace $tmp $path
    } catch {
        if (Test-Entry $tmp) { Remove-TreeSafe $tmp }
        throw
    }
}

function Test-OnPath([string]$Dir) {
    $cmp = Get-PathComparison
    $want = Remove-TrailingSeparator $Dir
    foreach ($e in ("$env:PATH" -split [regex]::Escape([string][IO.Path]::PathSeparator))) {
        if ($e -eq '') { continue }
        $e = Remove-TrailingSeparator ($e.Trim('"'))
        if ([string]::Equals($e, $want, $cmp)) { return $true }
    }
    return $false
}

function Write-PathNotice([string]$Dir) {
    if ($script:OnWindows) {
        $q = $Dir.Replace("'", "''")
        Write-Out "Notice: $Dir is not in PATH. Add it for your user with this PowerShell command, then open a new terminal:"
        Write-Out "[Environment]::SetEnvironmentVariable('Path', [Environment]::GetEnvironmentVariable('Path', 'User') + ';$q', 'User')"
    } else {
        Write-Out "Notice: $Dir is not in PATH. Add it with this line in your shell startup file:"
        Write-Out ('export PATH="' + $Dir + ':$PATH"')
    }
}

# ----------------------------------------------------------------- metadata

function Get-MetaValue([string]$Dir, [string]$Key) {
    $f = [IO.Path]::Combine([IO.Path]::Combine($Dir, '.claude-profile'), 'meta')
    if (-not ([IO.File]::Exists($f))) { return $null }
    foreach ($line in [IO.File]::ReadAllLines($f)) {
        $line = $line.TrimEnd("`r")
        if ($line.StartsWith("$Key=", [StringComparison]::Ordinal)) { return $line.Substring($Key.Length + 1) }
    }
    return $null
}

function Write-Meta([string]$Dir, [string]$Mode, [string]$Source, [string]$Except, [string]$Created) {
    $md = [IO.Path]::Combine($Dir, '.claude-profile')
    if (-not (Test-Directory $md)) { New-PrivateDirectory $md }
    $text = "mode=$Mode`nsource=$Source`nexcept=$Except`ncreated=$Created`ntool_version=$($script:Version)`n"
    Write-TextFile ([IO.Path]::Combine($md, 'meta')) $text
}

function Get-NowIso { return [DateTime]::UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [Globalization.CultureInfo]::InvariantCulture) }

# ------------------------------------------------------------- copy and apply

$script:NativeLinkLoaded = $false

function New-FileSystemLink([string]$Path, [string]$Target, [bool]$IsDir) {
    $fileMethod = [IO.File].GetMethod('CreateSymbolicLink', [type[]]@([string], [string]))
    if ($fileMethod) {
        if ($IsDir) { [void][IO.Directory]::CreateSymbolicLink($Path, $Target) } else { [void][IO.File]::CreateSymbolicLink($Path, $Target) }
        return
    }
    if (-not $script:OnWindows) {
        $null = New-Item -ItemType SymbolicLink -Path $Path -Value $Target -ErrorAction Stop
        return
    }
    if (-not $script:NativeLinkLoaded) {
        Add-Type -Namespace ClaudeProfile -Name NativeLink -MemberDefinition @'
[DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
[return: MarshalAs(UnmanagedType.I1)]
public static extern bool CreateSymbolicLinkW(string lpSymlinkFileName, string lpTargetFileName, int dwFlags);
'@
        $script:NativeLinkLoaded = $true
    }
    $flags = 0
    if ($IsDir) { $flags = 1 }
    # 2 = SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE (Developer Mode)
    $ok = [ClaudeProfile.NativeLink]::CreateSymbolicLinkW($Path, $Target, ($flags -bor 2))
    if (-not $ok) {
        $code = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
        if ($code -eq 87) {
            # older Windows without the flag
            $ok = [ClaudeProfile.NativeLink]::CreateSymbolicLinkW($Path, $Target, $flags)
            if (-not $ok) { $code = [Runtime.InteropServices.Marshal]::GetLastWin32Error() }
        }
        if (-not $ok) { throw ([ComponentModel.Win32Exception]::new($code)) }
    }
}

# Link an item (FR-012). A directory gets a symbolic link, or a junction if the
# symbolic link cannot be made. A file needs a symbolic link.
function New-ItemLink([string]$Path, [string]$Target, [string]$Item) {
    $isDir = Test-Directory $Target
    try {
        New-FileSystemLink $Path $Target $isDir
        return
    } catch {
        if (Test-Entry $Path) { Remove-TreeSafe $Path }
        $why = $_.Exception.Message
    }
    if ($isDir -and $script:OnWindows) {
        try {
            $null = New-Item -ItemType Junction -Path $Path -Value $Target -ErrorAction Stop
            return
        } catch {
            if (Test-Entry $Path) { Remove-TreeSafe $Path }
            throw "could not link $Item (symbolic link and junction failed: $($_.Exception.Message))"
        }
    }
    if ($script:OnWindows) {
        throw "could not link ${Item}: a symbolic link to a file needs Developer Mode or administrator rights ($why). Turn on Developer Mode (Settings > System > For developers) or use --copy"
    }
    throw "could not link ${Item}: $why"
}

# Copy an item (FR-013). A link at the top is followed; links inside stay links.
function Copy-ItemTree([string]$Src, [string]$Dst) {
    $real = Resolve-RealPath $Src
    $ok = $false
    try {
        if ($script:OnWindows) {
            if (Test-Directory $real) {
                $ErrorActionPreference = 'Continue'
                $null = & robocopy $real $Dst /E /SL /COPY:DAT /R:0 /W:0 /NFL /NDL /NJH /NJS /NP 2>&1
                $rc = $LASTEXITCODE
                $ErrorActionPreference = 'Stop'
                if ($rc -ge 8) { throw "robocopy failed with exit status $rc" }
            } else {
                [IO.File]::Copy($real, $Dst, $false)
            }
        } else {
            $ErrorActionPreference = 'Continue'
            # cp from PATH (not an alias); -P keeps links inside the tree as links
            $cpExe = @(Get-Command cp -CommandType Application -ErrorAction Stop)[0].Source
            & $cpExe -RP $real $Dst
            $rc = $LASTEXITCODE
            $ErrorActionPreference = 'Stop'
            if ($rc -ne 0) { throw "cp failed with exit status $rc" }
        }
        $ok = $true
    } finally {
        if (-not $ok -and (Test-Entry $Dst)) {
            try { Remove-TreeSafe $Dst } catch { Write-Err "could not delete the incomplete copy $Dst" }
        }
    }
}

$script:BackupDir = ''
$script:ApplyPlugins = $true

# Prepare an entry of the profile for replacement (FR-031).
function Invoke-PrepareReplace([string]$Dst, [string]$P) {
    if (Test-Link $P) {
        Remove-TreeSafe $P
        return
    }
    if (-not (Test-Entry $P)) { return }
    if (-not $script:BackupDir) {
        $base = [IO.Path]::Combine([IO.Path]::Combine($Dst, '.claude-profile'), 'backup')
        $ts = [DateTime]::Now.ToString('yyyyMMdd-HHmmss', [Globalization.CultureInfo]::InvariantCulture)
        $d = [IO.Path]::Combine($base, $ts)
        $n = 0
        while (Test-Entry $d) {
            $n++
            $d = [IO.Path]::Combine($base, "$ts-$n")
        }
        if (-not (Test-Directory $base)) {
            [void][IO.Directory]::CreateDirectory($base)
        }
        Set-UnixMode $base 448
        New-PrivateDirectory $d
        $script:BackupDir = $d
    }
    $leaf = [IO.Path]::GetFileName($P)
    $to = [IO.Path]::Combine($script:BackupDir, $leaf)
    if (Test-PlainDirectory $P) { [IO.Directory]::Move($P, $to) } else { [IO.File]::Move($P, $to) }
}

# A new value for a string of the plugin JSON files, or $null (FR-015).
function Convert-PluginPathValue([string]$V, [string[]]$Prefixes, [string]$To) {
    foreach ($a in $Prefixes) {
        if ($script:OnWindows) {
            $vn = $V.Replace('/', '\')
            $an = $a.Replace('/', '\')
            $cmp = [StringComparison]::OrdinalIgnoreCase
            $seps = @('\')
        } else {
            $vn = $V
            $an = $a
            $cmp = [StringComparison]::Ordinal
            $seps = @('/')
        }
        if ($vn.Length -eq $an.Length -and [string]::Equals($vn, $an, $cmp)) { return $To }
        if ($vn.Length -gt $an.Length -and $vn.StartsWith($an, $cmp) -and ($seps -contains [string]$vn[$an.Length])) {
            return $To + $V.Substring($an.Length)
        }
    }
    return $null
}

function Update-PluginJson([string]$File, [string[]]$Prefixes, [string]$To) {
    $doc = Read-JsonFile $File
    if ($null -eq $doc) { throw 'not valid JSON' }
    $tok = $doc.Tok
    $sb = [System.Text.StringBuilder]::new()
    $last = 0
    $changed = $false
    for ($i = 0; $i -lt $tok.Count; $i++) {
        $t = $tok[$i]
        if (-not $t.StartsWith('"')) { continue }
        if ($i + 1 -lt $tok.Count -and $tok[$i + 1] -eq ':') { continue }   # a key
        $v = ConvertFrom-JsonString $t
        $nv = Convert-PluginPathValue $v $Prefixes $To
        if ($null -eq $nv) { continue }
        $p = $doc.Pos[$i]
        [void]$sb.Append($doc.Text, $last, $p - $last)
        [void]$sb.Append((ConvertTo-JsonString $nv))
        $last = $p + $t.Length
        $changed = $true
    }
    if (-not $changed) { return }
    [void]$sb.Append($doc.Text, $last, $doc.Text.Length - $last)
    $tmp = "$File.tmp"
    Write-TextFile $tmp $sb.ToString()
    Move-FileReplace $tmp $File
}

# FR-015: delete synced and .trash, then replace the source paths.
function Repair-PluginCopy([string]$RealFrom, [string]$LogicalFrom, [string]$To) {
    try {
        Remove-TreeSafe ([IO.Path]::Combine($To, 'synced'))
        Remove-TreeSafe ([IO.Path]::Combine($To, '.trash'))
    } catch {
        Write-Err "could not delete plugins/synced or plugins/.trash: $($_.Exception.Message)"
        return $false
    }
    foreach ($f in @('installed_plugins.json', 'known_marketplaces.json')) {
        $p = [IO.Path]::Combine($To, $f)
        if (-not ([IO.File]::Exists($p))) { continue }
        try {
            Update-PluginJson $p @($RealFrom, $LogicalFrom) $To
        } catch {
            if (Test-Entry "$p.tmp") { Remove-TreeSafe "$p.tmp" }
            Write-Err "could not rewrite paths in plugins/${f}: $($_.Exception.Message)"
            return $false
        }
    }
    return $true
}

# Apply the setting items and the plugin item. Returns $true or $false.
function Invoke-ApplyItems([string]$Src, [string]$Dst, [string]$Mode, [string]$Exc) {
    foreach ($item in $script:SettingItems) {
        if (Test-Excepted $item $Exc) { continue }
        $sp = [IO.Path]::Combine($Src, $item)
        $real = $null
        if (Test-Entry $sp) {
            try { $real = Resolve-RealPath $sp } catch { $real = $null }
        }
        if ($null -eq $real) { continue }   # absent, or a link to nothing
        $dp = [IO.Path]::Combine($Dst, $item)
        try { Invoke-PrepareReplace $Dst $dp } catch {
            Write-Err "could not replace ${item}: $($_.Exception.Message)"
            return $false
        }
        if ($Mode -ceq 'link') {
            try { New-ItemLink $dp $real $item } catch {
                Write-Err $_.Exception.Message
                return $false
            }
        } else {
            try { Copy-ItemTree $sp $dp } catch {
                Write-Err "could not copy ${item}: $($_.Exception.Message)"
                return $false
            }
        }
    }
    $sp = [IO.Path]::Combine($Src, 'plugins')
    if (-not $script:ApplyPlugins -or (Test-Excepted 'plugins' $Exc) -or -not (Test-Directory $sp)) {
        return $true
    }
    $dp = [IO.Path]::Combine($Dst, 'plugins')
    try { Invoke-PrepareReplace $Dst $dp } catch {
        Write-Err "could not replace plugins: $($_.Exception.Message)"
        return $false
    }
    try {
        $from = Resolve-RealPath $sp
        Copy-ItemTree $sp $dp
    } catch {
        Write-Err "could not copy plugins: $($_.Exception.Message)"
        return $false
    }
    return (Repair-PluginCopy $from $sp $dp)
}

# ---------------------------------------------------------------------- MCP

# The global configuration file of the source (FR-019).
function Get-McpConfigFile([string]$Name) {
    if ($Name -ceq 'default') {
        $f = [IO.Path]::Combine($script:BaseDir, '.claude.json')
        if ([IO.File]::Exists($f)) { return $f }
        return [IO.Path]::Combine($script:HomeDir, '.claude.json')
    }
    return [IO.Path]::Combine((Get-ProfileDir $Name), '.claude.json')
}

function Add-McpServers([string]$From, [string]$Name) {
    $f = Get-McpConfigFile $From
    if (-not ([IO.File]::Exists($f))) {
        Write-Out 'No global configuration file for the source; no MCP server added.'
        return $true
    }
    $doc = $null
    try { $doc = Read-JsonFile $f } catch { $doc = $null }
    $servers = $null
    if ($null -ne $doc) {
        if ($doc.Tok[0] -eq '{') {
            $m = Find-JsonMember (Get-JsonMembers $doc 0) 'mcpServers'
            if ($null -eq $m -or $doc.Tok[$m.Start] -ceq 'null') {
                $servers = @{}
            } elseif ($doc.Tok[$m.Start] -eq '{') {
                $servers = @{}
                foreach ($sm in (Get-JsonMembers $doc $m.Start)) { $servers[$sm.Key] = $sm }
            }
        } elseif ($doc.Tok.Count -eq 1 -and $doc.Tok[0] -ceq 'null') {
            $servers = @{}
        }
    }
    if ($null -eq $servers) {
        Write-Err 'cannot read mcpServers from the global configuration file of the source'
        return $false
    }
    $names = [string[]]@($servers.Keys)
    if ($names.Count -eq 0) {
        Write-Out 'The source has no MCP server.'
        return $true
    }
    [Array]::Sort($names, [StringComparer]::Ordinal)
    foreach ($n in $names) {
        $sm = $servers[$n]
        $def = Get-JsonCompact $doc $sm.Start $sm.End
        $r = Invoke-ClaudeCapture $Name @('mcp', 'add-json', '--scope', 'user', $n, '-') -InputText $def
        if ($r.Rc -ne 0) {
            Write-Err "claude mcp add-json failed for server '$n'. One known cause: Claude Code refuses this call inside a Claude Code session. Run the command in a terminal."
            return $false
        }
        Write-Out "Added MCP server: $n"
    }
    return $true
}

# ------------------------------------------------------------------- remove

# Delete the directory of a profile (FR-052). Returns $true or $false.
function Remove-ProfileDir([string]$Name) {
    $d = Get-ProfileDir $Name
    if ($Name -ceq 'default' -or -not (Test-ValidName $Name) -or $Name -ceq 'profile') {
        Write-Err 'refusing to delete: invalid profile name'
        return $false
    }
    $parent = [IO.Path]::GetDirectoryName($d)
    if (-not $script:ProfileRoot -or -not $parent -or -not (Test-SamePath $parent $script:ProfileRoot) -or ([IO.Path]::GetPathRoot($script:ProfileRoot) -eq $script:ProfileRoot)) {
        Write-Err "refusing to delete: unexpected directory $d"
        return $false
    }
    if (Test-Link $d) {
        Write-Err "refusing to delete: $d is a symbolic link or junction"
        return $false
    }
    if (-not (Test-Entry $d)) { return $true }
    try {
        Remove-TreeSafe $d
    } catch {
        Write-Err "could not delete ${d}: $($_.Exception.Message)"
        return $false
    }
    return $true
}

# ----------------------------------------------------------------- commands

# Delete what this call of add created (FR-023).
function Undo-Add {
    $script:RolledBack = $true
    if ($script:CreatedLauncher) {
        try { Remove-TreeSafe $script:AddLauncher } catch { Write-Err "could not delete $($script:AddLauncher)" }
    }
    if ($script:CreatedDir) { [void](Remove-ProfileDir $script:AddName) }
}

function Stop-Add([string]$Message) {
    Write-Err $Message
    Undo-Add
    Write-Err "the profile '$($script:AddName)' was not created"
    Exit-Tool 1
}

function Invoke-Add([string[]]$A) {
    $name = ''; $mode = ''; $from = 'default'; $fromSet = $false; $exc = ''; $excSet = $false
    $withMcp = $false; $noLogin = $false; $email = ''; $emailSet = $false
    $i = 0
    while ($i -lt $A.Count) {
        $x = $A[$i]
        switch -CaseSensitive -Exact ($x) {
            { $_ -ceq '--link' -or $_ -ceq '--copy' -or $_ -ceq '--empty' } {
                $m = $x.Substring(2)
                if ($mode -and $mode -cne $m) { Stop-Usage 'options --link, --copy, and --empty exclude each other' }
                $mode = $m; $i++; break
            }
            '--from' { $from = Get-OptionValue '--from' $A $i; $fromSet = $true; $i += 2; break }
            '--except' { $exc = ConvertFrom-ExceptOption (Get-OptionValue '--except' $A $i); $excSet = $true; $i += 2; break }
            '--email' { $email = Get-OptionValue '--email' $A $i; $emailSet = $true; $i += 2; break }
            '--with-mcp' { $withMcp = $true; $i++; break }
            '--no-login' { $noLogin = $true; $i++; break }
            default {
                if ($x.StartsWith('-')) { Stop-Usage "unknown option for add: $x" }
                if ($name) { Stop-Usage "unexpected argument: $x" }
                $name = $x; $i++
            }
        }
    }
    if (-not $name) { Stop-Usage 'add needs a profile name' }
    if (-not $mode) { $mode = 'link' }
    Assert-Name $name
    Assert-Name $from -AllowDefault
    if ($mode -ceq 'empty' -and ($fromSet -or $excSet)) { Stop-Usage '--empty cannot be used together with --from or --except' }
    if ($emailSet -and $noLogin) { Stop-Usage '--email cannot be used together with --no-login' }
    Assert-Programs
    Initialize-Paths

    # Preconditions (FR-011): nothing is changed before all of them pass.
    $dir = Get-ProfileDir $name
    $launcher = Get-LauncherPath $name
    if (Test-Entry $dir) { Stop-Failure "profile '$name' already exists: $dir" }
    if ((Test-Entry $launcher) -and -not (Test-Launcher $launcher)) {
        Stop-Failure "$launcher exists and is not a $($script:Prog) launcher"
    }
    $srcDir = Get-ConfigDir $from
    if ($mode -cne 'empty') {
        if ($from -cne 'default' -and -not (Test-Directory $srcDir)) { Stop-Failure "source profile '$from' does not exist" }
        if (-not (Test-Directory $srcDir)) { Stop-Failure "source directory does not exist: $srcDir" }
    }

    Write-LoginEnvWarning
    if ($mode -cne 'empty' -and -not (Test-Excepted 'settings.json' $exc)) {
        Write-SettingsOverrideWarning ([IO.Path]::Combine($srcDir, 'settings.json'))
    }

    $script:AddName = $name
    $script:AddLauncher = $launcher
    $script:CreatedDir = $false
    $script:CreatedLauncher = $false
    $script:RolledBack = $false
    $done = $false
    try {
        # Step 2: directory and metadata (FR-010, FR-024, NFR-005)
        if (-not (Test-Directory $script:ProfileRoot)) {
            try {
                [void][IO.Directory]::CreateDirectory($script:ProfileRoot)
                Set-UnixMode $script:ProfileRoot 448
            } catch { Stop-Add "cannot create $($script:ProfileRoot)" }
        }
        try { New-PrivateDirectory $dir } catch { Stop-Add "cannot create $dir" }
        $script:CreatedDir = $true
        $metaSource = ''
        if ($mode -cne 'empty') { $metaSource = $from }
        try { Write-Meta $dir $mode $metaSource $exc (Get-NowIso) } catch { Stop-Add 'cannot write the metadata' }

        # Step 3: setting items and plugin item
        if ($mode -cne 'empty') {
            $script:BackupDir = ''
            $script:ApplyPlugins = $true
            if (-not (Invoke-ApplyItems $srcDir $dir $mode $exc)) { Stop-Add "cannot apply the settings of '$from'" }
        }

        # Step 4: MCP servers
        if ($withMcp) {
            if (-not (Add-McpServers $from $name)) { Stop-Add 'cannot add the MCP servers' }
        }

        # Step 5: launcher
        try { Write-Launcher $name } catch {
            if (Test-ExitException $_) { throw }
            Stop-Add "cannot create the launcher ${launcher}: $($_.Exception.Message)"
        }
        $script:CreatedLauncher = $true
        $done = $true
    } finally {
        if (-not $done -and -not $script:RolledBack) { Undo-Add }
    }

    Write-Out "Created profile '$name' ($mode mode): $dir"
    Write-Out "Launcher: claude-$name ($launcher)"
    Write-Out "Start it with: claude-$name   (or: $($script:Prog) run $name)"
    if (-not (Test-OnPath $script:BinDir)) { Write-PathNotice $script:BinDir }

    # Step 6: sign-in (FR-022)
    if (-not $noLogin) {
        $la = @('auth', 'login')
        if ($emailSet) { $la = @('auth', 'login', '--email', $email) }
        Invoke-ClaudeFor $name $la
        if ($script:ClaudeRc -ne 0) {
            Write-Warn 'the sign-in did not complete; the profile is kept'
            Write-Out "Sign in later with: $($script:Prog) login $name"
        }
    } else {
        Write-Out "Sign in with: $($script:Prog) login $name"
    }
    Exit-Tool 0
}

function Invoke-Sync([string[]]$A) {
    $name = ''; $mode = ''; $from = ''; $exc = ''; $excSet = $false; $plugins = $false; $excCliPlugins = $false
    $i = 0
    while ($i -lt $A.Count) {
        $x = $A[$i]
        switch -CaseSensitive -Exact ($x) {
            { $_ -ceq '--link' -or $_ -ceq '--copy' } {
                $m = $x.Substring(2)
                if ($mode -and $mode -cne $m) { Stop-Usage 'options --link and --copy exclude each other' }
                $mode = $m; $i++; break
            }
            '--from' { $from = Get-OptionValue '--from' $A $i; $i += 2; break }
            '--except' {
                $exc = ConvertFrom-ExceptOption (Get-OptionValue '--except' $A $i)
                $excSet = $true
                if (Test-Excepted 'plugins' $exc) { $excCliPlugins = $true }
                $i += 2; break
            }
            '--plugins' { $plugins = $true; $i++; break }
            default {
                if ($x.StartsWith('-')) { Stop-Usage "unknown option for sync: $x" }
                if ($name) { Stop-Usage "unexpected argument: $x" }
                $name = $x; $i++
            }
        }
    }
    if (-not $name) { Stop-Usage 'sync needs a profile name' }
    Assert-Name $name
    if ($from) { Assert-Name $from -AllowDefault }
    if ($plugins -and $excCliPlugins) { Stop-Usage '--plugins cannot be used together with --except that names plugins' }
    Assert-Programs
    Initialize-Paths

    $dir = Get-ProfileDir $name
    if (-not (Test-Directory $dir)) { Stop-Failure "profile '$name' does not exist" }
    $metaMode = Get-MetaValue $dir 'mode'
    $metaSource = Get-MetaValue $dir 'source'
    $metaExc = Get-MetaValue $dir 'except'
    $created = Get-MetaValue $dir 'created'
    if (-not $created) { $created = Get-NowIso }

    if (-not $mode) { $mode = "$metaMode" }
    if ($mode -ceq 'empty') {
        Write-Err "profile '$name' is in empty mode; give --link or --copy to apply settings"
        Exit-Tool 2
    }
    if ($mode -cne 'link' -and $mode -cne 'copy') { $mode = 'link' }
    if (-not $from) { $from = "$metaSource" }
    if (-not $from) { $from = 'default' }
    if (-not $excSet) { $exc = "$metaExc" }
    if ($plugins) {
        # FR-033: --plugins overrides a "plugins" exclusion that comes from the metadata
        $exc = Remove-CsvItem $exc 'plugins'
    }
    $script:ApplyPlugins = $plugins
    if ($from -ceq $name) { Stop-Usage 'a profile cannot be its own source' }
    $srcDir = Get-ConfigDir $from
    if ($from -cne 'default' -and -not (Test-Directory $srcDir)) { Stop-Failure "source profile '$from' does not exist" }
    if (-not (Test-Directory $srcDir)) { Stop-Failure "source directory does not exist: $srcDir" }

    if (-not (Test-Excepted 'settings.json' $exc)) {
        Write-SettingsOverrideWarning ([IO.Path]::Combine($srcDir, 'settings.json'))
    }

    $script:BackupDir = ''
    if (-not (Invoke-ApplyItems $srcDir $dir $mode $exc)) {
        if ($script:BackupDir) { Write-Out "Replaced entries were moved to: $($script:BackupDir)" }
        Stop-Failure "sync of '$name' failed"
    }
    try { Write-Meta $dir $mode $from $exc $created } catch { Stop-Failure 'cannot write the metadata' }
    Write-Out "Synced profile '$name' ($mode mode, source '$from')."
    if ($script:BackupDir) { Write-Out "Replaced entries were moved to: $($script:BackupDir)" }
    Exit-Tool 0
}

function Get-ProfileNames {
    $names = [System.Collections.Generic.List[string]]::new()
    if (Test-Directory $script:ProfileRoot) {
        foreach ($d in [IO.Directory]::GetDirectories($script:ProfileRoot)) {
            $n = [IO.Path]::GetFileName($d)
            if (-not (Test-ValidName $n) -or $n -ceq 'profile') { continue }
            $names.Add($n)
        }
    }
    $arr = $names.ToArray()
    [Array]::Sort($arr, [StringComparer]::Ordinal)
    return , $arr
}

function Format-ListLine([string]$A, [string]$B, [string]$C, [string]$D, [string]$E, [string]$F) {
    return ('{0,-16} {1,-6} {2,-16} {3,-30} {4,-12} {5}' -f $A, $B, $C, $D, $E, $F)
}

function Write-ListLine([string]$Name, [string]$Mode, [string]$Source, [string]$Launcher) {
    $r = Invoke-ClaudeCapture $Name @('auth', 'status', '--json')
    $email = '?'
    $plan = '-'
    $doc = $null
    if ($r.Out) { $doc = Read-JsonDocument $r.Out }
    if ($null -ne $doc -and $doc.Tok[0] -eq '{') {
        $members = Get-JsonMembers $doc 0
        $li = Find-JsonMember $members 'loggedIn'
        $liv = $null
        if ($li) { $liv = $doc.Tok[$li.Start] }
        if ($liv -ceq 'true') {
            $email = ''
            $em = Find-JsonMember $members 'email'
            if ($em) { $email = Get-JsonScalarText $doc $em }
            $pm = Find-JsonMember $members 'subscriptionType'
            $plan = ''
            if ($pm) { $plan = Get-JsonScalarText $doc $pm }
            if (-not $email) { $email = '?' }
            if (-not $plan) { $plan = '-' }
        } elseif ($liv -ceq 'false') {
            $email = '-'
            $plan = '-'
        }
    }
    Write-Out (Format-ListLine $Name $Mode $Source $email $plan $Launcher)
}

# The text of a member value as jq -r '.x // empty' gives it.
function Get-JsonScalarText($Doc, $Member) {
    $t = $Doc.Tok[$Member.Start]
    if ($t -ceq 'null' -or $t -ceq 'false') { return '' }
    if ($t.StartsWith('"')) { return (ConvertFrom-JsonString $t) }
    return (Get-JsonCompact $Doc $Member.Start $Member.End)
}

function Invoke-List([string[]]$A) {
    if ($A.Count -ne 0) { Stop-Usage 'list takes no arguments' }
    Assert-Programs
    Initialize-Paths
    Write-LoginEnvWarning
    Write-Out (Format-ListLine 'NAME' 'MODE' 'SOURCE' 'LOGIN' 'PLAN' 'LAUNCHER')
    Write-ListLine 'default' 'base' '-' 'claude'
    foreach ($name in (Get-ProfileNames)) {
        $d = Get-ProfileDir $name
        $mode = Get-MetaValue $d 'mode'
        if (-not $mode) { $mode = '?' }
        $source = Get-MetaValue $d 'source'
        if (-not $source) { $source = '-' }
        $launcher = '-'
        if (Test-Launcher (Get-LauncherPath $name)) { $launcher = "claude-$name" }
        Write-ListLine $name $mode $source $launcher
    }
    Exit-Tool 0
}

# An existing named profile, or default.
function Assert-ProfileExists([string]$Name) {
    if ($Name -cne 'default' -and -not (Test-Directory (Get-ProfileDir $Name))) {
        Stop-Failure "profile '$Name' does not exist"
    }
}

function Invoke-Login([string[]]$A) {
    if ($A.Count -lt 1) { Stop-Usage 'login needs a profile name' }
    $name = $A[0]
    $rest = @()
    if ($A.Count -gt 1) {
        if ($A[1] -cne '--') { Stop-Usage "unexpected argument: $($A[1]) (give options for claude after --; in a PowerShell session write '--' with quotes)" }
        if ($A.Count -gt 2) { $rest = $A[2..($A.Count - 1)] }
    }
    Assert-Name $name -AllowDefault
    Assert-Programs
    Initialize-Paths
    Write-LoginEnvWarning
    Assert-ProfileExists $name
    Invoke-ClaudeFor $name (@('auth', 'login') + $rest)
    Exit-Tool $script:ClaudeRc
}

function Invoke-Logout([string[]]$A) {
    if ($A.Count -lt 1) { Stop-Usage 'logout needs a profile name' }
    if ($A.Count -gt 1) { Stop-Usage "unexpected argument: $($A[1])" }
    Assert-Name $A[0] -AllowDefault
    Assert-Programs
    Initialize-Paths
    Assert-ProfileExists $A[0]
    Invoke-ClaudeFor $A[0] @('auth', 'logout')
    Exit-Tool $script:ClaudeRc
}

function Invoke-Run([string[]]$A) {
    if ($A.Count -lt 1) { Stop-Usage 'run needs a profile name' }
    $name = $A[0]
    $rest = @()
    if ($A.Count -gt 1) { $rest = $A[1..($A.Count - 1)] }
    Assert-Name $name -AllowDefault
    Assert-Programs
    Initialize-Paths
    Write-LoginEnvWarning
    Assert-ProfileExists $name
    Invoke-ClaudeFor $name $rest
    Exit-Tool $script:ClaudeRc
}

function Invoke-PathCommand([string[]]$A) {
    if ($A.Count -lt 1) { Stop-Usage 'path needs a profile name' }
    if ($A.Count -gt 1) { Stop-Usage "unexpected argument: $($A[1])" }
    Assert-Name $A[0] -AllowDefault
    Assert-Programs
    Initialize-Paths
    Assert-ProfileExists $A[0]
    Write-Out (Get-ConfigDir $A[0])
    Exit-Tool 0
}

function Invoke-Remove([string[]]$A) {
    $name = ''; $yes = $false
    foreach ($x in $A) {
        if ($x -ceq '--yes') { $yes = $true; continue }
        if ($x.StartsWith('-')) { Stop-Usage "unknown option for remove: $x" }
        if ($name) { Stop-Usage "unexpected argument: $x" }
        $name = $x
    }
    if (-not $name) { Stop-Usage 'remove needs a profile name' }
    Assert-Name $name
    Assert-Programs
    Initialize-Paths
    $dir = Get-ProfileDir $name
    $launcher = Get-LauncherPath $name
    if (Test-Link $dir) { Stop-Failure "refusing to remove: $dir is a symbolic link or junction" }
    if (-not (Test-Directory $dir)) { Stop-Failure "profile '$name' does not exist" }
    $meta = [IO.Path]::Combine([IO.Path]::Combine($dir, '.claude-profile'), 'meta')
    if (-not (Test-PlainFile $meta) -or (Test-Link ([IO.Path]::Combine($dir, '.claude-profile')))) {
        Stop-Failure "refusing to remove: $dir has no $($script:Prog) metadata file (.claude-profile/meta); it is not a profile of this tool"
    }

    if (-not $yes) {
        Write-Out "This deletes the profile '$name' and its launcher. The conversation history and the memory of the profile will be deleted."
        [Console]::Out.Write("Type the profile name '$name' to confirm: ")
        $line = [Console]::In.ReadLine()
        if ($line -cne $name) {
            Write-Err 'confirmation does not match; nothing was removed'
            Exit-Tool 1
        }
    }

    Invoke-ClaudeFor $name @('auth', 'logout')
    if ($script:ClaudeRc -ne 0) { Write-Warn 'the sign-out failed; the removal continues' }
    if (Test-Launcher $launcher) {
        try { [IO.File]::Delete($launcher) } catch { Stop-Failure "cannot delete the launcher $launcher" }
    }
    if (-not (Remove-ProfileDir $name)) { Stop-Failure "cannot delete $dir" }
    Write-Out "Removed profile '$name'."
    Exit-Tool 0
}

# --------------------------------------------------------------------- menu

# The menu (FR-061) asks for each value step by step and then runs the command
# with the values that the user gave, as if the user typed it.

# One line of the user; $null at end of input.
function Read-MenuLine([string]$Prompt) {
    [Console]::Out.Write($Prompt)
    $line = [Console]::In.ReadLine()
    if ($null -eq $line) { [Console]::Out.WriteLine('') }
    return $line
}

# The answer (the default for an empty line); $null at end of input.
function Read-MenuAnswer([string]$Prompt, [string]$Default) {
    $p = $Prompt
    if ($Default) { $p = "$Prompt [$Default]" }
    $line = Read-MenuLine "${p}: "
    if ($null -eq $line) { return $null }
    if ($line -eq '') { return $Default }
    return $line
}

# 'y', 'n', or $null at end of input.
function Read-MenuYesNo([string]$Question, [string]$Default) {
    $hint = 'y/N'
    if ($Default -ceq 'y') { $hint = 'Y/n' }
    while ($true) {
        $line = Read-MenuLine "$Question (${hint}): "
        if ($null -eq $line) { return $null }
        if ($line -eq '') { return $Default }
        if (@('y', 'Y', 'yes', 'YES', 'Yes') -ccontains $line) { return 'y' }
        if (@('n', 'N', 'no', 'NO', 'No') -ccontains $line) { return 'n' }
        Write-Out 'Answer y or n.'
    }
}

# The number of the choice (1..n); 0 at end of input.
function Read-MenuChoice([string]$Question, [string[]]$Choices) {
    $n = $Choices.Count
    Write-Out $Question
    for ($i = 0; $i -lt $n; $i++) { Write-Out ('  {0}) {1}' -f ($i + 1), $Choices[$i]) }
    while ($true) {
        $line = Read-MenuLine "Choose 1-${n}: "
        if ($null -eq $line) { return 0 }
        if ($line -cmatch '^[0-9]+\z') {
            $v = 0
            if ([int]::TryParse($line, [ref]$v) -and $v -ge 1 -and $v -le $n) { return $v }
        }
        Write-Out "Give a number from 1 to $n."
    }
}

# A profile from a numbered list; $null at end of input or without profiles.
function Read-MenuProfile([string]$Question, [bool]$WithDefault) {
    $names = @()
    if ($WithDefault) { $names = @('default') }
    $names = @($names) + @(Get-ProfileNames)
    if ($names.Count -eq 0) {
        Write-Out 'There is no profile yet. Add one first.'
        return $null
    }
    $pick = Read-MenuChoice $Question $names
    if ($pick -eq 0) { return $null }
    return $names[$pick - 1]
}

function Format-ShownArgument([string]$X) {
    if ($X -cmatch '^[A-Za-z0-9_.,@/:=+-]+\z') { return $X }
    return "'" + $X.Replace("'", "''") + "'"
}

# Run a command as main does; the exit status does not end the menu.
function Invoke-MenuCommand([string[]]$CmdArgs) {
    try {
        Invoke-Main $CmdArgs
    } catch {
        if (-not (Test-ExitException $_)) { throw }
    }
}

# Show the command, ask, and run it. $false at end of input.
function Invoke-MenuConfirmRun([string[]]$CmdArgs) {
    $shown = $script:Prog
    foreach ($a in $CmdArgs) { $shown += ' ' + (Format-ShownArgument $a) }
    Write-Out ''
    Write-Out "Command: $shown"
    $yn = Read-MenuYesNo 'Run it?' 'y'
    if ($null -eq $yn) { return $false }
    if ($yn -ceq 'n') {
        Write-Out 'Cancelled.'
        return $true
    }
    Invoke-MenuCommand $CmdArgs
    return $true
}

# $false at end of input.
function Invoke-MenuAdd {
    while ($true) {
        $name = Read-MenuAnswer "New profile name (a-z, 0-9, '_', '-'; empty line cancels)" ''
        if ($null -eq $name) { return $false }
        if ($name -eq '') {
            Write-Out 'Cancelled.'
            return $true
        }
        if (-not (Test-ValidName $name) -or $name -ceq 'default' -or $name -ceq 'profile') {
            Write-Out "Invalid name. Use 1 to 32 characters of a-z, 0-9, '_' and '-'. 'default' and 'profile' are not allowed."
        } elseif (Test-Entry (Get-ProfileDir $name)) {
            Write-Out "Profile '$name' already exists."
        } else {
            break
        }
    }
    $cmd = [System.Collections.Generic.List[string]]::new()
    $cmd.Add('add'); $cmd.Add($name)

    $pick = Read-MenuChoice 'How does the profile get its settings?' @(
        'link  - share the settings of a source (a change shows in both)',
        'copy  - copy the settings of a source (independent)',
        'empty - start without settings')
    if ($pick -eq 0) { return $false }
    $mode = @('link', 'copy', 'empty')[$pick - 1]
    $cmd.Add("--$mode")

    if ($mode -cne 'empty') {
        $from = Read-MenuProfile 'Source of the settings:' $true
        if ($null -eq $from) { return $false }
        if ($from -cne 'default') { $cmd.Add('--from'); $cmd.Add($from) }
        Write-Out "Setting items: $($script:SettingItems -join ' ') plugins"
        while ($true) {
            $exc = Read-MenuAnswer 'Items to leave out, separated by commas (empty line: none)' ''
            if ($null -eq $exc) { return $false }
            $exc = $exc.Replace(' ', '')
            if ($exc -eq '') { break }
            $bad = ''
            foreach ($it in $exc.Split(',')) {
                if ($it -eq '' -or ($it -cne 'plugins' -and -not (Test-SettingItem $it))) { $bad += " '$it'" }
            }
            if ($exc.StartsWith(',') -or $exc.EndsWith(',') -or $exc.Contains(',,')) { $bad += ' (empty item)' }
            if (-not $bad) { break }
            Write-Out "Unknown item:$bad"
        }
        if ($exc) { $cmd.Add('--except'); $cmd.Add($exc) }
        $yn = Read-MenuYesNo 'Add the MCP servers of the source too?' 'n'
        if ($null -eq $yn) { return $false }
        if ($yn -ceq 'y') { $cmd.Add('--with-mcp') }
    }

    $yn = Read-MenuYesNo 'Sign in now?' 'y'
    if ($null -eq $yn) { return $false }
    if ($yn -ceq 'y') {
        $em = Read-MenuAnswer 'Email address for the sign-in (empty line: choose in the browser)' ''
        if ($null -eq $em) { return $false }
        if ($em) { $cmd.Add('--email'); $cmd.Add($em) }
    } else {
        $cmd.Add('--no-login')
    }
    return (Invoke-MenuConfirmRun $cmd.ToArray())
}

# $false at end of input.
function Invoke-MenuSync {
    $name = Read-MenuProfile 'Profile to sync:' $false
    if ($null -eq $name) { return $false }
    $cmd = [System.Collections.Generic.List[string]]::new()
    $cmd.Add('sync'); $cmd.Add($name)
    $mode = Get-MetaValue (Get-ProfileDir $name) 'mode'
    if (-not $mode) { $mode = '?' }
    $pick = Read-MenuChoice "Mode (now: $mode):" @('keep the mode', 'link', 'copy')
    if ($pick -eq 0) { return $false }
    if ($pick -eq 2) { $cmd.Add('--link') }
    if ($pick -eq 3) { $cmd.Add('--copy') }
    $yn = Read-MenuYesNo 'Copy the plugins directory again too?' 'n'
    if ($null -eq $yn) { return $false }
    if ($yn -ceq 'y') { $cmd.Add('--plugins') }
    return (Invoke-MenuConfirmRun $cmd.ToArray())
}

function Invoke-Menu([string[]]$A) {
    if ($A.Count -ne 0) { Stop-Usage 'menu takes no arguments' }
    Assert-Programs
    Initialize-Paths
    while ($true) {
        Write-Out ''
        $pick = Read-MenuChoice "$($script:Prog) $($script:Version) - what do you want to do?" @(
            'List the profiles',
            'Add a profile',
            'Sync the settings of a profile',
            'Sign in',
            'Sign out',
            'Start Claude Code with a profile',
            'Show the configuration directory',
            'Remove a profile',
            'Quit')
        switch ($pick) {
            0 { Exit-Tool 0 }
            1 { Invoke-MenuCommand @('list') }
            2 { if (-not (Invoke-MenuAdd)) { Exit-Tool 0 } }
            3 { if (-not (Invoke-MenuSync)) { Exit-Tool 0 } }
            4 { $n = Read-MenuProfile 'Profile to sign in:' $true; if ($null -ne $n) { Invoke-MenuCommand @('login', $n) } }
            5 { $n = Read-MenuProfile 'Profile to sign out:' $true; if ($null -ne $n) { Invoke-MenuCommand @('logout', $n) } }
            6 { $n = Read-MenuProfile 'Profile to start:' $true; if ($null -ne $n) { Invoke-MenuCommand @('run', $n) } }
            7 { $n = Read-MenuProfile 'Profile:' $true; if ($null -ne $n) { Invoke-MenuCommand @('path', $n) } }
            8 { $n = Read-MenuProfile 'Profile to remove:' $false; if ($null -ne $n) { Invoke-MenuCommand @('remove', $n) } }
            9 { Exit-Tool 0 }
        }
    }
}

# --------------------------------------------------------------------- main

function Invoke-Main([string[]]$A) {
    if ($null -eq $A -or $A.Count -eq 0) {
        if (-not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected) {
            Invoke-Menu @()
        }
        [Console]::Error.WriteLine((Get-UsageText))
        Exit-Tool 2
    }
    $cmd = $A[0]
    $rest = @()
    if ($A.Count -gt 1) { $rest = [string[]]$A[1..($A.Count - 1)] }
    switch -CaseSensitive -Exact ($cmd) {
        { $_ -ceq 'help' -or $_ -ceq '--help' -or $_ -ceq '-h' } {
            if ($rest.Count -ne 0) { Stop-Usage 'help takes no arguments' }
            Write-Out (Get-UsageText)
            Exit-Tool 0
        }
        { $_ -ceq 'version' -or $_ -ceq '--version' } {
            if ($rest.Count -ne 0) { Stop-Usage 'version takes no arguments' }
            Write-Out "$($script:Prog) $($script:Version)"
            Exit-Tool 0
        }
        'add' { Invoke-Add $rest }
        'sync' { Invoke-Sync $rest }
        'list' { Invoke-List $rest }
        'login' { Invoke-Login $rest }
        'logout' { Invoke-Logout $rest }
        'run' { Invoke-Run $rest }
        'path' { Invoke-PathCommand $rest }
        'remove' { Invoke-Remove $rest }
        'menu' { Invoke-Menu $rest }
        default { Stop-Usage "unknown command: $cmd" }
    }
}

$script:ExitCode = 0
try {
    Invoke-Main $script:Argv
} catch {
    if (Test-ExitException $_) {
        $script:ExitCode = [int]$_.Exception.Data['ExitCode']
    } else {
        Write-Err "unexpected failure: $($_.Exception.Message)"
        $script:ExitCode = 1
    }
}
[Console]::Out.Flush()
exit $script:ExitCode
