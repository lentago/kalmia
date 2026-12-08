# Claude Code footer

The `editors` role (tag `claude-footer`, toggle `claude_footer`) gives every
Claude Code terminal session a three-row footer. It also turns GitHub
references in the conversation into clickable badges:

```text
cpitzi@cpitzi-ThinkPad:~/repos/lentago/kalmia lentago/kalmia ⎇ main ✓ PR #421 approved
cpitzi-ThinkPad/term · Fix the RC defaults │ term·alacritty │ ⇄ RC │ ↩ phone (android) │ 13:58
[Opus 5.5 · xhigh] ctx 61% · 241k · 1.0M max │ cache 47m │ 5h 83% ↻15:16 · 7d 61% ↻Fri 03:00 │ $12.35 · 1h15m (api 20m) · +582 −2
… built-in row … · drosera#169 · lentago/kalmia#421
```

It is the companion of the [session titles](claude-session-titles.md): the
title says which machine and client a session lives in, and the footer says
the same, live, in the session itself.

## What it changes

| Path | What |
|---|---|
| `~/.claude/statusline-command.sh` | the footer script ([`roles/editors/files/claude-statusline`](../roles/editors/files/claude-statusline)), replaced on every run. A replaced copy that differs is kept beside it as a timestamped backup. The path is the one Claude Code's own `/statusline` writes to |
| `~/.claude/settings.json` | `statusLine` running that script every 2 seconds, and `footerLinksRegexes` from `claude_footer_links`, each only when the key is absent |

The settings are merged key by key ([`claude-settings-merge`](../roles/editors/files/claude-settings-merge)),
as the session-title settings are. A status line that points elsewhere, or link
badges someone set, are kept. The script needs `jq` (`cli_tools`) and `git`.

## The rows

Segments without data are left out: no repo, no PR, no plan limits yet, and so on.

| Row | Shows |
|---|---|
| where | `user@host:cwd`; the GitHub repo (a link); `⎇` branch with `↑`/`↓` ahead/behind, `+` staged, `~` modified, `?` untracked, or `✓` clean; the branch's open PR or MR, coloured by review state and linked |
| session | the session title; the surface and terminal (`term·ghostty`, `term·vscode`, `term·tmux`, `+ssh`); `⇄ RC` linked to the session on claude.ai, or `RC off`; `↩ phone (android)`, `↩ web` or `↩ desktop app` when the last prompt came from that client; the clock |
| meters | model and effort; context %; prompt-cache minutes left; the 5-hour and 7-day plan limits with their reset times; cost, wall time, API time, lines added and removed |

## Where the data comes from

Most of it is the JSON Claude Code passes the script on stdin
([status line docs](https://code.claude.com/docs/en/statusline)). Three
signals are not in that JSON. They were checked on Claude Code 2.1.339
(2026-12-08):

- **Remote Control** comes from `CLAUDE_CODE_BRIDGE_SESSION_ID`. It is in the
  script's environment only while Remote Control is connected. In the test it
  went away on disconnect and came back, with a new id, on reconnect, so the
  badge follows the live state. The badge links to
  `https://claude.ai/code/<id>`.
- **The client that sent the last prompt** comes from the transcript. A user
  turn that arrived over Remote Control carries `clientPlatform`: `android`,
  `web_claude_ai` or `desktop_app`. A turn typed in the terminal carries none.
  The script reads the last 3000 lines of `transcript_path`, which takes a few
  milliseconds. A prompt sent while Claude is mid-turn is recorded without
  `clientPlatform`, so the mark changes on whole turns only. Claude Code
  reports nothing about whether a phone or browser is attached right now.
- **The surface** comes from `CLAUDE_CODE_ENTRYPOINT`, which the session-title
  hook also uses. The terminal comes from `TERM_PROGRAM`, `GHOSTTY_*` or
  `ALACRITTY_*`. Inside tmux those describe whichever window started the tmux
  server, so the footer says `tmux` and nothing more.

The script runs on every refresh, every 2 seconds, in each open session. It
uses bash for everything but `jq`, `git` and the transcript read. One run takes
about 25 ms of CPU on the ThinkPad, which is roughly 1% of one core per open
session. `git status` is cut off after 1 second, so a slow mount cannot stall
the footer.

`context_window.used_percentage` is measured against the auto-compact window,
which is 400k by default on 1M-context models, not against
`context_window_size`. The footer therefore prints the model's ceiling
separately, as `1.0M max`.

## Link badges

`footerLinksRegexes` adds a badge to the built-in footer row for each match
in Claude's output. Claude Code keeps the latest five. The defaults link:

| Pattern | Example | Goes to |
|---|---|---|
| `owner/repo#N` | `anthropics/claude-code#999` | that repo |
| a bare lentago repo name | `kalmia#421`, `.github#404`, `site-lentago-dev#3` | `github.com/lentago/…` |

Every link goes to `/issues/N`, and GitHub redirects that to `/pull/N` for a
pull request. A ref inside a path or a file anchor (`docs/x.md#3`) is not
matched. Claude Code reads this key only from user, flag and managed settings,
never from a repo's `.claude/settings.json`.

`claude_footer_links_extra` adds rules after the defaults. This repo is public,
so a rule that names private or personal repos goes in a vars file kept outside
it, passed on the first run:

```yaml
# ~/kalmia-local.yml, not committed
claude_footer_links_extra:
  - type: regex
    pattern: "(?<![\\w./-])(?<repo>my-repo|other-repo)#(?<num>\\d+)\\b"
    url: "https://github.com/me/{repo}/issues/{num}"
    label: "{repo}#{num}"
```

```bash
ansible-playbook site.yml --tags claude-footer -e @~/kalmia-local.yml
```

## Rollout

User space only, no sudo:

```bash
ansible-playbook site.yml --tags claude-footer --check --diff   # preview
ansible-playbook site.yml --tags claude-footer                  # apply
```

Running sessions pick up the new script on their next refresh. The status line
renders in the terminal CLI.

`statusLine` and `footerLinksRegexes` are written only when absent, so a later
change to `claude_footer_links` or `claude_footer_links_extra` does not reach a
host that already has the key. To take the new list there, delete
`footerLinksRegexes` from `~/.claude/settings.json` and run the tag again. The
script itself is replaced on every run, so its changes always arrive.
