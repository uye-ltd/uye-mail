# AGENTS.md: server/

Inbound mail server for `uye.rocks`, built on docker-mailserver. `README.md` holds the contract; change it together with the manifest in `infra-ansible` and the `stream` block in `infra-edge`.

## Delivery

As for the relay, see `../AGENTS.md`. Both images are one release: a merge promotes both.

## Rules

- The repository is public: no private addresses, no password, no hash, also not in tests. Further aliases come from the mounted file and are not printed in errors.
- Port 25 never relays and never offers AUTH. `mynetworks` stays empty.
- Outbound mail has one way out, the relay. Never set another `relayhost`, a fallback or credentials. No bounce goes to an outside address.
- The unencrypted IMAP and submission listeners are for infra-edge only: PROXY protocol, `INBOUND_SUBNET`. No key of the sites enters the container.
- The catch-all never widens the list of sender addresses (`senders`, `sender_headers`).
- Every log line goes through `redact` in `bin/mail-server`. Do not enable debug logs: they print addresses and content.
- The health check must not depend on the relay or the internet.
- Settings that never change belong in `dms/`, `rspamd/`, `postfix/` or the Dockerfile; what depends on the runtime is written by `configure()` at every start, because docker-mailserver sets itself up only once per container.
- Do not add capabilities. `tests/stack.sh` checks the set.
- A new rule needs a check in `tests/stack.sh` or `tests/guard.py` that fails without it.

## Checks

```bash
make lint
make test   # TEST_INBOUND_NET if 172.31.251.0/28 is taken
```

Use Conventional Commits without attribution to tools. Never push to `main`.
