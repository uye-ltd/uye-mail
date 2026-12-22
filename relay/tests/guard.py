"""Unit tests of bin/relay: log redaction, counting and the policy answers."""
import importlib.machinery
import importlib.util
import io
import json
import tempfile
import time
import unittest
from pathlib import Path

loader = importlib.machinery.SourceFileLoader("relay", str(Path(__file__).resolve().parent.parent / "bin/relay"))
relay = importlib.util.module_from_spec(importlib.util.spec_from_loader("relay", loader))
loader.exec_module(relay)
PREFIX = "Dec 22 09:00:00 relay postfix/"


class Redaction(unittest.TestCase):
    def test_recipients_are_hidden_everywhere(self):
        for line in (
            "smtp[1]: AB12: to=<person@example.net>, relay=x[192.0.2.1]:587, status=sent (250 ok)",
            "smtp[1]: AB12: to=<person@uye.rocks>, orig_to=<person@example.net>, status=sent (250 ok)",
            "smtp[1]: AB12: to=<\"a person\"@example.net>, status=bounced (host x said: 550 <person@example.net>: no)",
            "smtp[1]: AB12: to=<x@y.example>, status=bounced (host x said: 550 no user person@example.net here)",
            "smtpd[1]: NOQUEUE: reject: RCPT from unknown[192.0.2.2]: 554 5.7.1 <person@example.net>: Sender address "
            "rejected: no; from=<person@example.net> to=<person@example.net> proto=ESMTP helo=<x>",
            "cleanup[1]: AB12: reject: header From: A person <a@b.example> from unknown[192.0.2.2]; "
            "from=<no-reply@uye.rocks> to=<person@example.net> proto=ESMTP helo=<x>: 5.7.1 no",
            "smtp[1]: AB12: to=<персона@example.net>, status=deferred (x)",
        ):
            shown = relay.redact(PREFIX + line)
            for word in ("person", "example.net", "b.example", "персона"):
                self.assertNotIn(word, shown)

    def test_useful_fields_stay(self):
        for text in ("from=<no-reply@uye.rocks>", "message-id=<1.2@keycloak>", "queued as <3@relay.example>",
                     "status=sent", "relay=smtp-relay.brevo.com[192.0.2.1]:587"):
            self.assertIn(text, relay.redact(f"{PREFIX}smtp[1]: AB12: to=<a@b.example>, {text}, x"))

    def test_health_check_lines_are_dropped(self):
        out = io.StringIO()
        relay.follow_log(io.BytesIO(b"".join(f"{PREFIX}smtpd[1]: {verb} from unknown[{ip}] x\n".encode()
                                             for verb in ("connect", "disconnect")
                                             for ip in ("192.0.2.2", "192.0.2.20"))), out, "192.0.2.2")
        self.assertEqual(out.getvalue().count("\n"), 2)
        self.assertNotIn("[192.0.2.2]", out.getvalue())


class Counting(unittest.TestCase):
    def test_results(self):
        for line in ("smtp[1]: A: to=<x>, relay=y, status=sent (250)", "smtp[1]: A: to=<x>, status=deferred (z)",
                     "smtp[1]: A: to=<x>, status=bounced (z)", "qmgr[1]: A: from=<x>, status=expired, returned",
                     "discard[1]: A: to=<x>, relay=none, status=sent (silently)",
                     "smtpd[1]: NOQUEUE: reject: RCPT from x"):
            relay.count(PREFIX + line)
        self.assertEqual(relay.counters, {"sent": 1, "deferred": 1, "bounced": 1, "expired": 1})
        self.assertEqual(relay.rejected, 1)


class Volume(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / "accepted.json"

    def test_limits_stay_below_brevos(self):
        self.assertLess(dict(relay.LIMITS)[relay.DAY], 300)

    def test_hour_day_and_restart(self):
        now = time.time()
        self.path.write_text(json.dumps([[now - 90000, 500], [now - 7200, 270]]))
        volume = relay.Volume(self.path)
        self.assertEqual(volume.used(relay.DAY), 270)
        self.assertTrue(volume.take(9))
        self.assertFalse(relay.Volume(self.path).take(2))
        self.assertTrue(relay.Volume(self.path).take(1))
        self.path.unlink()
        volume = relay.Volume(self.path)
        self.assertTrue(volume.take(60))
        self.assertIn("DEFER", relay.decide(volume, {"recipient_count": "1"}))

    def test_an_unreadable_request_or_disk_is_not_accepted(self):
        volume = relay.Volume(self.path)
        with self.assertRaises(KeyError):
            relay.decide(volume, {})
        volume.path = Path("/nonexistent/accepted.json")
        with self.assertRaises(OSError):
            volume.take(1)
        self.assertEqual(volume.used(relay.DAY), 0)


if __name__ == "__main__":
    unittest.main()
