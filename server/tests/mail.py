"""Clients of the test: a stranger on port 25, and the mail program behind infra-edge.

  mail.py send [options] <recipient>...    prints "accepted" or "refused <code> <text>"
  mail.py ports <host> <port>...           prints the ports that accept a connection
  mail.py ehlo                             prints the EHLO answers on port 25 before and after STARTTLS
  mail.py auth                             tries to log in on port 25
  mail.py cert                             prints the fingerprint of the certificate on port 25
  mail.py folder <folder>                  prints the subjects in a folder
  mail.py read <folder> <subject>          prints a message
  mail.py move <subject> <from> <to>       moves a message
  mail.py login [password]                 logs in over IMAP, prints "ok", "refused" or "closed"
  mail.py bare <port>                      prints what a client without the PROXY header gets, "closed" if nothing
"""
import argparse
import base64
import hashlib
import imaplib
import os
import re
import smtplib
import socket
import ssl
import subprocess
import sys
from pathlib import Path

SERVER = os.environ.get("SERVER", "mail.uye.rocks")
IMAP, SUBMISSION = int(os.environ.get("IMAP", 10993)), int(os.environ.get("SUBMISSION", 10465))
SECRET = Path(os.environ.get("SECRET", "/secret"))
LOGIN = "admin@uye.rocks"
TLS = ssl._create_unverified_context()  # self-signed on purpose
# The address infra-edge reports; it must be the one that is logged.
PROXY = b"PROXY TCP4 192.0.2.7 127.0.0.1 50000 993\r\n"

# Rspamd learns nothing from fewer than eleven words.
BODY = "Hello, the garden fence needs new paint before winter. Could we choose a colour together on Sunday morning?"


def password():
    return (SECRET / "password").read_text(encoding="utf-8").strip()


def through_edge(port, proxy=True):
    connection = socket.create_connection((SERVER, port), timeout=20)
    if proxy:
        connection.sendall(PROXY)
    return connection


class Submission(smtplib.SMTP):
    def _get_socket(self, host, port, timeout):
        return through_edge(port)


class Imap(imaplib.IMAP4):
    def _create_socket(self, timeout):
        return through_edge(self.port)


def imap():
    client = Imap(SERVER, IMAP)
    client.login(LOGIN, password())
    return client


def messages(client, folder):
    if client.select(folder)[0] != "OK":
        return
    for number in client.search(None, "ALL")[1][0].split():
        yield number, client.fetch(number, "(BODY.PEEK[])")[1][0][1].decode("utf-8", "replace")


def subject(message):
    return re.search(r"^Subject: (.*?)\r?$", message, re.M | re.I)[1]


def signed(headers, body, domain):
    """DKIM with simple canonicalization: enough for a message that is not changed on its way."""
    sender = next(h for h in headers if h.startswith("From:"))
    digest = base64.b64encode(hashlib.sha256(body.encode()).digest()).decode()
    field = f"DKIM-Signature: v=1; a=rsa-sha256; c=simple/simple; d={domain}; s=test; h=From; bh={digest}; b="
    signature = subprocess.run(["openssl", "dgst", "-sha256", "-sign", SECRET / "dkim.pem"], check=True,
                               input=f"{sender}\r\n{field}".encode(), capture_output=True).stdout
    return [field + base64.b64encode(signature).decode(), *headers]


