# Claude Code session titles and Remote Control

The `editors` role (tag `claude-session-titles`, toggle `claude_session_titles`)
makes every interactive Claude Code session start with Remote Control and
renames it after where it runs:

```text
<host>/<surface> · <title>        driver/vscode · Fix the RC defaults
```

The Claude Desktop Code view lists the sessions of every client on the machine
in one place: terminal and VS Code sessions, its own, and those started from the
phone. Through Remote Control, claude.ai/code and the mobile app list sessions
from every machine. A title then says which machine and which client a session
lives in. The host comes first, as in `standing`'s `<host>/<name>` (kalmia#330),
so a list that cuts names short still shows it.

## What it changes

| Path | What |
|---|---|
| `~/.local/bin/claude-session-title` | the hook ([`roles/editors/files/claude-session-title`](../roles/editors/files/claude-session-title)) |
| `~/.claude/settings.json` | `remoteControlAtStartup: true` if the key is absent; the hook on `UserPromptSubmit` and `SessionStart` if no entry runs it yet |
| `~/.config/Claude/claude_desktop_config.json` | `preferences.ccRemoteControlDefaultEnabled: true` if absent, only where Claude Desktop already made the file |

The settings are merged key by key ([`claude-settings-merge`](../roles/editors/files/claude-settings-merge)),
never templated: Claude Code, VS Code and Desktop rewrite these files themselves.
A value someone set is kept. Turning Remote Control off in `/config`, in VS
Code's "Enable Remote Control for all sessions" or in Desktop's "Connect new
sessions to Remote Control" survives a re-run. All three are user scope, so
nothing is locked the way managed settings would lock it.

`remoteControlAtStartup` covers the terminal CLI and the VS Code extension,
because VS Code's toggle is that same key in the user settings file. Claude
Desktop has its own switch, the `ccRemoteControlDefaultEnabled` preference.

## Surfaces

| Label | Session | How the hook knows |
|---|---|---|
| `term` | the CLI in a terminal | `CLAUDE_CODE_ENTRYPOINT=cli` |
| `vscode` | the VS Code extension | `claude-vscode` |
| `desktop` | Claude Desktop's Code tab | `claude-desktop` |
| `remote` | started on this machine from the Claude mobile app or claude.ai/code | `claude-desktop`, and Desktop's record of the session has `remoteControlSpawn` |
| `project` | started by a claude.ai Project | `remoteControlSpawn.projectThreadChild` |
| `sdk` | headless / Agent SDK | `sdk-*` |

`CLAUDE_CODE_ENTRYPOINT` is set by Claude Code but not documented, so a new
client can show up under its raw entrypoint name until it gets a label here.

## How Claude Code behaves, and what the hook does about it

Checked on Claude Code 2.1.339 (2026-12-08):

- **A hook's `sessionTitle` is a `/rename`.** It is saved as the session's
  custom title. It also becomes the session's **peer name**, the one
  `ListAgents` shows and `SendMessage` addresses. And it stops automatic
  titling for good. So the hook never names a session that Claude has not
  titled yet. It waits for the first automatic title, which arrives after the
  first prompt, and prefixes it on the **second** prompt. Before that, the
  session carries Claude's own title, and Remote Control's placeholder
  (`<hostname>-<adjective>-<noun>`) already starts with the hostname.
- **A name someone gave** (`/rename`, `--name`) is kept and prefixed on the
  next prompt. A name already qualified with this machine's host
  (`<host>/<name>`, the `standing` EMs and the Director) is left exactly as it
  is. The host labels are the hook's own, `hostname -s` and `STANDING_HOST`, so
  a name like `feature/auth` still gets the prefix.
- **A session resumed in another client** gets that client's label.
- **A renamed host.** `host_renames` in `group_vars/all.yml` maps former
  hostnames to current ones, and the role writes it to
  `~/.config/claude-session-title/host-renames.json`. A title under one of this
  machine's former names moves to the new one: `xubuntu-ws/term · x` becomes
  `xws/term · x`, and a standing `xubuntu-ws/lentago-director` becomes
  `xws/lentago-director`. Without the entry it would be prefixed a second time.
  Keep the entries, as Terraform's `moved` blocks are kept: an old session
  resumed later still carries its old title, and only the entry moves it.
- Desktop shows a session's custom title for the CLI sessions it lists, so
  the same title appears in Desktop, on claude.ai/code and in `/resume`.

The hook keeps a small cursor per session in `~/.cache/claude-session-title/`
so it reads only the new part of a transcript. On any error it prints nothing
and exits 0. Set `CLAUDE_HOST_LABEL` to use a shorter host label than
`hostname -s`.

## Rollout

User space only, no sudo:

```bash
ansible-playbook site.yml --tags claude-session-titles --check --diff   # preview
ansible-playbook site.yml --tags claude-session-titles                  # apply
```

Running sessions pick up the hook when Claude Code reloads its settings.
Remote Control at startup applies to sessions started afterwards. Remote
Control needs a full claude.ai login, not a `setup-token` or API key.
