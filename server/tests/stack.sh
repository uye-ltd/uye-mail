#!/usr/bin/env bash
# The mail server with a fake internet. `outside` plays every stranger, the name server and
# infra-edge; `relay` stores what is sent out.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
project="uye-mail-server-test-$$"
image=uye-mail-server:test
net="${TEST_INBOUND_NET:-172.31.251}"  # the first three numbers of a free /28
export TEST_DIR="$tmp" INBOUND_SUBNET="$net.0/28" OUTSIDE="$net.10" CATCH_ALL=on
password="$(openssl rand -hex 20)"

compose() { docker compose --env-file /dev/null -p "$project" -f "$root/tests/compose.yml" "$@"; }
step() { printf '\n== %s\n' "$*"; }
ok() { printf '  ok: %s\n' "$*"; }
fail() { printf 'FAILED: %s\n' "$*" >&2; exit 1; }

cleanup() {
  local status=$?
  if [ "$status" -ne 0 ]; then
    echo '--- server log'
    compose logs --no-color --tail 25 server 2>/dev/null || true
  fi
  compose down -v --remove-orphans >/dev/null 2>&1 || true
  rm -rf "$tmp"
  exit "$status"
}
trap cleanup EXIT

# until_true <seconds> <message> <command>...
until_true() {
  local deadline=$((SECONDS + $1)) message="$2"
  shift 2
  until "$@"; do
    [ "$SECONDS" -lt "$deadline" ] || fail "$message"
    sleep 0.3
  done
  ok "$message"
}

