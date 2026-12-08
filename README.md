# Claude Ampel

A macOS menu bar traffic light (German: *Ampel*) for your Claude Code sessions. It shows at a glance which sessions are working, which need you, and which have finished, across the Claude desktop app (Code tab), your terminals, and SSH hosts.

Not affiliated with or endorsed by Anthropic.

**Requirements:** macOS 14 or later, a Swift 6 toolchain (Xcode or the Command Line Tools) to build, and `jq` for the hook (`brew install jq`).

| LED | Meaning |
| --- | --- |
| 🔴 red | Claude is blocked and needs you: a permission, a question, or a plan to approve. This includes a turn that ended with a question to you (the Claude app's closing card, or a final line ending in "?") |
| 🟡 yellow | Claude is working, or ended its turn but will resume by itself (a background task is still running, or a `ScheduleWakeup` timer is set) |
| 🟢 green | finished, and you haven't looked yet (clicking the row marks it seen) |
| ⚪ grey | finished and seen, or idle |

The menu bar shows one LED for the most urgent state. Clicking it opens the list of sessions. An optional floating panel stays above all apps, on every Space and over full-screen apps. It can be turned off, or shown *only when something is happening* or *always*.

A session started from another chat in the Claude app is listed indented below that chat. Each session shows how long it has been in its colour. Yellow counts from your prompt and keeps running through an answered permission prompt. The floating panel can show or hide names, times and the folder each session started in, and can be locked in place. Sliders set the text size and the opacity of the text and of the glass background, which can go down to 0. As the background gets more transparent, the text gets an outline in the opposite colour so it stays readable. The look (System / Light / Dark) can be switched in the menu. Hover over it to get a grab margin for dragging it. The sound on red can be any macOS system sound or "System", the alert sound set in System Settings.

Clicking a session marks it as seen and takes you there:
- **Claude app sessions** (local or SSH) open via `claude://code/continue?session=local_…`.
- **Terminal sessions** bring their terminal to the front, and a minimised window comes back too. In Terminal.app and iTerm2 the right tab is selected via AppleScript, so macOS asks once for Automation permission. Because each local build gets a new ad-hoc signature, it may ask again after a rebuild.
- **Terminals in the Claude app's own terminal pane** open the chat they belong to. That is the chat that launched them, or else the most recently active chat in the same folder. A collapsed terminal pane stays collapsed, because the app offers no link for that.
- **Terminal sessions on SSH hosts** cannot be traced back to a window on the Mac. A click only marks them as seen.

## How it works

- **`~/.claude/sessions/<pid>.json`** is written live by every running `claude` process, in the terminal and in the Claude app. It gives the status (`busy` / `waiting` / `idle`), the title, and whether the session comes from the app or the terminal. The format is undocumented, so the app reads it leniently.
- **Ampel hook** (`hooks/ampel-hook.sh` → `~/.claude/ampel/hook.sh`) records each session's last lifecycle event in `~/.claude/ampel/state/<session_id>.json`. These events are `PermissionRequest`, `Notification`, `Stop`, `UserPromptSubmit` and so on. When the two sources disagree, the newer one wins. A background task that has not reported back within 3 hours is taken as lost. A workflow counts from the last file written in its transcript folder instead of from its start, so a long workflow stays yellow as long as its agents keep working (on SSH hosts, 3 hours from its start still apply).
- **Claude app metadata** (`~/Library/Application Support/Claude/claude-code-sessions/…/local_*.json`) supplies the sidebar title and lets the app hide archived sessions.

- **SSH hosts:** every 5 s the app runs one `ssh` command per host (non-interactive, shared ControlMaster connection under `~/.claude/ampel/ssh-*`). That command reads `~/.claude/sessions` and the Ampel hook's state on the host. The hosts come from the Claude app's SSH connections, plus any you add under "SSH hosts" in the menu. A host that can't be reached shows a warning and never blocks the local display.

## Build & install

```sh
scripts/install-hook.sh          # installs the hook into ~/.claude/settings.json (with backup)
scripts/build-app.sh --install   # builds "Claude Ampel.app" into /Applications and launches it
```

Install the hook on an SSH host (needs `jq` there): `scripts/install-hook.sh --remote user@host`
Remove the hook: `scripts/install-hook.sh --uninstall` (or with `--remote user@host`)

### Updating

Once a day the app asks GitHub for the latest release (nothing about you or your sessions is sent). When there is a newer one, the menu shows "Update … available". To update:

```sh
git pull
scripts/install-hook.sh          # also re-run with --remote user@host for each SSH host
scripts/build-app.sh --install
```

## Tests

```sh
swift test             # status model + scanner
sh Tests/hook-test.sh  # hook script
```

The app is built locally and ad-hoc signed, so there is nothing to notarize or download.

Debug hook payloads: `touch ~/.claude/ampel/debug` makes the hook append raw events to `~/.claude/ampel/debug.log`.

## License

MIT, see [LICENSE](LICENSE).
