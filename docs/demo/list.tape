# Takes docs/images/list.png: vhs docs/demo/list.tape (from the project directory)
Output /tmp/claude-profile-commands.gif
Set Shell bash
Set FontSize 15
Set Width 1280
Set Height 420
Set Theme "Catppuccin Mocha"
Set TypingSpeed 45ms
Hide
Type ". docs/demo/setup.sh && claude-profile add work --no-login >/dev/null && : > ~/.claude-profiles/work/.demo-login && clear" Enter
Sleep 800ms
Show
Type "claude-profile add personal --copy" Sleep 300ms Enter Sleep 2500ms
Type "claude-profile list" Sleep 300ms Enter Sleep 1500ms
Screenshot docs/images/list.png
Sleep 500ms
