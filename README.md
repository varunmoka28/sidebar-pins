# Sidebar Pins for OpenBot

Keeps the OpenBot chats that need you at the top of your sidebar — automatically — and asks before it takes quiet ones down.

When you run many AI agents in [OpenBot](https://github.com/openbot-hub/openbot), chats with active work and agents that have stopped on a model error quickly get buried below channels and old threads. OpenBot's own backlog has an open request for pinning chats from outside the app ([#20996](https://github.com/openbot-hub/openbot/issues/20996)).

Sidebar Pins is two small parts that work together:

- **A server script (`server/sidebar-pins.py`)** reads OpenBot's own records and decides what should be pinned, unpinned or asked about. It uses **no AI model** for normal checks.
- **A tiny Mac menu-bar-less helper (`mac/`)** (`Sidebar Pins.app`) reads that plan and clicks **Pin** or **Unpin** in OpenBot's own right-click menu, using macOS Accessibility.

## Why someone would use it

- A chat where an agent is doing real work for you moves to the top instead of getting lost.
- An agent stuck on a model error or silent for 45 minutes is pinned at the top, so you can switch its model.
- You can type `pin sofia to the sidebar` (or `@Sofia pin`) and the agent's own chat is pinned — without agents being able to pin themselves or each other.
- Quiet chats are never removed behind your back: a small Close / Keep card asks first. Pins you placed inside folders by hand are left alone.

## What it pins (rules)

| Rule | Default behaviour |
|---|---|
| Active work | Pins when you wrote there in the last 24 hours and an agent runs for at least 1 minute (or twice in 30 minutes in a direct chat). Scheduled runs and bot-to-bot messages do not count. |
| Stuck agents | Pins when the newest run failed or nothing has been heard for 45 minutes. Turn off with `"pin_stuck": false`. |
| Pin by name | Typing only `"pin <agent name> to the sidebar"` or `"@<agent> pin"` pins that agent's own chat. |
| Quiet chats | After 60 minutes of nothing happening, a Close / Keep card asks. Only clicking **Close** (or unpinning by hand) removes the pin. |
| Moved by agents | If an agent moves a pinned chat into a folder (which unpins it), Sidebar Pins puts it back unless you closed it. |

## Requirements

- macOS 14.2+ on Apple Silicon (for the included `build.sh`; Intel Macs can adjust the `swiftc` target) and the Xcode command-line tools (`swiftc`, `codesign`).
- The OpenBot desktop app on that Mac. If the OpenBot server runs on another machine (for example a Linux server), that machine also needs to be reachable over SSH with key-based login (`BatchMode`).

## How the Mac app behaves around you

- Never moves the mouse, never types, never brings OpenBot to the front, and never presses anything while another menu is open or the cursor is in a text field.
- Only presses **Pin** or **Unpin** (and folder headers to reach a hidden row), and only when it can read the whole sidebar and match exactly one row.
- Waits until the Mac has been idle and the microphone is off before acting on its own; Close cards wait for your click.
- Reads sidebar item names, never your messages. Does nothing when its plan is older than 15 minutes.

## Setup

### 1. Server script

Copy `server/sidebar-pins.py` somewhere on the machine that runs the OpenBot server (for example into an OpenBot agent's `scripts/` folder).

Create `config.json` beside it (or pass `--config /path/to/config.json`, or set `SIDEBAR_PINS_CONFIG` for manual runs). Start from `config.example.json`:

| Key | Meaning |
|---|---|
| `openbot_dir` | OpenBot's data folder. Examples: `~/.config/OpenBot` on Linux, `/var/lib/openbot/.config/OpenBot` on a Linux server install, `~/Library/Application Support/OpenBot` on macOS. |
| `owner_member_id` | **Required.** Your own OpenBot member id (the `author.id` of your messages). To find it from `openbot.db`: `sqlite3 openbot.db "select distinct json_extract(message_json,'$.author.id') from projection_channel_messages limit 10"`. |
| `server_name` | The server name as shown in the Mac app's server button tooltip/menu (`Open server menu for <name>`). `"Local"` by default. |
| `mac_dir` | Folder where `plan.json` (written by the server) and `mac.json` (written by the Mac app) are exchanged. Default `~/.local/state/sidebar-pins`. |
| `run_as_user` | Optional Unix user name. If set (for example when the script runs as root but the SSH user is someone else), files in `mac_dir` are written via `sudo -n -u <user>`. Leave `""` otherwise. |
| `never_unpin` | List of `"agent:<id>"` or `"channel:<id>"` entries that are never asked about for unpinning. |
| `pin_stuck` | `true` by default; set `false` to disable pinning stuck agents. |

Test it manually once (read-only `show` prints the plan it would write):

```bash
python3 server/sidebar-pins.py --config /path/to/config.json show
python3 server/sidebar-pins.py --config /path/to/config.json     # writes plan.json to mac_dir
```

#### Run every 3 minutes as an OpenBot routine check script (recommended)

OpenBot routines can run a pre-run check script on their own agent's `scripts` folder. If the last non-empty line of output is `{"wakeAgent": false}`, OpenBot skips the model turn entirely — so **normal checks cost zero tokens**. Sidebar Pins prints `{"wakeAgent": false}` when healthy and `{"wakeAgent": true}` (plus a short message) only when the Mac needs attention.

1. Put `sidebar-pins.py` and `config.json` in that agent's `scripts/` folder. Make `sidebar-pins.py` executable (`chmod +x`).
2. Create a routine for that agent, scheduled **every 3 minutes**, with an instruction such as:
   `Sidebar Pins reported a problem on my Mac. Read the last output and tell me what needs attention; do not change settings yourself.`
3. Set the routine's **check script** (`checkScript`) to `sidebar-pins.py` (the file name only). Note: check scripts are configured by the agent itself or an owner/admin.

You can also run it from cron (`*/3 * * * *`) and ignore the last JSON line.

### 2. Mac app

On the Mac, from a checkout of this repository:

```bash
# Only needed when the OpenBot server is on ANOTHER machine:
mkdir -p ~/.config/sidebar-pins
cp mac/config.example.json ~/.config/sidebar-pins/mac.json
# Edit ~/.config/sidebar-pins/mac.json: set sshHost to your SSH host alias, and serverName to your server_name.

sh mac/install.sh
```

- With `"sshHost": ""` (the default) the Mac app writes `mac.json` and reads `plan.json` directly in its local `~/.local/state/sidebar-pins` folder — matching a `mac_dir` pointing to the same folder on that Mac. In that case you can also run `sidebar-pins.py` locally on the Mac with `cron` or `launchd`.
- With `sshHost` set, the Mac app connects over SSH to write `mac.json` and read `plan.json` in `$HOME/.local/state/sidebar-pins` on the server (override with `"remoteDir"`). Make sure the server's `mac_dir` matches that folder for the SSH user, and set `"run_as_user"` on the server if needed so both users can read and write those two files.

Then enable **Accessibility** for `Sidebar Pins` in **System Settings → Privacy & Security → Accessibility** when prompted.

> Note: macOS ties the Accessibility permission to one exact build. Re-running `install.sh` after a rebuild clears the permission entry (`tccutil reset`); turn the switch on again.

#### Uninstall

```sh
launchctl bootout gui/$(id -u)/net.sidebarpins.app
tccutil reset Accessibility net.sidebarpins.app
rm -rf "$HOME/Applications/Sidebar Pins.app" "$HOME/Library/LaunchAgents/net.sidebarpins.app.plist" "$HOME/.local/state/sidebar-pins"
```

Your existing pins stay as they are; unpin them manually in OpenBot's right-click menu if you want.

### 3. Optional: `pin <name>` skill for your agents

The automatic rules work without installing any skill. If you also want your agents to answer your `"pin X to the sidebar"` messages with the live pin status, install `skill/side-bar-pin` as a local OpenBot skill (edit `SCRIPT_PATH` in its `SKILL.md` first). The skill is read-only (`check` mode) — it cannot pin anything itself.

## Tests and checks included (not run for this release)

- `tests/test_pin_requests.py` — Python checks of the `@mention` / typed-name pin rules on a temporary made-up database:
  `python3 tests/test_pin_requests.py server/sidebar-pins.py`
- `mac/selftest.sh` (after `sh mac/build.sh`) — Swift self-test of the pin/unpin decisions and Accessibility pressing logic against a fake sidebar (`mac/test/fake.swift`). Never touches OpenBot.

The maintainer's release policy required owner approval before running tests, so **these tests and the Swift build were not run** as part of preparing this repository. Please run `build.sh` and `selftest.sh` on your Mac first.

## Privacy and security notes

- The server script opens `openbot.db` **read-only** (`mode=ro`) and only reads the sidebar layout/pins JSON files.
- Only chat **names and ids**, pin state and the last log lines go into `plan.json` / `mac.json` (mode `0600` state). Messages themselves are never written to the plan or sent to the Mac helper.
- No telemetry, no external services, no credentials in code. You supply your own paths and ids in local config files that are excluded by `.gitignore`.

## Licence

MIT — see [LICENSE](LICENSE).
