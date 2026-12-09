#!/bin/bash
# shellcheck disable=SC2034,SC2119,SC2120
# Self-test for ./autoupdate.sh: local git repos stand in for GitHub (GIT_BASE), the distfiles are file:// URLs.
# No network. The package list is read from autoupdate.sh itself, so a package added there is covered automatically.
#   bash ci/selftest-autoupdate.sh
cd "$(dirname "$0")/.." || exit 2
ROOT="$PWD"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "  ok   $*"; }
bad() { fail=$((fail + 1)); echo "  FAIL $*"; }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (wanted '$2', got '$3')"; fi; }

# the tracked packages, exactly as autoupdate.sh lists them: "repo pkg pattern"
mapfile -t LIST < <(sed -nE "s/^check_github_tagged_updates +([^ ]+) +([^ ]+) +'(.*)'\$/\1 \2 \3/p" autoupdate.sh)
[ "${#LIST[@]}" -gt 0 ] || { echo "could not read the package list from autoupdate.sh"; exit 2; }
PINNED=hyprutils      # pinned to a series ('^v(0\.14\.[0-9]+)$')
PLAIN=noctalia        # plain vX.Y.Z

tag() { ( cd "$T/git/$1.git" && git -c user.name=t -c user.email=t@t commit -q --allow-empty -m "release $2" && git tag "v$2" ); }
newrepo() { rm -rf "$T/git/$1.git"; mkdir -p "$T/git/$1.git"; ( cd "$T/git/$1.git" && git init -q -b main . ); }
mkdist() { mkdir -p "$T/dist"; printf 'source of %s %s\n' "$1" "$2" > "$T/dist/$1-v$2.tar.gz"; }
sha() { sha256sum "$T/dist/$1-v$2.tar.gz" | cut -d' ' -f1; }
ver_of() { sed -nE 's/^version=//p' "$ROOT/pkgs/$1/template" | head -n1 | tr -d '"'; }

# fresh world: every package up to date (the version its real template has), revision=3 to see it reset
world() {
    W="$T/w.$1"; rm -rf "$W" "$T/git" "$T/dist"; mkdir -p "$W/pkgs" "$T/git" "$T/dist"
    local entry repo pkg pat v
    for entry in "${LIST[@]}"; do
        read -r repo pkg pat <<< "$entry"
        v="$(ver_of "$pkg")"
        newrepo "$repo"; tag "$repo" "$v"; mkdist "$pkg" "$v"
        mkdir -p "$W/pkgs/$pkg"
        cat > "$W/pkgs/$pkg/template" <<EOF
pkgname=$pkg
version=$v
revision=3
homepage="https://example.invalid/$pkg"
distfiles="file://$T/dist/\${pkgname}-v\${version}.tar.gz"
checksum="$(sha "$pkg" "$v")"
short_desc="keep me, this line must never change"
EOF
    done
    cp -r "$W/pkgs" "$W/pkgs.orig"
}
repo_of() { local e r p x; for e in "${LIST[@]}"; do read -r r p x <<< "$e"; [ "$p" = "$1" ] && { echo "$r"; return; }; done; }
run() { # [env...]
    : > "$W/out"; : > "$W/summary"
    ( cd "$ROOT" && env PKGS_DIR="$W/pkgs" GIT_BASE="file://$T/git" RETRY_SLEEP=0 GITHUB_OUTPUT="$W/out" GITHUB_STEP_SUMMARY="$W/summary" "$@" bash ./autoupdate.sh > "$W/log" 2>&1 ); }
out_has() { grep -q -- "$1" "$W/out"; }
val() { sed -nE "s/^$2=//p" "$W/pkgs/$1/template" | head -n1 | tr -d '"'; }
untouched() { cmp -s "$W/pkgs/$1/template" "$W/pkgs.orig/$1/template"; }

echo "1. everything up to date: nothing happens"
world 1; run; rc=$?
eq "exit 0" 0 "$rc"
check "no updates" bash -c "! grep -q '^updates<<' '$W/out'"
check "no failures" bash -c "! grep -q '^failures<<' '$W/out'"
check "no notices" bash -c "! grep -q '^notices<<' '$W/out'"
check "series_checked=true" out_has '^series_checked=true'
check "no template changed" diff -r "$W/pkgs" "$W/pkgs.orig" >/dev/null

