#!/usr/bin/env bash
#
# ISP Management Solution — bootstrap installer
# Downloads the package from GitHub, extracts the password-protected .rar into a
# temporary folder, runs the installer, then deletes the temporary folder.
#
# Run it ON THE ISP SERVER (the Ubuntu machine), as root:
#
#     curl -fsSL https://raw.githubusercontent.com/OWNER/REPO/main/install-ispdash.sh | sudo bash
#
#   or download it first, then run:
#
#     sudo bash install-ispdash.sh
#
# Pass options to the installer with INSTALL_ARGS (port / folder / service name):
#
#     curl -fsSL .../install-ispdash.sh | sudo INSTALL_ARGS="8080 /opt/ispdash" bash
#
set -euo pipefail

# ============================ settings ============================
# Your GitHub repository that holds the release. CHANGE THIS.
REPO="${REPO:-dcfiberinet/ispmansol}"

# Leave PKG_URL empty to auto-pick the newest .rar from the repo's latest release.
# Or set it to a direct .rar link (a release asset, or a raw file in the repo):
#   https://github.com/OWNER/REPO/releases/latest/download/ispdash.rar
#   https://raw.githubusercontent.com/OWNER/REPO/main/ispdash.rar
PKG_URL="${PKG_URL:-}"

# Only needed if the repo is PRIVATE: a GitHub token with read access.
GITHUB_TOKEN="${GITHUB_TOKEN:-}"

# Passed straight to install.sh (e.g. "8080 /opt/ispdash ispdash"). Empty = defaults.
INSTALL_ARGS="${INSTALL_ARGS:-}"

# You can also set the password ahead of time with RAR_PASSWORD=... (otherwise you are asked).
# ==================================================================

say(){ printf '\n\033[1;36m==>\033[0m %s\n' "$*"; }
die(){ printf '\n\033[1;31mError:\033[0m %s\n' "$*" >&2; exit 1; }
# ask "Question" "default"  ->  prints the answer (the default when Enter is pressed or there is no terminal)
ask(){
  local ans=""
  if [ "${HAS_TTY:-0}" -eq 1 ]; then
    printf '%s [%s]: ' "$1" "$2" >/dev/tty
    read -r ans </dev/tty || ans=""
  fi
  printf '%s' "${ans:-$2}"
}

[ "$(id -u)" -eq 0 ] || die "Please run as root, e.g.  sudo bash $0   (or  curl ... | sudo bash )"

# is there a real terminal to ask questions on? (works even when piped from curl)
if ( exec 3<>/dev/tty ) 2>/dev/null; then HAS_TTY=1; else HAS_TTY=0; fi

AUTH=()
[ -n "$GITHUB_TOKEN" ] && AUTH=(-H "Authorization: Bearer $GITHUB_TOKEN")

# ---- temporary folder, always wiped on exit (success or failure) ----
TMP="$(mktemp -d /tmp/ispman-pkg.XXXXXX)"
cleanup(){
  local rc=$?
  rm -rf -- "$TMP"
  if [ "$rc" -ne 0 ]; then
    printf '\n\033[1;31mStopped before finishing.\033[0m Temporary files were deleted. You can run this again.\n' >&2
  fi
}
trap cleanup EXIT

# ---- make sure a downloader is present ----
if command -v curl >/dev/null 2>&1; then DL=curl
elif command -v wget >/dev/null 2>&1; then DL=wget
else
  say "Installing curl"
  if command -v apt-get >/dev/null 2>&1; then apt-get update -y && apt-get install -y curl
  else die "Please install curl or wget first."; fi
  DL=curl
fi

