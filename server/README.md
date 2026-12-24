# uye-mail server

Inbound mail for `uye.rocks`: docker-mailserver 17 (Postfix, Rspamd, Dovecot) with a fixed configuration and one mailbox, `admin@uye.rocks`. Port 25 receives mail from the internet. The owner's mail program reads over IMAP and sends through this server, which hands everything for other domains to the relay in `../relay`.

Image: `ghcr.io/uye-ltd/uye-mail-server`. The manifest, networks, password hash and playbook live in `infra-ansible`; TLS for the mail program lives in `infra-edge`.

## Runtime contract

```yaml
services:
  uye-mail-server:
    image: ghcr.io/uye-ltd/uye-mail-server
    restart: unless-stopped
    environment:
      INBOUND_SUBNET: 172.22.4.0/24   # subnet of mail-inbound
      CATCH_ALL: "off"                # "on": every address of the domain leads to admin@
    cap_drop: [ALL]
    cap_add: [CHOWN, DAC_OVERRIDE, FOWNER, KILL, SETGID, SETUID]
    security_opt: [no-new-privileges:true]
    mem_limit: 1g
    pids_limit: 256
    stop_grace_period: 60s
    ports:
      - "0.0.0.0:25:25"               # the only port for the internet
      - "127.0.0.1:10465:10465"       # submission, for infra-edge
      - "127.0.0.1:10993:10993"       # IMAP, for infra-edge
    volumes:
      - mail:/var/mail
      - state:/var/mail-state
      - type: bind
        source: /etc/uye-deploy/secrets/uye-mail-server
        target: /run/uye-mail
        read_only: true
        bind: {create_host_path: false}
    networks: [mail-inbound, mail-net, telemetry-net]
```

- **Networks:** `mail-inbound` is the only one that is not `internal`, so Docker publishes the ports through it. No other container belongs there. `mail-net` leads to the relay, `telemetry-net` to the metrics.
- **Port 25** needs the real address of each client for SPF and spam checks, so publish it for IPv4 only: Docker would show the bridge address for IPv6 clients.
- **Password:** `/run/uye-mail/password`, one line with a SHA512-CRYPT hash (`$6$...`, a `{SHA512-CRYPT}` prefix is allowed), owner root, mode 0600. The container does not start without it.
- **Further aliases:** `/run/uye-mail/aliases`, optional, owner root, mode 0600. One name per line, without `@uye.rocks`; `#` starts a comment. `privacy`, `postmaster` and `abuse` always exist. The file may be missing or empty. It is not in the environment because the addresses are private.
- **Changes** of the password or the aliases apply after a restart of the container.
- **Volumes:** `/var/mail` holds the messages, `/var/mail-state` the queue, the statistics of Rspamd and the certificate of port 25, which is made at the first start.
- **Health check:** in the image. SMTP, IMAP and Rspamd answer. It does not need the relay or the internet.
- **Root filesystem** is writable: docker-mailserver writes its configuration to `/etc` at the first start. Capabilities were tried one by one, except `SETGID`: without `CHOWN`, `DAC_OVERRIDE` or `SETUID` nothing starts, without `FOWNER` the setup leaves wrong file modes, without `KILL` Rspamd and Postfix cannot stop their own workers.
- A stop takes about 20 seconds.

Make the hash. The password goes through standard input, never into arguments:

```bash
security find-generic-password -s <Keychain item> -w \
  | docker run --rm -i --network none --entrypoint openssl ghcr.io/uye-ltd/uye-mail-server passwd -6 -stdin
```

The salt is random, so the hash differs each time.

## Contract with infra-edge

nginx ends TLS in a `stream` block and connects to the loopback ports without TLS. Both ports require the PROXY protocol, version 1, which `proxy_protocol on;` sends.

| Client port | Upstream | Protocol behind TLS |
|---|---|---|
| 993 | `127.0.0.1:10993` | IMAP |
| 465 | `127.0.0.1:10465` | SMTP submission |

```nginx
server {
  listen 993 ssl;
  proxy_pass 127.0.0.1:10993;
  proxy_protocol on;
}
```

The logs then show the real client address. The unencrypted hop is loopback and one Docker bridge, inside the host. The image keeps it there: Dovecot drops connections that do not come from `INBOUND_SUBNET`, submission listens on that network only, and neither talks to a client that does not send the PROXY header. The published ports must still stay on `127.0.0.1`.

