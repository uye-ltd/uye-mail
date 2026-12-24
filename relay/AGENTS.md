# AGENTS.md: relay/

Outbound mail relay for UYE. `README.md` holds the contract; change it together with the manifest `uye-mail.yml` in `infra-ansible`. The inbound mail server is the separate image in `../server`; it is one of the relay's clients. Do not mix the two.

## Delivery

A release covers this image and `uye-mail-server` together. CI signs and promotes only from protected `main`; a merge is a production release. The executor needs: workflow `ci.yml`, SHA tag equal to `latest`, a keyless cosign signature, the label `org.opencontainers.image.revision`, and a single manifest (`provenance: false`, `sbom: false`). The GHCR package must be public. CI never connects to the server or to Brevo.

## Rules

- The repository is public: no credentials, no Brevo login, no real addresses, also not in tests.
- Never relax `smtp_tls_security_level = secure` or add another upstream.
- Mail is accepted only from `RELAY_SUBNET` and only from senders at `uye.rocks`. Keep `inet_interfaces = loopback-only`: with one external address there, Postfix would also send from it.
- Credentials stay in the mounted file. Never copy them to the environment, arguments, generated config or logs.
- Every log line goes through `redact` in `bin/relay`. Do not enable `debug_peer_list` or verbose daemons: they print message content and the login.
- Keep the daily limit below 300. Refuse mail over the limit, do not queue it.
- The health check must not depend on Brevo.
- User and group IDs are fixed in the Dockerfile, because the queue volume outlives the image.
- A new rule needs a check in `tests/stack.sh` or `tests/guard.py` that fails without it.

## Checks

```bash
make lint
make test   # TEST_MAIL_SUBNET if 172.31.250.0/28 is taken
```

Use Conventional Commits without attribution to tools. Never push to `main`.
