#!/bin/bash
# One-time setup of phase.bleep.live. Run on the server as root: sudo bash ~/setup-phase-site.sh
# Later content updates need no sudo: scripts/deploy-site.sh rsyncs straight into $ROOT (owned by alek).
set -e

DOMAIN=phase.bleep.live
ROOT=/usr/share/nginx/bleep.live/phase
SRC=/home/alek/phase-site
AVAIL=/etc/nginx/sites-available/$DOMAIN
ENABLED=/etc/nginx/sites-enabled/$DOMAIN

[ -f "$SRC/index.html" ] || { echo "missing $SRC/index.html"; exit 1; }

echo "==> webroot $ROOT"
mkdir -p "$ROOT"
cp -r "$SRC"/. "$ROOT"/
chown -R alek:alek /usr/share/nginx/bleep.live
find "$ROOT" -type d -exec chmod 755 {} + ; find "$ROOT" -type f -exec chmod 644 {} +

echo "==> nginx config"
cat > "$AVAIL" <<'CONF'
server {
    listen 80;
    listen [::]:80;
    server_name phase.bleep.live;

    root /usr/share/nginx/bleep.live/phase;
    index index.html;

    gzip on;
    gzip_types text/css application/javascript application/json image/svg+xml;
    gzip_min_length 1024;

    location / {
        add_header Cache-Control "no-cache";
        try_files $uri $uri/ =404;
    }

    location /img/ {
        add_header Cache-Control "public, max-age=86400";
    }

    location /download/ {
        types {
            application/x-apple-diskimage dmg;
            application/zip zip;
            text/plain SHA256SUMS;
        }
        default_type text/plain;
        add_header Cache-Control "no-cache";
    }
}
CONF

ln -sfn "$AVAIL" "$ENABLED"

echo "==> test + reload"
nginx -t
service nginx reload

echo "==> certificate"
certbot --nginx -d "$DOMAIN" --non-interactive --agree-tos \
        --register-unsafely-without-email --redirect || {
  echo "!! certbot failed - site is live over HTTP only; see /var/log/letsencrypt/"
  exit 0
}

nginx -t && service nginx reload
echo "==> done: https://$DOMAIN"
