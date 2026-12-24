"""The internet of the test: a name server for /dns/zone, and the mail server of every stranger.

The zone has lines "<name> <type> <value>". Any other name does not exist.
"""
import socketserver
import threading
from pathlib import Path

import dns.flags
import dns.message
import dns.rcode
import dns.rdatatype
import dns.rrset

import sink


class Names(socketserver.BaseRequestHandler):
    def handle(self):
        data, socket = self.request
        query = dns.message.from_wire(data)
        question = query.question[0]
        name, kind = question.name.to_text().rstrip(".").lower(), dns.rdatatype.to_text(question.rdtype)
        records = [line.split(" ", 2) for line in Path("/dns/zone").read_text(encoding="utf-8").splitlines()]
        answer = dns.message.make_response(query, recursion_available=True)
        values = [value for owner, type_, value in records if owner == name and type_ == kind]
        if values:
            answer.answer.append(dns.rrset.from_text(question.name, 60, "IN", kind, *values))
        elif not any(owner == name for owner, _, _ in records):
            answer.set_rcode(dns.rcode.NXDOMAIN)
        socket.sendto(answer.to_wire(), self.client_address)


threading.Thread(target=socketserver.ThreadingUDPServer(("0.0.0.0", 53), Names).serve_forever, daemon=True).start()
sink.Server(("0.0.0.0", 25), sink.Session).serve_forever()
