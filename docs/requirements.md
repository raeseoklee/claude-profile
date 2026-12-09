# claude-profile — Software Requirements Specification

| Item | Value |
|---|---|
| Version | 0.1 (draft) |
| Date | 2026-12-05 |
| Status | Draft. The owner has not reviewed this document. |
| Standard | ISO/IEC/IEEE 29148:2018, clause 9.6 (SRS outline) |
| Korean version | [requirements.ko.md](requirements.ko.md) |

## 1. Introduction

### 1.1 Purpose

This document specifies the requirements for `claude-profile`.
`claude-profile` is a command-line tool that lets one person stay signed in to several Claude Code accounts on one computer with macOS or Linux. A PowerShell implementation for Windows is described in section 3.8.
The readers are the owner of the tool and the persons who implement, test, or change it.

### 1.2 Scope

Claude Code keeps one login per configuration directory.
The official method to use several accounts is to give each account its own directory with the `CLAUDE_CONFIG_DIR` environment variable (reference R2).
The manual procedure has many steps: make the directory, make an alias, share or copy the settings, keep account data out, register MCP servers again, and sign in.

`claude-profile` does these steps with one command.

The tool does these things:

- It creates, lists, updates, and removes profiles.
- It shares (symbolic links) or clones (copies) the user settings of an existing profile.
- It creates a launcher command for each profile.
- It starts the Claude Code sign-in and sign-out for a profile.

The tool does not do these things:

- It does not select or switch an account automatically (for example, when a usage limit is reached).
- It does not let several persons use one login.
- It does not connect a login to a bot, a scheduler, a gateway, or a proxy.
- It does not copy conversation history, auto memory, or credentials between profiles.
- It does not change the Claude desktop application or IDE extensions.

### 1.3 Product overview

#### 1.3.1 Product perspective

`claude-profile` is a wrapper around the `claude` command.
It changes files only in the profile root, the launcher directory, and (through Claude Code) the files that a shared link points to.
It reads the login state only through `claude auth status`.

```
user ──> claude-profile ──> claude (with CLAUDE_CONFIG_DIR=<profile directory>)
              │
              ├── <profile root>/<name>/          one configuration directory per profile
              └── <launcher directory>/claude-<name>   one launcher per profile
```

#### 1.3.2 Product functions

| Command | Function |
|---|---|
| `add` | Create a profile, apply settings, create the launcher, start the sign-in |
| `sync` | Apply the settings of the source to an existing profile again |
| `list` | Show all profiles with their login state |
| `login`, `logout` | Sign in to or sign out of a profile |
| `run` | Start Claude Code with a profile |
| `path` | Print the configuration directory of a profile |
| `remove` | Delete a profile and its launcher |
| `help`, `version` | Show the usage or the version |

#### 1.3.3 User characteristics

The user is a developer who uses Claude Code in a terminal on macOS or Linux.
The user knows shell commands. The user does not need to know the internal layout of the configuration directory.

#### 1.3.4 Limitations

- L1. Two Claude Console sign-ins without an API key are not kept apart. Claude Code stores that kind of sign-in outside the configuration directory (R2).
- L2. Hook scripts and status line commands that contain the absolute path `~/.claude/...` continue to use the base directory.
- L3. In link mode, all linked profiles share one `settings.json`. A change from one profile (permission rules, plugin enablement, model) applies to all of them.
- L4. The behaviours in section 5.1 are not all documented by Anthropic. A Claude Code update can change them.
- L5. The first interactive start of a new profile shows the Claude Code onboarding screens.

### 1.4 Definitions

