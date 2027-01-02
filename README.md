<p align="center"><img src="assets/banner.svg" width="100%" alt="Sidebar Pins for OpenBot — Active work rises to the top"></p>

<p align="center"><i>The OpenBot chats that need you move to the top of your sidebar — and ask before one is taken away.</i></p>

<p align="center"><a href="#-why-use-it"><b>Why use it</b></a> · <a href="#-how-it-works"><b>How it works</b></a> · <a href="#set-up-the-server-script"><b>Set up server</b></a> · <a href="#install-the-mac-app"><b>Install on Mac</b></a></p>

## 📌 Why use it

**Why it exists:** when you run many AI agents in [OpenBot](https://github.com/openbot-hub/openbot), real work and stuck agents sink below quiet channels and old threads. OpenBot's own backlog has an open request for pinning chats from outside the app ([#20996](https://github.com/openbot-hub/openbot/issues/20996)).

Sidebar Pins lifts the chats with active work to the top, pins the ones whose agent is stuck, and never removes a quiet pin without asking you.

<p align="center"><img src="assets/demo.svg" width="960" alt="Animation: two busy or stuck chats rise to the top of an OpenBot sidebar. Beside it, a Close or Keep card asks before removing a quiet pin."></p>

<p align="center"><i>Made-up chat names. A normal check runs a plain script — no AI model and zero tokens.</i></p>

<table>
<tr>
<td width="50%" valign="top"><h3>Active work rises</h3><p>A chat you wrote in during the last 24 hours gets pinned when an agent does real work there, instead of sliding under old channels.</p></td>
<td width="50%" valign="top"><h3>Stuck agents show up</h3><p>An agent stopped by a model error, or silent for 45 minutes, is pinned at the top where you can switch its model.</p></td>
</tr>
<tr>
<td width="50%" valign="top"><h3>Say “pin sofia”</h3><p>Write <code>pin sofia to the sidebar</code> or <code>@Sofia pin</code> and that agent's chat is pinned. Agents cannot pin themselves or each other.</p></td>
<td width="50%" valign="top"><h3>Never removed in silence</h3><p>After an hour of quiet, a <b>Close / Keep</b> card asks first. Pins you placed by hand — and pins inside folders — are left alone.</p></td>
</tr>
</table>

## ⚙️ How it works

Two small parts work together: a Python script on the machine running the OpenBot server, and a tiny `Sidebar Pins.app` helper on your Mac.

<p align="center"><img src="assets/how-it-works.svg" width="760" alt="1. Script checks OpenBot. 2. One plan.json file is written. 3. The Mac app presses Pin."></p>

The script reads OpenBot's database **read-only** and writes one small plan file. The Mac app reads that plan and presses **Pin** or **Unpin** in OpenBot's own right-click menu.

- **Polite hands.** Never moves your cursor, types, or brings OpenBot to the front. Waits until you are idle and not dictating, and never acts while a menu is open.
- **No blind clicks.** Only presses when it can read the whole sidebar and match exactly one row. Stops using a plan older than 15 minutes.
- **Knows when to wake you.** As an OpenBot routine check script, it prints `{"wakeAgent": false}` when healthy — OpenBot skips the AI turn completely. It wakes the agent only if your Mac needs attention.

| Rule | Default behaviour |
|---|---|
| Active work | You wrote there in the last 24 hours and an agent runs at least 1 minute (or twice in 30 minutes in a direct chat). Scheduled runs and bot-to-bot chatter do not count. |
| Stuck agents | Newest run failed, or nothing heard for 45 minutes. Turn off with `"pin_stuck": false`. |
| Quiet chats | 60 minutes of nothing happening triggers a Close / Keep card. Only **Close** or your own click removes the pin. |
| Moved by agents | If an agent moves a pinned chat into a folder (which unpins it), it goes back unless you closed it. |

> **Preview.** Built for OpenBot on macOS 14.2+ (Apple Silicon in `build.sh`). This public version was generalised from a tool in daily use, but its Swift build and test scripts have not been run yet. Please run the [checks](#run-the-checks-yourself) on your Mac before relying on it.

<a id="set-up-the-server-script"></a>
<details>
<summary><b>Set up the server script</b></summary>

You need Python 3 on the machine that runs the OpenBot server (your Mac for a local install, or a Linux server). If the server is on another machine, that machine must be reachable from your Mac over SSH with key-based login (`BatchMode`).

1. Copy `server/sidebar-pins.py` onto that machine — for example into an OpenBot agent's `scripts/` folder.
2. Copy `config.example.json` beside it as `config.json` and fill it in:

   | Key | Meaning |
   |---|---|
   | `owner_member_id` | **Required.** Your OpenBot member id (the `author.id` of your messages). Find it with: `sqlite3 openbot.db "select distinct json_extract(message_json,'$.author.id') from projection_channel_messages limit 10"` |
   | `openbot_dir` | OpenBot's data folder: `~/.config/OpenBot` on Linux, `~/Library/Application Support/OpenBot` on macOS. |
   | `server_name` | The server name in OpenBot's server button (`Open server menu for <name>`). `"Local"` for a local Mac install. |
   | `mac_dir` | Shared folder for `plan.json` and `mac.json`. Default `~/.local/state/sidebar-pins`. |
   | `run_as_user` | Optional. Unix user to write `mac_dir` files as via `sudo -n -u` when the script runs as another user (for example root). |
   | `never_unpin` | `"agent:<id>"` or `"channel:<id>"` entries never asked about for unpinning. |
   | `handing_agent_id` | Optional. Id of the agent that passes your jobs on to channels. A job it posts there, in a turn your own message started, counts like your message (never as a talk). Empty: off. |
   | `pin_stuck` | `true` by default; `false` disables pinning stuck agents. |

3. Run a read-only preview (`show` prints the plan without writing anything), then a real run:

   ```sh
   python3 server/sidebar-pins.py --config /path/to/config.json show
   python3 server/sidebar-pins.py --config /path/to/config.json
   ```

   Config is read from `--config`, else `SIDEBAR_PINS_CONFIG`, else `config.json` beside the script, else `~/.config/sidebar-pins/config.json`.

#### Run every 3 minutes as an OpenBot routine check script (recommended)

1. Put `sidebar-pins.py` and `config.json` in the agent's `scripts/` folder and `chmod +x sidebar-pins.py`.
2. Create a routine for that agent scheduled **every 3 minutes**, with a short instruction such as:
   `Sidebar Pins reported a problem on my Mac. Read the last output and tell me what needs attention.`
3. Set the routine's **check script** (`checkScript`) to `sidebar-pins.py` — the bare file name only.

You can also run it from cron (`*/3 * * * *`) and ignore the last JSON line.

</details>

<a id="install-the-mac-app"></a>
<details>
<summary><b>Install the Mac app</b></summary>

On your Mac, from a checkout of this repo (needs `swiftc` and `codesign` from `xcode-select --install`):

```sh
git clone https://github.com/varunmoka28/sidebar-pins
cd sidebar-pins

# Skip this step if the OpenBot server runs on THIS Mac.
mkdir -p ~/.config/sidebar-pins
cp mac/config.example.json ~/.config/sidebar-pins/mac.json
# Edit ~/.config/sidebar-pins/mac.json:
#   sshHost    — your SSH host alias for the server
#   serverName — same name as server_name in the server config.json

sh mac/install.sh
```

- **`sshHost` empty (default):** the Mac app writes `mac.json` and reads `plan.json` directly in `~/.local/state/sidebar-pins`. Set the server script's `mac_dir` to the same folder on the same Mac. Run `sidebar-pins.py` with cron or `launchd` — no OpenBot routine needed on a server.
- **`sshHost` set:** the Mac app exchanges the two files with `$HOME/.local/state/sidebar-pins` on the server over SSH (override with `remoteDir`). Point the server's `mac_dir` at that folder, and set `run_as_user` if the script and SSH user differ.

Turn on **Accessibility** for `Sidebar Pins` in **System Settings → Privacy & Security → Accessibility** when asked.

> Re-running `install.sh` after a code change clears the Accessibility permission (`tccutil reset`) because macOS ties it to one exact build. Turn the switch on once more.

Uninstall — your existing pins stay as they are:

```sh
launchctl bootout gui/$(id -u)/net.sidebarpins.app
tccutil reset Accessibility net.sidebarpins.app
rm -rf "$HOME/Applications/Sidebar Pins.app" "$HOME/Library/LaunchAgents/net.sidebarpins.app.plist" "$HOME/.local/state/sidebar-pins"
```

</details>

<details>
<summary><b>Optional: “pin X” skill for your agents</b></summary>

The automatic rules and pin-by-name checks work without any skill. If you also want agents to reply to your `"pin X to the sidebar"` messages with the live pin status, install [skill/side-bar-pin](skill/side-bar-pin) as a local OpenBot skill. Replace `SCRIPT_PATH` in its `SKILL.md` with the full path to `sidebar-pins.py` first. The skill only runs `check` — it is read-only and cannot pin anything itself.

</details>

<a id="run-the-checks-yourself"></a>
<details>
<summary><b>Run the checks yourself</b></summary>

**Python pin rules** (uses a temporary made-up database; touches nothing live):

```sh
python3 tests/test_pin_requests.py server/sidebar-pins.py
```

**Swift build and sidebar self-test on a Mac** (runs against a fake sidebar in `mac/test/fake.swift`, never touches OpenBot):

```sh
sh mac/build.sh
sh "${TMPDIR:-/tmp/}sidebar-pins-build/selftest.sh"
```

</details>

## More

- **Privacy.** No telemetry and no external services. `plan.json` and `mac.json` carry chat names, ids and pin state (state file mode `0600`) — never message bodies. Your local `config.json` files are ignored by `.gitignore`.
- **Links.** [Report a fault](https://github.com/varunmoka28/sidebar-pins/issues) · [OpenBot feature request #20996](https://github.com/openbot-hub/openbot/issues/20996) · [Server script](server/sidebar-pins.py) · [Mac app](mac/sidebar-pins.swift)
- **Licence.** [MIT](LICENSE)
