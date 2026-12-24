# uye-mail

Mail for `uye.rocks`, as two container images:

| Part | Image | Purpose |
|---|---|---|
| [`relay/`](relay/README.md) | `ghcr.io/uye-ltd/uye-mail-relay` | outbound: UYE services and the mail server send through Brevo |
| [`server/`](server/README.md) | `ghcr.io/uye-ltd/uye-mail-server` | inbound: port 25, spam filter, one mailbox with IMAP |

```text
internet ── :25 ─→ server (Postfix, Rspamd, Dovecot) ─→ mailbox
mail program ── infra-edge :993, :465 (TLS) ─→ server ─→ relay ─→ Brevo
Keycloak and other services ──────────────────────────→ relay ─→ Brevo
```

The manifests, networks and secrets live in `infra-ansible`. A merge to `main` is a production release: CI builds, tests, signs and promotes both images together, and `uye-deploy` installs them.

```bash
tests/lint.sh           # static checks and unit tests of the whole repository; needs Docker
relay/tests/stack.sh    # the relay against a fake Brevo
server/tests/stack.sh   # the mail server with fake internet, relay and infra-edge
```
