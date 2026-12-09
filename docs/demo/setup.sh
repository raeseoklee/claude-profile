#!/bin/bash
# Prepares a demo environment for the screenshots: a temporary HOME and a
# replacement claude. No real account is used. Source it: . docs/demo/setup.sh
# The short path keeps the output narrow. It is deleted and made again.
DEMO=/tmp/you
rm -rf -- "$DEMO" /tmp/claude-profile-demo-stub
export HOME=$DEMO CLAUDE_PROFILE_HOME=$DEMO/.claude-profiles
export CLAUDE_PROFILE_BIN=$DEMO/.local/bin
mkdir -p "$HOME/.claude/skills/review" "$HOME/.claude/commands" /tmp/claude-profile-demo-stub "$CLAUDE_PROFILE_BIN"
printf '{"model":"opus"}\n' >"$HOME/.claude/settings.json"
printf '# memory\n' >"$HOME/.claude/CLAUDE.md"
: >"$HOME/.claude/.demo-login"
cat >"/tmp/claude-profile-demo-stub/claude" <<'STUB'
#!/bin/bash
cfg=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
name=${cfg##*/}; [ "$name" = .claude ] && name=me
case "$1 $2" in
  "auth status")
    if [ -e "$cfg/.demo-login" ]; then
      plan=max; [ "$name" = me ] || plan=team
      printf '{"loggedIn":true,"email":"%s@example.com","subscriptionType":"%s"}\n' "$name" "$plan"
      exit 0
    fi
    echo '{"loggedIn":false}'; exit 1 ;;
  "auth login") sleep 1; : >"$cfg/.demo-login"; echo "Login successful."; exit 0 ;;
  "auth logout") rm -f "$cfg/.demo-login"; echo "Successfully logged out."; exit 0 ;;
esac
echo "Claude Code (demo)"
STUB
chmod +x "/tmp/claude-profile-demo-stub/claude"
ln -s "$PWD/bin/claude-profile" "$CLAUDE_PROFILE_BIN/claude-profile"
export PATH=$CLAUDE_PROFILE_BIN:/tmp/claude-profile-demo-stub:$PATH
export PS1='$ '
cd "$HOME" || return
