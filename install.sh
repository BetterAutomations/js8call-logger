#!/bin/sh
# Offline install for js8call-logger.
#
# Copies the tree, unpacks the bundled JS8Call AppImage (no FUSE needed) and
# links the command. Nothing is downloaded.
#
#   ./install.sh                     -> /opt/js8call-logger, needs sudo
#   ./install.sh --prefix ~/.local   -> user-local, no sudo
#   ./install.sh --force             -> install even if another copy is on PATH
#
# One install per machine: it refuses to add a second copy that would shadow
# the first on PATH, because `js8call-logger` then silently means the older
# build. It never enables the systemd unit - that is `service install`.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
prefix=/opt
explicit_prefix=0
force=0
while [ $# -gt 0 ]; do
    case "$1" in
        --prefix) prefix=${2:?--prefix needs a directory}; explicit_prefix=1; shift 2 ;;
        --prefix=*) prefix=${1#--prefix=}; explicit_prefix=1; shift ;;
        --force) force=1; shift ;;
        -h|--help) sed -n '2,/^set -eu/p' "$0" | sed '$d'; exit 0 ;;
        --service) service_flag=1; shift ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
done
service_flag=${service_flag:-0}
dest=$prefix/js8call-logger
sudo=
if [ "$(id -u)" -ne 0 ]; then
    probe=$prefix
    while [ ! -e "$probe" ]; do probe=$(dirname "$probe"); done
    [ -w "$probe" ] || sudo=sudo
fi
# Where the command goes. A default (/opt) install is system-wide and lands in
# /usr/local/bin, as morse-logger does. An explicit --prefix is a user-local
# install, so it goes in <prefix>/bin where no root is needed.
if [ -n "${JS8CALL_LOGGER_BINDIR:-}" ]; then
    bindir=$JS8CALL_LOGGER_BINDIR
elif [ "$explicit_prefix" -eq 1 ]; then
    bindir=$prefix/bin
else
    bindir=/usr/local/bin
fi

# Ask for the password once, up front, the way morse-logger's installer does.
# Everything after this - including the question about the data directory and
# the long unpack - then runs without another prompt in the middle of it.
if [ -n "$sudo" ]; then
    $sudo -v || { echo "sudo is required to install into $prefix" >&2; exit 1; }
fi

command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 1; }
python3 - <<'PY' || exit 1
import sys
if sys.version_info < (3, 10):
    sys.exit("python3 >= 3.10 required, found " + sys.version.split()[0])
PY

# One install, not two. Running this with a different --prefix used to leave a
# second copy earlier on PATH, so `js8call-logger` silently meant the older
# build and the systemd unit pointed at whichever was installed last.
if [ "$force" -eq 0 ]; then
    existing=$(command -v js8call-logger 2>/dev/null || true)
    if [ -n "$existing" ]; then
        real=$(readlink -f "$existing" 2>/dev/null || echo "$existing")
        case $real in
            "$dest"/*) ;;                        # this install, refreshing it
            *)
                echo "another js8call-logger is already installed:" >&2
                echo "  $existing -> $real" >&2
                echo "Remove that one first (rm -rf its directory and its" >&2
                echo "symlink), or pass --force to install alongside it." >&2
                exit 2 ;;
        esac
    fi
fi

# Where the logs should live, the way morse-logger does. Under `sudo` HOME is
# /root, so asking $HOME would put the logs and the first-run config in /root
# where the person who ran the installer cannot even read them; use the
# invoking user's home instead and give them the directory. Only prompt when
# there is a terminal: a piped or unattended run takes the default silently.
data_base=$HOME
data_owner=
if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then
    data_base=$(getent passwd "$SUDO_USER" 2>/dev/null | cut -d: -f6)
    [ -n "$data_base" ] || data_base=/home/$SUDO_USER
    data_owner=$SUDO_USER
fi
data_default=$data_base/js8call-logger
data_home=${JS8CALL_LOGGER_HOME:-$data_default}
if [ -t 0 ]; then
    printf 'JS8 logger data directory [%s]: ' "$data_default"
    read -r answer || true
    [ -n "${answer:-}" ] && data_home=$answer
fi
case "$data_home" in
    "~/"*) data_home=$data_base/${data_home#"~/"} ;;
esac
mkdir -p "$data_home"
[ -n "$data_owner" ] && chown "$data_owner": "$data_home"

echo "installing to $dest"
$sudo mkdir -p "$dest" "$bindir"
$sudo rm -rf "$dest/js8call_logger"
$sudo cp -a "$here/js8call_logger" "$dest/"
$sudo cp -a "$here/tests" "$dest/"
$sudo cp -a "$here/README.md" "$here/FIXME.txt" "$dest/"
$sudo cp -a "$here/js8call-logger" "$dest/js8call-logger"

# The decoder: unpack once, so the install needs neither FUSE nor a network.
if [ -f "$here/bundle/JS8Call.AppImage" ]; then
    if [ ! -x "$dest/app/usr/bin/JS8Call" ]; then
        echo "unpacking JS8Call (59 MB AppImage)"
        tmp=$(mktemp -d)
        cp "$here/bundle/JS8Call.AppImage" "$tmp/JS8Call.AppImage"
        chmod +x "$tmp/JS8Call.AppImage"
        ( cd "$tmp" && ./JS8Call.AppImage --appimage-extract >/dev/null )
        $sudo rm -rf "$dest/app"
        $sudo mv "$tmp/squashfs-root" "$dest/app"
        rm -rf "$tmp"
    fi
    $sudo chmod +x "$dest/app/AppRun" 2>/dev/null || true
    decoder=$dest/app/usr/bin/JS8Call
else
    echo "warning: bundle/JS8Call.AppImage missing - run refresh-bundle.sh first"
    decoder=
fi

# One real launcher, and a symlink where the shell looks. The launcher copied
# above is self-locating (it puts its own directory on PYTHONPATH), so nothing
# has to be generated per install, and /usr/local/bin holds a symlink rather
# than a second copy of anything.
$sudo chmod 755 "$dest/js8call-logger"
$sudo ln -sfn "$dest/js8call-logger" "$bindir/js8call-logger"

# Older versions of this script wrote a second launcher into <prefix>/bin; take
# it out so there is exactly one file and one symlink.
stale=$prefix/bin/js8call-logger
if [ "$bindir" != "$prefix/bin" ] && [ -f "$stale" ] \
        && grep -q js8call_logger "$stale" 2>/dev/null; then
    $sudo rm -f "$stale"
    $sudo rmdir "$prefix/bin" 2>/dev/null || true
    echo "removed stale launcher $stale"
fi

# First-run config, only if the user has none yet.
home=$data_home
mkdir -p "$home"
if [ ! -f "$home/config.json" ] && [ -n "$decoder" ]; then
    python3 - "$home/config.json" "$decoder" <<'PY'
import json, sys
path, decoder = sys.argv[1], sys.argv[2]
json.dump({"js8call_binary": decoder}, open(path, "w"), indent=2)
PY
    # Written as root when the installer ran under sudo; it belongs to the user.
    [ -n "$data_owner" ] && chown "$data_owner": "$home/config.json"
    echo "wrote $home/config.json"
fi

echo "done. logs will go to $home"
case ":$PATH:" in
    *":$bindir:"*) ;;
    *) echo "note: $bindir is not on your PATH; add it or call $bindir/js8call-logger" ;;
esac
echo "Next: js8call-logger doctor && js8call-logger start"
if [ "$service_flag" -eq 1 ]; then
    "$bindir/js8call-logger" service install
else
    echo "Tip: $bindir/js8call-logger service install   # start at boot"
fi
