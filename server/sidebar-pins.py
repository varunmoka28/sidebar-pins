#!/usr/bin/python3 -I
"""Decides which chats belong at the top of your OpenBot sidebar and writes a plan for the Mac app.

Run every 3 minutes as an OpenBot routine check script (or any scheduler). It reads OpenBot's own records and writes
one plan file. The Mac app fetches that plan and presses Pin and Unpin in OpenBot's own menus, because OpenBot has no
other way to pin chats. Set options in config.json beside this file (see config.example.json in the repository).

pin    Work: you wrote there in the last 24 hours and an agent works there for a minute or more. Or a direct conversation:
       you wrote there twice within 30 minutes. A thread of a channel pins its channel, a thread of an agent pins that agent.
       Scheduled runs, letters between agents and one quick question with its answer do not count.
handed With handing_agent_id set: a job that this agent posts in a channel, in a turn that your own message started (its main
       chat or a side thread), counts there like a message from you, except that it never makes a talk. A note, and a job from
       a routine, a letter or a result, does not count.
close  A chat that is at the top for 60 minutes or more, and for 60 minutes nothing ran there and you wrote nothing. The Mac asks
       with Close and Keep. Only Close unpins. Entries in never_unpin are never asked about.
A chat that was closed, on the card or by hand, comes back when new work or talk starts after 60 minutes of quiet.
A chat you pinned inside its folder stays there: you chose that place by hand.
stuck  An agent whose model stopped it: its newest run failed, or nothing has been heard from its runs for 45 minutes.
       Its own chat goes to the top so you can switch its model (disable with pin_stuck=false).
asked  You write "@Sofia pin" or "pin sofia to the sidebar" and nothing else: that agent's own chat goes to the top.
back   An agent that moves a chat to another folder also takes it off your pins. You did not close that one, so it goes back.
wake   The routine's agent wakes once when the Mac cannot press buttons, lost Accessibility permission or stopped reporting.

sidebar-pins.py [--config FILE]               write the plan (what the routine check script does)
sidebar-pins.py [--config FILE] show          print the plan and the Mac's last report, change nothing
sidebar-pins.py [--config FILE] check NAME    report on a request to pin an agent, change nothing
"""
import collections, html, json, os, re, sqlite3, subprocess, sys, time, unicodedata
from datetime import datetime, timezone


def config_path(argv):
    if "--config" in argv:
        i = argv.index("--config")
        if i + 1 >= len(argv):
            raise SystemExit("--config needs a file path")
        path = argv.pop(i + 1)
        argv.pop(i)
        return os.path.expanduser(path)
    if os.environ.get("SIDEBAR_PINS_CONFIG"):
        return os.path.expanduser(os.environ["SIDEBAR_PINS_CONFIG"])
    local = os.path.join(os.path.dirname(os.path.abspath(__file__)), "config.json")
    fallback = os.path.expanduser("~/.config/sidebar-pins/config.json")
    return local if os.path.isfile(local) else fallback


_CONFIG_FILE = config_path(sys.argv)


def load(path, otherwise):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return otherwise


_cfg = load(_CONFIG_FILE, {})
OWNER_ID = _cfg.get("owner_member_id", "")
OPENBOT = os.path.expanduser(_cfg.get("openbot_dir", "~/.config/OpenBot")).rstrip("/") + "/"
_STATE_DIR = os.path.expanduser(_cfg.get("state_dir", os.path.join(os.path.dirname(os.path.abspath(__file__)), "state")))
STATE = os.path.join(_STATE_DIR, "sidebar-pins.json")
FOLDER = os.path.expanduser(_cfg.get("mac_dir", "~/.local/state/sidebar-pins"))
RUN_AS_USER = _cfg.get("run_as_user", "")
SERVER_NAME = _cfg.get("server_name", "Local")
PIN_STUCK = _cfg.get("pin_stuck", True)
HANDING = _cfg.get("handing_agent_id", "")      # the agent that passes your jobs on to channels; empty: off
STAYS = {tuple(k.split(":", 1)) for k in _cfg.get("never_unpin", []) if ":" in k}
DAY = 86400
WINDOW, LONG_RUN, FRESH, QUIET = DAY + 7200, 60, 1800, 3600      # FRESH: work that ended, or a talk, this long ago still counts
SILENT = 2700      # a run that says nothing for this long is stuck; healthy commands have been silent for 36 minutes
# A failed run with one of these words is not the model's fault: a restart, or a turn that ended without a text.
NOT_THE_MODEL = ("OpenBot restarted", "with no answer", "but did not answer")
MENTION = re.compile(r"@\[[^\]\n]*\]\(agent:([\w-]+)\)")
# The whole message must be the request. @ stands for one or several mentions.
_DEST = r"(?: (?:to|on|in|at)(?: the| my)? (?:side ?bar|top)(?: of the side ?bar)?)?"
_ASK = r"(?:(?:can|could) you )?(?:please |pls )?"
_END = r"(?: please| pls)? ?[.!?]*"
PIN_REQUEST = re.compile(r"(?:hey )?(?:@ ?[,:]? ?" + _ASK + r"pin(?: yourself| urself| yourselves| you| this agent| themselves| them)?"
                         + r"|" + _ASK + r"pin @)" + _DEST + _END, re.IGNORECASE)