| Term | Definition |
|---|---|
| Configuration directory | The directory that Claude Code uses for settings, history, plugins, and login. `CLAUDE_CONFIG_DIR` selects it. |
| Base directory | The default configuration directory, `~/.claude`. Its global configuration file is `~/.claude.json`. |
| Profile | A named configuration directory that this tool manages. The name `default` refers to the base directory. |
| Profile root | The directory that contains all profiles. Default: `~/.claude-profiles`. |
| Launcher | An executable file `claude-<name>` that starts Claude Code with a profile. |
| Launcher directory | The directory that contains the launchers. Default: `~/.local/bin`. |
| Setting item | An entry of a configuration directory that the user authors (R3): `settings.json`, `CLAUDE.md`, `keybindings.json`, `commands`, `skills`, `agents`, `output-styles`, `rules`, `workflows`, `themes`. |
| Plugin item | The entry `plugins` of a configuration directory. |
| Account state | All other entries of a configuration directory, for example `.claude.json`, `.credentials.json`, `projects`, `history.jsonl`, `sessions`, `remote-settings.json`, `policy-limits.json`, `backups`. |
| Source | The profile that settings are taken from. |
| Link mode | The profile gets symbolic links to the setting items of the source. |
| Copy mode | The profile gets independent copies of the setting items of the source. |
| Empty mode | The profile gets no setting item and no plugin item. |

## 2. References

| ID | Reference |
|---|---|
| R1 | ISO/IEC/IEEE 29148:2018, Systems and software engineering — Life cycle processes — Requirements engineering |
| R2 | Claude Code documentation, "Authentication", sections "Log in with multiple accounts" and "Credential management". https://code.claude.com/docs/en/authentication |
| R3 | Claude Code documentation, "The .claude directory". https://code.claude.com/docs/en/claude-directory |
| R4 | Claude Code documentation, "Environment variables". https://code.claude.com/docs/en/env-vars |
| R5 | Claude Code documentation, plugin loading (`installed_plugins.json`, `known_marketplaces.json`, `synced/`). https://code.claude.com/docs/en/plugins/loading |
| R6 | Claude Code documentation, "MCP" (user scope, `claude mcp add-json`). https://code.claude.com/docs/en/mcp |
| R7 | anthropics/claude-code issue 78162, "Atomic write to ~/.claude/settings.json fails ... when the file is a symlink-to-a-symlink" (open on 2026-12-05). https://github.com/anthropics/claude-code/issues/78162 |

## 3. Requirements

Each requirement has an identifier. Section 4 gives the verification method for each identifier.

### 3.1 Functions

#### 3.1.1 Common rules

**FR-001 Profile name.**
The tool shall accept a new profile name only if the name matches `^[a-z0-9][a-z0-9_-]{0,31}$` and is not `default` or `profile`.
The tool shall accept the name `default` only as the argument of `--from`, `login`, `logout`, `run`, and `path`.

**FR-002 Paths.**
The tool shall use these paths. An environment variable, when it is set and not empty, replaces the default.

| Path | Default | Environment variable |
|---|---|---|
| Profile root | `$HOME/.claude-profiles` | `CLAUDE_PROFILE_HOME` |
| Base directory | `$HOME/.claude` | `CLAUDE_PROFILE_BASE` |
| Launcher directory | `$HOME/.local/bin` | `CLAUDE_PROFILE_BIN` |

The configuration directory of profile `<name>` shall be `<profile root>/<name>`.

**FR-003 Configuration directory of each call.**
For each call of `claude` for a named profile, the tool shall set `CLAUDE_CONFIG_DIR` to the absolute path of the profile directory.
For each call of `claude` for `default`, the tool shall remove `CLAUDE_CONFIG_DIR` from the environment if the base directory is `$HOME/.claude`. If not, the tool shall set `CLAUDE_CONFIG_DIR` to the base directory.
The value of `CLAUDE_CONFIG_DIR` in the environment of the caller shall not change the result.

**FR-004 Exit status and messages.**
The tool shall exit with status 0 on success, 1 on a runtime failure, and 2 on a usage error.
A usage error is an unknown command, an unknown option, a missing argument, an invalid profile name, or options that exclude each other.
The tool shall write error and warning messages to standard error.