echo "2. a newer patch inside the pinned series is built: version, checksum, revision reset, nothing else"
world 2; r="$(repo_of $PINNED)"; cur="$(ver_of $PINNED)"; new="${cur%.*}.$(( ${cur##*.} + 1 ))"
tag "$r" "$new"; mkdist "$PINNED" "$new"; run
eq "version bumped" "$new" "$(val $PINNED version)"
eq "checksum is the sha256 of the downloaded file" "$(sha $PINNED "$new")" "$(val $PINNED checksum)"
eq "revision reset to 1" 1 "$(val $PINNED revision)"
check "other lines untouched" grep -q '^short_desc="keep me, this line must never change"' "$W/pkgs/$PINNED/template"
check "reported as an update" out_has "^$PINNED=$new\$"
check "no notice (same series)" bash -c "! grep -q '^notices<<' '$W/out'"
others_untouched() { local e r p x; for e in "${LIST[@]}"; do read -r r p x <<< "$e"; [ "$p" = "$PINNED" ] || untouched "$p" || return 1; done; }
check "the other packages untouched" others_untouched

echo "3. a newer SERIES upstream (pinned package): not built, but you are told"
world 3; r="$(repo_of $PINNED)"; cur="$(ver_of $PINNED)"; major="${cur%%.*}"; minor="${cur#*.}"; minor="${minor%%.*}"
tag "$r" "$major.$((minor + 1)).0"; mkdist "$PINNED" "$major.$((minor + 1)).0"; run
check "template untouched" untouched $PINNED
check "no update line" bash -c "! grep -q '^updates<<' '$W/out'"
check "notice names the package" out_has "^$PINNED: upstream released $major.$((minor + 1)).0"
check "notice shows the version you build" out_has "builds $cur"
check "series_checked=true" out_has '^series_checked=true'
check "summary lists it" grep -q "newer series upstream" "$W/summary"

echo "4. a newer version of a PLAIN package is built and gives no notice"
world 4; r="$(repo_of $PLAIN)"; cur="$(ver_of $PLAIN)"; new="$(( ${cur%%.*} + 1 )).0.0"
tag "$r" "$new"; mkdist "$PLAIN" "$new"; run
eq "version bumped" "$new" "$(val $PLAIN version)"
check "no notice" bash -c "! grep -q '^notices<<' '$W/out'"

echo "5. upstream only has OLDER tags than the template: left alone (never downgrades)"
world 5; r="$(repo_of $PINNED)"; cur="$(ver_of $PINNED)"; newrepo "$r"; tag "$r" "${cur%.*}.0"; run   # same series, older patch
check "template untouched" untouched $PINNED
check "says so" grep -q 'older than template' "$W/log"
check "no failure recorded" bash -c "! grep -q '^failures<<' '$W/out'"

echo "6. one upstream is unreachable: the others are still checked, the problem is reported, the issue must not be closed"
world 6; r6="$(repo_of hyprlock)"; rm -rf "$T/git/$r6.git"
r="$(repo_of $PINNED)"; cur="$(ver_of $PINNED)"; new="${cur%.*}.$(( ${cur##*.} + 1 ))"; tag "$r" "$new"; mkdist "$PINNED" "$new"; run; rc=$?
eq "exit 0" 0 "$rc"
check "failure names hyprlock" out_has '^hyprlock: could not reach upstream'
eq "hyprutils still updated" "$new" "$(val $PINNED version)"
check "series_checked=false" out_has '^series_checked=false'

echo "7. the new distfile cannot be downloaded: template stays exactly as it was"
world 7; r="$(repo_of $PINNED)"; cur="$(ver_of $PINNED)"; new="${cur%.*}.$(( ${cur##*.} + 1 ))"; tag "$r" "$new"   # no mkdist
run
check "template untouched" untouched $PINNED
check "failure says why" out_has "^$PINNED: could not download"

echo "8. a pre-release tag is never picked up"
world 8; r="$(repo_of $PINNED)"; cur="$(ver_of $PINNED)"; tag "$r" "${cur%.*}.$(( ${cur##*.} + 1 ))-rc1"; run
check "template untouched" untouched $PINNED
check "no notice either" bash -c "! grep -q '^notices<<' '$W/out'"

echo
echo "passed: $pass  failed: $fail"
[ "$fail" = 0 ]
