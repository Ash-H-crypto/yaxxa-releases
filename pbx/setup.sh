#!/usr/bin/env bash
# Puts the PBX on a client's own server, with the install code Yaxxa gave them (docs/adr/0055).
# Every release publishes this file; the client runs one command as root:
#
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/Ash-H-crypto/yaxxa-releases/main/pbx/setup.sh)" setup
#
#   It asks for the code. '--code YP-…' gives it too, but others on the server can read that.
#
#   --email you@example.com      who runs it; asked for when left out
#   --domain pbx.example.com     leads here already. Left out, the server gets an address made of its own
#   --address 203.0.113.10       its public address, when it is behind a router and has no domain yet
#   --with ID [--witness]        another server of an installation that has one: 'pair.sh more' there
#                                shows this command. It then waits for pair.sh
#
# It can be run again: what is there already stays.
set -euo pipefail
umask 077
export PBX_DIR="${PBX_DIR:-/opt/pbx}"
CENTRE="${PBX_CENTRE_URL:-https://pbx-stg.yaxxacx.com}"
# The code goes nowhere it can be read on the way; only a test has a centre of its own.
[[ "$CENTRE" = https://* ]] || [ -n "${PBX_RELEASE_KEY:-}" ] || { echo "The centre's address must begin with https://." >&2; exit 1; }
CODE=""; EMAIL=""; DOMAIN=""; ADDRESS=""; WITH=""; WITNESS=no
stop() { echo; echo "Stopped: $*" >&2; exit 1; }
say() { echo "- $*"; }
[ "${1:-}" != setup ] || shift
while [ $# -gt 0 ]; do
  case "$1" in
    --witness) WITNESS=yes; shift; continue ;;
    --code | --email | --domain | --address | --with) [ -n "${2:-}" ] || stop "$1 needs a value." ;;
    *) stop "$1 is not known here. Example: --code YP-…  --email you@example.com --domain pbx.example.com" ;;
  esac
  case "$1" in
    --code) CODE="$2" ;; --email) EMAIL="$2" ;; --domain) DOMAIN="${2,,}" ;; --address) ADDRESS="$2" ;; --with) WITH="$2" ;;
  esac
  shift 2
done
ENV="$PBX_DIR/compose/.env"
setting() { [ ! -f "$ENV" ] || sed -n "s/^$1=//p" "$ENV" | tail -1; }
[ "$(id -u)" = 0 ] || stop "run it as root, with sudo."
CODE="${CODE:-$(setting PBX_INSTALL_CODE)}"
[ -n "$CODE" ] || { [ -r /dev/tty ] && read -rsp "Install code, as Yaxxa gave it (YP-…; it is not shown): " CODE < /dev/tty && echo >&2; } 2>/dev/tty || true
[[ "$CODE" =~ ^YP-[A-Z0-9-]+$ ]] || stop "the install code is missing: YP-…, as Yaxxa gave it."
[ "$WITNESS" = no ] || [ -n "$WITH" ] || stop "a witness is added to an installation that is there: run 'pair.sh more' on its server."
[ -z "$WITH" ] || [[ "$WITH" =~ ^[0-9a-f]{32}$ ]] || stop "what follows --with is not what 'pair.sh more' showed."

echo "This server"
# shellcheck source=/dev/null
. /etc/os-release
[ "${ID:-}" = debian ] && [ "${VERSION_ID:-0}" -ge 13 ] || stop "the PBX runs on Debian 13; this is ${PRETTY_NAME:-something else}."
[ "$(dpkg --print-architecture)" = amd64 ] || stop "it needs an Intel or AMD processor (amd64)."
for f in sse4_2 popcnt; do
  grep -qw "$f" /proc/cpuinfo || stop "its processor type lacks $f. On a virtual server, set the type to 'host' or x86-64-v3."
done
memory=$(($(sed -n 's/^MemTotal: *\([0-9]*\) kB/\1/p' /proc/meminfo) / 1000000))
disk=$(($(df --output=avail -k /var/lib | tail -1) / 1000000))
if [ $WITNESS = yes ]; then least=1; room=10; else least=7; room=40; fi
[ "$memory" -ge "$least" ] || stop "it has $memory GB of memory; $((least + 1)) GB is the least."
[ "$disk" -ge "$room" ] || [ -n "$(setting PBX_VERSION)" ] || stop "it has $disk GB of free disk; $room GB is the least."
say "Debian $VERSION_ID, $(nproc) processors, $memory GB of memory, $disk GB of free disk"

