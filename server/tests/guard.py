"""Unit tests of bin/mail-server: log redaction, the password file and the alias list."""
import importlib.machinery
import importlib.util
import tempfile
import unittest
from pathlib import Path

PATH = Path(__file__).resolve().parent.parent / "bin/mail-server"
loader = importlib.machinery.SourceFileLoader("mail_server", str(PATH))
server = importlib.util.module_from_spec(importlib.util.spec_from_loader("mail_server", loader))
loader.exec_module(server)


class Redaction(unittest.TestCase):
    def test_addresses_are_hidden_everywhere(self):
        for line in (
            "postfix/lmtp[1]: AB: to=<admin@uye.rocks>, orig_to=<person@uye.rocks>, status=sent (250 <admin@uye.rocks> ok)",
            "postfix/smtp[1]: AB: to=<\"a person\"@example.net>, status=bounced (host x said: 550 <person@example.net>: no)",
            "postfix/smtpd[1]: NOQUEUE: reject: RCPT from x[192.0.2.2]: 550 5.1.1 <person@uye.rocks>: Recipient address "
            "rejected: no; from=<person@example.net> to=<person@uye.rocks> proto=ESMTP helo=<x>",
            "postfix/submission/cleanup[1]: AB: reject: header From: A person <a@b.example> from x[192.0.2.2]; "
            "from=<admin@uye.rocks> to=<person@example.net> proto=ESMTP helo=<x>: 5.7.1 no",
            "postfix/submission/smtpd[1]: AB: client=x[192.0.2.2], sasl_method=PLAIN, sasl_username=person",
            "postfix/cleanup[1]: AB: message-id=<person.1@example.net>",
            "dovecot: imap-login: Logged in: user=<person>, method=PLAIN, rip=192.0.2.2",
            "dovecot: lmtp(person@uye.rocks)<1><x>: sieve: msgid=<person@example.net>: stored mail into mailbox 'INBOX'",
            "dovecot: auth(person@uye.rocks,192.0.2.2,<x>): Password mismatch",
            "postfix/smtp[1]: AB: to=<персона@example.net>, status=deferred (x)",
        ):
            shown = server.redact(line)
            for word in ("person", "admin", "@", "example.net", "персона"):
                self.assertNotIn(word, shown)

    def test_useful_fields_stay(self):
        for text in ("4jvvZ64JWQz7FFw: client=mx.example.net[192.0.2.1]", "message-id=<1.2@uye.rocks>",
                     "status=sent (250 2.0.0 ok)", "relay=uye-mail[172.22.2.2]:25", "rip=192.0.2.7"):
            self.assertIn(text, server.redact(f"postfix/smtp[1]: {text}, x"))


class Input(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        server.INPUT = Path(directory.name)

    def test_password(self):
        digest = "$6$" + "s" * 16 + "$" + "h" * 86
        for text in (digest, digest + "\n", "{SHA512-CRYPT}" + digest, digest.replace("$6$", "$6$rounds=100000$")):
            (server.INPUT / "password").write_text(text)
            self.assertTrue(server.password_hash().startswith("{SHA512-CRYPT}$6$"))
        for text in ("", "secret", digest + ":", digest + "\n" + digest, "$1$salt$hash", "{PLAIN}" + digest):
            (server.INPUT / "password").write_text(text)
            with self.assertRaises(SystemExit) as refused:
                server.password_hash()
            self.assertNotIn("secret", str(refused.exception))

    def test_aliases(self):
        base = ["abuse", "postmaster", "privacy"]
        self.assertEqual(server.aliases(), base)  # no file
        for text in ("", "\n# none\n", "admin\nprivacy\n"):
            (server.INPUT / "aliases").write_text(text)
            self.assertEqual(server.aliases(), base)
        (server.INPUT / "aliases").write_text("Extra.Name # comment\n")
        self.assertEqual(server.aliases(), ["abuse", "extra.name", "postmaster", "privacy"])
        for text in ("a@uye.rocks", "a b", "/x/", "*"):
            (server.INPUT / "aliases").write_text(text)
            self.assertRaises(SystemExit, server.aliases)


if __name__ == "__main__":
    unittest.main()