CARD_HTML = """<!doctype html><html><head><meta charset="utf-8"><style>
html,body{margin:0;height:100%;background:transparent;font:13px/1.35 system-ui,-apple-system,sans-serif;color:#f4f0e8}
main{box-sizing:border-box;height:100%;padding:10px 12px;border-radius:18px;background:#28222b;border:2px solid #3d3543;overflow:hidden}
b{display:block;font-size:14px;font-weight:700;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
i{display:block;font-style:normal;opacity:.7;font-size:12px;margin-top:2px}
p{margin:6px 0 0;font-size:11px;opacity:.8}
</style></head><body><main><b>{{NAME}}</b><i>{{QUIET}}</i><p>Close it? It only leaves the top of your sidebar.</p></main></body></html>"""


def stamp(text):
    return datetime.fromisoformat(text.replace("Z", "+00:00")).timestamp()


def as_text(at):
    return datetime.fromtimestamp(at, timezone.utc).strftime("%Y-%m-%dT%H:%M:%S")


def tidy(name):
    """A name as the Mac reads it from the screen: extra spaces and two ways to write the same letter look alike there."""
    return " ".join(unicodedata.normalize("NFC", name or "").split())


def as_user(script, *args, text=None):
    """Runs a shell snippet as the account that owns the Mac report and plan files (optionally via sudo)."""
    if RUN_AS_USER:
        cmd = ["sudo", "-n", "-u", RUN_AS_USER, "-H", "sh", "-c", script, "sh", *args]
    else:
        cmd = ["sh", "-c", script, "sh", *args]
    r = subprocess.run(cmd, input=None if text is None else text.encode(),
                       stdout=subprocess.PIPE, check=True, timeout=30, cwd="/")
    return r.stdout.decode()


def asked_to_pin(text):
    """The ids of the agents that this whole message asks to pin, else none."""
    ids = MENTION.findall(text or "")
    words = " ".join(MENTION.sub(" @ ", text or "").split())
    words = re.sub(r"@(?: ?(?:,|and|&)? ?@)+", "@", words)
    return set(ids) if ids and PIN_REQUEST.fullmatch(words) else set()


TYPED = re.compile(r"(?:hey )?(?:@([^@]+?)[,:]? " + _ASK + r"pin(?: yourself)?|" + _ASK + r"pin @?([^@]+?))" + _DEST + _END, re.IGNORECASE)


def agent_named(word, agents):
    """The one agent with exactly this name (capitals aside), else None."""
    found = [a for a, v in agents.items() if not v.get("archived") and tidy(v.get("name")).casefold() == tidy(word).casefold()]
    return found[0] if len(found) == 1 else None


def asked_by_name(text, agents):
    """The same request with typed names. Every name has to be an agent's, else it was about something else."""
    m = TYPED.fullmatch(" ".join((text or "").split()))
    if not m:
        return set()
    agents = {a: v for a, v in agents.items() if not v.get("archived")}
    words = m[1] or m[2]
    one = agent_named(words, agents)
    found = {one} if one else {agent_named(w, agents) for w in re.split(r" ?(?:,|&| and ) ?", words)}
    return set() if None in found else found


