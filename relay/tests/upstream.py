"""A stand-in for Brevo: STARTTLS, AUTH and an inbox directory. Never relays anything.

/inbox/mode selects a fault: no-tls (STARTTLS is not offered). The certificate is /tls/server.crt
and is read for every connection, so a test can replace it.
"""
import base64
import json
import os
import socketserver
import ssl
import uuid
from pathlib import Path

INBOX = Path("/inbox")


def note(event):
    with open(INBOX / "events", "a", encoding="utf-8") as stream:
        stream.write(event + "\n")


class Session(socketserver.StreamRequestHandler):
    timeout = 20

    def say(self, text):
        self.wfile.write((text + "\r\n").encode())
        self.wfile.flush()

    def line(self):
        return self.rfile.readline().decode("utf-8", "replace").rstrip("\r\n")

    @staticmethod
    def decode(token):
        return base64.b64decode(token).decode("utf-8", "replace")

    def ask(self, prompt):
        self.say("334 " + base64.b64encode(prompt.encode()).decode())
        return self.line()

    def handle(self):
        note("connect")
        mode = (INBOX / "mode").read_text().strip() if (INBOX / "mode").exists() else ""
        login, password = (INBOX / "expected").read_text().strip().split(":", 1)
        tls = authenticated = False
        sender, recipients = None, []
        self.say("220 fake ESMTP")
        while line := self.line():
            verb = line.split(" ")[0].upper()
            if verb in ("EHLO", "HELO"):
                offers = ["250-fake"]
                if tls:
                    offers.append("250-AUTH PLAIN LOGIN")
                elif mode != "no-tls":
                    offers.append("250-STARTTLS")
                for offer in offers:
                    self.say(offer)
                self.say("250 8BITMIME")
            elif verb == "STARTTLS":
                self.say("220 go ahead")
                context = ssl.create_default_context(ssl.Purpose.CLIENT_AUTH)
                context.load_cert_chain("/tls/server.crt", "/tls/server.key")
                try:
                    self.connection = context.wrap_socket(self.connection, server_side=True)
                except (ssl.SSLError, OSError):
                    note("tls-refused")
                    return
                self.rfile, self.wfile = self.connection.makefile("rb"), self.connection.makefile("wb")
                tls = True
            elif verb == "AUTH":
                # Which of the two offered mechanisms is used depends on the SASL library.
                _, mechanism, *initial = line.split(" ")
                if mechanism.upper() == "PLAIN":
                    given = self.decode(initial[0] if initial else self.ask(""))
                else:
                    name = initial[0] if initial else self.ask("Username:")
                    given = f"\0{self.decode(name)}\0{self.decode(self.ask('Password:'))}"
                authenticated = given == f"\0{login}\0{password}"
                note(f"auth tls={tls} ok={authenticated}")
                self.say("235 ok" if authenticated else "535 5.7.8 Authentication failed")
            elif verb == "MAIL" and not authenticated:
                note("unauthenticated")
                self.say("530 5.7.0 Authentication required")
            elif verb == "MAIL":
                sender, recipients = line[10:].split(" ")[0].strip("<>"), []
                self.say("250 ok")
            elif verb == "RCPT":
                recipient = line[8:].split(" ")[0].strip("<>")
                if recipient.startswith("unknown"):
                    self.say(f"550 5.1.1 <{recipient}>: no such user {recipient}")
                else:
                    recipients.append(recipient)
                    self.say("250 ok")
            elif verb == "DATA":
                self.say("354 go")
                data = []
                while (part := self.rfile.readline()) not in (b".\r\n", b""):
                    data.append(part.decode("utf-8", "replace"))
                name = uuid.uuid4().hex
                body = {"sender": sender, "recipients": recipients, "tls": tls, "data": "".join(data)}
                (INBOX / "tmp").write_text(json.dumps(body), encoding="utf-8")
                os.replace(INBOX / "tmp", INBOX / f"{name}.json")
                self.say(f"250 2.0.0 OK: queued as <{name}@fake.example>")
            elif verb == "QUIT":
                self.say("221 bye")
                return
            else:
                self.say("250 ok")


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = daemon_threads = True


Server(("0.0.0.0", 587), Session).serve_forever()