def send(arguments):
    parser = argparse.ArgumentParser()
    parser.add_argument("--from", dest="sender", default="someone@example.net")
    parser.add_argument("--header", action="append", default=[])
    parser.add_argument("--subject", default="test")
    parser.add_argument("--body", default=BODY)
    parser.add_argument("--dkim", help="sign for this domain")
    parser.add_argument("--submission", action="store_true")
    parser.add_argument("--password")
    parser.add_argument("--no-login", action="store_true")
    parser.add_argument("recipients", nargs="+")
    args = parser.parse_args(arguments)
    headers = [h for h in args.header if h != "From:"]
    if not any(h.lower().startswith("from") for h in args.header):
        headers.insert(0, f"From: Somebody <{args.sender}>")
    name = hashlib.sha256(args.subject.encode()).hexdigest()[:16]
    headers += [f"Subject: {args.subject}", f"To: {args.recipients[0]}", f"Message-ID: <{name}@example.net>",
                "Date: " + subprocess.run(["date", "-R"], capture_output=True, text=True, check=True).stdout.strip(),
                "MIME-Version: 1.0"]
    if not any(h.startswith("Content-Type") for h in headers):
        headers.append("Content-Type: text/plain; charset=utf-8")
    body = args.body + "\r\n"
    if args.dkim:
        headers = signed(headers, body, args.dkim)
    client, port = (Submission, SUBMISSION) if args.submission else (smtplib.SMTP, 25)
    try:
        with client(SERVER, port, local_hostname="mx.example.net", timeout=30) as server:
            server.ehlo()
            if args.submission and not args.no_login:
                server.login(LOGIN, args.password or password())
            for command, argument in (("MAIL", f"FROM:<{args.sender}>"),
                                      *(("RCPT", f"TO:<{r}>") for r in args.recipients)):
                code, text = server.docmd(command, argument)
                if code >= 400:
                    raise smtplib.SMTPResponseException(code, text)
            code, text = server.data("\r\n".join([*headers, "", body]).encode())
            if code >= 400:
                raise smtplib.SMTPResponseException(code, text)
        print("accepted")
    except smtplib.SMTPResponseException as error:
        print("refused", error.smtp_code, error.smtp_error.decode())
    except (smtplib.SMTPException, OSError) as error:
        print("unreachable", type(error).__name__)


def ports(host, *numbers):
    for number in numbers:
        try:
            socket.create_connection((host, int(number)), timeout=2).close()
            print(number)
        except OSError:
            pass


def ehlo():
    with smtplib.SMTP(SERVER, 25, timeout=30) as server:
        print(server.ehlo()[1].decode())
        server.starttls(context=TLS)
        print("--- TLS\n" + server.ehlo()[1].decode())


def auth():
    with smtplib.SMTP(SERVER, 25, timeout=30) as server:
        token = base64.b64encode(f"\0{LOGIN}\0{password()}".encode()).decode()
        for _ in range(2):
            server.ehlo()
            print(server.docmd("AUTH", "PLAIN " + token)[0])
            if server.has_extn("starttls"):
                server.starttls(context=TLS)


def cert():
    with smtplib.SMTP(SERVER, 25, timeout=30) as server:
        server.starttls(context=TLS)
        print(hashlib.sha256(server.sock.getpeercert(True)).hexdigest())


def folder(name):
    for _, message in messages(imap(), name):
        print(subject(message))


def read(name, wanted):
    for _, message in messages(imap(), name):
        if subject(message) == wanted:
            print(message)


def move(wanted, source, target):
    client = imap()
    for number, message in messages(client, source):
        if subject(message) == wanted:
            client._simple_command("MOVE", number, target)
            return


def login(secret=None):
    try:
        Imap(SERVER, IMAP).login(LOGIN, secret or password())
        print("ok")
    except (imaplib.IMAP4.abort, OSError):  # no greeting
        print("closed")
    except imaplib.IMAP4.error:
        print("refused")


def bare(port):
    with through_edge(int(port), proxy=False) as connection:
        connection.sendall(b"EHLO x\r\n")
        try:
            print(connection.recv(200).decode() or "closed")
        except OSError:
            print("closed")


if __name__ == "__main__":
    command, *rest = sys.argv[1:]
    if command == "send":
        send(rest)
    else:
        {"ports": ports, "ehlo": ehlo, "auth": auth, "cert": cert, "folder": folder, "read": read, "move": move,
         "login": login, "bare": bare}[command](*rest)
