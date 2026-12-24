"""A mail server that stores every message as JSON in /inbox and never relays anything.

It plays the relay (../../relay): 10 recipients at most, no empty sender. Recipients that start with
"unknown" are refused for good. /inbox/connections counts the connections.
"""
import json
import os
import socketserver
import uuid
from pathlib import Path

INBOX = Path("/inbox")


class Session(socketserver.StreamRequestHandler):
    timeout = 20

    def say(self, text):
        self.wfile.write((text + "\r\n").encode())

    def handle(self):
        with open(INBOX / "connections", "a", encoding="utf-8") as stream:
            stream.write(self.client_address[0] + "\n")
        sender, recipients = None, []
        self.say("220 sink ESMTP")
        while line := self.rfile.readline().decode("utf-8", "replace").rstrip("\r\n"):
            verb = line[:4].upper()
            address = line.partition("<")[2].partition(">")[0]
            if verb == "MAIL" and not address:
                self.say("554 5.7.1 empty sender")
            elif verb == "MAIL":
                sender, recipients = address, []
                self.say("250 ok")
            elif verb == "RCPT" and (address.startswith("unknown") or len(recipients) == 10):
                self.say("550 5.1.1 refused")
            elif verb == "RCPT":
                recipients.append(address)
                self.say("250 ok")
            elif verb == "DATA" and not recipients:
                self.say("554 5.5.1 no recipients")
            elif verb == "DATA":
                self.say("354 go")
                data = b""
                while (part := self.rfile.readline()) not in (b".\r\n", b""):
                    data += part
                body = {"sender": sender, "recipients": recipients, "data": data.decode("utf-8", "replace")}
                name = INBOX / uuid.uuid4().hex
                name.write_text(json.dumps(body), encoding="utf-8")
                os.replace(name, name.with_suffix(".json"))
                self.say("250 2.0.0 stored")
            elif verb == "QUIT":
                self.say("221 bye")
                return
            else:
                self.say("250 ok")


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = daemon_threads = True


if __name__ == "__main__":
    Server(("0.0.0.0", 25), Session).serve_forever()
