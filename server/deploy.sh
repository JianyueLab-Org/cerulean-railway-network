#!/bin/sh
set -eu
cd "$(dirname "$0")"
umask 077
export CRN_BIND="${CRN_BIND:-127.0.0.1}"
export CRN_PUBLISH="${CRN_PUBLISH:-28443}"
case "$CRN_PUBLISH" in *[!0-9]*|0*|??????*|'') echo 'Invalid CRN_PUBLISH' >&2; exit 1;; esac
if [ "$CRN_PUBLISH" -lt 1024 ] || [ "$CRN_PUBLISH" -gt 65535 ]; then
    echo 'Use a port between 1024 and 65535' >&2
    exit 1
fi
test -s release/scene.json || { echo 'Missing release/scene.json' >&2; exit 1; }
test -s release/playtest-v2.tsv || { echo 'Missing release/playtest-v2.tsv' >&2; exit 1; }
compose() { docker compose -f compose.host.yaml "$@"; }
mkdir -p .host
chmod 700 .host
for file in db-user db-root invite; do
    if [ ! -e ".host/$file" ]; then
        value=$(openssl rand -hex 24)
        printf '%s' "$value" | tr -d '\r\n' > ".host/$file"
        unset value
    fi
    test "$(wc -c < ".host/$file")" -eq 48 || { echo "Unexpected $file format; retain existing secrets and volume" >&2; exit 1; }
done
if [ ! -e .host/dev.pfx ] && [ ! -e .host/server.cer ]; then
    tmp=$(mktemp -d .host/tls.XXXXXX)
    trap 'rm -f "$tmp/key.pem" "$tmp/cert.pem"; rmdir "$tmp"' EXIT
    openssl req -new -x509 -newkey rsa:3072 -sha256 -nodes -days 90 -subj '/CN=CRN playtest' \
        -addext 'subjectAltName=IP:127.0.0.1,DNS:localhost' -keyout "$tmp/key.pem" -out "$tmp/cert.pem"
    openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -passout pass: -out .host/dev.pfx
    openssl x509 -in "$tmp/cert.pem" -outform DER -out .host/server.cer
fi
test -s .host/dev.pfx && test -s .host/server.cer
openssl x509 -in .host/server.cer -inform DER -checkend 0 -noout
chmod 444 .host/db-user .host/db-root .host/invite .host/dev.pfx .host/server.cer
compose build api
compose up -d --wait db
compose cp db:/var/lib/mysql/ca.pem .host/mysql-ca.new
mv -f .host/mysql-ca.new .host/mysql-ca.pem
chmod 444 .host/mysql-ca.pem
compose up -d --wait --no-build api
compose ps
echo "WSS $CRN_BIND:$CRN_PUBLISH/crn. Share only .host/server.cer and the invitation separately."