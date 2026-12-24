# AGENTS.md: uye-mail

Two images, one release:

- `relay/`: outbound mail of the UYE services through Brevo.
- `server/`: inbound mail for `uye.rocks`, IMAP and submission for its owner. It sends through the relay.

Each part has its own `AGENTS.md` and `README.md`; read them before a change there. `infra-ansible` owns manifests, networks and secrets, `infra-edge` owns TLS.

## Delivery

CI signs and promotes only from protected `main`; a merge is a production release of both images. The executor needs, for each image: workflow `ci.yml`, SHA tag equal to `latest`, a keyless cosign signature, the label `org.opencontainers.image.revision`, and a single manifest (`provenance: false`, `sbom: false`). `scripts/promote-images.sh` moves both `latest` tags only after both signatures are verified. The GHCR packages must be public. CI never connects to the server or to Brevo.

`tests/lint.sh` checks the whole repository; `relay/tests/stack.sh` and `server/tests/stack.sh` test the images. The jobs `lint`, `stack` and `server-stack` are required checks: do not rename them.

The repository is public: no credentials, no private addresses, also not in tests. Use Conventional Commits without attribution to tools. Never push to `main`.
