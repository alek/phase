#!/bin/zsh
# Publishes site/ (landing page + build/dist downloads) to phase.bleep.live.
# Usage: scripts/deploy-site.sh [--build]   (--build rebuilds the app bundles first)
# First deploy only: afterwards run `sudo bash ~/setup-phase-site.sh` on the server once.
set -euo pipefail
cd "$(dirname "$0")/.."

HOST=alek@142.0.201.68
ROOT=/usr/share/nginx/bleep.live/phase

[[ "${1:-}" == "--build" ]] && scripts/build-app.sh --dist
mkdir -p site/download
rsync -a --delete build/dist/ site/download/

if ssh "${HOST}" "test -w $ROOT"; then
  rsync -avz --delete --chmod=D755,F644 --exclude '.DS_Store' site/ "${HOST}:$ROOT/"
  echo "Deployed to https://phase.bleep.live"
else
  rsync -avz --delete --exclude '.DS_Store' site/ "${HOST}:phase-site/"
  scp -q scripts/server/setup-phase-site.sh "${HOST}:setup-phase-site.sh"
  echo "Uploaded. The site isn't set up yet; on the server run once:"
  echo "  sudo bash ~/setup-phase-site.sh"
fi
