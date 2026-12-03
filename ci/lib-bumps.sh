# shellcheck shell=bash
# lib-bumps.sh - how often was a package already rebuilt automatically? Sourced by ci/check-abi and ci/watch-official.
# The history is the record: every automatic rebuild is a commit whose SUBJECT is "[abi-rebuild] <pkg> <pkg> ...".
# Needs a git checkout WITH history (fetch-depth: 0); without it every count is 0 (and the caller is told).

re_escape() { printf '%s' "$1" | sed 's/[][\.*^$+?(){}|/]/\\&/g'; }

# bump_commits <name> <git --since spec>   number of commits in that time whose subject lists EXACTLY this package
bump_commits() {
    [ -d .git ] || { echo 0; return 0; }
    git log --since="$2" -E --grep="^\[abi-rebuild\] (.* )?$(re_escape "$1")( .*)?$" --format='%h %s' 2>/dev/null |
        awk -v n="$1" '{ sub(/^[^ ]+ /, ""); m = split($0, w, " "); for (i = 2; i <= m; i++) if (w[i] == n) { c++; break } } END { print c + 0 }'
}

# abi_state <name>   prints  stuck | cooldown | open   (needs ABI_COOLDOWN_HOURS ABI_MAX_BUMPS ABI_CAP_DAYS)
#   stuck     rebuilt ABI_MAX_BUMPS times in ABI_CAP_DAYS days and still stale: a rebuild does not fix it
#   cooldown  rebuilt within ABI_COOLDOWN_HOURS: the fix is on its way (or failed), do not pile on
#   open      neither: a rebuild is the right reaction
abi_state() {
    if [ "$(bump_commits "$1" "$ABI_CAP_DAYS days ago")" -ge "$ABI_MAX_BUMPS" ]; then echo stuck
    elif [ "$(bump_commits "$1" "$ABI_COOLDOWN_HOURS hours ago")" -gt 0 ]; then echo cooldown
    else echo open; fi
}