echo "What it needs"
missing=(); for c in curl jq openssl; do command -v $c >/dev/null || missing+=($c); done
if [ ${#missing[@]} -gt 0 ]; then apt-get update -qq && apt-get install -yqq ca-certificates "${missing[@]}" >/dev/null || stop "${missing[*]} could not be installed."; fi
if ! docker compose version >/dev/null 2>&1; then
  ! command -v docker >/dev/null || stop "docker is here without its compose part. Install docker-compose-plugin from download.docker.com and run this again."
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc && chmod 644 /etc/apt/keyrings/docker.asc
  echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian $VERSION_CODENAME stable" > /etc/apt/sources.list.d/docker.list
  chmod 644 /etc/apt/sources.list.d/docker.list
  apt-get update -qq && apt-get install -yqq docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin >/dev/null || stop "Docker could not be installed."
  systemctl enable --now docker >/dev/null 2>&1
fi
docker info >/dev/null 2>&1 || stop "Docker is installed but does not run."
say "Docker $(docker version --format '{{.Server.Version}}')"

if [ $WITNESS = no ]; then
  DOMAIN="${DOMAIN:-$(setting PBX_HOST)}"
  private() { [[ "$1" =~ ^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.) ]]; }
  leads="$([ -z "$DOMAIN" ] || getent ahostsv4 "$DOMAIN" | awk '{print $1; exit}' || true)"
  own="$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -1)"
  ADDRESS="${ADDRESS:-$(setting PUBLIC_IP)}"
  if [ -z "$ADDRESS" ]; then
    if [ -n "$own" ] && ! private "$own"; then ADDRESS="$own"; else ADDRESS="$leads"; fi
  fi
  [[ "$ADDRESS" =~ ^[0-9]+(\.[0-9]+){3}$ ]] || stop "this server is behind a router (${own:-no address of its own}). Say what its public address is: --address 203.0.113.10"
  if [ -n "$DOMAIN" ]; then
    # Of several servers behind one name, each is only one of its addresses.
    [ -n "$WITH" ] || getent ahostsv4 "$DOMAIN" | awk '{print $1}' | grep -qxF "$ADDRESS" ||
      stop "$DOMAIN leads to ${leads:-nowhere}, not to $ADDRESS. Set that in its DNS and run this again, or leave --domain out for now."
  else DOMAIN="${ADDRESS//./-}.sslip.io"; fi
  if [ -z "$WITH" ] && [ -z "$EMAIL" ] && [ "$(setting PBX_VERSION)" != "" ] && [ "$(setting PBX_VERSION)" != none ]; then :
  elif [ -z "$WITH" ]; then
    [ -n "$EMAIL" ] || { [ -r /dev/tty ] && read -rp "Email address of the person who will run the PBX: " EMAIL < /dev/tty; } || true
    [[ "$EMAIL" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]] || stop "that is not an email address: --email you@example.com"
  fi
else DOMAIN="${DOMAIN:-witness.invalid}"; fi

echo "The install code"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
# Kept before it is told: the code belongs to this name from then on, also when what follows fails.
NAME="$PBX_DIR/install-server"
SERVER="$(setting PBX_INSTALL_SERVER)"; SERVER="${SERVER:-${WITH:-$(cat "$NAME" 2>/dev/null || true)}}"
if [ -z "$SERVER" ]; then
  SERVER="$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  mkdir -p "$PBX_DIR"; echo "$SERVER" > "$NAME"; sync "$NAME"
fi
status="$(CODE="$CODE" jq -n --arg server "$SERVER" --arg hostname "$(hostname)" '{code: env.CODE, server: $server, hostname: $hostname, version: "none"}' |
  curl -sS --max-time 30 -H 'content-type: application/json' -d @- -o "$WORK/answer.json" -w '%{http_code}' "$CENTRE/api/v1/installations/check-in")" ||
  stop "Yaxxa's server ($CENTRE) cannot be reached from here."
case "$status" in
  200) ;;
  401) stop "Yaxxa does not know this install code. Check that it was copied whole." ;;
  409) stop "this code already belongs to another server. For a new server in its place, ask Yaxxa to release it; for a second one beside it, run 'pair.sh more' on the first." ;;
  429) stop "too many tries. Wait a few minutes." ;;
  *) stop "Yaxxa's server answered $status. Try again in a few minutes." ;;
esac
[ "$(jq -r .status "$WORK/answer.json")" = ACTIVE ] || stop "$(jq -r '.message // "this installation is not active. Speak to Yaxxa."' "$WORK/answer.json")"
say "For $(jq -r .name "$WORK/answer.json")"