**FR-005 Required programs.**
All commands except `help` and `version` need `claude` and `jq` on `PATH`.
If one of them is missing, the tool shall name the missing program, exit with status 1, and change nothing.

**FR-006 Warning about a login override.**
Some settings override the login that a profile stores (R2). The tool shall print a warning for each of these conditions:

- `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, or `CLAUDE_CODE_OAUTH_TOKEN` is set in the environment. This applies to `add`, `list`, `login`, and `run`.
- The `settings.json` of the source contains the key `apiKeyHelper`, or its `env` object contains `ANTHROPIC_API_KEY` or `ANTHROPIC_AUTH_TOKEN`. This applies to `add` and `sync` when `settings.json` is applied.

The warning shall give the name of the variable or key. The warning shall not give its value.

#### 3.1.2 `add`

Usage: `claude-profile add <name> [--link | --copy | --empty] [--from <profile>] [--except <item>[,<item>...]] [--with-mcp] [--no-login] [--email <address>]`

**FR-010 Create a profile.**
`add <name>` shall do these steps in this sequence:

1. Check the preconditions (FR-011).
2. Create the profile directory and the metadata (FR-024).
3. Apply the setting items and the plugin item (FR-012 to FR-017).
4. Add the MCP servers, if `--with-mcp` is given (FR-019).
5. Create the launcher (FR-020).
6. Start the sign-in, unless `--no-login` is given (FR-022).

**FR-011 Preconditions.**
The tool shall check these conditions before it changes anything. If one condition is false, the tool shall print the reason and change nothing.

- The name obeys FR-001.
- The profile directory does not exist.
- The launcher path does not exist, or the file there is a launcher that this tool created (FR-020).
- At most one of `--link`, `--copy`, and `--empty` is given.
- The source exists, if the mode is not empty mode.
- Each name in `--except` is a setting item name or `plugins`, or the value of `--except` is `none`.
- `--empty` is not given together with `--from` or `--except`.
- `--email` is not given together with `--no-login`.

The exit status shall be 2 if the false condition is a usage error (FR-004). If not, the exit status shall be 1.

**FR-012 Link mode.**
Link mode is the default mode.
For each setting item that exists in the source, the tool shall create a symbolic link in the profile directory.
The link target shall be the absolute real path of the source item, with all symbolic links resolved.

> Rationale: Claude Code resolves only one link when it writes `settings.json`. A chain of two links loses the middle link (R7).

**FR-013 Copy mode.**
With `--copy`, for each setting item that exists in the source, the tool shall create an independent copy in the profile directory.
If the source item is a symbolic link, the tool shall copy the file or directory that the link points to.
A symbolic link inside a source directory shall stay a symbolic link in the copy.
The tool shall first request a clone copy: `cp -c` on macOS (APFS), `cp --reflink=always` on Linux (for example Btrfs, XFS). If the clone copy fails, the tool shall delete the incomplete copy and make an ordinary copy.

> Rationale: `cp -c` fails with "Cross-device link" when the source and the destination are on different volumes. Measured on 2026-12-05.

**FR-014 Empty mode.**
With `--empty`, the tool shall apply no setting item and no plugin item.

**FR-015 Plugin item.**
In link mode and in copy mode, if the source has a `plugins` directory, the tool shall copy it into the profile directory with the copy method of FR-013. The tool shall never create a link for `plugins`.
After the copy, the tool shall:

1. Delete `plugins/synced` and `plugins/.trash` from the copy.
2. In `plugins/installed_plugins.json` and `plugins/known_marketplaces.json` of the copy, replace each string value that is equal to the path of the source `plugins` directory, or that starts with that path and `/`. The replacement shall start with the path of the `plugins` directory of the profile. The remaining part of the string shall stay the same.

The path of the source `plugins` directory has two forms: the real path, and `<configuration directory of the source>/plugins`. The tool shall replace both forms.

> Rationale: `plugins/synced` belongs to one claude.ai account (R3, R5). The two JSON files contain absolute install paths. Without the replacement, an uninstall or a cleanup in the new profile can delete files of the source.

**FR-016 Source.**
`--from <profile>` shall select the source. The default source is `default`.
The source can be `default` or an existing profile.

**FR-017 Exclusions.**
`--except <item>[,<item>...]` shall exclude the named setting items and `plugins` from FR-012, FR-013, and FR-015.
The value `none` shall give an empty list of exclusions.

**FR-018 Account state.**
The tool shall not copy, link, move, or read an entry of the account state of the source.
The only exception is the read operation in FR-019.

> Rationale: Conversation history, memory, and MCP connections can contain data that must stay with one account.

**FR-019 MCP servers.**
Without `--with-mcp`, the tool shall add no MCP server to the profile.
With `--with-mcp`, the tool shall read only the top-level object `mcpServers` from the global configuration file of the source.
For each server in that object, the tool shall call `claude mcp add-json --scope user <server name> -` for the new profile. The tool shall give the server definition on standard input.
The tool shall print the names of the servers that it added. The tool shall not print a server definition.
The global configuration file of a profile is `<profile directory>/.claude.json`. For `default`, it is `<base directory>/.claude.json` if that file exists. If not, it is `$HOME/.claude.json`.

> Rationale: A server definition can contain tokens. Standard input keeps the definition out of the process list. `claude mcp add-json` is the documented interface (R6). Claude Code refuses this call inside a Claude Code session. Then FR-023 applies.

**FR-020 Launcher.**
The tool shall create the file `<launcher directory>/claude-<name>` with mode `0755`. The tool shall create the launcher directory if it does not exist.
The launcher shall set `CLAUDE_CONFIG_DIR` to the absolute path of the profile directory. Then it shall replace itself with `claude` and pass all its arguments without change.
The launcher shall contain the marker line `# claude-profile launcher`. The tool shall treat a file as its own launcher only if the file contains this line.

