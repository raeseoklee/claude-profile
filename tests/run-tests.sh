#!/bin/bash
# Automated tests for claude-profile (docs/requirements.md, section 4, method T).
# Uses a temporary HOME and a replacement "claude" program. Bash 3.2 compatible.
# The real claude, ~/.claude, ~/.claude.json, and the Keychain are never used.

set -u

SELF_DIR=$(cd "$(dirname "$0")" && pwd -P)
PROJECT_DIR=$(cd "$SELF_DIR/.." && pwd -P)
TOOL="$PROJECT_DIR/bin/claude-profile"
ORIG_PATH=$PATH

T=$(mktemp -d "${TMPDIR:-/tmp}/claude-profile-test.XXXXXX") || exit 1
T=$(cd "$T" && pwd -P)
case $T in
  */claude-profile-test.*) ;;
  *)
    echo "unexpected temporary directory: $T" >&2
    exit 1
    ;;
esac
trap 'rm -rf -- "$T"' EXIT
trap 'exit 130' INT TERM

# From here on, HOME is inside the temporary directory.
HOME=$T/home0
export HOME
mkdir -p "$HOME"
unset CLAUDE_CONFIG_DIR ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN

IO=$T/io
STUBBIN=$T/stubbin
CPWRAP=$T/cpwrap
mkdir -p "$IO" "$STUBBIN" "$CPWRAP"

# ------------------------------------------------------------ replacement claude

cat >"$STUBBIN/claude" <<'EOF'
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
EOF
chmod 0755 "$STUBBIN/claude"

# A replacement cp: CP_MODE=clonefail fails for a clone option (-c, --reflink) and leaves
# an incomplete copy; CP_MODE=fail always fails.
cat >"$CPWRAP/cp" <<'EOF'
#!/bin/bash
echo "$*" >>"${CP_LOG:-/dev/null}"
clone=0
for a in "$@"; do
  case $a in
    --) break ;;
    --reflink*) clone=1 ;;
    --*) ;;
    -*) case $a in *c*) clone=1 ;; esac ;;
  esac
done
if [ "${CP_MODE:-}" = clonefail ] && [ "$clone" = 1 ]; then
  last="${!#}"
  mkdir -p "$last"
  : >"$last/partial"
  echo "clonefile failed: Cross-device link" >&2
  exit 1
fi
if [ "${CP_MODE:-}" = fail ]; then
  echo "cp: forced failure" >&2
  exit 1
fi
exec /bin/cp "$@"
EOF
chmod 0755 "$CPWRAP/cp"

PATH=$STUBBIN:$ORIG_PATH
export PATH
if [ "$(command -v claude)" != "$STUBBIN/claude" ]; then
  echo "the replacement claude is not first on PATH; stopping" >&2
  exit 1
fi

# A PATH that has the basic tools but not claude or jq (for FR-005).
TB_BASE=$T/tb-base
TB_NOCLAUDE=$T/tb-noclaude
TB_NOJQ=$T/tb-nojq
mkdir -p "$TB_BASE" "$TB_NOCLAUDE" "$TB_NOJQ"
for c in mkdir chmod cp rm mv ln date env cat dirname basename sort ls grep sed awk readlink uname find realpath; do
  p=$(PATH=$ORIG_PATH command -v "$c") && ln -s "$p" "$TB_BASE/$c"
  [ -e "$TB_BASE/$c" ] && { ln -s "$p" "$TB_NOCLAUDE/$c"; ln -s "$p" "$TB_NOJQ/$c"; }
done
ln -s "$(PATH=$ORIG_PATH command -v jq)" "$TB_NOCLAUDE/jq"
ln -s "$STUBBIN/claude" "$TB_NOJQ/claude"

# ------------------------------------------------------------------- helpers

PASS=0
FAIL=0
ok() {
  PASS=$((PASS + 1))
  printf 'ok %s %s\n' "$1" "$2"
}
nok() {
  FAIL=$((FAIL + 1))
  printf 'not ok %s %s\n' "$1" "$2"
}
res() { # <id> <description> <status>
  if [ "$3" -eq 0 ]; then ok "$1" "$2"; else nok "$1" "$2"; fi
}
rs() { # <id> <description>: result of the previous command
  local s=$?
  res "$1" "$2" "$s"
}
has() { # <text> <fragment>
  case $1 in
    *"$2"*) return 0 ;;
  esac
  return 1
}

IN_FILE=/dev/null
RC=0
OUT=""
ERR=""
tool() {
  /bin/bash "$TOOL" "$@" >"$IO/out" 2>"$IO/err" <"$IN_FILE"
  RC=$?
  OUT=$(<"$IO/out")
  ERR=$(<"$IO/err")
}
tool_in() { # <stdin text> <args...>
  printf '%s\n' "$1" >"$IO/in"
  shift
  IN_FILE=$IO/in tool "$@"
}

calls() { grep '^CALL' "$STUB_LOG"; }
env_lines() { grep '^ENV' "$STUB_LOG"; }
mget() { sed -n "s/^$2=//p" "$1"; }
mode_of() {
  if [ "$(uname -s)" = Darwin ]; then
    stat -f %Lp "$1"
  else
    stat -c %a "$1"
  fi
}
rp() { # <path>: the path with all links resolved
  if [ -x /bin/realpath ]; then /bin/realpath "$1"; else realpath "$1"; fi
}

tree_sum() { # <dir>
  (
    cd "$1" || exit 1
    find . | LC_ALL=C sort | while IFS= read -r p; do
      if [ -L "$p" ]; then
        printf 'L %s %s\n' "$p" "$(readlink "$p")"
      elif [ -f "$p" ]; then
        printf 'F %s %s\n' "$p" "$(cksum <"$p")"
      else
        printf 'D %s\n' "$p"
      fi
    done
  )
}

NENV=0
newenv() {
  NENV=$((NENV + 1))
  E=$T/e$NENV
  mkdir -p "$E/home" "$E/bin"
  HOME=$E/home
  CLAUDE_PROFILE_HOME=$E/profiles
  CLAUDE_PROFILE_BASE=$HOME/.claude
  CLAUDE_PROFILE_BIN=$E/bin
  STUB_LOG=$T/stub-$NENV.log
  : >"$STUB_LOG"
  export HOME CLAUDE_PROFILE_HOME CLAUDE_PROFILE_BASE CLAUDE_PROFILE_BIN STUB_LOG
  unset STUB_LOGIN_FAIL STUB_LOGOUT_FAIL STUB_MCP_FAIL STUB_STATUS_GARBAGE STUB_PROBE_LAUNCHER STUB_PROBE_DIR
  unset CP_MODE CP_LOG CLAUDE_CONFIG_DIR ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN
  PATH=$STUBBIN:$ORIG_PATH
  export PATH
  IN_FILE=/dev/null
  ROOT=$CLAUDE_PROFILE_HOME
  BIN=$CLAUDE_PROFILE_BIN
  BASE=$CLAUDE_PROFILE_BASE
}

MCP_JSON='{"projects":{"/example":{"history":[]}},"mcpServers":{"alpha":{"type":"stdio","command":"npx","args":["-y","pkg"],"env":{"TOKEN":"SECRET-VALUE-123"}},"beta":{"type":"http","url":"https://example.com/mcp"}}}'
ACCOUNT_STATE=(.claude.json .credentials.json history.jsonl remote-settings.json policy-limits.json projects sessions backups)

# A base directory with setting items, plugins, and account state.
mkbase() {
  local b=$CLAUDE_PROFILE_BASE
  mkdir -p "$b/commands" "$b/skills/s1" "$b/plugins/cache/p1" "$b/plugins/synced" "$b/plugins/.trash" \
    "$b/projects/p" "$b/sessions" "$b/backups"
  printf '{"model":"opus"}\n' >"$b/settings.json"
  printf '# memory\n' >"$b/CLAUDE.md"
  printf '{}\n' >"$b/keybindings.json"
  printf 'cmd\n' >"$b/commands/c.md"
  printf 'skill\n' >"$b/skills/s1/SKILL.md"
  PFROM=$(cd "$b/plugins" && pwd -P)
  printf '{"version":2,"plugins":{"p1@m":[{"installPath":"%s/cache/p1","version":"1"}]}}\n' "$PFROM" >"$b/plugins/installed_plugins.json"
  printf '{"m":{"installLocation":"%s/marketplaces/m","source":{"source":"github"}}}\n' "$PFROM" >"$b/plugins/known_marketplaces.json"
  printf 'payload\n' >"$b/plugins/cache/p1/file.txt"
  printf 'synced\n' >"$b/plugins/synced/s.txt"
  printf 'trash\n' >"$b/plugins/.trash/t.txt"
  printf '%s\n' "$MCP_JSON" >"$b/.claude.json"
  printf 'SECRET-STATE-1\n' >"$b/.credentials.json"
  printf 'h\n' >"$b/history.jsonl"
  printf 'r\n' >"$b/remote-settings.json"
  printf 'p\n' >"$b/policy-limits.json"
  printf 'x\n' >"$b/projects/p/x"
  printf 's\n' >"$b/sessions/s"
  printf 'b\n' >"$b/backups/b"
}

