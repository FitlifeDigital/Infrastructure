#!/bin/sh
set -eu

CERT_DIR="/etc/nginx/certs"
mkdir -p "$CERT_DIR"

if [ ! -f "$CERT_DIR/fullchain.pem" ] || [ ! -f "$CERT_DIR/privkey.pem" ]; then
  DOMAIN="${TLS_DOMAIN:-fitlife-digital.local}"
  echo "[Nginx TLS] Genererer TLS-certifikat for CN=${DOMAIN} (brug Let's Encrypt i ./certs på Azure FQDN)..."
  openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
    -keyout "$CERT_DIR/privkey.pem" \
    -out "$CERT_DIR/fullchain.pem" \
    -subj "/C=DK/ST=Midtjylland/L=Aarhus/O=FitLife Digital/CN=${DOMAIN}" \
    -addext "subjectAltName=DNS:${DOMAIN},DNS:localhost,IP:127.0.0.1" >/dev/null 2>&1
fi

exec nginx -g "daemon off;"
