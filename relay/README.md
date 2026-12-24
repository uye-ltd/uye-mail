# uye-mail relay

Outbound mail only: UYE services on `mail-net` hand messages to `uye-mail:25`, and this Postfix sends them through Brevo. It receives nothing from the internet; that is the job of the mail server in `../server`, which sends its outbound mail through this relay too.

Image: `ghcr.io/uye-ltd/uye-mail-relay`. The manifest, networks, credentials and playbook live in `infra-ansible`.

## Rules for senders

| Rule | Value |
|---|---|
| Server | `uye-mail`, port 25, no TLS, no login; reachable from `mail-net` only |
| Envelope sender, `From`, `Sender`, `Resent-*` | one address at exactly `uye.rocks` |
| Subdomains, empty envelope sender | refused |
| `Reply-To` | not checked |
| Recipients | any, up to 10 in one message |
| Size | 2 MB |
| Volume | 60 recipients in an hour, 280 in 24 hours; then `450`, try again later |

Subdomains are refused because only `uye.rocks` is authenticated at Brevo. A display name may not contain `@`, `<` or `,`, so it cannot show another address. A missing `From` becomes the envelope sender. `Received` headers are removed: they show internal addresses.

Brevo's free plan sends 300 mails a day. The limits count accepted recipients in a rolling window and survive a restart. They refuse new mail instead of queueing it, because a login link would be dead by the time it left. A message refused for its headers has already been counted.

## Upstream

Only `smtp-relay.brevo.com:587`, with STARTTLS, a certificate valid for that name, and a login. Without any of these nothing is sent and the message waits in the queue.

| Case | What happens |
|---|---|
| Brevo is unreachable, untrusted, or refuses the login | Retried after 1 minute, then up to every 15 minutes, for 12 hours |
| Brevo refuses the message for good | Dropped and logged as `bounced` |
| 12 hours have passed | Dropped and logged as `expired` |

No bounce messages are sent. They would cost quota and nobody reads `no-reply`.

## Runtime contract

```yaml
environment:
  RELAY_SUBNET: 172.22.2.0/24   # subnet of mail-net
read_only: true
tmpfs: ["/run:size=16m,mode=0755"]
cap_drop: [ALL]
cap_add: [DAC_OVERRIDE, SETGID, SETUID]
security_opt: [no-new-privileges:true]
volumes:
  - <queue volume>:/var/lib/uye-mail
  - <directory with sasl_passwd>:/run/uye-mail:ro
```

- **Networks:** `mail-net` (internal), one network with a route out, `telemetry-net`. SMTP listens only on the container's address inside `RELAY_SUBNET` and accepts only clients from it. Publish no ports.
- **Credentials:** `/run/uye-mail/sasl_passwd`, one line: `[smtp-relay.brevo.com]:587 <login>:<key>`. Root reads it; mode 0600. The container does not start without it.
- **Volume:** the queue and the daily count. Mail in the queue contains recipients and login links.
- **Health check:** in the image, the SMTP greeting on `mail-net`. It does not depend on Brevo, so an outage there does not roll back a release.
- **Metrics:** port 9154, `/metrics`.

| Metric | Meaning |
|---|---|
| `uye_mail_accepted_recipients_24h`, `uye_mail_daily_limit` | used and allowed volume, also `_1h` and `uye_mail_hourly_limit` |
| `uye_mail_queue_messages`, `uye_mail_queue_oldest_seconds` | waiting mail |
| `uye_mail_deliveries_total{status}` | `sent`, `deferred` (each attempt), `bounced`, `expired` |
| `uye_mail_rejected_total` | refused by the rules above |

## Logs

Container logs go to Loki, where every Grafana viewer can read them. Recipients, foreign senders and refused headers are replaced by `<hidden>` before a line is written, also inside replies from Brevo. Kept are the queue ID, our own sender, the message ID, the result and Brevo's message ID. To find the recipient of a message, search Brevo's transactional log by time or message ID.

## Operation

```bash
docker exec uye-mail-uye-mail-1 postqueue -j    # waiting mail; shows recipients
docker exec uye-mail-uye-mail-1 postqueue -f    # retry now
```

Rotate the key: create a new one in Brevo, update the Keychain item, run `playbooks/uye-mail.yml` in infra-ansible, then delete the old key.

## Development

```bash
make lint   # the whole repository: shell, Dockerfiles, workflow, unit tests, promotion rules; needs Docker
make test   # the same, then the relay against a fake Brevo; about 1 minute
```

The test stack has no route to the internet. The fake upstream answers to Brevo's name with a certificate from a test CA, so the image has no test settings.

A merge to `main` is a production release: CI builds, signs and promotes both images of this repository, and `uye-deploy` installs it.