# ============================================================== FR-001

newenv
mkbase
for n in a work-1 a_b 0x abcdefghijklmnopqrstuvwxyz012345; do
  tool add "$n" --empty --no-login
  [ "$RC" -eq 0 ] && [ -d "$ROOT/$n" ]
  rs FR-001 "valid name accepted: $n"
done
before=$(ls -A "$ROOT"; ls -A "$BIN")
for n in Work _a a.b "a b" a/b abcdefghijklmnopqrstuvwxyz0123456 .. default profile; do
  tool add "$n" --empty --no-login
  after=$(ls -A "$ROOT"; ls -A "$BIN")
  [ "$RC" -eq 2 ] && [ "$before" = "$after" ] && [ -n "$ERR" ]
  rs FR-001 "invalid name refused with status 2 and no file: '$n'"
done
tool add y --from default --no-login
[ "$RC" -eq 0 ]
rs FR-001 "default accepted as argument of --from"
tool login default
r1=$RC
tool logout default
r2=$RC
tool run default
r3=$RC
tool path default
r4=$RC
[ "$r1" -eq 0 ] && [ "$r2" -eq 0 ] && [ "$r3" -eq 0 ] && [ "$r4" -eq 0 ]
rs FR-001 "default accepted for login, logout, run, path"
tool sync default
r1=$RC
tool remove default --yes
r2=$RC
[ "$r1" -eq 2 ] && [ "$r2" -eq 2 ]
rs FR-001 "default refused for sync and remove (status 2)"
tool path profile
[ "$RC" -eq 2 ]
rs FR-001 "name 'profile' refused for path"

# ============================================================== FR-002

