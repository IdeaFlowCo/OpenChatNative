#!/usr/bin/env python3
"""Synthetic OpenChat API for simulator checks. Fictional people, loopback only, in memory.

Mirrors the documented contract: a repeated client id by the same sender in the
same conversation returns the stored message instead of creating another.
POST /fixture/lose-next-ack stores the next message, then drops the connection.
POST /fixture/hush does that for every message and every look at messages, until POST /fixture/speak.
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
lock = threading.Lock()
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

def conversation(cid, person):
    mine = [m for m in messages if m["conversationId"] == cid]
    last = mine[-1] if mine else None
    return {"id": cid, "type": "direct", "title": None, "lastMessage": last,
            "lastMessageAt": last and last["createdAt"], "createdAt": "2026-12-01T00:00:00Z",
            "participants": [{"user": ME, "role": "member"}, {"user": person, "role": "member"}], "canPost": True,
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
        with lock:
            if parts[0] == "fixture":
                if parts[1] == "lose-next-ack": lose[0] = True; return self.reply(200, {"ok": True})
                if parts[1] in ("hush", "speak"): hush[0] = parts[1] == "hush"; return self.reply(200, {"ok": True})
                if parts[1] in ("shut", "open"): shut[0] = parts[1] == "shut"; return self.reply(200, {"ok": True})
                if parts[1] == "state": return self.reply(200, {"messages": messages, "log": log})
            log.append(f"{self.command} {self.path}")
            if parts[:3] != ["api", "chat", "conversations"]: return self.reply(404, {"error": "not found"})
            if self.headers.get("Authorization") != "Bearer synthetic": return self.reply(401, {"error": "sign in"})
            if len(parts) == 3:
                if shut[0]: return self.reply(503, {"error": "closed for a test"})
                rows = [conversation(c, p) for c, p in PEOPLE.items()]
                return self.reply(200, sorted(rows, key=lambda r: r["lastMessageAt"] or "", reverse=True))
            cid = parts[3]
            if cid not in PEOPLE: return self.reply(404, {"error": "Conversation not found"})
            if parts[4] == "read":
                read[cid] = stamp(); return self.reply(200, {"ok": True})
            if self.command == "GET":
                if hush[0]: self.close_connection = True; self.connection.close(); return
                return self.reply(200, {"messages": [m for m in messages if m["conversationId"] == cid], "hasMore": False})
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