**FR-021 Launcher directory not on `PATH`.**
If the launcher directory is not an entry of `PATH`, `add` shall print a notice with the line that adds the directory to `PATH`.
The tool shall not edit a shell startup file (NFR-004).

**FR-022 Sign-in.**
Unless `--no-login` is given, `add` shall call `claude auth login` for the new profile after step 5. With `--email <address>`, the tool shall pass `--email <address>` to that call.
If the sign-in fails or the user cancels it, the tool shall keep the profile, print the command that starts the sign-in again, and exit with status 0.

**FR-023 No partial profile.**
If a step from step 2 to step 5 of FR-010 fails, the tool shall delete the profile directory and the launcher that it created in this call. Then it shall exit with status 1.

**FR-024 Metadata.**
The tool shall write the file `<profile directory>/.claude-profile/meta` with one `key=value` line for each of these keys: `mode` (`link`, `copy`, or `empty`), `source`, `except`, `created` (ISO 8601 date and time), and `tool_version`.

#### 3.1.3 `sync`

Usage: `claude-profile sync <name> [--link | --copy] [--from <profile>] [--except <item>[,<item>...]] [--plugins]`

**FR-030 Apply the settings again.**
`sync <name>` shall apply FR-012 or FR-013, with FR-016 and FR-017, to an existing profile.
The mode, the source, and the exclusions come from the options. If an option is absent, the value comes from the metadata.
If the resulting mode is `empty`, the tool shall print the reason and exit with status 2.
After a successful `sync`, the tool shall write the values that it used to the metadata.

**FR-033 Plugin item in `sync`.**
`sync` shall apply FR-015 only if `--plugins` is given. Without `--plugins`, `sync` shall not change the `plugins` entry of the profile.
If `--plugins` and an `--except` option that names `plugins` are given together, the tool shall print the reason and exit with status 2.
If `--plugins` is given and the exclusions from the metadata contain `plugins`, the tool shall apply FR-015. Then it shall write the exclusions without `plugins` to the metadata.

