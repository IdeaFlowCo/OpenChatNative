#!/usr/bin/env python3
"""Synthetic OpenChat API for simulator checks. Fictional people, loopback only, in memory.

Mirrors the documented contract: a repeated client id by the same sender in the
same conversation returns the stored message instead of creating another.
POST /fixture/lose-next-ack stores the next message, then drops the connection.
POST /fixture/hush does that for every message and every look at messages, until POST /fixture/speak.
POST /fixture/slow/9,9,6 makes the next three looks at messages or new messages wait that many seconds. POST /fixture/slow ends that.
POST /fixture/refuse makes the next new message fail, and stores nothing.
POST /fixture/say/<conversation> adds a message from that person.
POST /fixture/twins adds names that sound the same and two groups with one name, until POST /fixture/plain.
POST /fixture/shut makes the list of conversations fail, until POST /fixture/open.
GET /fixture/state returns every stored message and the request log.
"""
import json, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ME = {"id": "me", "name": "Robin Test", "email": "robin@example.com"}
PEOPLE = {
    "conv-maya": {"id": "u1", "name": "Maya Chen", "email": "maya.chen@example.com"},
    "conv-alex-1": {"id": "u2", "name": "Alex Kim", "email": "alex@design.example"},
    "conv-alex-2": {"id": "u3", "name": "Alex Kim", "email": "alex@sales.example"},
    "conv-omar": {"id": "u4", "name": "Omar Haddad", "email": "omar@example.com"},
}
TWINS = {
    "conv-ann": {"id": "u5", "name": "Ann Lee", "email": "ann.lee@example.com"},
    "conv-anne": {"id": "u6", "name": "Anne Lee", "email": "anne.lee@example.com"},
    "conv-lunch-1": [PEOPLE["conv-maya"], PEOPLE["conv-omar"]],
    "conv-lunch-2": [PEOPLE["conv-alex-1"], {"id": "u7", "name": "Priya Shah", "email": "priya@example.com"}],
}
lock = threading.Lock()
slow, refuse, twins = [], [False], [False]
log, read, lose, hush, shut = [], {}, [False], [False], [False]
clock = [time.time() - 3600]

def stamp():
    clock[0] = max(clock[0] + 1, clock[0])
    return time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(clock[0]))

def message(conv, sender, text, mid):
    return {"id": mid, "content": text, "senderId": sender["id"], "conversationId": conv, "messageType": "text",
            "createdAt": stamp(), "sender": sender}

messages = [
    message("conv-omar", PEOPLE["conv-omar"], "Thanks for yesterday", "m0"),
    message("conv-maya", PEOPLE["conv-maya"], "Are we still on for lunch?", "m1"),
    message("conv-maya", PEOPLE["conv-maya"], "I can do 12:30", "m2"),
]
read["conv-omar"] = messages[0]["createdAt"]

def rooms(): return {**PEOPLE, **(TWINS if twins[0] else {})}

def conversation(cid, who):
    group = isinstance(who, list)
    mine = [m for m in messages if m["conversationId"] == cid]
    last = mine[-1] if mine else None
    return {"id": cid, "type": "group" if group else "direct", "title": "Lunch club" if group else None, "lastMessage": last,
            "lastMessageAt": last and last["createdAt"], "createdAt": "2026-12-01T00:00:00Z",
            "participants": [{"user": u, "role": "member"} for u in [ME, *(who if group else [who])]], "canPost": True,
            "unreadCount": sum(m["senderId"] != "me" and m["createdAt"] > read.get(cid, "") for m in mine)}

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def reply(self, status, value):
        body = json.dumps(value).encode()
        self.send_response(status); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def route(self):
        size = int(self.headers.get("Content-Length") or 0)
        body = json.loads(self.rfile.read(size) or b"{}") if size else {}
        parts = self.path.split("?")[0].strip("/").split("/")
        if parts[:1] == ["api"] and parts[-1] == "messages" and slow: time.sleep(slow.pop(0))
        with lock:
            if parts[0] == "fixture":
                if parts[1] == "lose-next-ack": lose[0] = True; return self.reply(200, {"ok": True})
                if parts[1] in ("hush", "speak"): hush[0] = parts[1] == "hush"; return self.reply(200, {"ok": True})
                if parts[1] == "slow": slow[:] = [float(n) for n in parts[2].split(",")] if len(parts) > 2 else []; return self.reply(200, {"ok": True})
                if parts[1] == "refuse": refuse[0] = True; return self.reply(200, {"ok": True})
                if parts[1] == "say": messages.append(message(parts[2], PEOPLE[parts[2]], "Are you free?", f"i{len(messages)}")); return self.reply(200, {"ok": True})
                if parts[1] in ("twins", "plain"): twins[0] = parts[1] == "twins"; return self.reply(200, {"ok": True})
                if parts[1] in ("shut", "open"): shut[0] = parts[1] == "shut"; return self.reply(200, {"ok": True})
                if parts[1] == "state": return self.reply(200, {"messages": messages, "log": log})
            log.append(f"{self.command} {self.path}")
            if parts[:3] != ["api", "chat", "conversations"]: return self.reply(404, {"error": "not found"})
            if self.headers.get("Authorization") != "Bearer synthetic": return self.reply(401, {"error": "sign in"})
            if len(parts) == 3:
                if shut[0]: return self.reply(503, {"error": "closed for a test"})
                rows = [conversation(c, p) for c, p in rooms().items()]
                return self.reply(200, sorted(rows, key=lambda r: r["lastMessageAt"] or "", reverse=True))
            cid = parts[3]
            if cid not in rooms(): return self.reply(404, {"error": "Conversation not found"})
            if parts[4] == "read":
                read[cid] = stamp(); return self.reply(200, {"ok": True})
            if self.command == "GET":
                if hush[0]: self.close_connection = True; self.connection.close(); return
                return self.reply(200, {"messages": [m for m in messages if m["conversationId"] == cid], "hasMore": False})
            if refuse[0]: refuse[0] = False; return self.reply(403, {"error": "Posting is closed for a test"})
            found = next((m for m in messages if m["id"] == body.get("id")), None)
            if found and (found["senderId"] != "me" or found["conversationId"] != cid):
                return self.reply(409, {"error": "Message id already in use"})
            if not found:
                found = message(cid, ME, body["content"].strip(), body.get("id") or f"s{len(messages)}")
                messages.append(found)
            if lose[0] or hush[0]:
                lose[0] = False; self.close_connection = True; self.connection.close(); return
            self.reply(201, found)
    do_GET = do_POST = do_PATCH = route

port = int(sys.argv[1]) if len(sys.argv) > 1 else 8743
print(f"synthetic OpenChat on http://localhost:{port}", flush=True)
ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
