---
name: side-bar-pin
description: Answers the owner's request to pin an agent's chat to the OpenBot sidebar. Use when the user's own message is only a pin request for an agent, such as "pin amy to the sidebar", "@name pin" or "pin @name". Not for a request inside another sentence, for unpinning, or for pinning a channel or a message.
---

# Side Bar Pin (optional companion skill for Sidebar Pins)

The Sidebar Pins server script reads the user's request itself and pins the named agent's own chat through the Mac app. Nothing you run pins anything. You only report what will happen.

Never click in a sidebar, edit a pin file, write a plan or state file, or run the helper without `check`.

## Setup (once, by the owner)

Replace `SCRIPT_PATH` in step 2 below with the full path to `sidebar-pins.py` on the OpenBot server (for example `/path/to/agent/scripts/sidebar-pins.py`). Run the Python interpreter of that server.

## Do

1. Take the agent that the user's message names, as written. For "yourself", take your own agent id from your profile.
2. Run, once, read-only:

   ```bash
   /usr/bin/python3 -I SCRIPT_PATH --config /path/to/server/config.json check "<name or agent id>"
   ```

   If `config.json` sits beside `sidebar-pins.py`, omit `--config ...` and pass only `SCRIPT_PATH check "<name or agent id>"`.

3. Answer in one short line, where the user asked.

| Result | Say |
|---|---|
| `requested` | Pin requested, not confirmed yet. It should show at the top within a few minutes, when the Sidebar Pins Mac app is running. |
| `confirmed-pinned` | Confirmed: it is in your pinned chats. |
| `pinned-in-folder` | Already pinned inside a folder, so it stays there. |
| `taken-off-since` | The pin was taken off after your request. Ask again to pin it. |
| `cannot-pin-name` or `unknown-or-shared-name` | Cannot pin: that sidebar name matches no single agent. |
| `no-request` | Not requested: write only "pin <name> to the sidebar". |

If the command fails or prints anything else, say the pin was not confirmed and give the error in one line. Never say "pinned" on `requested`.