> Rationale: The `plugins` directory is large, and a profile can have plugins that the source does not have.

**FR-031 Backup before replacement.**
Before `sync` replaces an entry of the profile that is a regular file or a directory, the tool shall move the entry to `<profile directory>/.claude-profile/backup/<YYYYMMDD-HHMMSS>/`.
The tool shall replace an existing symbolic link without a backup.
The tool shall print the backup directory if it moved at least one entry.
The tool shall not change an entry of the profile that the source does not have.

**FR-032 Account state stays.**
`sync` shall not change the account state of the profile. The profile shall stay signed in.

#### 3.1.4 `login`, `logout`, `list`, `run`, `path`

**FR-040 `login`.**
`claude-profile login <name> [-- <options>]` shall call `claude auth login` for the profile. The tool shall pass the arguments after `--` to that call without change.
The exit status shall be the exit status of the call.

**FR-041 `logout`.**
`claude-profile logout <name>` shall call `claude auth logout` for the profile. The exit status shall be the exit status of the call.

**FR-042 `list`.**
`claude-profile list` shall print one header line. Then it shall print one line for `default` and one line for each profile, sorted by name.
Each line shall contain these columns:

| Column | Content |
|---|---|
| `NAME` | Profile name |
| `MODE` | `mode` from the metadata. `base` for `default`. `?` if there is no metadata. |
| `SOURCE` | `source` from the metadata. `-` for `default`. |
| `LOGIN` | The `email` value of `claude auth status --json` if `loggedIn` is true. `-` if `loggedIn` is false. `?` if the tool cannot read the status. |
| `PLAN` | The `subscriptionType` value of the same output. `-` if there is no value. |
| `LAUNCHER` | `claude-<name>` if the launcher of this tool exists. `-` if not. `claude` for `default`. |

**FR-043 `run`.**
`claude-profile run <name> [arguments...]` shall replace itself with `claude` for the profile (FR-003) and pass the arguments without change.

**FR-044 `path`.**
`claude-profile path <name>` shall print the absolute path of the configuration directory of the profile on standard output.

**FR-045 Unknown profile.**
If the profile of `sync`, `login`, `logout`, `run`, `path`, or `remove` does not exist, the tool shall print the reason and exit with status 1.

#### 3.1.5 `remove`

Usage: `claude-profile remove <name> [--yes]`

**FR-050 Confirmation.**
Without `--yes`, `remove` shall tell the user that the conversation history and the memory of the profile will be deleted. Then it shall read one line from standard input.
The tool shall continue only if the line is equal to the profile name. If not, the tool shall change nothing and exit with status 1.

**FR-051 Actions.**
`remove` shall do these steps in this sequence:

1. Call `claude auth logout` for the profile. A failure of this call shall not stop the removal.
2. Delete the launcher, if it is a launcher of this tool (FR-020).
3. Delete the profile directory.

> Rationale: The sign-out removes the stored login of the profile through Claude Code: the macOS Keychain entry, or on Linux the credentials file in the configuration directory.

**FR-052 Deletion safety.**
`remove` shall delete only a directory that is a direct child of the profile root and that contains the metadata file of FR-024.
If the metadata file is absent, the tool shall print the reason, change nothing, and exit with status 1.
`remove` shall not follow symbolic links. The files of the source shall stay unchanged.
`remove` shall not accept the name `default`.

#### 3.1.6 `help`, `version`

**FR-060 Help and version.**
`claude-profile help`, `claude-profile --help`, and `claude-profile -h` shall print the usage on standard output and exit with status 0.
`claude-profile version` and `claude-profile --version` shall print the tool version on standard output and exit with status 0.
`claude-profile` without a command shall start the menu of FR-061 if standard input and standard output are terminals. If not, it shall print the usage on standard error and exit with status 2.

