<p align="center">
  <img src="icon/AppIcon-1024.png" width="128" alt="Gauge icon">
</p>

<h1 align="center">Gauge</h1>

<p align="center">
  A tiny native macOS menu bar app that shows your <b>Claude</b> and <b>Codex</b> plan usage —
  how much of each limit you've used, and when it resets.
</p>

<p align="center">
  <img src="docs/panel.png" width="320" alt="Gauge panel">
</p>

## Features

- **Both limits for each tool**: the 5-hour session window and the weekly window
- **Reset times**, as a clock time and a countdown
- **Pace marker** on each bar: where you'd be if you spread usage evenly across the window. An *Above pace* warning appears when you're well ahead of it
- **Menu bar readout**: both tools side by side, the highest or the lowest of the two, or just one. Side by side, and for the highest or lowest, each tool's icon is a small dial that fills with its usage, so you can tell which tool the number is for

  <img src="docs/menubar.png" width="220" alt="Menu bar modes">

- **Open sessions**: how many Claude Code and Codex sessions are open in a terminal, and how many of them are working, e.g. *3 open · 2 working*. [More below](#open-sessions)
- **Keep awake**: keep the Mac from sleeping while Claude Code or Codex is working, or for 1, 2, 4 or 8 hours, or until you stop it. It can also keep going with the lid closed, so agents keep working with the laptop shut. [More below](#keep-awake)
- **Private by design**: no network requests, no API keys, no logins. Gauge only reads files that Claude Code and Codex already write on your Mac
- About 1,900 lines of Swift in one file, with no dependencies

## How it gets the data

| | Source | Updates when |
|---|---|---|
| **Claude** | Claude Code passes your plan's `rate_limits` to its [status line](https://code.claude.com/docs/en/statusline) script. The included `statusline.sh` saves them to `usage-cache.json` in the session's config folder (`$CLAUDE_CONFIG_DIR`, or `~/.claude` if it isn't set). Gauge reads `~/.claude/usage-cache.json`, so sessions of another account set up with `CLAUDE_CONFIG_DIR` don't show up | Claude Code redraws its status line, i.e. while you're using Claude Code |
| **Codex** | Codex logs `rate_limits` in its session files under `~/.codex/sessions/` | You send a message in Codex (CLI, IDE extension or desktop app) |

Gauge re-reads both every 15 seconds. When a window's reset time passes, it shows 0% even without new data. If the data is more than 30 minutes old, the dot next to "Updated" turns amber.

Claude limits require a Pro, Max or Ultra subscription. Usage from claude.ai on the web, or Codex in ChatGPT on the web, shows up the next time you use the local tool.

## Requirements

- macOS 14 (Sonoma) or later
- `jq` for the Claude status line script. It's included with macOS 15 and later; otherwise run `brew install jq`

## Install

```sh
curl -fsSL https://claudiaribeiro.github.io/gauge/install.sh | bash
```

This downloads the latest release into `~/Applications`, points Claude Code's status line at the script inside the app (see below) and opens Gauge. Turn on **Open at login** in the panel to keep it running. Run the same command again to update.

The [install script](docs/install.sh) is short; read it first if you like. Or download [Gauge.zip](https://github.com/claudiaribeiro/gauge/releases/latest/download/Gauge.zip) yourself: the app isn't notarized, so the first time you open it, macOS blocks it until you click **Open Anyway** in System Settings > Privacy & Security.

### Build from source

Needs Xcode or the Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/claudiaribeiro/gauge.git ~/code/gauge
cd ~/code/gauge
./build.sh
```

This builds `Gauge.app`, copies it to `~/Applications` and launches it.

### Claude: set up the status line

The install script does this for you, unless you already have a status line of your own. To do it by hand, add this to `~/.claude/settings.json`:

```json
{
  "statusLine": {
    "type": "command",
    "command": "~/Applications/Gauge.app/Contents/Resources/statusline.sh"
  }
}
```

If you built from source, you can use `~/code/gauge/statusline.sh` instead (adjust the path if you cloned elsewhere).

As well as saving your usage for Gauge, the script prints a status line under the Claude Code prompt:

```
Opus 5.5 · ctx 15% · session 36%, week 13% · +1014/−313 · open 1h56m (12m working) · cache 97%
```

That's context window used, plan usage, lines changed, session time, and the share of input tokens served from the prompt cache. Lower-priority parts are dropped as the terminal gets narrower.

If you already have your own status line, keep it and add one line to your script so Gauge still gets the data (it updates the cache and its own output is discarded):

```sh
echo "$input" | ~/Applications/Gauge.app/Contents/Resources/statusline.sh >/dev/null
```

where `$input` is the JSON your script read from stdin.

### Codex

Nothing to set up. Use Codex as normal.

## Open sessions

Next to each tool's "Updated" line, the panel shows how many of its sessions are open and how many are working, e.g. *3 open · 2 working*. Hover it for details.

- **Open** counts the `claude` and `codex` processes that are running in a terminal, read from the process list. Each terminal session is one process. Background processes without a terminal aren't counted: the `codex app-server` behind the Codex desktop app and IDE extension, or `claude -p` run from a script.
- **Working** counts the sessions that did something in the last 10 minutes, the same check that [Keep awake](#keep-awake) uses. Subagents count with the session that started them. This comes from the session logs, so it can include sessions that aren't counted as open, such as Claude Code in the desktop app.

The counts update every 15 seconds while the panel is open. Keep awake's status uses them too: *Awake while 2 Claude sessions are working*.

## Keep awake

Open the panel's **Keep awake** section (collapsed by default, it shows one line until you click it) and pick an option. Click it again, or turn off the switch, to stop.

- **While agents work**: the Mac stays awake while Claude Code or Codex is working, and for 10 minutes after their last activity. Gauge treats a new message in a Claude Code session log (`~/.claude/projects`), or any write to a Codex one (`~/.codex/sessions`), as activity. The grace period covers long builds or test runs, which write nothing until they finish
- **1h, 2h, 4h, 8h, ∞**: stays awake for that long

On its own, Keep awake only stops *idle* sleep: the display can still turn off, and closing the lid still puts the Mac to sleep.

**Keep going with the lid closed** also turns sleep fully off (`pmset disablesleep 1`) whenever Keep awake is active. It's an add-on to Keep awake: while Keep awake is off, the switch is dimmed and locked. This needs root, so the first time you turn it on, Gauge asks for your administrator password once. It uses it to install a sudoers rule, `/etc/sudoers.d/gauge-lid`, that lets your user run only `pmset disablesleep 1` and `pmset disablesleep 0` without a password. Normal sleep comes back as soon as Keep awake stops, when Gauge quits, or on the next launch if Gauge crashed. If the lid was closed in the meantime, Gauge puts the Mac to sleep then.

A closed MacBook running flat out gets warm and drains its battery, so keep it plugged in and out of a bag. Gauge has safety limits for this (below), but they're a backstop, not a reason to rely on it. To remove the rule: `sudo rm /etc/sudoers.d/gauge-lid`.

While Keep awake is on, the menu bar shows a cup next to the readout, or a laptop while sleep is fully off. To hide it, untick **Keep awake icon** in the **Menu bar** menu at the bottom of the panel.

#### Safety limits

Gauge lifts the lid override, letting a closed Mac sleep, when:

- it's on battery below 20% (back on at 25% or when plugged in)
- macOS reports the Mac as running hot (thermal state *serious* or worse)
- the override has been on for 12 hours (restart Keep awake to resume)

If Gauge itself dies or hangs while the override is on, a small watchdog process clears it within about 2 minutes (see below).

### How it works

- **Staying awake.** Gauge holds a macOS power assertion (`PreventUserIdleSystemSleep`), the same mechanism `caffeinate -i` uses. You can see it in `pmset -g assertions` as "Gauge: Keep awake". Gauge releases it when Keep awake stops, and macOS drops it if Gauge quits or crashes.
- **Spotting agent work.** Every 30 seconds, Gauge checks when a session log under `~/.claude/projects` or `~/.codex/sessions` was last written. For Codex, a write in the last 10 minutes counts as working. An idle Claude Code session still appends bookkeeping every few minutes (Remote Control, cost totals), so for Claude Gauge reads the end of each recently written log and uses the timestamp of the last user or assistant message instead. Only those timestamps are used, not the content.
- **The lid.** macOS has no assertion that survives closing the lid, so this uses `pmset disablesleep 1`, a system-wide switch that only root can flip. That's why there's a one-time password prompt to install the sudoers rule. Before setting the switch, Gauge records that it did so. On the next launch after a crash it sees that record and turns the switch back off.
- **The watchdog.** When the override goes on, Gauge starts a small shell process and touches a file holding its pid, `~/Library/Application Support/Gauge/sleep-override`, every 30 seconds. If Gauge's process disappears, or the file goes 2 minutes without a touch (Gauge hung), the watchdog clears the override itself, sleeps the Mac if the lid is closed, and exits. When Gauge clears the override normally, it deletes the file and the watchdog exits. While Keep awake runs, Gauge also opts out of App Nap, so its timers, and so the heartbeat, aren't delayed.
- **Waking up after a closed lid.** macOS only checks the lid when it opens or closes. If the lid shut while sleep was off, clearing the switch alone would leave the Mac running, so Gauge asks it to sleep right away. It doesn't when a closed lid wouldn't normally cause sleep, e.g. with an external display connected.

## Development

```sh
./build.sh                                            # build, install to ~/Applications, relaunch
build/Gauge.app/Contents/MacOS/Gauge --snapshot out.png dark   # render the panel with sample data
swift icon/make-icon.swift icon/AppIcon-1024.png      # redraw the app icon
tests/keep-awake.sh status                            # what Keep awake has set right now
```

To release, push a version tag, e.g. `git tag v1.1 && git push origin v1.1`. The [Release workflow](.github/workflows/release.yml) builds a universal app (Apple silicon and Intel) with `./build.sh --release 1.1` and attaches `Gauge.zip` to a GitHub release, which is what the install script downloads.

`tests/keep-awake.sh` also has guided lid tests for a real MacBook: `stay-awake`, `agents-end`, `quit` and `crash`. Each asks you to close and open the lid, then reads the power log and prints PASS or FAIL. Run it with no arguments for details.

Colours live in `Palette` in `Gauge.swift`. The provider icons are drawn in `drawProviderIcon`; `icon/claude.svg` and `icon/codex.svg` show the same design as standalone SVGs.

## Caveats

- The Codex session log format isn't a public API, so a Codex update could change it and break the Codex section until Gauge is updated.
- Keep awake can't stop sleep that you ask for yourself (Apple menu > Sleep), or sleep caused by a critically low battery.
- The app is ad-hoc signed, not notarized. The install script avoids the Gatekeeper prompt because `curl` downloads aren't quarantined; a zip downloaded in a browser needs **Open Anyway** once.

## Contributing

Bug reports, ideas and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md).

## Disclaimer

Gauge is an independent project. It is not affiliated with, endorsed by, or sponsored by Anthropic or OpenAI. "Claude", "Claude Code" and "Codex", and the Claude Code and Codex logos, are trademarks of their respective owners and are used here only to show which tool each part of the app refers to.

## License

[MIT](LICENSE)