# ---- make sure we can open .rar files ----
have_rar(){ command -v unrar >/dev/null 2>&1 || command -v 7zz >/dev/null 2>&1 || command -v 7z >/dev/null 2>&1; }
if ! have_rar; then
  say "Installing RAR support (the package is a password-protected .rar)"
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -y
    apt-get install -y unrar \
      || { command -v add-apt-repository >/dev/null 2>&1 && add-apt-repository -y multiverse && apt-get update -y && apt-get install -y unrar; } \
      || apt-get install -y 7zip-rar || apt-get install -y p7zip-rar || apt-get install -y p7zip-full || true
  elif command -v dnf >/dev/null 2>&1; then dnf install -y unrar || dnf install -y p7zip p7zip-plugins || true
  elif command -v yum >/dev/null 2>&1; then yum install -y unrar || yum install -y p7zip p7zip-plugins || true
  elif command -v zypper >/dev/null 2>&1; then zypper --non-interactive install unrar || zypper --non-interactive install 7zip || true
  elif command -v pacman >/dev/null 2>&1; then pacman -Sy --noconfirm unrar || pacman -S --noconfirm p7zip || true
  fi
  have_rar || die "Could not install a RAR tool (unrar or 7z). Install one by hand and run again."
fi

# ---- work out the download URL ----
if [ -z "$PKG_URL" ]; then
  [ "$REPO" != "OWNER/REPO" ] || die "Edit REPO at the top of this script (set it to your-user/your-repo), or set PKG_URL."
  say "Finding the newest package in the latest release of $REPO"
  api="https://api.github.com/repos/$REPO/releases/latest"
  PKG_URL="$(curl -fsSL "${AUTH[@]}" -H 'Accept: application/vnd.github+json' "$api" 2>/dev/null \
            | grep -o '"browser_download_url"[[:space:]]*:[[:space:]]*"[^"]*\.rar"' | head -1 \
            | sed 's/.*"\(https\?:\/\/[^"]*\)"$/\1/' || true)"
  [ -n "$PKG_URL" ] || die "No .rar asset found in the latest release of $REPO (check the repo name, the release, and GITHUB_TOKEN if it is private)."
fi

# ---- download ----
say "Downloading the package"
PKG="$TMP/package.rar"
if [ "$DL" = curl ]; then
  curl -fL "${AUTH[@]}" -o "$PKG" "$PKG_URL" || die "Download failed. Check PKG_URL (and GITHUB_TOKEN if the repo is private)."
else
  WA=(); [ -n "$GITHUB_TOKEN" ] && WA=(--header="Authorization: Bearer $GITHUB_TOKEN")
  wget -q "${WA[@]}" -O "$PKG" "$PKG_URL" || die "Download failed. Check PKG_URL."
fi

# ---- sanity: is it really a .rar? ----
magic="$(head -c4 "$PKG" 2>/dev/null || true)"
if [ "$magic" != "Rar!" ]; then
  if head -c2 "$PKG" 2>/dev/null | grep -q 'PK'; then
    die "That file is a .zip, not a password-protected .rar. Point PKG_URL at the .rar package."
  fi
  die "The downloaded file is not a .rar package (wrong URL, a private repo without a token, or a changed asset name)."
fi
say "Downloaded $(( $(wc -c < "$PKG") / 1024 )) KB"

# ---- ask for the password and extract (up to 3 tries) ----
EXD="$TMP/files"; mkdir -p "$EXD"
got=0
for try in 1 2 3; do
  if [ -n "${RAR_PASSWORD:-}" ] && [ "$try" -eq 1 ]; then
    PW="$RAR_PASSWORD"
  elif [ "$HAS_TTY" -eq 1 ]; then
    printf '\nEnter the package password: ' >/dev/tty
    read -rs PW </dev/tty
    printf '\n' >/dev/tty
  else
    die "No terminal to read the password from. Re-run with RAR_PASSWORD=yourpassword set, or download the script first and run it directly (not through a pipe)."
  fi
  [ -n "$PW" ] || { [ "$HAS_TTY" -eq 1 ] && printf 'No password entered.\n' > /dev/tty; continue; }

  say "Extracting"
  rm -rf "${EXD:?}/"* 2>/dev/null || true
  if command -v unrar >/dev/null 2>&1; then
    unrar x -y -o+ -p"$PW" -inul "$PKG" "$EXD/" >/dev/null 2>&1 || true
  else
    SZ="$(command -v 7zz || command -v 7z)"
    "$SZ" x -y -p"$PW" -o"$EXD" "$PKG" >/dev/null 2>&1 || true
  fi

  # A correct password extracts files; a wrong one extracts nothing. (install.sh may be inside an inner .zip,
  # so we check for ANY extracted file here, not install.sh specifically — that is unpacked below.)
  if [ -n "$(find "$EXD" -mindepth 1 -print -quit 2>/dev/null)" ]; then got=1; break; fi
  msg="That password did not work (attempt $try of 3)."
  if [ "$HAS_TTY" -eq 1 ]; then printf '%s\n' "$msg" >/dev/tty; else printf '%s\n' "$msg" >&2; fi
