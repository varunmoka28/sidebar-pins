#!/usr/bin/python3 -I
"""Offline checks of the "@agent pin" rule on a made-up database, pin list and clock. No sudo, nothing of OpenBot's or the Mac's.
mention.py SCRIPT"""
import json, sqlite3, sys, tempfile, time
from datetime import datetime, timezone
code = open(sys.argv[1], encoding="utf-8").read()
assert 'if __name__ == "__main__":' in code
box = {"__file__": sys.argv[1], "__name__": "x"}
exec(compile(code.rsplit('if __name__ == "__main__":', 1)[0], sys.argv[1], "exec"), box)
box["OWNER_ID"] = "owner-test"


def forbidden(*a, **k):
    raise AssertionError("touched the Mac")


box["as_user"] = forbidden
box["card"] = lambda *a: "card"
V, now, bad, total = box["OWNER_ID"], time.time(), 0, 0
stamp = lambda minutes: datetime.fromtimestamp(now - minutes * 60, timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
tag = lambda a: "@[%s](agent:%s)" % (a.title(), a)


def case(name, got, want):
    global bad, total
    ok = got == want; bad += not ok; total += 1
    if not ok:
        print("WRONG", name, "\n      got ", got, "\n      want", want)


print("--- wording")
a, b = tag("amy"), tag("ben")
for text in (a + " pin", "pin " + a, a + " pin yourself", a + " pin yourself to the side bar", a + ", please pin yourself to the sidebar.",
             "@[Amy](agent:amy)  Pin  yourself", a + " can you pin yourself?", "please pin " + a + " to the top", "pin " + a + " to sidebar", "hey " + a + " pin"):
    case(text, box["asked_to_pin"](text), {"amy"})
for text in (a + " " + b + " pin", a + " and " + b + " pin yourselves", "pin " + a + ", " + b + " to the sidebar"):
    case(text, box["asked_to_pin"](text), {"amy", "ben"})
for text in (a + " fix the pin bug", a + " did you pin it?", a + " don't pin", a + " unpin", "unpin " + a, a + " pin the dashboard tab",
             "can " + a + " pin " + b, a + " pin " + b, a + " pin and then check the tests", "i want to add a skill where when i use @ agent to pin they pin",
             "> " + a + " pin", a + " what is a pin", a, "pin", a + " pin me"):
    case(text, box["asked_to_pin"](text), set())


def world(channel=(), direct=(), pins=(), folder=(), names=None, state=None, mac=None, at=now):
    """channel: (author, minutes ago, text). direct: (thread, sender, source, minutes ago, text)."""
    names = names or {"amy": "Amy", "ben": "Ben"}
    with tempfile.TemporaryDirectory() as d:
        db = sqlite3.connect(d + "/openbot.db")
        db.executescript("""create table projection_agents (agent_id, agent_json); create table projection_channels (channel_id, channel_json);
            create table projection_channel_contexts (thread_id, channel_id); create table projection_messaging_threads (thread_id);
            create table projection_threads (thread_id, agent_id); create table projection_agent_threads (thread_id, origin, routine_id);
            create table projection_deliveries (turn_id, error); create table orchestration_events (sequence, occurred_at, event_type, payload_json);
            create table projection_thread_activities (turn_id, activity_type, last_event_sequence);
            create table agent_usage_records (agent_id, turn_id, provider, model); create table agent_usage_activity (agent_id, turn_id, provider, model);
            create table agent_thread_models (thread_id, updated_at); create table projection_turns (turn_id, thread_id, status, started_at, completed_at);
            create table projection_thread_messages (message_id, thread_id, turn_id, item_type, created_at, author, ordinal, message_json, last_event_sequence);
            create table projection_channel_messages (channel_id, sequence, message_json);
            insert into projection_channels values ('c', '{"name": "Room"}');""")
        db.executemany("insert into projection_agents values (?, ?)", [(k, json.dumps({"name": n})) for k, n in names.items()])
        db.executemany("insert into projection_channel_messages values ('c', ?, ?)",
                       [(i, json.dumps({"author": {"id": who}, "message": {"createdAt": stamp(m), "text": t}})) for i, (who, m, t) in enumerate(channel)])
        for i, (thread, sender, source, m, text) in enumerate(direct):
            turn = "t%d" % i
            db.execute("insert into projection_threads values (?, 'amy')", (thread,))
            db.execute("insert into projection_agent_threads values (?, 'user', null)", (thread,))      # a thread that the owner opened
            db.execute("insert into projection_turns values (?, ?, 'completed', ?, ?)", (turn, thread, stamp(m), stamp(m)))
            db.execute("insert into projection_thread_messages values (?, ?, ?, null, ?, 'user', ?, ?, null)",
                       (str(i), thread, turn, stamp(m), i, json.dumps({"source": source, "text": text, "senderMember": sender and {"id": sender}})))
        db.commit(); db.close()
        listed = lambda ks: [{"kind": "agent", "id": k} for k in ks]
        json.dump({"members": {"owner": {"items": listed(pins), "folderItems": listed(folder)}}}, open(d + "/openbot-sidebar-pins-v1.json", "w"))
        json.dump({"sections": [], "agentAssignments": {}}, open(d + "/openbot-sidebar-layout-v1.json", "w"))
        keep, box["OPENBOT"] = box["OPENBOT"], d + "/"
        try:
            if isinstance(state, tuple):      # ("check", agent, state)
                real = box["card"]
                try: return box["check"](at, state[2], state[1])
                finally: box["card"] = real
            result, new = box["plan"](at, state or {}, mac or {})
            return [i["key"] for i in result["pin"]], new, [i["key"] for i in result["close"]]
        finally:
            box["OPENBOT"] = keep


S, A = "agent:amy", "agent:ben"
ask = [(V, 10, a + " pin")]
print("--- typed names")
who = {"amy": {"name": "Amy"}, "ben": {"name": "Ben"}, "boss": {"name": "Project Lead"}, "old": {"name": "Old", "archived": True},
       "t1": {"name": "Twin"}, "t2": {"name": "twin"}}
for text, want in (("pin amy to the sidebar", {"amy"}), ("Pin Amy", {"amy"}), ("can you pin amy to the side bar please?", {"amy"}),
                   ("@Amy pin", {"amy"}), ("pin Project Lead to the top", {"boss"}), ("pin amy and ben to the sidebar", {"amy", "ben"}),
                   ("pin it to the top", set()), ("pin the dashboard to the sidebar", set()), ("pin amy and the plan", set()),
                   ("unpin amy", set()), ("don't pin amy", set()), ("like i asked to pin amy instea of searching", set()),
                   ("pin amy to the sidebar and fix it", set()), ("pin twin", set()), ("pin old", set())):
    case(text, box["asked_by_name"](text, who), want)
print("--- the owner's case: Amy is answering in a channel")
talk = [(V, 4, "@[Amy](agent:amy) plan the next step"), (V, 1, "pin amy to the sidebar")]
pin, asked, _ = world(talk)
case("her own chat is asked for, not the channel", pin, [S])
case("before the Mac confirms: requested", world(talk, state=("check", "Amy", asked)), "requested")
case("after the pin shows: confirmed", world(talk, pins=["amy"], state=("check", "amy", asked), at=now + 200), "confirmed-pinned")
for text in ("pin Amy to the sidebar", "@Amy pin", "@[Amy](agent:amy) pin"):
    case("the owner's wording in a channel: " + text, world([(V, 1, text)])[0], [S])
    case("two agents share the name, nobody is pinned: " + text, world([(V, 1, text)], names={"amy": "Amy", "ben": "Amy"})[0], [])
print("--- who, where, duplicates")
case("channel request pins only that agent", world(ask)[0], [S])
case("request in her own main chat", world(direct=[("openbot-thread-agent-amy", V, "user", 5, a + " pin")])[0], [S])
case("request in a side thread without a named sender", world(direct=[("side", None, "user", 5, "pin " + b)])[0], [A])
case("another bot's channel message", world([("ben", 5, a + " pin")])[0], [])
case("another bot's letter in a thread", world(direct=[("side", None, "user", 5, "Request from OpenBot teammate x: " + a + " pin")])[0], [])
case("a scheduled prompt", world(direct=[("openbot-thread-agent-amy", V, "routine", 5, a + " pin")])[0], [])
case("an unrelated mention", world([(V, 5, a + " look at the pin bug")])[0], [])
case("a request older than a day", world([(V, 25 * 60, a + " pin")])[0], [])
case("an unknown agent", world([(V, 5, tag("ghost") + " pin")])[0], [])
case("asked three times, in two places: one pin", world(ask + [(V, 3, a + " pin")], direct=[("openbot-thread-agent-amy", V, "user", 2, a + " pin")])[0], [S])
case("asked and also at work: one pin", world(ask, direct=[("openbot-thread-agent-amy", V, "user", 20, "go"), ("openbot-thread-agent-amy", V, "user", 5, "go on")])[0], [S])
case("already pinned: nothing", world(ask, pins=["amy"])[0], [])
case("pinned inside its folder: stays there", world(ask, folder=["amy"])[0], [])
case("two agents with one name: neither", world(ask, names={"amy": "Amy", "ben": "Amy"})[0], [])
case("two requests in a channel are no talk there", world(ask + [(V, 2, a + " pin")])[0], [S])
case("real talk in a channel still pins the channel", world([(V, 10, "one"), (V, 2, "two")])[0], ["channel:c"])
print("--- manual unpin")
first = world(ask, at=now)[1]
case("not pinned yet: asked again at the next look", world(ask, state=first, at=now + 180)[0], [S])
held = world(ask, pins=["amy"], state=first, mac={"did": {S: now + 200}}, at=now + 360)[1]
pin, gone, _ = world(ask, state=held, at=now + 540)
case("the owner unpins by hand: stays off", (pin, S in gone["closed"]), ([], True))
case("still off later, with the same message", world(ask, state=gone, at=now + 3600)[0], [])
case("the owner asks again: pinned again", world(ask + [(V, -15, a + " pin")], state=gone, at=now + 1080)[0], [S])
case("pinned and unpinned between two looks: stays off", world(ask, state=first, mac={"did": {S: now + 60}}, at=now + 180)[0], [])
click = {"answers": {S: {"close": True, "done": True, "quiet": 0, "at": now + 400}}}
case("closed on the card: stays off", world(ask, state=held, mac=click, at=now + 540)[0], [])
print("--- the quiet question")
late = world(ask, pins=["amy"], state=first, at=now + 360)[1]
case("just pinned by request: no Close question yet", world(ask, pins=["amy"], state=late, at=now + 1800)[2], [])
case("an hour of quiet after the pin: the usual question", world(ask, pins=["amy"], state=late, at=now + 4200)[2], [S])
print("--- the check the agent runs")
for name, args, want in (("queued", dict(channel=ask), "requested"), ("already", dict(channel=ask, pins=["amy"]), "confirmed-pinned"),
                         ("folder", dict(channel=ask, folder=["amy"]), "pinned-in-folder"), ("none", dict(channel=[]), "no-request"),
                         ("twin", dict(channel=ask, names={"amy": "Amy", "ben": "Amy"}), "cannot-pin-name")):
    case("check " + name, world(state=("check", "amy", {}), **args), want)
case("check another agent: its own request only", world(ask, state=("check", "ben", {})), "no-request")
case("check after a manual unpin", world(ask, state=("check", "amy", gone), at=now + 720), "taken-off-since")
print("all %d right" % total if not bad else "%d of %d WRONG" % (bad, total))
sys.exit(bool(bad))