echo "The release"
# The same key as bin/release-key.pem, which the release's build checks.
cat > "$WORK/key.pem" <<'KEY'
-----BEGIN PUBLIC KEY-----
MCowBQYDK2VwAyEAtLh6/fi1YWZSkc+L2bg22I3A7InI8DyQicPlbH3hxW0=
-----END PUBLIC KEY-----
KEY
[ -z "${PBX_RELEASE_KEY:-}" ] || cp "$PBX_RELEASE_KEY" "$WORK/key.pem"
code="$(curl -sSL --max-time 30 -o "$WORK/manifest.json" -w '%{http_code}' "$(jq -r .releaseUrl "$WORK/answer.json")")" || stop "the release cannot be reached."
[ "$code" != 404 ] || stop "Yaxxa has not released a version for clients yet."
[ "$code" = 200 ] || stop "the release answered $code. Try again in a few minutes."
jq -ej .payload "$WORK/manifest.json" > "$WORK/payload" && jq -er .signature "$WORK/manifest.json" | base64 -d > "$WORK/signature" || stop "the release cannot be read."
openssl pkeyutl -verify -pubin -inkey "$WORK/key.pem" -rawin -in "$WORK/payload" -sigfile "$WORK/signature" >/dev/null 2>&1 || stop "the release is not signed by Yaxxa."
bundle="$(jq -er '.imagePrefix + "/bundle@" + .images.bundle' "$WORK/payload")"
if [ "$(jq -r '.images.server // empty' "$WORK/answer.json")" ]; then
  jq -r .images.token "$WORK/answer.json" | docker --config "$WORK/docker" login "$(jq -r .images.server "$WORK/answer.json")" -u "$(jq -r .images.user "$WORK/answer.json")" --password-stdin >/dev/null 2>&1 ||
    stop "Yaxxa's store of releases did not let us in. Try again in a few minutes."
fi
docker --config "$WORK/docker" pull -q "$bundle" >/dev/null || stop "the release cannot be fetched."
id="$(docker create "$bundle" none)"; docker cp -q "$id:/bundle" "$WORK/bundle"; docker rm "$id" >/dev/null
if [ ! -x "$PBX_DIR/bin/update.sh" ]; then
  mkdir -p "$PBX_DIR/bin" "$PBX_DIR/compose"
  cp -a "$WORK/bundle/bin/." "$PBX_DIR/bin/"; cp -a "$WORK/bundle/compose/." "$PBX_DIR/compose/"
fi
say "Version $(jq -r .version "$WORK/payload"), signed by Yaxxa"

# The settings, before anything runs by itself.
touch "$ENV"; chmod 600 "$ENV"
keep() { grep -q "^$1=" "$ENV" || printf '%s=%s\n' "$1" "$2" >> "$ENV"; }
keep PBX_CENTRE_URL "$CENTRE"
keep PBX_INSTALL_CODE "$CODE"
keep PBX_INSTALL_SERVER "$SERVER"
rm -f "$NAME"
keep PBX_LICENCE_KEY "$(jq -r .licenceKey "$WORK/answer.json")"
keep PBX_RELEASE_URL "$(jq -r .releaseUrl "$WORK/answer.json")"
[ -z "$WITH" ] || keep PBX_JOINS 1
kind=production; [ $WITNESS = no ] || kind=witness
PUBLIC_IP="$ADDRESS" "$PBX_DIR/bin/install.sh" "$DOMAIN" "$kind" >/dev/null
# A firewall of the server's own is told; one in front of it is the client's.
if command -v ufw >/dev/null && ufw status | grep -q '^Status: active'; then
  if [ $WITNESS = no ]; then for port in 80/tcp 443/tcp 443/udp 5060 5061/tcp 16384:20383/udp; do ufw allow "$port" >/dev/null; done; fi
  [ -z "$WITH" ] || ufw allow 51820/udp >/dev/null
fi
if [ -n "$WITH" ]; then
  echo; echo "Ready. Next, on this server: $PBX_DIR/bin/pair.sh key ${ADDRESS:-<its public address>}"
  echo "What follows is at the top of $PBX_DIR/bin/pair.sh."
  exit 0
fi

echo "Starting (about five minutes)"
"$PBX_DIR/bin/update.sh"
[ -z "$EMAIL" ] || "$PBX_DIR/bin/first-admin.sh" "$EMAIL" "${EMAIL%%@*}"
cat <<END

The PBX is at https://$DOMAIN

Behind a firewall or router? These must reach this server:
  80 and 443 TCP        the website and its certificate, and calls in a browser
  5060 UDP and TCP, 5061 TCP   phones and carriers
  16384 to 20383 UDP    the sound of calls

$ENV holds every secret of this server. Keep a copy of it somewhere safe,
apart from the backups: without it, a backup cannot be used.
END
