"""A private Unix socket that implements read RPCs and drops an accepted test write."""
import base64
import hashlib
import json
import os
import socketserver
import sqlite3
import struct
import subprocess
import sys
import threading


class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        key = None
        while (line := self.rfile.readline()) != b"\r\n":
            if not line:
                return
            if line.startswith(b"Sec-WebSocket-Key:"):
                key = line.split(b":", 1)[1].strip()
        accept = base64.b64encode(hashlib.sha1(key + b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11").digest())
        self.wfile.write(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
                         b"Connection: Upgrade\r\nSec-WebSocket-Accept: " + accept + b"\r\n\r\n")
        small_reads = 0
        while header := self.rfile.read(2):
            length = header[1] & 127
            if length == 126:
                length = int.from_bytes(self.rfile.read(2), "big")
            mask = self.rfile.read(4)
            request = json.loads(bytes(b ^ mask[i % 4] for i, b in enumerate(self.rfile.read(length))))
            method = request["method"]
            if method == "initialized":
                continue
            params = request["params"]
            if method == "initialize":
                result = {}
            elif method == "turn/start":
                assert params == {"threadId": "test"}
                self.server.writes += 1
                return
            elif method == "thread/turns/list":
                assert params["itemsView"] != "full" and params["deferImages"]
                if params["threadId"] == "saved":
                    result = {"data": [{"id": "turn", "status": "completed"}], "itemsRevision": "v1"}
                elif params["threadId"] == "big" and params["itemsView"] != "notLoaded":
                    self.oversize()
                    return
                else:
                    if params["threadId"] == "small":
                        small_reads += 1
                    result = {"data": [{"id": "turn", "status": "completed", "reads": small_reads}]}
            elif method == "thread/items/list":
                assert params["deferImages"] and all(params["deferOutput"].values())
                if params.get("cursor") or params["limit"] > 1:
                    self.oversize()
                    return
                label = "before" if params["sortDirection"] == "asc" else "after"
                item = {"id": label, "type": "agentMessage", "text": label}
                result = {"data": [{"item": item}], "nextCursor": "oversized"}
            else:
                raise AssertionError(method)
            payload = json.dumps({"id": request["id"], "result": result}).encode()
            self.wfile.write(b"\x81\x7e" + struct.pack(">H", len(payload)) + payload if len(payload) > 125
                             else bytes([129, len(payload)]) + payload)

    def oversize(self):
        # The frame header alone must make the decoder reject the response.
        self.wfile.write(b"\x81\x7f" + struct.pack(">Q", 16 * 1024 * 1024 + 1))
        # A real sender would still be writing the body. Wait for the
        # decoder to close so EOF never races rejection of the header.
        self.connection.settimeout(5)
        assert self.rfile.read(1) == b""


with sqlite3.connect(os.path.join(os.environ["TMPDIR"], "thread_history_1.sqlite")) as db:
    db.executescript("""
        CREATE TABLE thread_items(thread_id, turn_id, item_id, item_type, item_json, rollout_ordinal);
        CREATE TABLE thread_history_projection_state(thread_id, items_revision, items_revision_byte_offset, next_rollout_byte_offset);
        INSERT INTO thread_history_projection_state VALUES ('saved','v1',123,123), ('stale','v1',122,123);
    """)
    for ordinal, item in enumerate([
        dict(type="userMessage", id="prompt", content=[dict(type="image", url="omit-this", imageRef="ref")]),
        dict(type="agentMessage", id="working", phase="commentary", text="Working"),
        dict(type="commandExecution", id="cmd", command="echo ok", aggregatedOutput="x" * (17 * 1024 * 1024)),
        dict(type="userMessage", id="steer", content=[dict(type="text", text="Also")]),
        dict(type="agentMessage", id="done", phase="final_answer", text="Done")
    ]):
        db.execute("INSERT INTO thread_items VALUES ('saved','turn',?,?,?,?)",
                   (item["id"], item["type"], json.dumps(item), ordinal))
    db.execute("INSERT INTO thread_items SELECT 'stale', turn_id, item_id, item_type, item_json, rollout_ordinal FROM thread_items WHERE item_id='done'")
db.close()

path = os.path.realpath(os.path.join(os.environ["TMPDIR"], "test.sock"))
with socketserver.ThreadingUnixStreamServer(path, Handler) as server:
    server.writes = 0
    threading.Thread(target=server.serve_forever, daemon=True).start()
    subprocess.run([sys.argv[1], path], check=True, timeout=90)
    server.shutdown()
    assert server.writes == 1, server.writes
