#!/bin/sh
# phase installer: picks the right build for this Mac, verifies it, installs it and opens it.
#
#   curl -fsSL https://phase.bleep.live/install.sh | sh
#
# Options (environment): PHASE_DIR=<folder> installs elsewhere, PHASE_NO_OPEN=1 skips launching.
# Everything runs inside main(), so a partly downloaded script does nothing.

main() {
  set -eu
  BASE=${PHASE_BASE:-https://phase.bleep.live/download}
  T=${TMPDIR:-/tmp}; TMP=$(mktemp -d "${T%/}/phase-install.XXXXXX")
  trap 'rm -rf "$TMP"; printf "\033[?25h"' EXIT INT TERM

  # --- look -----------------------------------------------------------------------------
  if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    O=$(printf '\033[38;2;242;85;10m'); D=$(printf '\033[38;5;245m'); B=$(printf '\033[1m')
    G=$(printf '\033[38;2;120;200;120m'); R=$(printf '\033[0m'); TTY=1
  else
    O=""; D=""; B=""; G=""; R=""; TTY=0
  fi
  step() { printf "  ${O}▸${R} %-11s %s\n" "$1" "$2"; }
  ok() { printf "  ${G}✓${R} %-11s %s\n" "$1" "$2"; }
  fail() { printf "\n  ${O}✕${R} %s\n\n" "$1" >&2; exit 1; }

  printf "\n"
  printf "  ${O}█▀█ █ █ ▄▀█ █▀ █▀▀${R}\n"
  printf "  ${O}█▀▀ █▀█ █▀█ ▄█ ██▄${R}   ${B}synth studio for the mac${R}\n"
  printf "  ${D}▁▂▄▆▇▆▄▂▁▂▄▆▇▆▄▂▁▂${R}   ${D}installer · phase.bleep.live${R}\n\n"

  # --- this mac -------------------------------------------------------------------------
  [ "$(uname -s)" = "Darwin" ] || fail "phase is a Mac app. This looks like $(uname -s)."
  OSV=$(sw_vers -productVersion)
  MAJOR=${OSV%%.*}
  case "$(uname -m)" in arm64) CHIP="Apple silicon" ;; *) CHIP="Intel" ;; esac
  # Rosetta reports x86_64; ask the hardware.
  [ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" = "1" ] && CHIP="Apple silicon"
  NAME=$(osname "$MAJOR")
  step "mac" "macOS ${OSV} ${NAME} · ${CHIP}"

  # --- which build ----------------------------------------------------------------------
  curl -fsSL "$BASE/SHA256SUMS" -o "$TMP/SUMS" || fail "Couldn't reach phase.bleep.live. Check your connection."
  if [ "$MAJOR" -ge 15 ]; then
    FILE=$(grep -Eo 'Phase-[0-9.]+\.zip' "$TMP/SUMS" | head -1); BUILD="macOS 15+"
  elif [ "$MAJOR" -ge 12 ]; then
    FILE=$(grep -Eo 'Phase-[0-9.]+-macOS12\.zip' "$TMP/SUMS" | head -1); BUILD="macOS 12–14"
  else
    fail "phase needs macOS 12 Monterey or later (this Mac runs ${OSV})."
  fi
  [ -n "$FILE" ] || fail "No build listed on the server. Try again in a minute."
  VERSION=$(printf '%s' "$FILE" | sed -E 's/Phase-([0-9.]+[0-9]).*/\1/')
  step "build" "phase ${B}${VERSION}${R} for ${BUILD} ${D}(universal)${R}"

  # --- download -------------------------------------------------------------------------
  SIZE=$(curl -fsSIL "$BASE/$FILE" | tr -d '\r' | awk 'tolower($1)=="content-length:"{n=$2} END{print n+0}')
  curl -fsSL "$BASE/$FILE" -o "$TMP/$FILE" &
  PID=$!
  if [ "$TTY" = 1 ] && [ "$SIZE" -gt 0 ]; then
    printf '\033[?25l'
    while kill -0 "$PID" 2>/dev/null; do bar "$TMP/$FILE" "$SIZE"; sleep 0.08; done
    bar "$TMP/$FILE" "$SIZE"; printf '\r\033[2K\033[?25h'
  fi
  wait "$PID" || fail "The download failed. Try again."
  ok "download" "$FILE ${D}$(mb "$(wc -c < "$TMP/$FILE")")${R}"

  # --- verify ---------------------------------------------------------------------------
  WANT=$(grep " $FILE\$" "$TMP/SUMS" | awk '{print $1}')
  GOT=$(shasum -a 256 "$TMP/$FILE" | awk '{print $1}')
  [ -n "$WANT" ] && [ "$WANT" = "$GOT" ] || fail "Checksum mismatch: the download is damaged or was altered. Nothing was installed."
  ok "verified" "sha-256 ${D}$(printf '%s' "$GOT" | cut -c1-16)…${R}"

  # --- install --------------------------------------------------------------------------
  DIR=${PHASE_DIR:-/Applications}
  if [ -z "${PHASE_DIR:-}" ] && ! [ -w /Applications ]; then DIR="$HOME/Applications"; fi
  mkdir -p "$DIR"
  ditto -x -k "$TMP/$FILE" "$TMP/app" || fail "Couldn't unpack the download."
  [ -d "$TMP/app/Phase.app" ] || fail "The download didn't contain Phase.app."
  if pgrep -xq Phase; then
    printf "  ${O}!${R} %-11s %s" "running" "phase is open. Quit it to update? [y/N] "
    ANSWER=n
    if [ -r /dev/tty ]; then read -r ANSWER < /dev/tty || ANSWER=n; else printf "\n"; fi
    case "$ANSWER" in
      y|Y|yes) osascript -e 'tell application "Phase" to quit' >/dev/null 2>&1 || true
               i=0; while pgrep -xq Phase && [ $i -lt 50 ]; do sleep 0.2; i=$((i+1)); done
               pgrep -xq Phase && fail "phase is still open (unsaved changes?). Quit it and run the installer again." ;;
      *) fail "Left the running copy alone. Quit phase and run the installer again." ;;
    esac
  fi
  [ -e "$DIR/Phase.app" ] && { rm -rf "$DIR/Phase.app.old"; mv "$DIR/Phase.app" "$DIR/Phase.app.old"; }
  mv "$TMP/app/Phase.app" "$DIR/Phase.app" || fail "Couldn't write to $DIR."
  rm -rf "$DIR/Phase.app.old"
  # Downloaded with curl, so macOS hasn't flagged it; clear the flag anyway in case of an old copy.
  xattr -dr com.apple.quarantine "$DIR/Phase.app" 2>/dev/null || true
  ok "installed" "$DIR/Phase.app"

  # --- open -----------------------------------------------------------------------------
  if [ -z "${PHASE_NO_OPEN:-}" ]; then
    open "$DIR/Phase.app" && ok "opened" "press ${B}space${R} to play the demo song"
  fi
  printf "\n  ${D}update any time by running the same command · agent server: http://127.0.0.1:7341/mcp${R}\n\n"
}

osname() {
  case "$1" in
    12) echo "Monterey" ;; 13) echo "Ventura" ;; 14) echo "Sonoma" ;; 15) echo "Sequoia" ;; 26) echo "Tahoe" ;; *) echo "" ;;
  esac
}

mb() { awk -v b="$1" 'BEGIN{printf "%.1f MB", b/1048576}'; }

# Draws a 28-cell progress bar for the file being downloaded.
bar() {
  have=0; [ -f "$1" ] && have=$(wc -c < "$1")
  awk -v h="$have" -v t="$2" -v o="$O" -v d="$D" -v r="$R" 'BEGIN{
    p = t > 0 ? h / t : 0; if (p > 1) p = 1; w = 28; f = int(p * w + 0.5)
    s = ""; for (i = 0; i < w; i++) s = s (i < f ? o "█" r : d "░" r)
    printf "\r  %s▸%s %-11s %s %s%3d%%%s %s%.1f / %.1f MB%s", o, r, "download", s, "", p * 100, "", d, h/1048576, t/1048576, r
  }'
}

main "$@"