**FR-061 Menu.**
`claude-profile menu` shall ask for a command and then for each value of that command, step by step: for `add` the name, the mode, the source, the exclusions, the MCP servers, the sign-in and the email address; for `sync` the profile, the mode and the plugin item; for the other commands the profile.
- The tool shall check each answer and ask again after an invalid answer.
- A profile shall be chosen from a numbered list of the existing profiles. The tool shall not choose a profile without an answer of the user (NFR-009).
- Before `add` and `sync`, the tool shall show the complete command and run it only after a confirmation.
- The command shall behave as if the user typed it (FR-010 to FR-052). The confirmation of `remove` (FR-050) stays.
- At the end of standard input, the menu shall exit with status 0. `menu` with an argument is a usage error.

### 3.2 Performance requirements

**NFR-006 Copy time.**
When the source and the profile root are on the same APFS volume, `add --copy --no-login` shall complete in 30 seconds or less for a `plugins` directory of 1.1 GB.

> Measured on 2026-12-05: a clone copy of 1.1 GB took 3.9 seconds. `add --copy --no-login` with the real base directory took 14 seconds. The used space of the volume increased by 9 MB.

### 3.3 Usability requirements

**NFR-010 Messages.**
The tool shall write its messages in English.
After a successful `add`, the tool shall print the name of the launcher and the command that starts the profile.

### 3.4 Interface requirements

- The command-line interface is in sections 3.1.2 to 3.1.6.
- The environment variables are in FR-002.
- The tool uses these `claude` commands: `auth login`, `auth logout`, `auth status --json`, `mcp add-json --scope user <name> -`.
- The file interface is the metadata file (FR-024) and the launcher (FR-020).

### 3.5 Logical database requirements

Not applicable. The tool stores only the metadata file of FR-024.

### 3.6 Design constraints

**NFR-001 Platform.**
The tool shall operate on macOS 15 with the programs that macOS supplies (`/bin/bash` 3.2, `/usr/bin/jq`, `/bin/realpath`, `cp`) and with Claude Code 2.1.336 or later.
The tool shall also operate on Linux with Bash 4 or later, GNU coreutils, and `jq` 1.6 or later. If `realpath` is absent, the tool shall resolve links with `readlink`.
Operation on Linux and on WSL is not a requirement.

**NFR-007 Implementation.**
The tool shall be one Bash script that runs with Bash 3.2.
`shellcheck` shall report no finding for the script and for the test script.

**NFR-004 Shell startup files.**
The tool shall not create or edit a shell startup file (for example `~/.zshrc`, `~/.zshenv`, `~/.bash_profile`).

**NFR-009 Explicit selection.**
The tool shall start Claude Code with a profile only when the user gives the profile name in the command or uses the launcher of that profile.
The tool shall have no function that selects or changes the profile automatically.

### 3.7 Software system attributes

**NFR-002 Credentials.**
The tool shall not read, write, or delete a Keychain entry or a `.credentials.json` file directly. It shall use only `claude auth login`, `claude auth logout`, and `claude auth status`.
The tool shall not write a token, a key, or an MCP server definition to its output.

**NFR-003 Source stays unchanged.**
`add`, `sync`, and `remove` shall not create, change, or delete a file in the configuration directory of the source or in the global configuration file of the source.

**NFR-005 File modes.**
The tool shall create the profile root, the profile directory, and the `.claude-profile` directory with mode `0700`.

**NFR-008 Tests without the real account.**
With the three environment variables of FR-002 and a replacement `claude` program on `PATH`, all commands shall operate without access to `$HOME/.claude`, `$HOME/.claude.json`, and the Keychain.

### 3.8 Supporting information

