"""Send one message through the relay, or try to. Prints "accepted" or "refused <code> <text>".

Usage: send.py [--from ADDRESS] [--header "Name: value"]... [--host HOST] <recipient>...
A given From header replaces the default one; `--header From:` leaves it out.
"""
import argparse
import smtplib

parser = argparse.ArgumentParser()
parser.add_argument("--from", dest="sender", default="no-reply@uye.rocks")
parser.add_argument("--header", action="append", default=[])
parser.add_argument("--host", default="uye-mail")
parser.add_argument("recipients", nargs="+")
args = parser.parse_args()

headers = [h for h in args.header if h != "From:"]
if not any(h.lower().startswith("from") for h in args.header):
    headers.insert(0, "From: UYE <no-reply@uye.rocks>")
message = "\r\n".join([*headers, "Subject: test", "To: undisclosed-recipients:;", "", "body-marker", ""])
try:
    with smtplib.SMTP(args.host, 25, local_hostname="keycloak-container", timeout=15) as server:
        server.ehlo()
        for command, argument in (("MAIL", f"FROM:<{args.sender}>"),
                                  *(("RCPT", f"TO:<{r}>") for r in args.recipients)):
            code, text = server.docmd(command, argument)
            if code >= 400:
                raise smtplib.SMTPResponseException(code, text)
        code, text = server.data(message.encode())
        if code >= 400:
            raise smtplib.SMTPResponseException(code, text)
    print("accepted")
except smtplib.SMTPResponseException as error:
    print("refused", error.smtp_code, error.smtp_error.decode())
except smtplib.SMTPException as error:
    print("refused", error)
except OSError as error:
    print("unreachable", type(error).__name__)