done
[ "$got" -eq 1 ] || die "Could not open the package — the password may be wrong, or the installed RAR tool cannot read this archive."
# clear the password from memory
PW=""; unset PW RAR_PASSWORD 2>/dev/null || true

# ---- if the files were wrapped in a .zip, unpack that too ----
if ! find "$EXD" -name install.sh -print -quit 2>/dev/null | grep -q .; then
  Z="$(find "$EXD" -name '*.zip' -print -quit 2>/dev/null || true)"
  if [ -n "$Z" ]; then
    say "The package contains a .zip — unpacking it"
    UZD="$EXD/_unzipped"; mkdir -p "$UZD"
    if command -v unzip >/dev/null 2>&1; then unzip -o -q "$Z" -d "$UZD"
    elif command -v 7z   >/dev/null 2>&1; then 7z  x -y -o"$UZD" "$Z" >/dev/null 2>&1 || true
    elif command -v 7zz  >/dev/null 2>&1; then 7zz x -y -o"$UZD" "$Z" >/dev/null 2>&1 || true
    elif command -v python3 >/dev/null 2>&1; then python3 -m zipfile -e "$Z" "$UZD" 2>/dev/null || true
    else
      command -v apt-get >/dev/null 2>&1 && apt-get install -y unzip >/dev/null 2>&1 && unzip -o -q "$Z" -d "$UZD" || true
    fi
  fi
fi

# ---- find install.sh, make it executable ----
INSTALL_SH="$(find "$EXD" -name install.sh | head -1)"
[ -n "$INSTALL_SH" ] || die "The package opened, but install.sh was not found inside it. The .rar should contain the ISPdash files (app.py, install.sh, ...) or the ISPdash .zip."
SRCDIR="$(dirname "$INSTALL_SH")"
say "Making the installer executable"
chmod +x "$INSTALL_SH"

# ---- installation options (user-defined; Enter accepts the default) ----
RUN_ENV=()
if [ -n "$INSTALL_ARGS" ]; then
  # caller passed options straight in (non-interactive) — use them as-is
  ARGS="$INSTALL_ARGS"
  [ -n "${HTTPS_NAME:-}" ] && RUN_ENV+=("HTTPS_NAME=$HTTPS_NAME")
  [ -n "${PORTAL_PORT:-}" ] && RUN_ENV+=("PORTAL_PORT=$PORTAL_PORT")
elif [ "$HAS_TTY" -eq 1 ]; then
  say "Installation options — press Enter to accept each default"
  PORT_IN="$(ask 'Dashboard port' '8080')"
  DIR_IN="$(ask 'Install folder' '/opt/ispdash')"
  SVC_IN="$(ask 'Service name (give a separate copy its own)' 'ispdash')"
  HNAME_IN="$(ask 'HTTPS name, e.g. dashboard.internal (blank = plain HTTP)' "${HTTPS_NAME:-}")"
  PPORT_IN="$(ask 'Customer portal port (0 turns it off)' "${PORTAL_PORT:-8090}")"
  ARGS="$PORT_IN $DIR_IN $SVC_IN"
  [ -n "$HNAME_IN" ] && RUN_ENV+=("HTTPS_NAME=$HNAME_IN")
  RUN_ENV+=("PORTAL_PORT=$PPORT_IN")
else
  # no terminal and no INSTALL_ARGS: fall back to install.sh defaults, but still honour any env vars set
  ARGS=""
  [ -n "${HTTPS_NAME:-}" ] && RUN_ENV+=("HTTPS_NAME=$HTTPS_NAME")
  [ -n "${PORTAL_PORT:-}" ] && RUN_ENV+=("PORTAL_PORT=$PORTAL_PORT")
fi

say "Running the installer"
( cd "$SRCDIR" && env "${RUN_ENV[@]}" ./install.sh $ARGS )

say "Finished. Cleaning up the temporary files."
# the EXIT trap removes $TMP