client() { compose exec -T outside python3 /tests/mail.py "$@"; }
server() { docker exec "$server" "$@"; }
is() { [ "$2" = "$3" ] || fail "$1: expected '$2', got '$3'"; }
accepted() { is "$*" accepted "$(client send "$@")"; }
# refused <code> <what> <send arguments>...
refused() {
  local code="$1" what="$2" answer
  shift 2
  answer="$(client send "$@")"
  [[ "$answer" == "refused $code "* ]] || fail "$what: expected a $code refusal, got: $answer"
  ok "$what: refused"
}
submit() { accepted --submission "$@"; }
no_submit() { local code="$1" what="$2"; shift 2; refused "$code" "$what" --submission "$@"; }
in_folder() { client folder "$1" | grep -qx "$2"; }
mail_is_there() { in_folder INBOX to-privacy && in_folder Junk forged-header; }
# arrives <folder> <subject>
arrives() { until_true 15 "$2: in $1" in_folder "$1" "$2"; }
queue_is() { [ "$(server postqueue -j | grep -c . || true)" = "$1" ]; }
relayed() { find "$tmp/relayed" -name '*.json' | wc -l | tr -d ' '; }
relayed_is() { [ "$(relayed)" = "$1" ]; }
metric() { compose exec -T outside python3 -c '
import sys, urllib.request
for line in urllib.request.urlopen("http://mail.uye.rocks:9154/metrics").read().decode().splitlines():
    if line.startswith("uye_mail_server_" + sys.argv[1] + " "): print(line.split()[-1])' "$1"; }
start() {
  compose up -d --wait "$@" >/dev/null 2>&1 || fail "cannot start $*"
  server="$(compose ps -q server)"
}
keep_log() { docker logs "$server" >> "$tmp/log" 2>&1; }
set_password() { printf '%s' "$1" | docker run --rm -i --network none --entrypoint openssl "$image" passwd -6 -stdin; }

mkdir -p "$tmp"/{input,dns,outside,relayed,secret}
chmod 755 "$tmp"
chmod 777 "$tmp"/{outside,relayed}
printf '%s\n' "$password" > "$tmp/secret/password"
openssl genrsa -out "$tmp/secret/dkim.pem" 2048 2>/dev/null
chmod 644 "$tmp"/secret/*
key="$(openssl rsa -in "$tmp/secret/dkim.pem" -pubout 2>/dev/null | grep -v -- --- | tr -d '\n')"
# The policies of uye.rocks are the real ones: neither SPF nor DMARC asks to refuse a forgery.
cat > "$tmp/dns/zone" <<ZONE
uye.rocks MX 10 mail.uye.rocks.
uye.rocks TXT "v=spf1 ~all"
_dmarc.uye.rocks TXT "v=DMARC1; p=none"
test._domainkey.uye.rocks TXT "v=DKIM1; k=rsa; p=${key:0:200}" "${key:200}"
example.net MX 10 mx.example.net.
example.net TXT "v=spf1 ip4:$OUTSIDE -all"
_dmarc.example.net TXT "v=DMARC1; p=none"
bounces.example.net MX 10 mx.example.net.
bounces.example.net TXT "v=spf1 ip4:$OUTSIDE -all"
mx.example.net A $OUTSIDE
ZONE

step 'input'
compose build --quiet server
# no_start <expected message> <docker arguments>...
no_start() {
  local message="$1"
  shift
  if docker run --rm --network none -v "$tmp/input:/run/uye-mail:ro" "$@" "$image" > "$tmp/start.log" 2>&1; then
    fail "started in spite of: $message"
  fi
  grep -q "$message" "$tmp/start.log" || fail "expected '$message', got: $(cat "$tmp/start.log")"
  if grep -qF "$password" "$tmp/start.log"; then fail 'the password was printed'; fi
}
no_start 'password is missing'
for content in '' "$password" "{PLAIN}$password" "\$6\$short\$hash"; do
  printf '%s\n' "$content" > "$tmp/input/password"
  no_start 'must be one line with a SHA512-CRYPT hash'
done
set_password "$password" > "$tmp/input/password"
no_start 'INBOUND_SUBNET must be'
no_start 'CATCH_ALL must be' -e INBOUND_SUBNET=127.0.0.0/8 -e CATCH_ALL=yes
echo 'name@uye.rocks' > "$tmp/input/aliases"
no_start 'aliases, line 1' -e INBOUND_SUBNET=127.0.0.0/8
rm "$tmp/input/aliases"
no_start '/var/mail-state must be a volume' -e INBOUND_SUBNET=127.0.0.0/8 -v /var/mail
ok 'refuses to start without a valid password hash, subnet, catch-all switch, alias list or volume'

step 'start, without a list of further aliases'
start
ok 'healthy'

step 'container'
grep -q '^CapEff:.*00000000000000eb$' <<< "$(server cat /proc/1/status)" || fail 'unexpected capabilities'
grep -q '^NoNewPrivs:.*1$' <<< "$(server cat /proc/1/status)" || fail 'new privileges are possible'
guard="$(server ps -o user= -C python3 -o args= | grep 'mail-server guard')"
[[ "$guard" == guard* ]] || fail 'the guard is not unprivileged'
ok 'six capabilities, no new privileges, unprivileged guard'
all=(25 80 110 143 465 587 993 995 4190 6379 8891 8893 9154 10024 10465 10993 11332 11333 11334)
is 'open ports on the inbound network' '25 9154 10465 10993 ' "$(client ports mail.uye.rocks "${all[@]}" | tr '\n' ' ')"
from_mail_net() { compose exec -T -e SERVER=server relay python3 /tests/mail.py "$@"; }
is 'open ports on mail-net' '25 9154 10993 ' "$(from_mail_net ports server "${all[@]}" | tr '\n' ' ')"
is 'IMAP login from mail-net' closed "$(from_mail_net login)"
is 'IMAP login through infra-edge' ok "$(client login)"
is 'IMAP without the PROXY header' closed "$(client bare 10993)"
[[ "$(client bare 10465)" != 220* ]] || fail 'submission answers without the PROXY header'
ok 'IMAP and submission only for infra-edge, with the PROXY header; Rspamd, POP3, ManageSieve closed'

published() { docker port "$server" "$1" | cut -d: -f2; }
from_host() {
  SERVER=127.0.0.1 IMAP="$(published 10993)" SUBMISSION="$(published 10465)" SECRET="$tmp/secret" \
    python3 "$root/tests/mail.py" "$@"
}
is 'IMAP login through the published port' ok "$(from_host login)"
is 'submission through the published port' accepted "$(from_host send --submission --from admin@uye.rocks abuse@uye.rocks)"
ok 'both work through the ports published on loopback, as infra-edge uses them'

step 'port 25 for strangers'
client ehlo > "$tmp/ehlo"
[ "$(grep -c -e '^STARTTLS' -e '--- TLS' "$tmp/ehlo")" = 2 ] || fail 'no STARTTLS'
if grep -qi '^AUTH' "$tmp/ehlo"; then fail 'port 25 offers AUTH'; fi
is 'AUTH before and after STARTTLS' '503 503 ' "$(client auth | tr '\n' ' ')"
ok 'STARTTLS, but no login before or after it'
refused 554 'mail for another domain' someone@example.org
refused 554 'mail for another domain, sent as ours' --from admin@uye.rocks someone@example.org
refused 554 'mail for the host name' root@mail.uye.rocks
refused 450 'a sender without a domain in DNS' --from a@nowhere.example privacy@uye.rocks
certificate="$(client cert)"

step 'delivery'
for name in admin privacy postmaster abuse; do
  accepted --subject "to-$name" "$name@uye.rocks"
  arrives INBOX "to-$name"
done
accepted --subject catch-all forgotten-name@uye.rocks
arrives INBOX catch-all
accepted --subject genuine --from b@bounces.example.net --header 'From: UYE <no-reply@uye.rocks>' --dkim uye.rocks \
  privacy@uye.rocks
arrives INBOX genuine
client read INBOX genuine > "$tmp/message"
for symbol in R_SPF_ALLOW R_DKIM_ALLOW 'DMARC_POLICY_ALLOW(.*uye.rocks'; do
  grep -q "$symbol" "$tmp/message" || fail "no $symbol"
done
ok 'our own mail that comes back through Brevo is accepted; SPF, DKIM and DMARC were checked'

step 'spam and forgeries'
fuzzy="$(server rspamadm configdump fuzzy_check 2>/dev/null)"
grep -q 'enabled = false' <<< "$fuzzy" || fail 'Rspamd sends hashes of messages to rspamd.com'
gtube='XJS*C4JDBQADN1.NSBN3*2IDNEN*GTUBE-STANDARD-ANTI-UBE-TEST-EMAIL*C.34X'
refused 554 GTUBE --subject gtube --body "$gtube" privacy@uye.rocks
accepted --subject forged-header --from b@bounces.example.net --header 'From: UYE <no-reply@uye.rocks>' privacy@uye.rocks
arrives Junk forged-header
accepted --subject forged-subdomain --from b@bounces.example.net --header 'From: UYE <a@mail.uye.rocks>' privacy@uye.rocks
arrives Junk forged-subdomain
accepted --subject forged-both --from no-reply@uye.rocks privacy@uye.rocks
arrives Junk forged-both
accepted --subject two-senders --from b@bounces.example.net --header 'From: A <a@example.net>' \
  --header 'From: UYE <no-reply@uye.rocks>' privacy@uye.rocks
arrives Junk two-senders
if client folder INBOX | grep -E 'gtube|forged|two-senders'; then fail 'spam in the inbox'; fi
learned() { server rspamc stat | grep -q '^Messages learned: 1$'; }
client move to-abuse INBOX Junk
until_true 10 'a message moved to Junk teaches Rspamd' learned
server supervisorctl stop rspamd >/dev/null
refused 451 'mail while Rspamd is down' privacy@uye.rocks
if server mail-server healthcheck 2>/dev/null; then fail 'healthy without Rspamd'; fi
is 'metric without Rspamd' 0 "$(metric healthy)"
server supervisorctl start rspamd >/dev/null
until_true 20 'healthy again' server mail-server healthcheck

step 'submission'
no_submit 554 'without a login' --no-login --from admin@uye.rocks a@example.net
no_submit 535 'a wrong password' --password wrong --from admin@uye.rocks a@example.net
no_submit 553 'a foreign envelope sender' --from someone@example.net a@example.net
no_submit 553 'an address of the catch-all as envelope sender' --from forgotten-name@uye.rocks a@example.net
no_submit 554 'an empty envelope sender' --from '' --header 'From: admin@uye.rocks' a@example.net
no_submit 550 'a foreign From' --from admin@uye.rocks --header 'From: A <someone@example.net>' a@example.net
no_submit 550 'an address of the catch-all in From' --from admin@uye.rocks --header 'From: no-reply@uye.rocks' a@example.net
no_submit 550 'a foreign Sender' --from admin@uye.rocks --header 'Sender: someone@example.net' a@example.net
no_submit 550 'a foreign address as display name' --from admin@uye.rocks \
  --header 'From: "someone@example.net" <admin@uye.rocks>' a@example.net
is 'sent so far' 0 "$(relayed)"
submit --subject answer --from privacy@uye.rocks --header 'From: UYE <Privacy@uye.rocks>' first-person@example.net
until_true 15 'an answer from privacy@ reached the relay' relayed_is 1
grep -q '"sender": "privacy@uye.rocks", "recipients": \["first-person@example.net"\]' "$tmp"/relayed/*.json \
  || fail 'wrong envelope'
submit --subject attached --from admin@uye.rocks --header 'Content-Type: message/rfc822' \
  --body $'From: someone@example.net\r\nSubject: inner\r\n\r\ntext' first-person@example.net
until_true 15 'an attached message keeps its foreign sender' relayed_is 2
many=()
for i in {1..11}; do many+=("$i@example.net"); done
submit --subject many --from admin@uye.rocks "${many[@]}"
until_true 15 'eleven recipients are split for the relay' relayed_is 4
submit --subject local --from admin@uye.rocks abuse@uye.rocks
arrives INBOX local
submit --subject hopeless --from admin@uye.rocks unknown-person@example.net
arrives INBOX 'Undelivered Mail Returned to Sender'
server sh -c 'printf "Subject: bounce\n\nx\n" | sendmail -f "" someone@example.net'
sleep 1
until_true 15 'a bounce to an outside address is dropped' queue_is 0
is 'local mail, bounces and refused mail at the relay' 4 "$(relayed)"

step 'relay down, backup, container replaced, catch-all off, one more alias'
compose stop relay >/dev/null 2>&1
submit --subject waiting --from admin@uye.rocks second-person@example.net
deferred() { docker logs "$server" 2>&1 | grep -q 'status=deferred'; }
until_true 30 'the message is deferred' deferred
is 'queue metric' 1 "$(metric queue_messages)"
server mail-server healthcheck || fail 'unhealthy without the relay'
server mail-server backup > "$tmp/backup.tar"
[ -s "$tmp/backup.tar" ] || fail 'empty backup'
keep_log
old="$server"
CATCH_ALL=off
printf '# private\nExtra.Name  # comment\n\n' > "$tmp/input/aliases"
start server
[ "$server" != "$old" ] || fail 'the container was not replaced'
queue_is 1 || fail 'the queue did not survive a new container'
mail_is_there || fail 'mail did not survive a new container'
is 'certificate' "$certificate" "$(client cert)"
learned || fail 'the learned spam did not survive a new container'
ok 'mail, queue, certificate and spam statistics are still there'
refused 550 'an unknown recipient' forgotten-name@uye.rocks
no_submit 550 'an unknown local recipient' --from admin@uye.rocks forgotten-name@uye.rocks
accepted --subject to-extra extra.name@uye.rocks
arrives INBOX to-extra
submit --subject from-extra --from extra.name@uye.rocks abuse@uye.rocks
arrives INBOX from-extra
sent_after_flush() { server postqueue -f; sleep 0.5; relayed_is "$1"; }
start relay
until_true 30 'the waiting message left once the relay was back' sent_after_flush 5

step 'crash and restart with a new password'
other="$(openssl rand -hex 20)"
set_password "$other" > "$tmp/input/password"
docker kill "$server" >/dev/null
start server
is 'old password' refused "$(client login "$password")"
is 'new password' ok "$(client login "$other")"
printf '%s\n' "$other" > "$tmp/secret/password"
ok 'starts again after a crash; a restart is enough for a new password'

step 'restore'
run_restore() { compose run --rm -T --no-deps server restore < "$tmp/backup.tar"; }
if run_restore > "$tmp/restore.log" 2>&1; then fail 'restored over existing mail'; fi
grep -q 'must be an empty volume' "$tmp/restore.log" || fail "restore: $(cat "$tmp/restore.log")"
keep_log
SECONDS=0
compose stop server >/dev/null 2>&1
[ "$SECONDS" -lt 50 ] || fail 'the server had to be killed'
ok "refuses to restore over existing mail; stopped in $SECONDS s"
compose rm -f server >/dev/null 2>&1
docker volume rm "${project}_mail" "${project}_state" >/dev/null
run_restore > "$tmp/restore.log" 2>&1 || fail "restore: $(cat "$tmp/restore.log")"
start server
mail_is_there || fail 'mail is missing after the restore'
is 'certificate after the restore' "$certificate" "$(client cert)"
accepted --subject after-restore privacy@uye.rocks
arrives INBOX after-restore
until_true 30 'mail is there, and the message that waited during the backup was sent' sent_after_flush 6

step 'internet and log'
[ ! -e "$tmp/outside/connections" ] || fail 'the server sent mail past the relay'
ok 'nothing was ever sent past the relay'
keep_log
grep -q 'to=<hidden>.*status=sent' "$tmp/log" || fail 'deliveries are not logged'
if grep '@' "$tmp/log"; then fail 'an address is in the log'; fi
for word in "$password" "$other" person someone forgotten extra.name wrong; do
  if grep -iF -- "$word" "$tmp/log"; then fail "the log contains '$word'"; fi
done
docker inspect "$server" > "$tmp/inspect"
server sh -c 'cat /proc/[0-9]*/environ /proc/[0-9]*/cmdline' > "$tmp/processes" 2>/dev/null || true
[ -s "$tmp/processes" ] || fail 'cannot read the processes'
hash="$(cut -d'$' -f4 "$tmp/input/password")"
for word in "$password" "$other" "$hash"; do
  if grep -qaF -- "$word" "$tmp/log" "$tmp/inspect" "$tmp/processes"; then fail 'a password or its hash left its file'; fi
done
ok 'no address, password or hash in the log, the environment or the arguments'

echo
echo 'stack checks passed'
