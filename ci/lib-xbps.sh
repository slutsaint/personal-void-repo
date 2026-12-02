# shellcheck shell=bash
# lib-xbps.sh - small helpers around the REAL xbps solver. Sourced by ci/abi-scan, ci/shadow-check.
#
# Why the solver: "is this package still installable next to what Void ships today?" is exactly what xbps-install
# decides on your machine. Asking it (in a dry run, on an empty root directory) gives the same answer as your
# `sudo xbps-install -Su`, with no tar/zstd parsing and no xlocate. Needs only the xbps tools.
#
# Env:
#   ARCH              default x86_64
#   OFFICIAL_REPOS    space separated repository URLs/dirs to treat as "official Void".
#                     Unset (normal CI) = copy the repository configuration of the machine the script runs on.
#   XB_SYNC_TRIES     default 3
# Functions set/use XB_ROOT (a temp directory, removed by xb_cleanup) and XB_OUT (output of the last xb_sim).

: "${ARCH:=x86_64}"
: "${XB_SYNC_TRIES:=3}"
export XBPS_ARCH="$ARCH"
XB_ROOT=""

xb_cleanup() { [ -n "$XB_ROOT" ] && rm -rf "$XB_ROOT"; XB_ROOT=""; }

# xb_prepare - empty root with the official repository config + keys, repository data synced. Returns 0 on success.
xb_prepare() {
    local i=0 r f
    XB_ROOT="$(mktemp -d)"; XB_OUT="$XB_ROOT/.out"
    mkdir -p "$XB_ROOT/var/db/xbps" "$XB_ROOT/etc/xbps.d"
    if [ -n "$OFFICIAL_REPOS" ]; then
        for r in $OFFICIAL_REPOS; do i=$((i + 1)); echo "repository=$r" > "$XB_ROOT/etc/xbps.d/$(printf '%02d' "$i")-official.conf"; done
    else
        # same precedence xbps itself uses: /etc/xbps.d overrides /usr/share/xbps.d by file name
        for f in /usr/share/xbps.d/*.conf /etc/xbps.d/*.conf; do [ -f "$f" ] && cp "$f" "$XB_ROOT/etc/xbps.d/${f##*/}"; done
        # a machine that is not Void (the hourly watcher runs on Ubuntu) has no repository config: use the official one
        if ! grep -qsE '^[[:space:]]*repository=' "$XB_ROOT"/etc/xbps.d/*.conf; then
            echo "repository=${OFFICIAL_DEFAULT:-https://repo-default.voidlinux.org/current}" > "$XB_ROOT/etc/xbps.d/00-official-default.conf"
        fi
    fi
    [ -d /var/db/xbps/keys ] && cp -r /var/db/xbps/keys "$XB_ROOT/var/db/xbps/"
    for i in $(seq 1 "$XB_SYNC_TRIES"); do
        xbps-install -S -y -r "$XB_ROOT" -C "$XB_ROOT/etc/xbps.d" >"$XB_ROOT/.sync" 2>&1 && return 0
        [ "$i" -lt "$XB_SYNC_TRIES" ] && sleep $((i * 5))
    done
    return 1
}

# xb_sim <own repository (dir or URL)> <package>...   dry-run install, own repository FIRST. Output -> $XB_OUT.
# Exit codes (from xbps): 0 fine, 8 unresolved shlibs, 19 unresolved dependencies, 2 package not found, others: trouble.
xb_sim() {
    local own="$1"; shift
    xbps-install -n -y -r "$XB_ROOT" -C "$XB_ROOT/etc/xbps.d" -R "$own" "$@" > "$XB_OUT" 2>&1
}

# xb_official_has <name>   is a package of that name in the official repositories (not counting the own one)?
xb_official_has() { xbps-query -r "$XB_ROOT" -C "$XB_ROOT/etc/xbps.d" -R -p pkgver "$1" >/dev/null 2>&1; }

# xb_official_revdeps <name>   official packages that depend on <name> (pkgver per line)
xb_official_revdeps() { xbps-query -r "$XB_ROOT" -C "$XB_ROOT/etc/xbps.d" -R -X "$1" 2>/dev/null; }

# xb_provides <repo> <name>     shared libraries a package of <repo> provides, one per line
xb_provides() { xbps-query -r "$XB_ROOT" -C "$XB_ROOT/etc/xbps.d" -i -R --repository="$1" -p shlib-provides "$2" 2>/dev/null; }
# xb_requires <repo> <name>     shared libraries it needs
xb_requires() { xbps-query -r "$XB_ROOT" -C "$XB_ROOT/etc/xbps.d" -i -R --repository="$1" -p shlib-requires "$2" 2>/dev/null; }

# xb_names <repo>   every package name of a repository index (newest version of each)
xb_names() {
    xbps-query -r "$XB_ROOT" -C "$XB_ROOT/etc/xbps.d" -i -R --repository="$1" -s '' 2>/dev/null |
        awk '{ n = $2; sub(/-[^-]+_[0-9]+$/, "", n); print n }' | sort -u
}

# xb_official_provides <name>   shared libraries the OFFICIAL package of that name provides
xb_official_provides() { xbps-query -r "$XB_ROOT" -C "$XB_ROOT/etc/xbps.d" -R -p shlib-provides "$1" 2>/dev/null; }
# xb_official_pkgver <name>
xb_official_pkgver() { xbps-query -r "$XB_ROOT" -C "$XB_ROOT/etc/xbps.d" -R -p pkgver "$1" 2>/dev/null; }
# xb_own_pkgver <repo> <name>
xb_own_pkgver() { xbps-query -r "$XB_ROOT" -C "$XB_ROOT/etc/xbps.d" -i -R --repository="$1" -p pkgver "$2" 2>/dev/null; }

# xb_prepare_offline   an empty root with NO repositories and no network: enough for xbps-query on a local repo (-i)
xb_prepare_offline() {
    XB_ROOT="$(mktemp -d)"; XB_OUT="$XB_ROOT/.out"
    mkdir -p "$XB_ROOT/var/db/xbps" "$XB_ROOT/etc/xbps.d"
}

# xb_fetch_index <repository URL>   download ONLY the repository index (<arch>-repodata, a few KB) into a new temp
# directory and print that directory. A directory holding just the index is enough for every query and dry-run
# install this library does (nothing is ever unpacked or installed). Without this, xbps-query on a remote URL
# lists nothing in a fresh root, which made the watcher report "all fine" for a repository it had not read.
xb_fetch_index() {
    local d
    d="$(mktemp -d)" || return 1
    if curl -fsSL --retry 3 --retry-delay 5 -m 120 -o "$d/$ARCH-repodata" "${1%/}/$ARCH-repodata" && [ -s "$d/$ARCH-repodata" ]; then
        echo "$d"
    else
        rm -rf "$d"; return 1
    fi
}

# xb_index_dir   make $OWN (a directory with or without index, or an http(s) URL) readable by xbps queries:
#   URL                 -> only its index is downloaded
#   directory + index   -> used as it is
#   directory, no index -> a private index of the NEWEST file of each package (the build job has not signed yet)
# Sets OWN (and XB_TMP, a temp directory the caller removes). Returns 0 ok, 1 unreadable, 2 no packages at all.
XB_TMP=""
xb_index_dir() {
    local f b n
    case "$OWN" in
        http://*|https://*) XB_TMP="$(xb_fetch_index "$OWN")" || return 1; OWN="$XB_TMP"; return 0 ;;
    esac
    [ -d "$OWN" ] || return 1
    [ -f "$OWN/$ARCH-repodata" ] && return 0
    declare -A NEW=()
    for f in "$OWN"/*."$ARCH".xbps; do
        [ -e "$f" ] || continue
        b="${f##*/}"; b="${b%."$ARCH".xbps}"; n="$(printf '%s' "$b" | sed -E 's/-[^-]+_[0-9]+$//')"
        if [ -z "${NEW[$n]}" ] || [ "$(printf '%s\n%s\n' "$b" "${NEW[$n]}" | sort -V | tail -n 1)" = "$b" ]; then NEW[$n]="$b"; fi
    done
    [ "${#NEW[@]}" -gt 0 ] || return 2
    XB_TMP="$(mktemp -d)" || return 1
    for n in "${!NEW[@]}"; do ln -s "$(readlink -f "$OWN/${NEW[$n]}.$ARCH.xbps")" "$XB_TMP/${NEW[$n]}.$ARCH.xbps"; done
    xbps-rindex -a "$XB_TMP"/*.xbps >/dev/null 2>&1 || return 1
    OWN="$XB_TMP"
}