def by_owner(thread, message, source, item, member, text, own_start, opening):
    """Is this message of an agent's main chat or side thread one that the owner wrote?"""
    if source != "user" or item not in (None, "channel_resume"):
        return False
    # In an agent's main chat OpenBot names the sender. In a side thread it often does not: then it is the owner,
    # except the brief that opens a thread an agent started, and requests that OpenBot passes on.
    main = thread.startswith("openbot-thread-agent-")
    by_hand = not main and not member and not (text or "").startswith("Request from OpenBot teammate") \
        and (thread in own_start or not opening or message != opening[0])
    return member == OWNER_ID or bool(by_hand)


class Records:
    """What ran where, and when the owner wrote there. A place is ("channel", id) or ("agent", id)."""

    def __init__(self, now):
        if not OWNER_ID:
            raise ValueError("Set owner_member_id in sidebar-pins config.json (see README.md)")
        since = as_text(now - WINDOW)
        db = sqlite3.connect("file:" + OPENBOT + "openbot.db?mode=ro", uri=True, timeout=10)
        self.agents = {a: json.loads(j) for a, j in db.execute("select agent_id, agent_json from projection_agents")}
        self.channels = {c: json.loads(j) for c, j in db.execute("select channel_id, channel_json from projection_channels")}
        in_channel = dict(db.execute("select thread_id, channel_id from projection_channel_contexts"))
        messaging = {t for t, in db.execute("select thread_id from projection_messaging_threads")}
        owner = dict(db.execute("select thread_id, agent_id from projection_threads"))
        own_start = {t for t, in db.execute("select thread_id from projection_agent_threads where origin = 'user' and routine_id is null")}
        self.wrote = collections.defaultdict(list)       # place -> the times the owner wrote there
        self.runs = collections.defaultdict(list)        # place -> [(start, end or None while it runs)]
        self.asked = {}      # ("agent", id) -> when the owner last asked to pin it
        self.handed = collections.defaultdict(list)      # channel -> the times the handing agent posted a job of the owner's there
        jobs = {}      # turn of the handing agent's -> did the owner's own message start it
        first = "select message_id from projection_thread_messages where thread_id = ? order by created_at, ordinal limit 1"

        def owner_started(turn):
            found = db.execute("select thread_id from projection_turns where turn_id = ?", (turn,)).fetchone()
            thread = found and found[0]
            if owner.get(thread) != HANDING or thread in in_channel or thread in messaging:
                return False
            start = db.execute("select message_id, json_extract(message_json, '$.source'), item_type, json_extract(message_json, '$.senderMember.id'),"
                               " json_extract(message_json, '$.text') from projection_thread_messages"
                               " where thread_id = ? and turn_id = ? and author in ('user', 'agent') order by created_at, ordinal limit 1", (thread, turn)).fetchone()
            return bool(start) and by_owner(thread, *start, own_start, db.execute(first, (thread,)).fetchone())

        by_thread = collections.defaultdict(list)
        for turn, thread, status, start, end in db.execute(
                "select turn_id, thread_id, status, started_at, completed_at from projection_turns where started_at > ? or status = 'running'", (since,)):
            by_thread[thread].append((turn, stamp(start), None if status == "running" and not end else stamp(end or start)))
        for thread, turns in by_thread.items():
            if thread in messaging:
                continue
            channel = in_channel.get(thread)
            place = ("channel", self.top(channel)) if channel else ("agent", owner.get(thread))
            scheduled, first_of_turn, mine = set(), set(), []
            asked = min([now] + [a for _, a, b in turns if b is None]) - WINDOW      # long work that the owner asked for counts until it ends
            opening = db.execute(first, (thread,)).fetchone()
            for message, turn, item, at, source, member, text in db.execute(
                    "select message_id, turn_id, item_type, created_at, json_extract(message_json, '$.source'), json_extract(message_json, '$.senderMember.id'),"
                    " json_extract(message_json, '$.text') from projection_thread_messages"
                    " where thread_id = ? and created_at > ? and author in ('user', 'agent') order by created_at, ordinal", (thread, as_text(asked))):
                if turn and turn not in first_of_turn:
                    first_of_turn.add(turn)
                    if source == "routine" or item == "routine":
                        scheduled.add(turn)
                if not channel and by_owner(thread, message, source, item, member, text, own_start, opening):
                    if not self.ask(text, stamp(at), now):
                        mine.append(stamp(at))
            if not channel and not mine:
                continue      # agents talking to each other
            self.wrote[place] += mine
            self.runs[place] += [(a, b) for turn, a, b in turns if turn not in scheduled]
        for channel in self.channels:
            for author, at, text, kind, job, turn in db.execute("select json_extract(message_json, '$.author.id'), json_extract(message_json, '$.message.createdAt'),"
                                         " json_extract(message_json, '$.message.text'), json_extract(message_json, '$.author.kind'),"
                                         " json_extract(message_json, '$.taskId'), json_extract(message_json, '$.senderTurnId') from projection_channel_messages where channel_id = ? order by sequence desc", (channel,)):
                if at and at < since:
                    break
                if at and author == OWNER_ID:
                    if not self.ask(text, stamp(at), now):
                        self.wrote["channel", self.top(channel)].append(stamp(at))
                # A note has no task and another kind of author: only a request for work counts.
                elif at and author == "agent:" + HANDING and kind == "member" and job and turn:
                    if turn not in jobs:
                        jobs[turn] = owner_started(turn)
                    if jobs[turn]:
                        self.handed["channel", self.top(channel)].append(stamp(at))
        self.stuck = self.stuck_bots(db, now, since)
        db.close()

    def ask(self, text, at, now):
        """True for a pin request. It is no talk: it must not pin the chat it was written in."""
        agents = asked_to_pin(text) or asked_by_name(text, self.agents)
        for agent in agents if now - at < DAY else ():
            if agent in self.agents:
                self.asked["agent", agent] = max(at, self.asked.get(("agent", agent), 0))
        return bool(agents)

    def stuck_bots(self, db, now, since):
        """("agent", id) -> since when its AI model has let it down."""
        harmless = {t for t, error in db.execute("select turn_id, error from projection_deliveries where error is not null")
                    if any(words in error for words in NOT_THE_MODEL)}
        ended, running, bad = {}, collections.defaultdict(list), collections.defaultdict(list)      # bad: the runs that let it down
        for agent, turn, status, start, end in db.execute(
                "select o.agent_id, t.turn_id, t.status, t.started_at, t.completed_at from projection_turns t join projection_threads o"
                " on o.thread_id = t.thread_id where t.started_at > ? or t.status = 'running' order by t.completed_at", (since,)):
            if status in ("completed", "failed") and end and turn not in harmless:
                ended[agent] = (status, stamp(end), turn)
            elif status == "running":
                running[agent].append((turn, stamp(start)))
        found = {a: end for a, (status, end, _) in ended.items() if status == "failed"}
        for agent in found:
            bad[agent] = [ended[agent][2]]
        for agent, turns in running.items():
            signs, waits, newest = [], False, 0
            for turn, start in turns:
                # A message that grows keeps its time, so the time of its newest event counts.
                times = [start]
                for table in ("projection_thread_messages", "projection_thread_activities"):
                    times += [stamp(at) for at, in db.execute(
                        "select max(e.occurred_at) from %s x join orchestration_events e on e.sequence = x.last_event_sequence"
                        " where x.turn_id = ?" % table, (turn,)) if at]
                asks = [kind for kind, in db.execute("select activity_type from projection_thread_activities where turn_id = ?"
                                                     " and activity_type in ('prompt.requested', 'prompt.resolved')", (turn,))]
                if asks.count("prompt.requested") > asks.count("prompt.resolved"):
                    waits = True      # it waits for the owner: its model has just asked him
                else:
                    signs.append(max(times))
                newest = max(newest, start)
            heard = max(signs, default=None)
            if waits or (heard and now - heard < SILENT):      # it works
                if newest >= found.get(agent, 0):
                    found.pop(agent, None)
            elif heard:
                found[agent] = heard + SILENT      # stuck since then
                bad[agent] = [turn for turn, _ in turns]
        for payload, at in db.execute("select payload_json, occurred_at from orchestration_events where event_type = 'agent.model-changed'"
                                      " and occurred_at > ?", (since,)):
            agent = json.loads(payload)["modelChange"]["targetAgentId"]
            if stamp(at) > found.get(agent, now):
                del found[agent]      # a bot has changed the model: done, until it fails again
        # A change made by hand in the app leaves no such record. So: is its model now one that the bad run used?
        for agent in list(found):
            used = {row for turn in bad[agent] for table in ("agent_usage_records", "agent_usage_activity")
                    for row in db.execute("select provider, model from %s where agent_id = ? and turn_id = ?" % table, (agent, turn))}
            now_on = self.agents.get(agent) or {}
            # A thread may have a model of its own. Set before the stop, it explains the difference: nobody changed anything.
            own = any(stamp(at) < found[agent] for turn in bad[agent] for at, in db.execute(
                "select m.updated_at from agent_thread_models m join projection_turns t on t.thread_id = m.thread_id where t.turn_id = ?", (turn,)))
            if not own and used and (now_on.get("provider"), now_on.get("model")) not in used:
                del found[agent]
        return {("agent", a): at for a, at in found.items() if now - at < DAY}

    def top(self, channel):
        return (self.channels.get(channel) or {}).get("parentChannelId") or channel

    def name(self, place):
        there = (self.agents if place[0] == "agent" else self.channels).get(place[1]) or {}
        return None if there.get("archived") else tidy(there.get("name"))


