# claude-profile

`claude-profile` keeps several Claude Code accounts signed in on one computer: macOS, Linux, or Windows.
Each account gets its own configuration directory and its own command, for example `claude-work`.

Korean version: [README.ko.md](README.ko.md)

> This is an unofficial community tool. It is not made, supported, or endorsed by Anthropic. Claude and Claude Code are trademarks of Anthropic.

Claude Code keeps one login per configuration directory. The official method for several accounts is the `CLAUDE_CONFIG_DIR` environment variable ([Claude Code documentation](https://code.claude.com/docs/en/authentication)). This tool does the setup steps for you: it makes the directory, shares or clones your settings, makes the command, and starts the sign-in.

## Requirements

All systems: Claude Code 2.1.336 or later (`claude` on `PATH`).

| System | Requirements |
|---|---|
| macOS | macOS 15. It supplies Bash 3.2 and `/usr/bin/jq`. |
| Linux | Bash 4 or later, GNU coreutils, `jq` 1.6 or later (for example `sudo apt install jq`) |
| Windows | Windows PowerShell 5.1 (part of Windows 10 and 11) or PowerShell 7. No `jq`. Link mode for files needs Developer Mode or administrator rights. See [Windows](#windows) for the installation. |

## Install

```sh
ln -s "$PWD/bin/claude-profile" ~/.local/bin/claude-profile
```

`~/.local/bin` must be on `PATH`. The same line works on Linux.

## Quick start

```sh
claude-profile add work      # make the profile, share the settings, sign in
claude-work                  # start Claude Code with the second account
claude                       # your first account, as before
claude-profile list          # show all profiles and who is signed in
```

![claude-profile list](docs/images/list.png)

Run `claude-profile` without a command in a terminal to get a menu that asks for each step: what to do, the profile name, the mode, the source, and so on. It shows the command before it runs it.

![The menu adds a profile step by step](docs/images/menu.gif)

## Commands

| Command | Function |
|---|---|
| `add <name> [options]` | Make a profile, apply settings, make the launcher `claude-<name>`, start the sign-in |
| `sync <name> [options]` | Apply the settings of the source again. Replaced files go to a backup directory. |
| `list` | Show all profiles: mode, source, signed-in account, plan, launcher |
| `login <name> [-- options]` | Sign in. Options after `--` go to `claude auth login`. |
| `logout <name>` | Sign out |
| `run <name> [arguments]` | Start Claude Code with a profile, without the launcher |
| `path <name>` | Print the configuration directory |
| `remove <name> [--yes]` | Sign out, delete the launcher and the profile |
| `menu` | Ask for the command and its values step by step (also `claude-profile` without a command, in a terminal) |
| `help`, `version` | Show the usage or the version |

Options of `add`:

| Option | Function |
|---|---|
| `--link` | Share the settings with symbolic links. This is the default. |
| `--copy` | Clone the settings. The profile gets independent copies. |
| `--empty` | Apply no settings. |
| `--from <profile>` | Take the settings from this profile. Default: `default` (`~/.claude`). |
| `--except <item>[,<item>...]` | Do not apply these items, for example `--except plugins`. |
| `--with-mcp` | Add the user-scope MCP servers of the source to the profile. |
| `--no-login` | Do not start the sign-in. |
| `--email <address>` | Fill in this address on the sign-in page. |

`sync` accepts `--link`, `--copy`, `--from`, `--except`, and `--plugins`. Without options, it uses the values of the last `add` or `sync`.
`sync` does not change the `plugins` directory of the profile unless you give `--plugins`.
`--except none` clears the exclusions.

## Share or clone

| | `--link` (default) | `--copy` |
|---|---|---|
| Settings | One set. A change from one profile applies to all linked profiles. | Independent. Use `sync` to apply the source again. |
| Use it when | The accounts use the same model, permissions, and plugins. | The accounts need different settings. |

These items are settings: `settings.json`, `CLAUDE.md`, `keybindings.json`, `commands`, `skills`, `agents`, `output-styles`, `rules`, `workflows`, `themes`.

`plugins` is always copied, not linked. The copy does not include `plugins/synced`, because that directory belongs to one claude.ai account. Plugins that come from marketplaces keep their status. On the same APFS volume (macOS) or on Btrfs or XFS (Linux) the copy is a clone: 1.1 GB took 3.9 seconds and uses almost no additional disk space.

## What stays separate

The tool does not copy or link these entries. Each profile has its own:

- Login (macOS: Keychain entry; Linux: `.credentials.json` in the profile directory)
- `.claude.json` (account details, project trust decisions, MCP servers)
- Conversation history and auto memory (`projects`, `history.jsonl`)
- Organization policy caches (`remote-settings.json`, `policy-limits.json`)

MCP servers are not copied unless you give `--with-mcp`. An MCP server can read company data. Make sure that the second account is permitted to see that data before you use `--with-mcp`.

`--with-mcp` does not operate inside a Claude Code session. Claude Code refuses the call there. Run `claude-profile add ... --with-mcp` in a terminal.

## Notes

- **CAUTION:** `remove` deletes the conversation history and the memory of the profile. The tool asks you to type the profile name first. `remove` deletes only a directory that this tool created.
- In copy mode, a symbolic link inside a copied directory stays a link. The profiles continue to share the target of that link.
- In link mode, do not replace a shared file with a link to a different file. Claude Code resolves only one link when it writes `settings.json`.
- If `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, or `CLAUDE_CODE_OAUTH_TOKEN` is set, that value has priority over the login of every profile. The tool prints a warning.
- Hook scripts and status line commands that contain `~/.claude/...` continue to use the base directory.
- Two Claude Console sign-ins without an API key are not kept apart. Claude Code stores them outside the configuration directory.
- The first interactive start of a new profile shows the Claude Code onboarding screens.
- The tool does not select or change the account automatically. You select the account with the command that you run, or with a number in the menu.
- The Claude desktop application and IDE extensions use the base directory.

## Paths

| Path | Default | Environment variable |
|---|---|---|
| Profiles | `~/.claude-profiles/<name>` | `CLAUDE_PROFILE_HOME` |
| Base directory | `~/.claude` | `CLAUDE_PROFILE_BASE` |
| Launchers | `~/.local/bin/claude-<name>` | `CLAUDE_PROFILE_BIN` |

On Windows `~` is `%USERPROFILE%` and the launcher is `claude-<name>.cmd`.

## Tests

```sh
/bin/bash tests/run-tests.sh
```

The tests use a temporary directory and a replacement `claude` program. They do not use your account.

The screenshots come from `docs/demo` with a replacement `claude` and no real account: `vhs docs/demo/menu.tape`, `vhs docs/demo/list.tape` ([vhs](https://github.com/charmbracelet/vhs)).

The Windows version has its own tests: `pwsh -NoProfile -File tests/run-tests.ps1`.

## Windows

`bin/claude-profile.ps1` is the same tool for Windows PowerShell 5.1 and PowerShell 7. It has the same commands, options, menu, and messages. `bin/claude-profile.cmd` lets you type `claude-profile` in cmd.exe and in PowerShell.

Install (PowerShell):

```powershell
$bin = "$env:USERPROFILE\.local\bin"
New-Item -ItemType Directory -Force $bin | Out-Null
Copy-Item bin\claude-profile.ps1, bin\claude-profile.cmd $bin
```

`%USERPROFILE%\.local\bin` is where the Claude Code installer puts `claude.exe`, so it is usually on `PATH` already.

Differences from macOS and Linux:

- The launcher is `claude-<name>.cmd`.
- `jq` is not needed.
- Link mode: a directory becomes a junction when a symbolic link is not allowed. A file needs a symbolic link, which needs Developer Mode (Settings > System > For developers) or administrator rights. Without them, `add` stops and removes what it made; use `--copy` instead.
- Copies are ordinary copies; there is no clone step.
- The login is `.credentials.json` in the profile directory, as on Linux.

The Windows version is tested with `pwsh` on macOS (`pwsh -NoProfile -File tests/run-tests.ps1`). It has not run on Windows yet: junctions, symbolic links, the `.cmd` launchers, and Windows PowerShell 5.1 still need a check on a Windows computer.

## Documents

- [Requirements specification](docs/requirements.md) ([Korean](docs/requirements.ko.md))

## License

[MIT](LICENSE)