## Mail program

IMAP `mail.uye.rocks:993` and SMTP `mail.uye.rocks:465`, both with TLS; login `admin@uye.rocks`. To answer as `privacy@uye.rocks`, add it as another sender address of the same account.

## Rules

| Case | What happens |
|---|---|
| Mail on port 25 for another domain | refused, `554` |
| Login on port 25 | not offered, also not after STARTTLS |
| Unknown recipient | `550` during SMTP; with `CATCH_ALL=on` it goes to `admin@` |
| Spam score 11 and more | refused during SMTP, `554` |
| Spam score from 6 | Junk |
| Rspamd is down | `451`, the sender tries again |
| Message size | 25 MB incoming, 2 MB outgoing (the limit of the relay) |
| Sender of outgoing mail | envelope and `From`, `Sender`, `Resent-*` must be `admin@` or an alias; the catch-all does not count |
| Mail for `uye.rocks` from the mail program | delivered here |
| Mail for other domains | relay `uye-mail:25`, in messages of at most 10 recipients; if it is down, the queue waits up to 5 days |
| Undeliverable mail | the owner gets a bounce in the inbox; a bounce to an outside address is dropped |

There is no way past the relay: Postfix has a `relayhost` and no fallback, so it never looks up a mail server.

Moving a message to Junk teaches Rspamd that it is spam, moving it out teaches the opposite.

**Our own domain as sender.** Mail from Keycloak also comes in from outside: relay, Brevo, MX, this server. Its envelope belongs to Brevo, but its DKIM signature is ours, so it passes DMARC and is delivered. A message that shows or uses `uye.rocks` or a subdomain without passing DMARC goes to Junk, whatever its score. It is not refused, because the DMARC policy of the domain is `p=none`, and a DNS failure or a forwarder that breaks the signature would then lose genuine mail.

Off: ClamAV, fail2ban, POP3, ManageSieve, SpamAssassin, Amavis, OpenDKIM, OpenDMARC, update checks and reports by mail. The web interface of Rspamd listens on loopback inside the container. Rspamd asks DNS blocklists about the sending server and the links in a message, but sends no hashes of messages to rspamd.com. Outgoing mail is not signed here; Brevo signs it.

## Metrics

Port 9154, `/metrics`. When Postfix is down the page answers 500, so the target shows as down.

| Metric | Meaning |
|---|---|
| `uye_mail_server_healthy` | 1 when SMTP, IMAP and Rspamd answer |
| `uye_mail_server_queue_messages`, `uye_mail_server_queue_oldest_seconds` | waiting mail |

## Logs

Container logs go to Loki, where every Grafana viewer can read them. Every mail address, login and refused header is replaced by `<hidden>` before a line is written, also our own addresses. Kept are queue IDs, host names and IP addresses of clients, results and message IDs of our own domain. Inside the container `/var/log/mail` has the full text for up to two days.

## Backup and restore

The state can be copied while the server runs: a message file is never modified, and Valkey replaces its file in one step. A message that arrives during the copy may be missing.

```bash
docker exec <container> mail-server backup > mail.tar
```

Restore, with the container removed and two new, empty volumes:

```bash
docker run --rm -i --network none -v <mail volume>:/var/mail -v <state volume>:/var/mail-state \
  ghcr.io/uye-ltd/uye-mail-server restore < mail.tar
```

Then start the container. The archive contains all mail and the key of the port 25 certificate, but not the password. It also contains the queue: outgoing messages that waited at the time of the backup are sent again. If the backup is old, disconnect the relay first and delete them with `postsuper -d ALL`.

## Operation

```bash
docker exec <container> postqueue -j                       # waiting mail; shows recipients
docker exec <container> postqueue -f                       # retry now
docker exec <container> doveadm mailbox status messages '*' -u admin@uye.rocks
docker exec <container> rspamc stat
```

## Development

```bash
make lint   # the whole repository; needs Docker
make test   # the same, then the server with fake internet, relay and infra-edge; about 2 minutes
```

The test stack has its own name server that knows only test names, so nothing reaches the internet. `TEST_INBOUND_NET` changes its subnet if `172.31.251.0/28` is taken.

Updating docker-mailserver: read its changelog first. `dms/postfix-main.cf`, `dms/dovecot.cf` and `rspamd/` build on its files, and `postfix/master.cf` replaces one.