newenv
tool add x --empty --no-login
tool path x
p=$OUT
[ "$p" = "$ROOT/x" ] && [ -d "$ROOT/x" ] && [ -f "$BIN/claude-x" ]
rs FR-002 "environment variables replace the profile root and the launcher directory"
mkbase
tool path default
[ "$OUT" = "$BASE" ]
rs FR-002 "CLAUDE_PROFILE_BASE replaces the base directory"
case $p in "$T"/*) r=0 ;; *) r=1 ;; esac
case $ROOT in "$T"/*) :;; *) r=1 ;; esac
res FR-002 "all paths of a test are below the temporary directory" "$r"
(
  unset CLAUDE_PROFILE_HOME CLAUDE_PROFILE_BASE CLAUDE_PROFILE_BIN
  tool add d1 --empty --no-login
  [ "$RC" -eq 0 ] && [ -d "$HOME/.claude-profiles/d1" ] && [ -f "$HOME/.local/bin/claude-d1" ]
)
rs FR-002 "defaults are \$HOME/.claude-profiles and \$HOME/.local/bin"
(
  CLAUDE_PROFILE_HOME=""
  CLAUDE_PROFILE_BIN=""
  export CLAUDE_PROFILE_HOME CLAUDE_PROFILE_BIN
  unset CLAUDE_PROFILE_BASE
  tool add d2 --empty --no-login
  tool path default
  [ -d "$HOME/.claude-profiles/d2" ] && [ -f "$HOME/.local/bin/claude-d2" ] && [ "$OUT" = "$HOME/.claude" ]
)
rs FR-002 "an empty variable is treated as not set"

# ============================================================== FR-003

newenv
tool add x --empty --no-login
: >"$STUB_LOG"
CLAUDE_CONFIG_DIR=/evil tool run x a
[ "$(env_lines)" = "ENV CLAUDE_CONFIG_DIR=$ROOT/x" ]
rs FR-003 "run sets CLAUDE_CONFIG_DIR to the profile directory; a caller value is ignored"
: >"$STUB_LOG"
CLAUDE_CONFIG_DIR=/evil tool run default a
[ "$(env_lines)" = "ENV CLAUDE_CONFIG_DIR=<unset>" ]
rs FR-003 "default: variable removed when the base is \$HOME/.claude (caller value ignored)"
: >"$STUB_LOG"
CLAUDE_PROFILE_BASE=$E/otherbase CLAUDE_CONFIG_DIR=/evil tool run default a
[ "$(env_lines)" = "ENV CLAUDE_CONFIG_DIR=$E/otherbase" ]
rs FR-003 "default: variable set to the base directory when the base is not \$HOME/.claude"
: >"$STUB_LOG"
CLAUDE_CONFIG_DIR=/evil tool login x
CLAUDE_CONFIG_DIR=/evil tool logout x
CLAUDE_CONFIG_DIR=/evil tool list
n_bad=$(env_lines | grep -v "^ENV CLAUDE_CONFIG_DIR=$ROOT/x\$" | grep -vc '^ENV CLAUDE_CONFIG_DIR=<unset>$')
[ "$n_bad" -eq 0 ] && [ "$(env_lines | grep -c "=$ROOT/x\$")" -ge 3 ]
rs FR-003 "login, logout, list also use the profile directory"

# ============================================================== FR-004

expect_usage() { # <description> <args...>
  local d=$1
  shift
  tool "$@"
  [ "$RC" -eq 2 ] && [ -n "$ERR" ] && [ -z "$OUT" ]
  rs FR-004 "usage error gives status 2, message on stderr: $d"
}
newenv
expect_usage "unknown command" bogus
expect_usage "add without name" add
expect_usage "unknown option" add x --bogus
expect_usage "missing option argument --from" add x --from
expect_usage "missing option argument --except" add x --except
expect_usage "missing option argument --email" add x --email
expect_usage "option argument that is an option" add x --from --copy
expect_usage "invalid name" add Bad
expect_usage "options that exclude each other" add x --link --copy
expect_usage "empty with --from" add x --empty --from default
expect_usage "empty with --except" add x --empty --except skills
expect_usage "unknown --except item" add x --except nosuch
expect_usage "sync without name" sync
expect_usage "sync unknown option" sync x --bogus
expect_usage "sync with --empty" sync x --empty
expect_usage "list with argument" list extra
expect_usage "login without name" login
expect_usage "logout without name" logout
expect_usage "run without name" run
expect_usage "path without name" path
expect_usage "path with two names" path a b
expect_usage "remove without name" remove
expect_usage "remove unknown option" remove x --bogus
expect_usage "login with a stray argument" login x y
tool path nosuch
[ "$RC" -eq 1 ] && [ -n "$ERR" ] && [ -z "$OUT" ]
rs FR-004 "runtime failure gives status 1, message on stderr"
tool add x --empty --no-login
[ "$RC" -eq 0 ]
rs FR-004 "success gives status 0"

# ============================================================== FR-005

newenv
mkbase
PATH=$TB_NOCLAUDE tool add x --no-login
[ "$RC" -eq 1 ] && has "$ERR" claude && [ ! -e "$ROOT" ] && [ -z "$(ls -A "$BIN")" ]
rs FR-005 "PATH without claude: status 1, claude named, no file created"
PATH=$TB_NOJQ tool add x --no-login
[ "$RC" -eq 1 ] && has "$ERR" jq && [ ! -e "$ROOT" ] && [ -z "$(ls -A "$BIN")" ]
rs FR-005 "PATH without jq: status 1, jq named, no file created"
PATH=$TB_BASE tool add x --no-login
[ "$RC" -eq 1 ] && has "$ERR" claude && has "$ERR" jq
rs FR-005 "PATH without both: both programs named"
for c in list "path default" "login default" "logout default" "run default"; do
  # shellcheck disable=SC2086 # word splitting of the example command is intended
  PATH=$TB_NOCLAUDE tool $c
  [ "$RC" -eq 1 ] && has "$ERR" claude
  rs FR-005 "command '$c' needs claude"
done
PATH=$TB_BASE tool help
r1=$RC
PATH=$TB_BASE tool version
r2=$RC
[ "$r1" -eq 0 ] && [ "$r2" -eq 0 ]
rs FR-005 "help and version work without claude and jq"

# ============================================================== FR-006

for v in ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN; do
  newenv
  tool add x --empty --no-login
  export "$v=SECRET-VALUE-ENV"
  tool add y --empty --no-login
  r1=0
  has "$ERR" "$v" || r1=1
  has "$ERR$OUT" SECRET-VALUE-ENV && r1=1
  for c in list "login x" "run x"; do
    # shellcheck disable=SC2086 # word splitting of the example command is intended
    tool $c
    has "$ERR" "$v" || r1=1
    has "$ERR$OUT" SECRET-VALUE-ENV && r1=1
  done
  unset "$v"
  res FR-006 "warning names $v and not its value (add, list, login, run)" "$r1"
done
newenv
tool add x --empty --no-login
tool list
r=0
has "$ERR" warning && r=1
res FR-006 "no warning when no override is set" "$r"
newenv
mkbase
printf '{"apiKeyHelper":"/bin/SECRET-VALUE-HELPER","env":{"ANTHROPIC_API_KEY":"SECRET-VALUE-KEY","ANTHROPIC_AUTH_TOKEN":"SECRET-VALUE-TOK","OTHER":"1"}}\n' >"$BASE/settings.json"
tool add x --no-login
[ "$RC" -eq 0 ] && has "$ERR" apiKeyHelper && has "$ERR" ANTHROPIC_API_KEY && has "$ERR" ANTHROPIC_AUTH_TOKEN && ! has "$ERR$OUT" SECRET-VALUE
rs FR-006 "add: warning for settings.json keys, names only"
tool sync x
[ "$RC" -eq 0 ] && has "$ERR" apiKeyHelper && has "$ERR" ANTHROPIC_API_KEY && ! has "$ERR$OUT" SECRET-VALUE
rs FR-006 "sync: warning for settings.json keys, names only"
tool add z --no-login --except settings.json
r=0
has "$ERR" apiKeyHelper && r=1
res FR-006 "no settings warning when settings.json is not applied" "$r"
tool add w --empty --no-login
r=0
has "$ERR" apiKeyHelper && r=1
res FR-006 "no settings warning in empty mode" "$r"

# ============================================================== FR-010 FR-019 NFR-008 NFR-010

newenv
mkbase
STUB_PROBE_LAUNCHER=$BIN/claude-w tool add w --with-mcp --email user@example.com
exp='CALL [mcp] [add-json] [--scope] [user] [alpha] [-]
CALL [mcp] [add-json] [--scope] [user] [beta] [-]
CALL [auth] [login] [--email] [user@example.com]'
[ "$RC" -eq 0 ] && [ "$(calls)" = "$exp" ]
rs FR-010 "sequence of claude calls: mcp servers, then sign-in"
[ -d "$ROOT/w" ] && [ -f "$ROOT/w/.claude-profile/meta" ] && [ -L "$ROOT/w/settings.json" ] && [ -x "$BIN/claude-w" ] && [ -d "$ROOT/w/plugins" ]
rs FR-010 "resulting files: directory, metadata, links, plugins, launcher"
grep -q '^PROBE launcher=1' "$STUB_LOG"
rs FR-010 "the launcher exists before the sign-in starts"
[ "$(env_lines | sort -u)" = "ENV CLAUDE_CONFIG_DIR=$ROOT/w" ]
rs FR-010 "all calls use the new profile directory"
[ "$(grep '^HOME=' "$STUB_LOG" | sort -u)" = "HOME=$HOME" ] && case $HOME in "$T"/*) true ;; *) false ;; esac
rs NFR-008 "the tool runs with HOME set to the temporary directory; claude sees the same HOME"
has "$OUT" "claude-w" && has "$OUT" "Start it with: claude-w"
rs NFR-010 "messages after add: launcher name and start command (English)"
# FR-019
[ "$(calls | grep -c 'mcp')" -eq 2 ] && grep -qF "STDIN $(jq -c '.mcpServers.alpha' "$BASE/.claude.json")" "$STUB_LOG" \
  && grep -qF "STDIN $(jq -c '.mcpServers.beta' "$BASE/.claude.json")" "$STUB_LOG"
rs FR-019 "one call per server, definition on standard input"
has "$OUT" "alpha" && has "$OUT" "beta" && ! has "$OUT$ERR" SECRET-VALUE-123 && ! has "$OUT$ERR" "https://example.com/mcp" && ! has "$OUT$ERR" '"command"'
r=$?
FR019_R=$r
res FR-019 "names only in the output; no definition, no secret value" "$FR019_R"
res NFR-002 "a secret value of a test server definition is absent from the output" "$FR019_R"
grep -q 'SECRET-VALUE-123' "$STUB_LOG" && [ ! -e "$ROOT/w/.claude.json" ]
rs FR-019 "the definition reaches claude only on standard input; no other global key is copied"
: >"$STUB_LOG"
tool add nomcp --no-login
[ "$RC" -eq 0 ] && [ "$(calls | grep -c 'mcp')" -eq 0 ]
rs FR-019 "without --with-mcp: no mcp call"
# HOME fallback for the default source
newenv
mkbase
rm -f "$BASE/.claude.json"
printf '%s\n' "$MCP_JSON" >"$HOME/.claude.json"
tool add h1 --with-mcp --no-login
[ "$RC" -eq 0 ] && [ "$(calls | grep -c 'mcp')" -eq 2 ]
rs FR-019 "default source: \$HOME/.claude.json is used when the base has no .claude.json"
# a named profile as the source
newenv
mkbase
tool add src --empty --no-login
printf '{"mcpServers":{"gamma":{"type":"http","url":"https://example.com/g"}}}\n' >"$ROOT/src/.claude.json"
: >"$STUB_LOG"
tool add m2 --from src --with-mcp --no-login
[ "$RC" -eq 0 ] && [ "$(calls)" = "CALL [mcp] [add-json] [--scope] [user] [gamma] [-]" ] && has "$OUT" gamma
rs FR-019 "named source: servers come from <profile>/.claude.json"
: >"$STUB_LOG"
tool add m3 --empty --with-mcp --no-login
[ "$RC" -eq 0 ] && [ "$(calls | grep -c mcp)" -eq 2 ]
rs FR-019 "empty mode with --with-mcp reads the default source"

# ============================================================== FR-011

newenv
mkbase
tool add p --no-login
snap1=$(tree_sum "$E")
tool add p --no-login
snap2=$(tree_sum "$E")
[ "$RC" -eq 1 ] && [ -n "$ERR" ] && [ "$snap1" = "$snap2" ]
rs FR-011 "profile directory exists: message, nothing changed"
newenv
mkbase
printf '#!/bin/sh\necho mine\n' >"$BIN/claude-f"
snap1=$(tree_sum "$E")
tool add f --no-login
snap2=$(tree_sum "$E")
[ "$RC" -eq 1 ] && [ -n "$ERR" ] && [ "$snap1" = "$snap2" ] && [ ! -e "$ROOT" ]
rs FR-011 "foreign launcher: message, nothing changed"
res FR-020 "a foreign file at the launcher path is not replaced" "$([ "$(cat "$BIN/claude-f")" = '#!/bin/sh
echo mine' ] && echo 0 || echo 1)"
tool add stale --empty --no-login
rm -rf "$ROOT/stale"
tool add stale --empty --no-login
[ "$RC" -eq 0 ] && [ -d "$ROOT/stale" ]
rs FR-011 "a launcher of this tool at the launcher path is accepted"
for spec in "add q --link --copy" "add q --empty --from default" "add q --empty --except skills" "add q --except nosuch" "add q --from nosuch" "add Bad"; do
  snap1=$(tree_sum "$E")
  # shellcheck disable=SC2086 # word splitting of the example command is intended
  tool $spec --no-login
  snap2=$(tree_sum "$E")
  { [ "$RC" -eq 2 ] || [ "$RC" -eq 1 ]; } && [ -n "$ERR" ] && [ "$snap1" = "$snap2" ]
  rs FR-011 "false precondition ($spec): message, nothing changed"
done
rm -rf "$BASE"
tool add q --no-login
[ "$RC" -eq 1 ] && [ ! -e "$ROOT/q" ]
rs FR-011 "missing source directory: message, nothing created"
tool add q --empty --no-login
[ "$RC" -eq 0 ]
rs FR-011 "empty mode needs no source"
snap1=$(tree_sum "$E")
tool add q2 --email user@example.com --no-login
snap2=$(tree_sum "$E")
[ "$RC" -eq 2 ] && [ -n "$ERR" ] && [ "$snap1" = "$snap2" ] && [ -z "$(calls)" ]
rs FR-011 "--email together with --no-login: status 2, message, nothing changed"
tool add q3 --empty --except none --no-login
r1=$RC
tool add q4 --empty --except none,plugins --no-login
[ "$r1" -eq 2 ] && [ "$RC" -eq 2 ] && [ ! -e "$ROOT/q3" ] && [ ! -e "$ROOT/q4" ]
rs FR-011 "--empty with --except none is a usage error"

# ============================================================== FR-012 FR-018 NFR-003

newenv
mkbase
mkdir -p "$E/real-skills/rs"
printf 'real\n' >"$E/real-skills/rs/SKILL.md"
rm -rf "$BASE/skills"
ln -s "$E/real-skills" "$BASE/skills"
printf 'real claude md\n' >"$E/real-claude.md"
ln -s "$E/real-claude.md" "$E/lnk1"
rm -f "$BASE/CLAUDE.md"
ln -s "$E/lnk1" "$BASE/CLAUDE.md"
sum_before=$(tree_sum "$BASE")
home_json_before=$(cksum <"$BASE/.claude.json")
tool add l1 --no-login
r=0
for item in settings.json CLAUDE.md keybindings.json commands skills; do
  tgt=$(readlink "$ROOT/l1/$item") || { r=1; continue; }
  [ "$tgt" = "$(rp "$BASE/$item")" ] || r=1
  [ ! -L "$tgt" ] || r=1
done
res FR-012 "links point to real paths (links in the source are resolved, no chain)" "$r"
[ "$(readlink "$ROOT/l1/skills")" = "$E/real-skills" ] && [ "$(readlink "$ROOT/l1/CLAUDE.md")" = "$E/real-claude.md" ]
rs FR-012 "a source item that is a link gives a link to the final target"
[ ! -e "$ROOT/l1/agents" ] && [ ! -L "$ROOT/l1/agents" ] && [ ! -L "$ROOT/l1/rules" ] && [ ! -e "$ROOT/l1/themes" ]
rs FR-012 "items that the source does not have are absent"
[ -d "$ROOT/l1/plugins" ] && [ ! -L "$ROOT/l1/plugins" ]
rs FR-012 "plugins is never a link"
r=0
for a in "${ACCOUNT_STATE[@]}"; do
  [ ! -e "$ROOT/l1/$a" ] && [ ! -L "$ROOT/l1/$a" ] || r=1
done
res FR-018 "account state entries of the source are absent from the profile (link mode)" "$r"
tool add c1 --copy --no-login
r=0
for a in "${ACCOUNT_STATE[@]}"; do
  [ ! -e "$ROOT/c1/$a" ] && [ ! -L "$ROOT/c1/$a" ] || r=1
done
res FR-018 "account state entries of the source are absent from the profile (copy mode)" "$r"
tool remove l1 --yes
r1=$RC
tool remove c1 --yes
r2=$RC
[ "$r1" -eq 0 ] && [ "$r2" -eq 0 ] && [ "$sum_before" = "$(tree_sum "$BASE")" ] && [ "$home_json_before" = "$(cksum <"$BASE/.claude.json")" ]
rs NFR-003 "checksums of the source are unchanged after add (link, copy) and remove"
res FR-052 "the source files stay after the removal of a link-mode profile" "$([ -f "$E/real-skills/rs/SKILL.md" ] && [ -f "$E/real-claude.md" ] && [ "$sum_before" = "$(tree_sum "$BASE")" ] && echo 0 || echo 1)"

# ============================================================== FR-013

tool add c2 --copy --no-login
r=0
for item in settings.json CLAUDE.md keybindings.json commands skills; do
  [ -e "$ROOT/c2/$item" ] && [ ! -L "$ROOT/c2/$item" ] || r=1
done
[ -f "$ROOT/c2/CLAUDE.md" ] && [ "$(cat "$ROOT/c2/CLAUDE.md")" = "real claude md" ] || r=1
[ -d "$ROOT/c2/skills/rs" ] && [ ! -L "$ROOT/c2/skills" ] || r=1
res FR-013 "copies are not links; a source item that is a link is copied as file or directory" "$r"
sum_before=$(tree_sum "$BASE")
sum_real=$(cksum <"$E/real-claude.md")
printf 'changed\n' >>"$ROOT/c2/settings.json"
printf 'changed\n' >>"$ROOT/c2/CLAUDE.md"
printf 'new\n' >"$ROOT/c2/skills/rs/new.txt"
[ "$sum_before" = "$(tree_sum "$BASE")" ] && [ "$sum_real" = "$(cksum <"$E/real-claude.md")" ] && [ ! -e "$E/real-skills/rs/new.txt" ]
rs FR-013 "a change of the copy does not change the source"
CP_LOG=$IO/cp.log
: >"$CP_LOG"
PATH=$CPWRAP:$PATH CP_MODE=clonefail CP_LOG=$CP_LOG tool add c3 --copy --no-login
r=0
[ "$RC" -eq 0 ] || r=1
[ -f "$ROOT/c3/settings.json" ] && [ ! -L "$ROOT/c3/settings.json" ] && [ -d "$ROOT/c3/skills/rs" ] || r=1
[ "$(cat "$ROOT/c3/CLAUDE.md")" = "real claude md" ] || r=1
find "$ROOT/c3" -name partial | grep -q . && r=1
grep -qE '^-RH (-c|--reflink=always) ' "$CP_LOG" && grep -q '^-RH -- ' "$CP_LOG" || r=1
res FR-013 "forced clone failure: incomplete copy deleted, ordinary copy made" "$r"
first=$(head -1 "$CP_LOG")
case $first in "-RH -c "* | "-RH --reflink=always "*) r=0 ;; *) r=1 ;; esac
res FR-013 "the clone copy (cp -c, cp --reflink=always) is tried first" "$r"

newenv
mkbase
mkdir -p "$E/outside"
printf 'out\n' >"$E/outside/o.txt"
ln -s "$E/outside" "$BASE/skills/x"
tool add il --copy --no-login
[ "$RC" -eq 0 ] && [ -d "$ROOT/il/skills" ] && [ ! -L "$ROOT/il/skills" ] && [ -L "$ROOT/il/skills/x" ] && [ "$(readlink "$ROOT/il/skills/x")" = "$E/outside" ]
rs FR-013 "a symbolic link inside a source directory stays a link with the same target in the copy"

# ============================================================== FR-014

newenv
mkbase
tool add e --empty --no-login
[ "$RC" -eq 0 ] && [ "$(ls -A "$ROOT/e")" = ".claude-profile" ]
rs FR-014 "no setting item and no plugins in the profile"
[ "$(mget "$ROOT/e/.claude-profile/meta" mode)" = empty ]
rs FR-014 "empty mode is recorded"

# ============================================================== FR-015

newenv
mkbase
sum_before=$(tree_sum "$BASE/plugins")
for mode in link copy; do
  tool add "p$mode" "--$mode" --no-login
  pd=$ROOT/p$mode/plugins
  [ -d "$pd" ] && [ ! -L "$pd" ] && [ -f "$pd/cache/p1/file.txt" ]
  rs FR-015 "plugins is a directory, not a link ($mode mode)"
  [ ! -e "$pd/synced" ] && [ ! -e "$pd/.trash" ]
  rs FR-015 "synced and .trash are absent ($mode mode)"
  r=0
  for f in installed_plugins.json known_marketplaces.json; do
    grep -qF "$PFROM" "$pd/$f" && r=1
    grep -qF "$pd" "$pd/$f" || r=1
  done
  [ "$(jq -r '.plugins["p1@m"][0].installPath' "$pd/installed_plugins.json")" = "$pd/cache/p1" ] || r=1
  [ "$(jq -r '.version' "$pd/installed_plugins.json")" = 2 ] || r=1
  [ "$(jq -r '.m.installLocation' "$pd/known_marketplaces.json")" = "$pd/marketplaces/m" ] || r=1
  [ "$(jq -r '.m.source.source' "$pd/known_marketplaces.json")" = github ] || r=1
  res FR-015 "no path of the source remains in the two JSON files; the rest is unchanged ($mode mode)" "$r"
done
[ "$sum_before" = "$(tree_sum "$BASE/plugins")" ] && [ -d "$BASE/plugins/synced" ]
rs FR-015 "the source plugins directory is unchanged"
tool add noplug --except plugins --no-login
[ ! -e "$ROOT/noplug/plugins" ] && [ -L "$ROOT/noplug/settings.json" ]
rs FR-015 "--except plugins leaves out the plugin item"

# FR-015 (round 2): exact path match, both forms of the source path
newenv
mkbase
mkdir -p "$E/realbase"
rm -rf "$E/realbase"
mv "$BASE" "$E/realbase"
ln -s "$E/realbase" "$E/linkbase"
CLAUDE_PROFILE_BASE=$E/linkbase
export CLAUDE_PROFILE_BASE
REAL=$(cd "$E/realbase/plugins" && pwd -P)
LOGI=$E/linkbase/plugins
printf '{"a":"%s","b":"%s/x/y","c":"%s2/x","d":"%s","e":"%s/z","f":["%s",{"g":"%s/w"}],"h":"%s-other","n":1}\n' \
  "$REAL" "$REAL" "$REAL" "$LOGI" "$LOGI" "$REAL" "$LOGI" "$LOGI" >"$E/realbase/plugins/installed_plugins.json"
printf '{"m":{"installLocation":"%s/marketplaces/m","alt":"%s/marketplaces/m"}}\n' "$REAL" "$LOGI" >"$E/realbase/plugins/known_marketplaces.json"
tool add pl --copy --no-login
pd=$ROOT/pl/plugins
ij=$pd/installed_plugins.json
[ "$RC" -eq 0 ] && [ "$(jq -r .a "$ij")" = "$pd" ] && [ "$(jq -r .d "$ij")" = "$pd" ]
rs FR-015 "a value equal to the source plugins path (real or logical) becomes the profile path"
[ "$(jq -r .b "$ij")" = "$pd/x/y" ] && [ "$(jq -r .e "$ij")" = "$pd/z" ] && [ "$(jq -r '.f[0]' "$ij")" = "$pd" ] && [ "$(jq -r '.f[1].g' "$ij")" = "$pd/w" ] && [ "$(jq -r .n "$ij")" = 1 ]
rs FR-015 "values that start with the source path and a slash are rewritten (nested too)"
[ "$(jq -r .c "$ij")" = "${REAL}2/x" ] && [ "$(jq -r .h "$ij")" = "$LOGI-other" ]
rs FR-015 "a value that only shares the prefix stays unchanged"
r=0
for f in "$ij" "$pd/known_marketplaces.json"; do
  left=$(jq -r --arg a "$REAL" --arg b "$LOGI" '[.. | strings | select(. == $a or startswith($a + "/") or . == $b or startswith($b + "/"))] | length' "$f")
  [ "$left" = 0 ] || r=1
done
[ "$(jq -r .m.installLocation "$pd/known_marketplaces.json")" = "$pd/marketplaces/m" ] || r=1
[ "$(jq -r .m.alt "$pd/known_marketplaces.json")" = "$pd/marketplaces/m" ] || r=1
res FR-015 "base reached through a symbolic link: no value of either form remains" "$r"

# ============================================================== FR-016

newenv
mkbase
tool add a --no-login
tool add b --from a --no-login
tgt=$(readlink "$ROOT/b/settings.json")
[ "$RC" -eq 0 ] && [ "$tgt" = "$(rp "$BASE/settings.json")" ] && [ "$(mget "$ROOT/b/.claude-profile/meta" source)" = a ]
rs FR-016 "--from another profile, link mode (target is the real path of the final file)"
[ -d "$ROOT/b/plugins" ] && jq -r '.plugins["p1@m"][0].installPath' "$ROOT/b/plugins/installed_plugins.json" | grep -qxF "$ROOT/b/plugins/cache/p1"
rs FR-016 "plugins of the other profile are copied with paths of the new profile"
tool add c --from a --copy --no-login
[ "$RC" -eq 0 ] && [ ! -L "$ROOT/c/settings.json" ] && [ "$(cat "$ROOT/c/settings.json")" = "$(cat "$BASE/settings.json")" ] && [ "$(mget "$ROOT/c/.claude-profile/meta" source)" = a ]
rs FR-016 "--from another profile, copy mode"
tool add d --no-login
[ "$(mget "$ROOT/d/.claude-profile/meta" source)" = default ]
rs FR-016 "the default source is default"
tool add e --from nosuch --no-login
[ "$RC" -eq 1 ] && [ ! -e "$ROOT/e" ]
rs FR-016 "a source that does not exist is refused"

# ============================================================== FR-017

newenv
mkbase
tool add x --except settings.json,skills,plugins --no-login
[ "$RC" -eq 0 ] && [ ! -e "$ROOT/x/settings.json" ] && [ ! -e "$ROOT/x/skills" ] && [ ! -e "$ROOT/x/plugins" ] && [ -L "$ROOT/x/CLAUDE.md" ] && [ -L "$ROOT/x/commands" ]
rs FR-017 "excluded items are absent (link mode)"
tool add y --copy --except CLAUDE.md,plugins --no-login
[ "$RC" -eq 0 ] && [ ! -e "$ROOT/y/CLAUDE.md" ] && [ ! -e "$ROOT/y/plugins" ] && [ -f "$ROOT/y/settings.json" ]
rs FR-017 "excluded items are absent (copy mode)"
snap1=$(tree_sum "$E")
tool add z --except settings.json,nosuch --no-login
snap2=$(tree_sum "$E")
[ "$RC" -eq 2 ] && [ "$snap1" = "$snap2" ]
rs FR-017 "an unknown item name gives status 2 and creates nothing"
tool sync x --except nosuch
[ "$RC" -eq 2 ]
rs FR-017 "sync: unknown item name gives status 2"
[ "$(mget "$ROOT/x/.claude-profile/meta" except)" = "settings.json,skills,plugins" ]
rs FR-017 "exclusions are recorded in the metadata"

# FR-017 (round 2): none
newenv
mkbase
tool add nx --except settings.json --no-login
[ "$RC" -eq 0 ] && [ ! -e "$ROOT/nx/settings.json" ] && [ "$(mget "$ROOT/nx/.claude-profile/meta" except)" = settings.json ]
rs FR-017 "setup: profile made with --except settings.json"
tool sync nx --except none
[ "$RC" -eq 0 ] && [ -L "$ROOT/nx/settings.json" ] && grep -q '^except=$' "$ROOT/nx/.claude-profile/meta"
rs FR-017 "sync --except none applies settings.json and writes an empty except"
tool add n2 --except none --no-login
[ "$RC" -eq 0 ] && [ -L "$ROOT/n2/settings.json" ] && [ -d "$ROOT/n2/plugins" ] && grep -q '^except=$' "$ROOT/n2/.claude-profile/meta"
rs FR-017 "add --except none excludes nothing; except is empty in the metadata"
snap1=$(tree_sum "$E")
tool add n3 --except none,plugins --no-login
r1=$RC
tool sync nx --except none,plugins
r2=$RC
tool add n4 --except plugins,none --no-login
[ "$r1" -eq 2 ] && [ "$r2" -eq 2 ] && [ "$RC" -eq 2 ] && [ "$snap1" = "$(tree_sum "$E")" ]
rs FR-017 "none is valid only as the whole value (none,plugins is a usage error, nothing changed)"

# ============================================================== FR-020 FR-021

newenv
mkbase
tool add x --empty --no-login
r=0
[ "$(mode_of "$BIN/claude-x")" = 755 ] || r=1
grep -qx '# claude-profile launcher' "$BIN/claude-x" || r=1
res FR-020 "launcher mode is 0755 and has the marker line" "$r"
: >"$STUB_LOG"
CLAUDE_CONFIG_DIR=/evil "$BIN/claude-x" "a b" 'c"d' -- --flag
[ "$(calls)" = 'CALL [a b] [c"d] [--] [--flag]' ] && [ "$(env_lines)" = "ENV CLAUDE_CONFIG_DIR=$ROOT/x" ]
rs FR-020 "CLAUDE_CONFIG_DIR and arguments reach claude unchanged"
ODD="$E/we ird'dir"
(
  CLAUDE_PROFILE_HOME=$ODD
  export CLAUDE_PROFILE_HOME
  tool add odd --empty --no-login
  : >"$STUB_LOG"
  "$BIN/claude-odd" arg
  [ "$RC" -eq 0 ] && [ "$(env_lines)" = "ENV CLAUDE_CONFIG_DIR=$ODD/odd" ] && [ "$(calls)" = "CALL [arg]" ]
)
rs FR-020 "a profile path with a space and a quote is quoted safely in the launcher"
[ "$(head -1 "$BIN/claude-x")" = '#!/bin/sh' ]
rs FR-020 "launcher is a POSIX sh script"
# launcher directory
newenv
tool add n1 --empty --no-login
[ "$RC" -eq 0 ] && has "$OUT$ERR" "export PATH=" && has "$OUT$ERR" "$BIN"
rs FR-021 "notice with the PATH line when the launcher directory is not on PATH"
PATH=$BIN:$PATH tool add n2 --empty --no-login
r=0
has "$OUT$ERR" "export PATH=" && r=1
has "$OUT$ERR" "not in PATH" && r=1
res FR-021 "no notice when the launcher directory is on PATH" "$r"
rm -rf "$BIN"
tool add n3 --empty --no-login
[ "$RC" -eq 0 ] && [ -x "$BIN/claude-n3" ]
rs FR-020 "the launcher directory is created when it does not exist"

# ============================================================== FR-022

newenv
mkbase
tool add s1 --no-login
r=0
calls | grep -q 'auth' && r=1
[ "$RC" -eq 0 ] || r=1
res FR-022 "--no-login: no sign-in call" "$r"
: >"$STUB_LOG"
tool add s2 --email user@example.com
[ "$RC" -eq 0 ] && [ "$(calls)" = "CALL [auth] [login] [--email] [user@example.com]" ] && [ -f "$ROOT/s2/.stub-login" ]
rs FR-022 "auth login is called with --email"
: >"$STUB_LOG"
tool add s3
[ "$(calls)" = "CALL [auth] [login]" ]
rs FR-022 "auth login is called without --email when none is given"
STUB_LOGIN_FAIL=1 tool add s4
[ "$RC" -eq 0 ] && [ -d "$ROOT/s4" ] && [ -x "$BIN/claude-s4" ] && has "$OUT$ERR" "claude-profile login s4"
rs FR-022 "a failed sign-in keeps the profile, prints the command, and gives status 0"

# ============================================================== FR-023

newenv
mkbase
tool add keep --no-login
: >"$STUB_LOG"
CP_LOG=$IO/cp2.log
PATH=$CPWRAP:$PATH CP_MODE=fail CP_LOG=$CP_LOG tool add r1
[ "$RC" -eq 1 ] && [ ! -e "$ROOT/r1" ] && [ ! -e "$BIN/claude-r1" ] && ! calls | grep -q 'auth login'
rs FR-023 "forced failure in step 3: directory and launcher absent, status 1"
: >"$STUB_LOG"
STUB_MCP_FAIL=1 tool add r2 --with-mcp
[ "$RC" -eq 1 ] && [ ! -e "$ROOT/r2" ] && [ ! -e "$BIN/claude-r2" ] && ! calls | grep -q 'auth login'
rs FR-023 "forced failure in step 4: directory and launcher absent, status 1"
has "$ERR" "One known cause" && has "$ERR" "inside a Claude Code session" && has "$ERR" "Run the command in a terminal" && has "$ERR" "failed for server 'alpha'"
rs FR-019 "failure text names the server and gives the cause as one known cause, not as a fact"
has "$OUT$ERR" SECRET-VALUE-123 && r=1 || r=0
res NFR-002 "a failed mcp call does not print the secret value" "$r"
printf 'file\n' >"$E/binfile"
: >"$STUB_LOG"
CLAUDE_PROFILE_BIN=$E/binfile tool add r3
[ "$RC" -eq 1 ] && [ ! -e "$ROOT/r3" ] && [ ! -e "$E/binfile/claude-r3" ] && ! calls | grep -q 'auth login'
rs FR-023 "forced failure in step 5: directory and launcher absent, status 1"
[ -d "$ROOT/keep" ] && [ -x "$BIN/claude-keep" ]
rs FR-023 "the rollback does not touch other profiles"

# ============================================================== FR-024 NFR-005

newenv
mkbase
tool add m1 --copy --from default --except skills,rules --no-login
meta=$ROOT/m1/.claude-profile/meta
created=$(mget "$meta" created)
iso='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(Z|[+-][0-9]{2}:?[0-9]{2})$'
r=0
[ "$(mget "$meta" mode)" = copy ] || r=1
[ "$(mget "$meta" source)" = default ] || r=1
[ "$(mget "$meta" except)" = "skills,rules" ] || r=1
[[ $created =~ $iso ]] || r=1
[ "$(mget "$meta" tool_version)" = 0.1.0 ] || r=1
[ "$(grep -c . "$meta")" -eq 5 ] || r=1
res FR-024 "keys and values of the metadata file (copy mode)" "$r"
tool add m2 --no-login
meta=$ROOT/m2/.claude-profile/meta
[ "$(mget "$meta" mode)" = link ] && [ "$(mget "$meta" source)" = default ] && [ -z "$(mget "$meta" except)" ] && grep -q '^except=$' "$meta"
rs FR-024 "metadata of a link-mode profile (except is empty)"
r=0
for d in "$ROOT" "$ROOT/m1" "$ROOT/m1/.claude-profile"; do
  [ "$(mode_of "$d")" = 700 ] || r=1
done
res NFR-005 "modes of the profile root, the profile directory, and .claude-profile are 0700" "$r"

# ============================================================== FR-030 FR-031 FR-032 NFR-003

newenv
mkbase
tool add s1 --no-login
mkdir -p "$BASE/agents"
printf 'agent\n' >"$BASE/agents/a.md"
tool sync s1
[ "$RC" -eq 0 ] && [ -L "$ROOT/s1/agents" ] && [ "$(readlink "$ROOT/s1/agents")" = "$(rp "$BASE/agents")" ]
rs FR-030 "a changed source is applied (new item linked)"
[ "$(mget "$ROOT/s1/.claude-profile/meta" mode)" = link ]
rs FR-030 "mode from the metadata when no option is given"
tool sync s1 --copy
[ "$RC" -eq 0 ] && [ -f "$ROOT/s1/settings.json" ] && [ ! -L "$ROOT/s1/settings.json" ] && [ "$(mget "$ROOT/s1/.claude-profile/meta" mode)" = copy ]
rs FR-030 "a changed mode is applied and written to the metadata"
printf '{"model":"sonnet"}\n' >"$BASE/settings.json"
tool sync s1 --except rules,agents
[ "$RC" -eq 0 ] && [ ! -L "$ROOT/s1/settings.json" ] && grep -q sonnet "$ROOT/s1/settings.json" && [ "$(mget "$ROOT/s1/.claude-profile/meta" mode)" = copy ] && [ "$(mget "$ROOT/s1/.claude-profile/meta" except)" = "rules,agents" ]
rs FR-030 "mode and source come from the metadata; --except is written to the metadata"
created1=$(mget "$ROOT/s1/.claude-profile/meta" created)
[ -n "$created1" ] && [ "$(mget "$ROOT/s1/.claude-profile/meta" tool_version)" = 0.1.0 ]
rs FR-030 "metadata keeps created and tool_version"
tool add e1 --empty --no-login
tool sync e1
[ "$RC" -eq 2 ] && [ -n "$ERR" ]
rs FR-030 "empty mode gives status 2 with a reason"
tool sync e1 --link
[ "$RC" -eq 0 ] && [ -L "$ROOT/e1/settings.json" ] && [ "$(mget "$ROOT/e1/.claude-profile/meta" mode)" = link ]
rs FR-030 "an option changes the empty mode to link"

# FR-031 / FR-032 / NFR-003 (copy mode profile with sign-in, local edits)
newenv
mkbase
tool add c1 --copy
printf 'LOCAL EDIT\n' >"$ROOT/c1/settings.json"
printf 'local\n' >"$ROOT/c1/skills/local.txt"
mkdir -p "$ROOT/c1/rules"
printf 'mine\n' >"$ROOT/c1/rules/r.md"
printf '{"profile":"state"}\n' >"$ROOT/c1/.claude.json"
printf 'SECRET-STATE-2\n' >"$ROOT/c1/.credentials.json"
mkdir -p "$ROOT/c1/projects"
printf 'convo\n' >"$ROOT/c1/projects/c.jsonl"
state_before=$(cd "$ROOT/c1" && for f in .claude.json .credentials.json .stub-login projects/c.jsonl; do printf '%s %s\n' "$f" "$(cksum <"$f")"; done)
base_before=$(tree_sum "$BASE")
: >"$STUB_LOG"
tool sync c1
bd=$(find "$ROOT/c1/.claude-profile/backup" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | head -1)
[ "$RC" -eq 0 ] && [ -n "$bd" ] && [ "$(cat "$bd/settings.json")" = "LOCAL EDIT" ] && [ -f "$bd/skills/local.txt" ]
rs FR-031 "a replaced file and a replaced directory are in the backup directory"
bd_re='^[0-9]{8}-[0-9]{6}(-[0-9]+)?$'
[[ $(basename "$bd") =~ $bd_re ]] && has "$OUT" "$bd"
rs FR-031 "backup directory is named YYYYMMDD-HHMMSS and is printed"
[ "$(cat "$ROOT/c1/settings.json")" = "$(cat "$BASE/settings.json")" ] && [ ! -e "$ROOT/c1/skills/local.txt" ]
rs FR-031 "the profile entries are replaced by the source entries"
[ -f "$ROOT/c1/rules/r.md" ] && [ "$(cat "$ROOT/c1/rules/r.md")" = mine ]
rs FR-031 "an entry that the source does not have stays"
state_after=$(cd "$ROOT/c1" && for f in .claude.json .credentials.json .stub-login projects/c.jsonl; do printf '%s %s\n' "$f" "$(cksum <"$f")"; done)
[ "$state_before" = "$state_after" ] && [ -z "$(calls)" ]
rs FR-032 "the login marker and .claude.json are unchanged after sync; no auth call"
[ "$base_before" = "$(tree_sum "$BASE")" ]
rs NFR-003 "checksums of the source are unchanged after sync"
# link mode: links replaced without backup
tool add l1 --except plugins --no-login
rm -f "$ROOT/l1/settings.json"
ln -s "$E/nowhere" "$ROOT/l1/settings.json"
tool sync l1
[ "$RC" -eq 0 ] && [ ! -e "$ROOT/l1/.claude-profile/backup" ] && [ "$(readlink "$ROOT/l1/settings.json")" = "$(rp "$BASE/settings.json")" ] && ! has "$OUT" "backup"
rs FR-031 "a symbolic link is replaced without a backup (nothing printed)"
tool add l2 --no-login
tool sync l2
[ "$RC" -eq 0 ] && [ ! -e "$ROOT/l2/.claude-profile/backup" ] && [ -d "$ROOT/l2/plugins" ] && [ ! -L "$ROOT/l2/plugins" ] && [ -L "$ROOT/l2/settings.json" ]
rs FR-031 "link-mode sync without --plugins: links replaced without backup, plugins untouched, no backup"
tool sync l2 --plugins
bd=$(find "$ROOT/l2/.claude-profile/backup" -mindepth 2 -maxdepth 2 -name plugins 2>/dev/null | head -1)
bd=${bd%/plugins}
[ "$RC" -eq 0 ] && [ -n "$bd" ] && [ "$(ls -A "$bd")" = plugins ] && [ -d "$ROOT/l2/plugins" ] && [ ! -L "$ROOT/l2/plugins" ]
rs FR-031 "sync --plugins: the old plugins directory is in the backup"

# ============================================================== FR-033

newenv
mkbase
tool add g1 --copy --no-login
printf 'profile-only\n' >"$ROOT/g1/plugins/local.txt"
printf 'changed\n' >"$BASE/plugins/cache/p1/file.txt"
printf 'new\n' >"$BASE/plugins/cache/p1/new.txt"
plug_before=$(tree_sum "$ROOT/g1/plugins")
tool sync g1
[ "$RC" -eq 0 ] && [ "$plug_before" = "$(tree_sum "$ROOT/g1/plugins")" ] && [ -z "$(find "$ROOT/g1/.claude-profile/backup" -name plugins 2>/dev/null)" ] && [ -f "$ROOT/g1/plugins/local.txt" ]
rs FR-033 "without --plugins: the plugins entry is unchanged and there is no backup of it"
tool sync g1 --plugins
bd=$(find "$ROOT/g1/.claude-profile/backup" -mindepth 2 -maxdepth 2 -name plugins 2>/dev/null | head -1)
bd=${bd%/plugins}
[ "$RC" -eq 0 ] && [ -n "$bd" ] && [ -f "$bd/plugins/local.txt" ] && [ ! -e "$ROOT/g1/plugins/local.txt" ] && [ "$(cat "$ROOT/g1/plugins/cache/p1/file.txt")" = changed ] && [ -f "$ROOT/g1/plugins/cache/p1/new.txt" ]
rs FR-033 "with --plugins: FR-015 is applied and the old directory is in the backup"
[ ! -e "$ROOT/g1/plugins/synced" ] && [ "$(jq -r '.plugins["p1@m"][0].installPath' "$ROOT/g1/plugins/installed_plugins.json")" = "$ROOT/g1/plugins/cache/p1" ]
rs FR-033 "with --plugins: synced removed and paths replaced"
snap1=$(tree_sum "$E")
tool sync g1 --plugins --except plugins
r1=$RC
tool sync g1 --except skills,plugins --plugins
[ "$r1" -eq 2 ] && [ "$RC" -eq 2 ] && [ "$snap1" = "$(tree_sum "$E")" ]
rs FR-033 "--plugins with --except naming plugins: status 2, nothing changed"
tool sync g1 --plugins --except skills
[ "$RC" -eq 0 ]
rs FR-033 "--plugins with --except that does not name plugins is accepted"
newenv
mkbase
tool add g2 --except plugins --no-login
[ ! -e "$ROOT/g2/plugins" ] && [ "$(mget "$ROOT/g2/.claude-profile/meta" except)" = plugins ]
rs FR-033 "setup: profile made with --except plugins"
tool sync g2
[ "$RC" -eq 0 ] && [ ! -e "$ROOT/g2/plugins" ] && [ "$(mget "$ROOT/g2/.claude-profile/meta" except)" = plugins ]
rs FR-033 "without --plugins and plugins in the metadata exclusions: plugins stays absent, exclusions unchanged"
tool sync g2 --plugins
[ "$RC" -eq 0 ] && [ -d "$ROOT/g2/plugins" ] && [ ! -L "$ROOT/g2/plugins" ] && grep -q '^except=$' "$ROOT/g2/.claude-profile/meta"
rs FR-033 "--plugins with plugins in the metadata exclusions: FR-015 applied, plugins removed from the metadata"
tool add g3 --except skills,plugins,rules --no-login
tool sync g3 --plugins
[ "$RC" -eq 0 ] && [ -d "$ROOT/g3/plugins" ] && [ "$(mget "$ROOT/g3/.claude-profile/meta" except)" = "skills,rules" ]
rs FR-033 "only plugins is removed from the metadata exclusions"
tool add g4 --no-login
tool sync --plugins
[ "$RC" -eq 2 ]
rs FR-033 "sync --plugins without a name is a usage error"
tool add g5 --empty --no-login
tool sync g5 --plugins
[ "$RC" -eq 2 ]
rs FR-033 "sync --plugins in empty mode still gives status 2"
tool help
has "$OUT" "--plugins" && has "$OUT" "--except none"
rs FR-033 "the usage text names --plugins and --except none"

# ============================================================== FR-040 FR-041

newenv
tool add x --empty --no-login
: >"$STUB_LOG"
tool login x -- --email a@b.example --sso
[ "$RC" -eq 0 ] && [ "$(calls)" = "CALL [auth] [login] [--email] [a@b.example] [--sso]" ] && [ "$(env_lines)" = "ENV CLAUDE_CONFIG_DIR=$ROOT/x" ]
rs FR-040 "login passes the arguments after -- unchanged"
: >"$STUB_LOG"
tool login x
[ "$(calls)" = "CALL [auth] [login]" ]
rs FR-040 "login without options"
STUB_LOGIN_FAIL=1 tool login x
[ "$RC" -eq 4 ]
rs FR-040 "the exit status is the exit status of the call"
: >"$STUB_LOG"
tool logout x
[ "$RC" -eq 0 ] && [ "$(calls)" = "CALL [auth] [logout]" ] && [ "$(env_lines)" = "ENV CLAUDE_CONFIG_DIR=$ROOT/x" ]
rs FR-041 "logout calls auth logout for the profile"
STUB_LOGOUT_FAIL=1 tool logout x
[ "$RC" -eq 3 ]
rs FR-041 "the exit status is the exit status of the call"

# ============================================================== FR-042

newenv
mkbase
tool add b --no-login
tool add a
mkdir -p "$ROOT/c"
printf '#!/bin/sh\n' >"$BIN/claude-c"
mkdir -p "$HOME/.claude"
: >"$HOME/.claude/.stub-login"
tool list
norm() { printf '%s\n' "$1" | tr -s ' '; }
exp='NAME MODE SOURCE LOGIN PLAN LAUNCHER
default base - user@example.com team claude
a link default user@example.com team claude-a
b link default - - claude-b
c ? - - - -'
[ "$RC" -eq 0 ] && [ "$(norm "$OUT")" = "$exp" ]
rs FR-042 "header, line order, and columns for signed-in, signed-out, and no-metadata profiles"
STUB_STATUS_GARBAGE=1 tool list
l=$(printf '%s\n' "$OUT" | sed -n 2p | tr -s ' ')
[ "$l" = "default base - ? - claude" ]
rs FR-042 "LOGIN is ? when the status cannot be read"

# ============================================================== FR-043 FR-044

newenv
tool add x --empty --no-login
: >"$STUB_LOG"
tool run x "a b" --flag -- 'q"r'
[ "$RC" -eq 0 ] && [ "$(calls)" = 'CALL [a b] [--flag] [--] [q"r]' ] && [ "$(env_lines)" = "ENV CLAUDE_CONFIG_DIR=$ROOT/x" ]
rs FR-043 "run passes the arguments without change; CLAUDE_CONFIG_DIR is set"
: >"$STUB_LOG"
tool run x
[ "$(calls)" = "CALL" ]
rs FR-043 "run without arguments"
tool path x
[ "$RC" -eq 0 ] && [ "$OUT" = "$ROOT/x" ]
rs FR-044 "path prints the absolute configuration directory"
case $OUT in /*) r=0 ;; *) r=1 ;; esac
res FR-044 "the printed path is absolute" "$r"
tool path default
[ "$OUT" = "$BASE" ]
rs FR-044 "path default prints the base directory"

# ============================================================== FR-045

newenv
: >"$STUB_LOG"
for c in "sync" "login" "logout" "run" "path" "remove"; do
  if [ "$c" = remove ]; then
    tool remove nosuch --yes
  else
    tool "$c" nosuch
  fi
  [ "$RC" -eq 1 ] && [ -n "$ERR" ]
  rs FR-045 "unknown profile: $c gives status 1 with a reason"
done
[ -z "$(calls)" ]
rs FR-045 "no claude call for an unknown profile"

# ============================================================== FR-050 FR-051 FR-052

newenv
mkbase
tool add x --no-login
: >"$STUB_LOG"
tool_in "wrong" remove x
[ "$RC" -eq 1 ] && [ -d "$ROOT/x" ] && [ -f "$BIN/claude-x" ] && [ -z "$(calls)" ]
rs FR-050 "a wrong line: nothing changes, status 1"
has "$OUT$ERR" history && has "$OUT$ERR" memory
rs FR-050 "the warning names the conversation history and the memory"
tool remove x
[ "$RC" -eq 1 ] && [ -d "$ROOT/x" ]
rs FR-050 "end of input without a line: nothing changes, status 1"
tool_in "x " remove x
[ "$RC" -eq 1 ] && [ -d "$ROOT/x" ]
rs FR-050 "a line that differs only by a space does not confirm"
tool_in "x" remove x
[ "$RC" -eq 0 ] && [ ! -e "$ROOT/x" ] && [ ! -e "$BIN/claude-x" ]
rs FR-050 "the correct line removes the profile and the launcher"
tool add y --no-login
tool remove y --yes
[ "$RC" -eq 0 ] && [ ! -e "$ROOT/y" ] && [ ! -e "$BIN/claude-y" ]
rs FR-050 "--yes removes without a question"

newenv
mkbase
tool add y --no-login
: >"$STUB_LOG"
STUB_PROBE_DIR=$ROOT/y STUB_PROBE_LAUNCHER=$BIN/claude-y tool remove y --yes
[ "$RC" -eq 0 ] && [ "$(calls)" = "CALL [auth] [logout]" ] && grep -q '^PROBE launcher=1 dir=1' "$STUB_LOG" && [ ! -e "$ROOT/y" ] && [ ! -e "$BIN/claude-y" ]
rs FR-051 "auth logout is called first (profile and launcher still exist), then both are deleted"
[ "$(env_lines)" = "ENV CLAUDE_CONFIG_DIR=$ROOT/y" ]
rs FR-051 "auth logout is called for the profile"
tool add z --no-login
STUB_LOGOUT_FAIL=1 tool remove z --yes
[ "$RC" -eq 0 ] && [ ! -e "$ROOT/z" ] && [ ! -e "$BIN/claude-z" ]
rs FR-051 "a failed sign-out does not stop the removal"
tool add w --no-login
rm -f "$BIN/claude-w"
printf '#!/bin/sh\necho foreign\n' >"$BIN/claude-w"
tool remove w --yes
[ "$RC" -eq 0 ] && [ ! -e "$ROOT/w" ] && [ "$(sed -n 2p "$BIN/claude-w")" = "echo foreign" ]
rs FR-051 "a foreign launcher stays"

# FR-052
newenv
mkbase
base_before=$(tree_sum "$BASE")
tool add l --no-login
tool add c --copy --no-login
mkdir -p "$E/external"
printf 'keep\n' >"$E/external/f.txt"
ln -s "$E/external" "$ROOT/l/ext-link"
tool remove l --yes
[ "$RC" -eq 0 ] && [ ! -e "$ROOT/l" ] && [ -f "$E/external/f.txt" ] && [ "$base_before" = "$(tree_sum "$BASE")" ]
rs FR-052 "links inside a profile are removed, not followed; the source stays"
tool remove default --yes
[ "$RC" -eq 2 ] && [ "$base_before" = "$(tree_sum "$BASE")" ]
rs FR-052 "the name default is refused"
mkdir -p "$E/victim"
printf 'victim\n' >"$E/victim/f.txt"
ln -s "$E/victim" "$ROOT/sl"
tool remove sl --yes
[ "$RC" -eq 1 ] && [ -L "$ROOT/sl" ] && [ -f "$E/victim/f.txt" ]
rs FR-052 "a profile directory that is a symbolic link is refused"
tool remove ../victim --yes
[ "$RC" -eq 2 ] && [ -f "$E/victim/f.txt" ]
rs FR-052 "a name with a path component is refused"
tool remove /tmp --yes
[ "$RC" -eq 2 ]
rs FR-052 "an absolute path as the name is refused"
tool remove c --yes
[ "$RC" -eq 0 ] && [ ! -e "$ROOT/c" ]
rs FR-052 "a direct child of the profile root is removed"

# FR-052 (round 2): no metadata file
newenv
mkbase
mkdir -p "$ROOT/nometa/sub"
printf 'data\n' >"$ROOT/nometa/sub/f"
mkdir -p "$BIN"
printf '#!/bin/sh\n# claude-profile launcher\nexec claude "$@"\n' >"$BIN/claude-nometa"
: >"$STUB_LOG"
snap1=$(tree_sum "$E")
tool remove nometa --yes
[ "$RC" -eq 1 ] && [ -n "$ERR" ] && [ -d "$ROOT/nometa" ] && [ -f "$BIN/claude-nometa" ] && [ -z "$(calls)" ] && [ "$snap1" = "$(tree_sum "$E")" ]
rs FR-052 "a directory without .claude-profile/meta: status 1, directory and launcher stay, no claude call"
tool_in "nometa" remove nometa
[ "$RC" -eq 1 ] && [ -d "$ROOT/nometa" ] && [ -z "$(calls)" ] && ! has "$OUT" "Type the profile name"
rs FR-052 "the metadata check comes before the confirmation prompt and before auth logout"
mkdir -p "$ROOT/nometa2/.claude-profile/meta"
tool remove nometa2 --yes
[ "$RC" -eq 1 ] && [ -d "$ROOT/nometa2" ]
rs FR-052 "a meta that is a directory, not a regular file, is refused"
tool add withmeta --no-login
tool remove withmeta --yes
[ "$RC" -eq 0 ] && [ ! -e "$ROOT/withmeta" ]
rs FR-052 "a directory with the metadata file is removed"

# ============================================================== FR-060

newenv
r=0
for a in help --help -h; do
  tool "$a"
  [ "$RC" -eq 0 ] && has "$OUT" "Usage:" && [ -z "$ERR" ] || r=1
done
res FR-060 "help, --help, -h: usage on standard output, status 0" "$r"
r=0
for a in version --version; do
  tool "$a"
  [ "$RC" -eq 0 ] && has "$OUT" "0.1.0" && [ -z "$ERR" ] || r=1
done
res FR-060 "version, --version: tool version on standard output, status 0" "$r"
tool
[ "$RC" -eq 2 ] && [ -z "$OUT" ] && has "$ERR" "Usage:"
rs FR-060 "no command: usage on standard error, status 2"

# ============================================================== FR-061

newenv
mkbase
tool menu extra
[ "$RC" -eq 2 ]
rs FR-061 "menu with an argument: status 2"
tool menu
[ "$RC" -eq 0 ] && has "$OUT" "Add a profile" && [ ! -e "$ROOT" ]
rs FR-061 "menu at end of input: status 0, nothing created"
# add: invalid name, valid name, copy, source default, unknown item, items, no MCP, no sign-in, run; then quit
tool_in "$(printf '%s\n' 2 'Bad!' m1 2 1 foo 'skills,plugins' n n y 9)" menu
[ "$RC" -eq 0 ] && has "$OUT" "Invalid name" && has "$OUT" "Unknown item: 'foo'" \
  && has "$OUT" "Command: claude-profile add m1 --copy --except skills,plugins --no-login" \
  && [ "$(mget "$ROOT/m1/.claude-profile/meta" mode)" = copy ] \
  && [ "$(mget "$ROOT/m1/.claude-profile/meta" except)" = "skills,plugins" ] \
  && [ -x "$E/bin/claude-m1" ] && [ -z "$(calls)" ]
rs FR-061 "menu add asks step by step and runs add with the given values"
tool_in "$(printf '%s\n' 2 m2 1 1 '' n n n 9)" menu
[ "$RC" -eq 0 ] && has "$OUT" "Cancelled." && [ ! -e "$ROOT/m2" ]
rs FR-061 "menu add: answer n to the confirmation runs nothing"
: >"$STUB_LOG"
tool_in "$(printf '%s\n' 4 2 9)" menu
[ "$RC" -eq 0 ] && [ "$(calls)" = "CALL [auth] [login]" ] && [ "$(env_lines)" = "ENV CLAUDE_CONFIG_DIR=$ROOT/m1" ]
rs FR-061 "menu sign-in uses the profile that the user chose"
tool_in "$(printf '%s\n' 7 1 9)" menu
[ "$RC" -eq 0 ] && has "$OUT" "$BASE"
rs FR-061 "menu path of default"
tool_in "$(printf '%s\n' 8 1 wrong 9)" menu
[ -d "$ROOT/m1" ]
rs FR-061 "menu remove keeps the typed confirmation of remove"

# ============================================================== NFR-003 (add, sync, remove together)

newenv
mkbase
sum_before=$(tree_sum "$BASE")
json_before=$(cksum <"$BASE/.claude.json")
tool add n1 --with-mcp --no-login
tool add n2 --copy --no-login
tool sync n1 --copy
tool sync n2 --link
tool remove n1 --yes
tool remove n2 --yes
[ "$sum_before" = "$(tree_sum "$BASE")" ] && [ "$json_before" = "$(cksum <"$BASE/.claude.json")" ]
rs NFR-003 "checksums of the source before and after add, sync, remove (with --with-mcp)"

# ============================================================== NFR-002 NFR-007 (inspection helpers)

if grep -nE '(^|[[:space:];&|(])security[[:space:]]' "$TOOL" >/dev/null; then r=1; else r=0; fi
if grep -nF '.credentials.json' "$TOOL" >/dev/null; then r=1; fi
res NFR-002 "the script has no security command and no .credentials.json" "$r"
/bin/bash -n "$TOOL"
r=$?
head -1 "$TOOL" | grep -qx '#!/bin/bash' || r=1
res NFR-007 "the script parses with /bin/bash and has the #!/bin/bash line" "$r"
if command -v shellcheck >/dev/null 2>&1; then
  shellcheck "$TOOL" "$SELF_DIR/run-tests.sh" >"$IO/sc.out" 2>&1
  rs NFR-007 "shellcheck reports no finding for the script and the test script"
else
  printf 'skip NFR-007 shellcheck is not installed\n'
fi

# ============================================================== NFR-004

found=$(find "$T" \( -name .zshrc -o -name .zshenv -o -name .zprofile -o -name .zlogin -o -name .bash_profile -o -name .bashrc -o -name .bash_login -o -name .profile \) 2>/dev/null)
[ -z "$found" ]
rs NFR-004 "no shell startup file exists below the test HOME after all tests"

# ------------------------------------------------------------------ summary

printf 'Summary: %d passed, %d failed\n' "$PASS" "$FAIL"
if [ "$FAIL" -gt 0 ] || [ "$PASS" -eq 0 ]; then
  exit 1
fi
exit 0
