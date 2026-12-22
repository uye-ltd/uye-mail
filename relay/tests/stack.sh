#!/usr/bin/env bash
# The relay against a fake Brevo, on networks without a route to the internet.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
project="uye-mail-test-$$"
export TEST_DIR="$tmp" MAIL_SUBNET="${TEST_MAIL_SUBNET:-172.31.250.0/28}"
# Not a real key: random for each run, in the shape of a Brevo one.
login="$(openssl rand -hex 6)@fake.example"
key="xsmtpsib-$(openssl rand -hex 32)-$(openssl rand -hex 8)"

compose() { docker compose --env-file /dev/null -p "$project" -f "$root/tests/compose.yml" "$@"; }
step() { printf '\n== %s\n' "$*"; }
ok() { printf '  ok: %s\n' "$*"; }
fail() { printf 'FAILED: %s\n' "$*" >&2; exit 1; }
logs() { docker logs "$relay" 2>&1; }

cleanup() {
  local status=$?
  if [ "$status" -ne 0 ]; then
    echo '--- relay log'
    compose logs --no-color --tail 40 uye-mail 2>/dev/null || true
    echo '--- upstream'
    tail -n 20 "$tmp/inbox/events" 2>/dev/null || true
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
    sleep 0.5
  done
  ok "$message"
}