- The project gives a test script `tests/run-tests.sh`. The script uses a temporary directory and a replacement `claude` program.
- `README.md` and `README.ko.md` give the installation and the usage.
- `bin/claude-profile.ps1` implements this specification for Windows PowerShell 5.1 and PowerShell 7, with these differences: the launcher is `claude-<name>.cmd` with the marker line `rem claude-profile launcher` (FR-020); `jq` is not required (FR-005); in link mode a directory becomes a junction if a symbolic link is not allowed, and a file needs a symbolic link (Developer Mode or administrator rights), else `add` fails and FR-023 applies (FR-012); the copy has no clone step (FR-013); the file modes of NFR-005 do not apply. Its tests are `tests/run-tests.ps1`. It is tested with PowerShell 7 on macOS only; the behaviour on Windows is not yet demonstrated.

## 4. Verification

Methods: **T** = automated test with `tests/run-tests.sh`. **D** = demonstration with the real Claude Code. **I** = inspection of the script.

| Requirement | Method | Verification |
|---|---|---|
| FR-001 | T | Valid and invalid names; `default` and `profile` are refused for `add` |
| FR-002 | T | All paths of a test are below the temporary directory |
| FR-003 | T | The replacement `claude` records `CLAUDE_CONFIG_DIR`; a caller value is ignored; `default` has no value |
| FR-004 | T | Exit status 2 for each usage error; messages on standard error |
| FR-005 | T | `PATH` without `claude`, then without `jq`: status 1, no file created |
| FR-006 | T | Warning with the name and without the value, for the environment and for `settings.json` |
| FR-010 | T | Sequence of calls in the record of the replacement `claude`; resulting files |
| FR-011 | T | Each false precondition: message, no file created or changed |
| FR-012 | T, D | Links point to real paths; a source item that is a link is resolved. D: a settings write through the link keeps the link |
| FR-013 | T, D | Copies are not links; a change of the copy does not change the source; a link inside a source directory stays a link; forced clone failure makes an ordinary copy. D: clone on APFS |
| FR-014 | T | No setting item and no `plugins` in the profile |
| FR-015 | T, D | `plugins` is a directory, not a link; `synced` and `.trash` are absent; no path of the source remains in the two JSON files, for both forms of the path; a path that only shares the prefix stays. D: `claude plugin list` shows the plugins |
| FR-016 | T | `--from` another profile, in link mode and in copy mode |
| FR-017 | T | Excluded items are absent; unknown item name gives status 2; `none` gives an empty list |
| FR-018 | T | Account state entries of the source are absent from the profile |
| FR-019 | T | Without the option: no `mcp` call. With the option: one call for each server, definition on standard input, names only in the output |
| FR-020 | T | Mode `0755`, marker line, `CLAUDE_CONFIG_DIR` and arguments reach the replacement `claude`; a foreign file is not replaced |
| FR-021 | T | Notice when the launcher directory is not on `PATH`; no notice when it is |
| FR-022 | T, D | `auth login` call with `--email`; a failed sign-in keeps the profile and gives status 0. D: real sign-in by the owner |
| FR-023 | T | A forced failure in step 3, 4, and 5: profile directory and launcher are absent, status 1 |
| FR-024 | T | Keys and values of the metadata file |
| FR-030 | T | A changed source is applied; a changed mode is written to the metadata; empty mode gives status 2 |
| FR-031 | T | Replaced file and directory are in the backup directory; a link is replaced without a backup; entries that the source does not have stay |
| FR-032 | T | The login marker of the replacement `claude` and `.claude.json` are unchanged after `sync` |
| FR-033 | T | Without `--plugins`: the `plugins` entry is unchanged and there is no backup of it. With `--plugins`: FR-015 is applied and the old directory is in the backup. `--plugins` with `--except plugins` gives status 2. `--plugins` with `plugins` in the exclusions of the metadata applies FR-015 and removes `plugins` from the metadata |
| FR-040, FR-041 | T | Calls and exit status of the replacement `claude` |
| FR-042 | T, D | Header, sequence of lines, values of each column for a signed-in profile, a signed-out profile, and a profile without metadata |
| FR-043, FR-044 | T | Arguments and `CLAUDE_CONFIG_DIR` reach the replacement `claude`; printed path |
| FR-045 | T | Status 1 for each command with an unknown profile |
| FR-050 | T | Wrong line: nothing changes, status 1. Correct line and `--yes`: removal |
| FR-051 | T | `auth logout` is called first; a failed sign-out does not stop the removal; a foreign launcher stays |
| FR-052 | T | The source files stay after the removal of a link-mode profile; `default` is refused; a directory without the metadata file is refused and stays |
| FR-060 | T | Output and status of each form |
| FR-061 | T | Scripted answers on standard input: invalid answers are asked again; the shown command and the resulting profile; no change without the confirmation; the chosen profile reaches the replacement `claude`; the confirmation of `remove` stays |
| NFR-001 | T, D | Demonstration on macOS 15.7.4 with Claude Code 2.1.336. T: the tests pass on Ubuntu 24.04, Debian 12 and Fedora 41 (containers). D: on Ubuntu 24.04 with Claude Code 2.1.340, `add` (link, copy), `list`, `run`, `remove` |
| NFR-002 | I, T | No `security` command and no `.credentials.json` in the script; a secret value of a test server definition is absent from the output |
| NFR-003 | T | Checksums of the source before and after `add`, `sync`, `remove` |
| NFR-004 | I, T | No startup file below the test `HOME` after all tests |
| NFR-005 | T | Modes of the three directories |
| NFR-006 | D | Time of `add --copy --no-login` with the real base directory |
| NFR-007 | I | `shellcheck` output; `/bin/bash` runs the script |
| NFR-008 | T | The tests run with `HOME` set to the temporary directory |
| NFR-009 | I | No command and no code path that selects a profile without a name from the user |
| NFR-010 | I, T | Messages after `add` |