def began(runs, wrote):
    """When the present work or talk there began: after the last 60 minutes without any."""
    start = end = 0
    for a, b in sorted(runs + [(t, t) for t in wrote]):
        if a - end >= QUIET:
            start = a
        end = max(end, b)
    return start


def ago(seconds):
    hours = int(seconds // 3600)
    n, unit = (hours // 24, "day") if hours >= 24 else (max(1, hours), "hour")
    return "quiet for %d %s%s" % (n, unit, "" if n == 1 else "s")


def card(place, name, quiet_for):
    return CARD_HTML.replace("{{NAME}}", html.escape(name)).replace("{{QUIET}}", html.escape(ago(quiet_for)))


def plan(now, state, mac):
    records = Records(now)
    lists = ((load(OPENBOT + "openbot-sidebar-pins-v1.json", {}).get("members") or {}).get("owner")) or {}
    pinned, in_folder = [(i["kind"], i["id"]) for i in lists["items"]], {i["kind"] + ":" + i["id"] for i in lists.get("folderItems", [])}
    layout = load(OPENBOT + "openbot-sidebar-layout-v1.json", {})
    layout = (layout.get("members") or {}).get("owner") or layout
    folders = {s["id"]: s for s in layout.get("sections", [])}
    where = layout.get("agentAssignments", {})
    names = collections.Counter(filter(None, map(records.name, [("agent", a) for a in records.agents] + [("channel", c) for c, v in records.channels.items() if not v.get("parentChannelId")])))
    keys, heard = [":".join(p) for p in pinned], state.get("heard", state.get("written", 0))

    # Whatever left the pins was closed, here or by hand, unless its folder changed at the same time: then an agent moved it.
    # The Mac also says what it pinned since its last report, and when the owner pressed Close. What began after that click still counts,
    # also when the Mac could press Unpin only later, and when its report comes after this look has seen the pin gone.
    closed, last, was = dict(state.get("closed", {})), dict(state.get("last", {})), state.get("where", where)      # copies: a look that breaks off changes nothing
    back = [k for k in state.get("back", []) if k not in keys]
    gone = {k: g for k, g in state.get("gone", {}).items() if k not in keys and g[0] > now - DAY}      # left the pins, no click known yet
    shut = dict(state.get("shut", {}))      # the earliest it can have been closed: by hand it was some time since the last look
    for key in dict.fromkeys(state.get("pins", []) + [k for k, t in (mac.get("did") or {}).items() if t > heard]):
        if key in keys:
            continue
        chat, answer = key.split(":", 1)[1], (mac.get("answers") or {}).get(key) or {}
        click, before = answer.get("at", 0) if answer.get("close") else 0, max(closed.get(key, 0), state.get("since", {}).get(key, 0))
        if click <= before:
            click = 0      # each Close counts once, and only for the pin it was about
        back = [k for k in back if k != key]
        gone.pop(key, None)
        if where.get(chat) != was.get(chat) and not (click and answer.get("quiet") == round(last.get(key, 0))):
            back.append(key)
        else:
            closed[key], shut[key] = click or now, click or state.get("written", now)
        if not click:
            gone[key] = [now, before, round(last.get(key, 0))]
    for key, (seen, before, quiet) in list(gone.items()):
        answer = (mac.get("answers") or {}).get(key) or {}
        if answer.get("close") and before < answer.get("at", 0) <= seen and (key not in back or answer.get("quiet") == quiet):
            closed[key], shut[key], back = answer["at"], answer["at"], [k for k in back if k != key]
            del gone[key]

    def headers(place):
        """The folders that hold a row, the outermost first, as the sidebar names them: Genshin agents, Genshin agents / Design team."""
        found, folder = [], where.get(place[1])
        while folder in folders:
            above = folders[folder].get("parentId")
            found.insert(0, (folders[above]["name"] + " / " if above in folders else "") + folders[folder]["name"])
            folder = above
        return found or (["Unassigned"] if folders else [])

    def item(place):
        """None when the row could not be told apart by its name. A row reads "name, title. more"."""
        name = records.name(place)
        if not name or names[name] != 1 or any(a.startswith((b + ", ", b + ". ")) for n in names for a, b in ((n, name), (name, n))):
            return None
        return {"key": ":".join(place), "kind": place[0], "name": name, "folders": headers(place)}

    to_pin, to_close = [(n - len(back), item(tuple(k.split(":", 1)))) for n, k in enumerate(back)], []      # those first, in their old order
    stuck = {":".join(p): at for p, at in records.stuck.items()}
    wanted = set()      # to be pinned now because it is stuck
    # `closed` is the latest time the pin can have been taken off, so an older request never undoes that.
    for place, at in sorted(records.asked.items(), key=lambda x: x[1]):
        key = ":".join(place)
        if key not in keys and key not in back and key not in in_folder and at > closed.get(key, 0):
            to_pin.append((0, item(place)))
            wanted.add(key)
    for key, at in (sorted(stuck.items(), key=lambda x: x[1]) if PIN_STUCK else []):
        if key not in keys and key not in wanted and key not in back and key not in in_folder and at > shut.get(key, closed.get(key, 0)):
            to_pin.append((0, item(tuple(key.split(":", 1)))))
            wanted.add(key)
    # Also asked for an hour ago: the Mac may have pinned it since, when it was already better.
    asked = {k: t for k, t in state.get("stuck", {}).items() if k in keys or t > now - QUIET}
    asked.update({k: now for k in wanted | (set(stuck) & set(keys))})
    for place in set(records.runs) | set(records.wrote):
        key, wrote = ":".join(place), sorted(records.wrote.get(place, []))
        runs = [(a, b or now) for a, b in records.runs.get(place, [])]
        said = sorted(wrote + records.handed.get(place, []))      # a handed job counts as the owner's word, but never makes a talk
        if key in keys or key in back or key in in_folder or key in wanted or began(runs, said) <= closed.get(key, 0):
            continue
        fresh = [(a, b) for a, b in runs if b > now - FRESH]
        works = any(b - a >= LONG_RUN for a, b in fresh) and said and said[-1] > now - DAY
        talk = [b for a, b in zip(wrote, wrote[1:]) if b - a <= FRESH and b > now - FRESH]
        if works or talk:
            to_pin.append((min([a for a, b in fresh] + talk), item(place)))
    since = {k: state.get("since", {}).get(k, 0 if k in state.get("pins", []) else now) for k in keys}      # when it came to the top
    for place in pinned:
        key, runs = ":".join(place), records.runs.get(place, [])
        last[key] = max([b or now for a, b in runs] + records.wrote.get(place, []) + records.handed.get(place, []) + [last.get(key, 0), stuck.get(key, 0)])
        if not last[key] and key in asked:
            last[key] = since[key] or now      # it got better before this look and the owner never wrote there: count from the pin
        if last[key] and key not in stuck and place not in STAYS and now - max(last[key], since[key]) >= QUIET:
            there = item(place)
            if there:
                to_close.append(dict(there, quiet=round(last[key]), html=card(place, there["name"], now - last[key])))
    new = {"stuck": asked, "shut": {k: t for k, t in shut.items() if t > now - 30 * DAY}, "pins": keys, "since": since, "back": back, "gone": gone, "where": where, "written": now, "heard": mac.get("time", heard),
           "closed": {k: t for k, t in closed.items() if t > now - 30 * DAY},
           "last": {k: t for k, t in last.items() if k in keys or k in back}, "fails": 0, "told": state.get("told", 0), "sick": state.get("sick", False),
           "here": max([state.get("here", 0)] + [t for wrote in records.wrote.values() for t in wrote])}
    return {"written": round(now, 1), "server": SERVER_NAME, "pinned": keys,
            "pin": [i for _, i in sorted(to_pin, key=lambda x: x[0]) if i], "close": sorted(to_close, key=lambda c: c["quiet"])}, new


def trouble(now, mac, here, off):
    """One sentence when the Mac cannot do its part, else nothing. `here` is when the owner last wrote anywhere, `off` when a report first
    said that the switch is off. The first report after a start can say so wrongly, so a later one has to say it too."""
    silent = now - mac.get("time", now)
    if silent > DAY:
        return "has not reported for %d hours, although the owner wrote in that time" % (silent // 3600) if here > now - DAY else ""
    if silent < 900 and mac.get("trusted") is False and mac.get("time", 0) > off:
        return "is not allowed to press anything: its switch in System Settings, Privacy & Security, Accessibility is off"
    if mac.get("misses", 0) >= 4:
        return "could not press Pin or Unpin %d times in a row" % mac["misses"]
    return ""


def mac_report():
    try:
        return json.loads(as_user('cat "$1" 2>/dev/null || echo "{}"', FOLDER + "/mac.json"))
    except ValueError:
        return {}


def save(state):
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    with open(STATE + ".new", "w", encoding="utf-8", opener=lambda path, flags: os.open(path, flags, 0o600)) as f:
        json.dump(state, f, indent=1)
    os.replace(STATE + ".new", STATE)


def check(now, state, agent):
    """What becomes of the owner's request to pin this agent. Reads only; the Mac and its files are not touched."""
    records = Records(now)
    agent = agent if agent in records.agents else agent_named(agent, records.agents)
    if not agent:
        return "unknown-or-shared-name"
    key = "agent:" + agent
    at = records.asked.get(("agent", agent))
    if not at:
        return "no-request"
    result, new = plan(now, state, {})
    if key in result["pinned"]:
        return "confirmed-pinned"
    if any(i["key"] == key for i in result["pin"]):
        return "requested"
    if new["closed"].get(key, 0) >= at:
        return "taken-off-since"
    if not records.name(("agent", agent)):
        return "cannot-pin-name"
    lists = ((load(OPENBOT + "openbot-sidebar-pins-v1.json", {}).get("members") or {}).get("owner")) or {}
    if any(i["kind"] + ":" + i["id"] == key for i in lists.get("folderItems", [])):
        return "pinned-in-folder"
    return "cannot-pin-name"


def main():
    now, state = time.time(), load(STATE, {})
    if len(sys.argv) == 3 and sys.argv[1] == "check":
        print(check(now, state, sys.argv[2]))
        return
    if sys.argv[1:] == ["show"]:
        mac = mac_report()
        result, _ = plan(now, state, mac)
        for c in result["close"]:
            c["html"] = "%d letters" % len(c["html"])
        print(json.dumps({"plan": result, "mac": mac}, indent=1, ensure_ascii=False))
        return
    wake = False
    try:
        mac = mac_report()
        result, new = plan(now, state, mac)
        new["off"] = (state.get("off") or mac.get("time", 0)) if mac.get("trusted") is False else 0
        sick = trouble(now, mac, new["here"], new["off"])
        if sick and not new["sick"] and now - new["told"] > DAY:      # once for each outage, and once a day at most
            wake, new["told"] = True, now
            print("Sidebar Pins on the Mac %s. Its last lines:\n%s" % (sick, "\n".join(mac.get("log", []))))
        new["sick"] = bool(sick) and (wake or new["sick"])
        as_user('umask 077; mkdir -p "$1" && cat > "$1/plan.new" && mv "$1/plan.new" "$1/plan.json"', FOLDER, text=json.dumps(result, ensure_ascii=False))
        save(new)
    except Exception as e:      # one broken look is no problem; an hour of them wakes the routine's agent once
        state["fails"] = state.get("fails", 0) + 1
        state["error"] = "%s: %s" % (type(e).__name__, e)
        wake = state["fails"] == 20
        save(state)
        print("sidebar-pins failed %d times in a row: %s" % (state["fails"], state["error"]))
    print(json.dumps({"wakeAgent": wake}))


if __name__ == "__main__":
    main()