send() { compose exec -T client python3 /tests/send.py "$@"; }
accepted() { local answer; answer="$(send "$@")"; [ "$answer" = accepted ] || fail "expected accepted: $answer"; }
# refused <code> <what> <send arguments>...
refused() {
  local code="$1" what="$2" answer
  shift 2
  answer="$(send "$@")"
  [[ "$answer" == "refused $code "* ]] || fail "$what: expected a $code refusal, got: $answer"
  ok "$what: refused"
}
flush() { docker exec "$relay" postqueue -f; }
queued() { docker exec "$relay" postqueue -j | grep -c . || true; }
queue_is() { [ "$(queued)" = "$1" ]; }
inbox() { find "$tmp/inbox" -name '*.json' | wc -l | tr -d ' '; }
inbox_is() { [ "$(inbox)" = "$1" ]; }
events() { grep -c "$1" "$tmp/inbox/events" || true; }
logged() { logs | grep -q "$1"; }
metric() { docker exec "$relay" python3 -c '
import sys, urllib.request
for line in urllib.request.urlopen("http://127.0.0.1:9154/metrics").read().decode().splitlines():
    if line.startswith(sys.argv[1] + " "): print(line.split()[-1])' "$1"; }
# A flush does not reach a message that is just being deferred, so repeat it.
drained() { flush; sleep 1; queue_is 0; }
release() { until_true 40 "$1" drained; inbox_is "$2" || fail "expected $2 messages"; }
start() {
  compose up -d --wait "$@" >/dev/null 2>&1 || fail "cannot start $*"
  relay="$(compose ps -q uye-mail)"
}
# certificate <directory name> <host name>: a new CA and a server certificate signed by it.
certificate() {
  local dir="$tmp/$1"
  mkdir -p "$dir"
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 2 -subj '/CN=test CA' \
    -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign \
    -keyout "$dir/ca.key" -out "$dir/ca.crt" 2>/dev/null
  leaf "$dir" "$dir" "$2"
}
# leaf <CA directory> <target directory> <host name>
leaf() {
  openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=$3" \
    -keyout "$2/server.key" -out "$2/server.csr" 2>/dev/null
  openssl x509 -req -days 2 -in "$2/server.csr" -CA "$1/ca.crt" -CAkey "$1/ca.key" -CAcreateserial \
    -extfile <(printf 'subjectAltName=DNS:%s' "$3") -out "$2/server.crt" 2>/dev/null
}
use_certificate() { cp "$tmp/$1/server.crt" "$tmp/$1/server.key" "$tmp/tls/"; chmod 644 "$tmp"/tls/*; }

mkdir -p "$tmp"/{credentials,tls,inbox,wrong-name}
chmod 755 "$tmp"
chmod 777 "$tmp/inbox"
certificate good smtp-relay.brevo.com
certificate foreign smtp-relay.brevo.com
leaf "$tmp/good" "$tmp/wrong-name" smtp.example.com
cp "$tmp/good/ca.crt" "$tmp/tls/ca.crt"
use_certificate good
printf '%s:%s\n' "$login" "$key" > "$tmp/inbox/expected"
touch "$tmp/inbox/events"

step 'build and start'
compose build --quiet uye-mail
if docker run --rm --network none -e RELAY_SUBNET=127.0.0.0/8 uye-mail-relay:test > "$tmp/start.log" 2>&1; then
  fail 'started without credentials'
fi
grep -q 'sasl_passwd is missing' "$tmp/start.log" || fail 'missing credentials are not reported'
if docker run --rm --network none uye-mail-relay:test > "$tmp/start.log" 2>&1; then fail 'started without a subnet'; fi
grep -q 'RELAY_SUBNET must be' "$tmp/start.log" || fail 'a missing subnet is not reported'
ok 'refuses to start without credentials or RELAY_SUBNET'
(umask 077; printf '[smtp-relay.brevo.com]:587 %s:%s\n' "$login" "$key" > "$tmp/credentials/sasl_passwd")
start uye-mail client upstream

step 'container'
[ "$(docker inspect -f '{{.HostConfig.ReadonlyRootfs}}' "$relay")" = true ] || fail 'root filesystem is writable'
[ -z "$(docker port "$relay")" ] || fail 'a port is published'
if docker exec "$relay" touch /usr/probe 2>/dev/null; then fail 'root filesystem is writable'; fi
docker exec "$relay" postconf -n > /dev/null 2> "$tmp/postconf.err"
[ ! -s "$tmp/postconf.err" ] || fail "main.cf warnings: $(cat "$tmp/postconf.err")"
listening="$(docker exec "$relay" netstat -ltn | awk '/LISTEN/ {print $4}' | grep -v '^127.0.0.11:' | sort | tr '\n' ' ')"
[[ "$listening" =~ ^0.0.0.0:9154\ 127.0.0.1:10030\ 172\.[0-9.]+:25\ $ ]] || fail "unexpected listeners: $listening"
processes="$(docker exec "$relay" ps -o user,args)"
grep -q '^guard .*relay guard' <<< "$processes" || fail 'the guard is not unprivileged'
grep -q '^postfix .*qmgr' <<< "$processes" || fail 'Postfix workers are not unprivileged'
ok 'read-only root, no published port, SMTP on the mail-net address only, unprivileged workers'
egress="$(docker inspect -f "{{(index .NetworkSettings.Networks \"${project}_egress\").IPAddress}}" "$relay")"
[ "$(compose exec -T upstream python3 /tests/send.py --host "$egress" a@example.net)" = 'unreachable ConnectionRefusedError' ] \
  || fail 'SMTP answers on the egress network'
ok 'SMTP is closed on the egress network'

step 'delivery'
accepted --header 'Received: from keycloak.internal ([10.9.8.7])' first-person@example.net
until_true 20 'the message reached the upstream' inbox_is 1
python3 - "$tmp/inbox" <<'PY'
import glob, json, sys
message = json.load(open(glob.glob(sys.argv[1] + "/*.json")[0]))
assert message["tls"] and message["sender"] == "no-reply@uye.rocks", message
assert message["recipients"] == ["first-person@example.net"], message
assert "body-marker" in message["data"] and "From: UYE <no-reply@uye.rocks>" in message["data"], message
assert "Received:" not in message["data"] and "10.9.8.7" not in message["data"], message
assert "Message-Id:" in message["data"] and "Date:" in message["data"], message
PY
[ "$(events 'auth tls=True ok=True')" = 1 ] || fail 'the login was not sent over TLS'
ok 'TLS, SASL login, sender kept, internal Received headers removed, missing headers added'
accepted --header From: first-person@example.net
until_true 20 'a message without From was sent' inbox_is 2
[ "$(grep -l 'From: no-reply@uye.rocks' "$tmp"/inbox/*.json | wc -l | tr -d ' ')" = 1 ] || fail 'From was not added'
ok 'a missing From becomes the envelope sender'

step 'senders'
refused 554 'foreign envelope sender' --from someone@example.com a@example.net
refused 554 'subdomain' --from no-reply@mail.uye.rocks a@example.net
refused 554 'lookalike domain' --from no-reply@uye.rocks.example.com a@example.net
refused 554 'empty sender' --from '' a@example.net
refused 504 'sender without a domain' --from root a@example.net
refused 550 'foreign From' --header 'From: someone@example.com' a@example.net
refused 550 'foreign From behind our display name' --header 'From: "no-reply@uye.rocks" <someone@example.com>' a@example.net
refused 550 'our address behind a foreign display name' --header 'From: "someone@example.com" <no-reply@uye.rocks>' a@example.net
refused 550 'two addresses in From' --header 'From: someone@example.com, no-reply@uye.rocks' a@example.net
refused 550 'second From' --header 'From: a@uye.rocks' --header 'From: someone@example.com' a@example.net
refused 550 'folded foreign From' --header $'From: UYE\r\n <someone@example.com>' a@example.net
refused 550 'foreign Sender' --header 'Sender: someone@example.com' a@example.net
refused 504 'recipient without a domain' root
accepted --header 'From: =?UTF-8?B?0KPQldCv?= <no-reply@uye.rocks>' first-person@example.net
until_true 20 'an encoded display name is accepted' inbox_is 3
# Postfix ends the header section at a malformed line, so this never becomes a sender.
accepted --header 'From : someone@example.com' first-person@example.net
until_true 20 'a malformed From was sent as text' inbox_is 4
python3 - "$tmp/inbox" <<'PY'
import email, glob, json, sys
for path in glob.glob(sys.argv[1] + "/*.json"):
    message = email.message_from_string(json.load(open(path))["data"])
    senders = [value for name, value in message.items() if name.strip().lower() in ("from", "sender")]
    assert len(senders) == 1 and senders[0].rstrip(">").endswith("no-reply@uye.rocks"), senders
PY
ok 'every message sent has one sender at uye.rocks'
[ "$(queued)" = 0 ] || fail 'a refused message is in the queue'

step 'permanent refusal by the upstream'
accepted unknown-person@example.net
until_true 20 'counted as bounced' logged 'status=bounced'
until_true 20 'no bounce message is sent' queue_is 0
[ "$(inbox)" = 4 ] || fail 'a bounce message was sent'

step 'upstream down, container replaced'
compose stop upstream >/dev/null 2>&1
accepted second-person@example.net
until_true 30 'the message is deferred' logged 'status=deferred'
[ "$(docker inspect -f '{{.State.Health.Status}}' "$relay")" = healthy ] || fail 'the relay is unhealthy without its upstream'
[ "$(metric uye_mail_queue_messages)" = 1 ] || fail 'the queue metric is wrong'
logs > "$tmp/first.log"
count="$(metric uye_mail_accepted_recipients_24h)"
# 6 accepted; a message refused for its headers has already been counted.
[ "$count" -ge 6 ] && [ "$count" -le 13 ] || fail "wrong daily count: $count"
old="$relay"
compose up -d --wait --force-recreate uye-mail >/dev/null 2>&1
relay="$(compose ps -q uye-mail)"
[ "$relay" != "$old" ] && [ "$(queued)" = 1 ] || fail 'the queue did not survive a new container'
ok 'the message is still queued in a new container, which is healthy'
start upstream
release 'delivered after the upstream returned' 5
[ "$(metric uye_mail_accepted_recipients_24h)" = "$count" ] || fail 'the daily count did not survive a new container'
ok 'the daily count survived too'

step 'untrusted upstream'
hold() { # hold <what> <address>: the message must stay queued, without a login attempt
  local logins refusals
  logins="$(events auth)"
  refusals="$(logs | grep -c 'status=deferred' || true)"
  accepted "$2"
  more_refusals() { [ "$(logs | grep -c 'status=deferred')" -gt "$refusals" ]; }
  until_true 30 "$1: the message is held back" more_refusals
  [ "$(events auth)" = "$logins" ] || fail "$1: the login was sent"
  [ "$(inbox)" = 5 ] || fail "$1: the message was sent"
  ok "$1: neither login nor message was sent"
}
use_certificate foreign
hold 'certificate from another CA' third-person@example.net
use_certificate wrong-name
hold 'certificate for another name' third-person@example.net
use_certificate good
echo no-tls > "$tmp/inbox/mode"
hold 'no STARTTLS' third-person@example.net
rm "$tmp/inbox/mode"
release 'all three were delivered once the upstream was right again' 8

step 'refused login'
printf '%s:%s\n' "$login" other > "$tmp/inbox/expected"
accepted third-person@example.net
until_true 30 'the login was refused' logged 'SASL authentication failed'
[ "$(queued)" = 1 ] || fail 'a refused login lost the message'
printf '%s:%s\n' "$login" "$key" > "$tmp/inbox/expected"
release 'delivered with the right key' 9

step 'volume limits'
left=$((60 - $(metric uye_mail_accepted_recipients_1h)))
while [ "$left" -gt 0 ]; do
  batch=$((left < 10 ? left : 10)) recipients=()
  for ((i = 0; i < batch; i++)); do recipients+=("$i@example.net"); done
  accepted "${recipients[@]}"
  left=$((left - batch))
done
refused 450 'recipient 61 within an hour' a@example.net
[ "$(metric uye_mail_accepted_recipients_1h)" = 60 ] || fail 'wrong hourly count'
compose stop uye-mail >/dev/null 2>&1
compose run --rm -T --no-deps --entrypoint python3 uye-mail -c 'import json, os, time
path = "/var/lib/uye-mail/guard/accepted.json"
json.dump([[time.time() - 90000, 100], [time.time() - 7200, 279]], open(path, "w"))' >/dev/null 2>&1
start uye-mail
accepted a@example.net
refused 450 'recipient 281 within a day' a@example.net
[ "$(metric uye_mail_accepted_recipients_24h)" = 280 ] || fail 'wrong daily count'

step 'secrets and personal data'
until_true 40 'everything was delivered' drained
logs >> "$tmp/first.log"
if grep -vE 'from=<no-reply@uye\.rocks>|message-id=<|queued as <' "$tmp/first.log" | grep '@'; then fail 'an address is in the log'; fi
for word in "$login" "$key" "${key:9:64}" person someone example.com example.net "$(printf '\0%s\0%s' "$login" "$key" | base64 | tr -d '\n')"; do
  if grep -vE 'message-id=<' "$tmp/first.log" | grep -F -- "$word"; then fail "the log contains '$word'"; fi
done
grep -q 'to=<hidden>.*status=sent' "$tmp/first.log" || fail 'deliveries are not logged'
ok 'no recipient, foreign sender, login or key in the log'
docker inspect "$relay" > "$tmp/inspect"
docker exec "$relay" sh -c 'cat /proc/[0-9]*/environ /proc/[0-9]*/cmdline' > "$tmp/processes" 2>/dev/null || true
docker exec "$relay" sh -c 'cat /etc/postfix/*.cf' > "$tmp/config"
[ -s "$tmp/processes" ] || fail 'cannot read the processes'
for word in "$login" "$key"; do
  if grep -qaF -- "$word" "$tmp/inspect" "$tmp/processes" "$tmp/config"; then fail 'a credential left its file'; fi
done
ok 'no login or key in the environment, arguments or generated config'

step 'stop'
SECONDS=0
compose stop uye-mail >/dev/null 2>&1
[ "$SECONDS" -lt 9 ] || fail 'the relay had to be killed'
ok "stops on SIGTERM in $SECONDS s"

echo
echo 'stack checks passed'