## 5. Appendices

### 5.1 Assumptions and dependencies

The design uses these behaviours of Claude Code. "Measured" means a test on 2026-12-05 with Claude Code 2.1.336 on macOS 15.7.4.

| ID | Behaviour | Basis |
|---|---|---|
| A1 | Each configuration directory has its own login. On macOS, the Keychain entry is keyed to the directory. On Linux, the login is the file `.credentials.json` in the directory. | Documented (R2). Measured: a new directory reports `loggedIn: false` while the base directory stays signed in. After `claude auth logout` for a profile directory, the base directory stays signed in. |
| A2 | `.claude.json` is inside the directory when `CLAUDE_CONFIG_DIR` is set. | Documented (R3). Measured. |
| A3 | A write to a `settings.json` that is one symbolic link to a real file keeps the link and changes the real file. | Not documented. Measured with `claude plugin disable`. A chain of two links loses the middle link (R7). |
| A4 | A `plugins` directory that is copied without `synced`, with the paths replaced, shows the plugins that come from marketplaces. | Not documented. Measured in a profile that was not signed in: 26 of the 31 plugins of the base directory are present with the same status, and there is no error. The 5 absent plugins are 3 plugins of the type `@synced` and 2 plugins of the type `@builtin`. The cause for the 2 `@builtin` plugins is not verified. |
| A5 | `claude auth status --json` gives `loggedIn`, `email`, `subscriptionType`. The exit status is 1 when the directory is not signed in. | Documented in part (R2). Measured. |
| A6 | `claude mcp add-json --scope user <name> -` reads the definition from standard input. Claude Code refuses this inside a Claude Code session. | Documented (R6) for the command. The refusal is measured. The successful call outside a session is not measured. |
| A7 | `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, `apiKeyHelper`, and `CLAUDE_CODE_OAUTH_TOKEN` have priority over the stored login. | Documented (R2). |

If a Claude Code update changes A3 or A4, use `--copy` or `--except plugins`, and correct this document.

### 5.2 Acronyms and abbreviations

| Term | Meaning |
|---|---|
| APFS | Apple File System |
| MCP | Model Context Protocol |
| SRS | Software requirements specification |
| WSL | Windows Subsystem for Linux |
