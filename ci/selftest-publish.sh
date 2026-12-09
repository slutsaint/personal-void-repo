#!/bin/bash
# Self-test for ci/publish-release: REAL .xbps packages and a REAL xbps index (to ask which version the index has),
# a fake `gh` whose "release" is a plain directory. Needs xbps-create/xbps-rindex/xbps-query and jq; without the xbps
# tools every test is SKIPPED (exit 0) unless REQUIRE_XBPS=1, like ci/selftest-abi.sh.
#   bash ci/selftest-publish.sh
cd "$(dirname "$0")/.." || exit 2
ROOT="$PWD"
for t in xbps-create xbps-rindex xbps-query jq; do
    command -v "$t" >/dev/null 2>&1 || { echo "SKIPPED: $t not found, the publish tests did not run"; [ "${REQUIRE_XBPS:-0}" = 1 ] && exit 1; exit 0; }
done
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export XBPS_ARCH=x86_64 XB_SYNC_TRIES=1
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "  ok   $*"; }
bad() { fail=$((fail + 1)); echo "  FAIL $*"; }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (wanted '$2', got '$3')"; fi; }

# fake gh: the release is the directory $FAKE_RELEASE. Logs "UP <file>" / "DEL <file>" lines to $GHLOG.
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'EOF'
#!/bin/bash
: "${FAKE_RELEASE:?fake gh needs FAKE_RELEASE}"; [ -d "$FAKE_RELEASE" ] || { echo "fake gh: $FAKE_RELEASE is not a directory" >&2; exit 3; }
case "$1 $2" in
    "release view")
        [ -n "$LIST_FAILS" ] && exit 1
        ( cd "$FAKE_RELEASE" && find . -maxdepth 1 -type f -printf '%f\t%s\n' ) |
            jq -R -s -c '{assets: (split("\n") | map(select(length > 0) | split("\t") | {name: .[0], size: (.[1] | tonumber)}))}' ;;
    "release upload")
        shift 3
        for f in "$@"; do
            case "$f" in -*) continue ;; esac
            if [ -n "$UPLOAD_FAILS" ] && [[ "${f##*/}" == *$UPLOAD_FAILS* ]]; then echo "upload of $f failed" >&2; exit 1; fi
            echo "UP ${f##*/}" >> "$GHLOG"; cp "$f" "$FAKE_RELEASE/"
        done ;;
    "release delete-asset") echo "DEL $4" >> "$GHLOG"; rm -f "$FAKE_RELEASE/$4" ;;
    *) echo "fake gh: unexpected: $*" >&2; exit 2 ;;
esac
EOF
chmod +x "$T/bin/gh"

# mkpkg <dir> <name-ver_rev>: a real package + a (fake) signature file next to it
mkpkg() {
    local dir="$1" pv="$2" root; root="$(mktemp -d -p "$T")"; mkdir -p "$root/usr/share" "$dir"
    echo "$pv" > "$root/usr/share/${pv%%-[0-9]*}.txt"
    ( cd "$dir" && xbps-create -A x86_64 -n "$pv" -s "$pv" "$root" >/dev/null ) || echo "mkpkg failed for $pv"
    echo "sig $pv" > "$dir/$pv.x86_64.xbps.sig2"
}
index() { ( cd "$1" && xbps-rindex -a ./*.xbps >/dev/null 2>&1 ); }

# fresh case: $W/repo/binpkgs (local, indexed) and $W/remote (what the release holds)
newcase() { W="$T/c.$1"; FAKE_RELEASE="$W/remote"; BIN="$W/repo/binpkgs"; GHLOG="$W/gh.log"; mkdir -p "$FAKE_RELEASE" "$BIN"; : > "$GHLOG"; }
publish() { # [env...]  (from $W with the relative REPO_DIR the workflow uses)
    ( cd "$W" && env PATH="$T/bin:$PATH" FAKE_RELEASE="$FAKE_RELEASE" GHLOG="$GHLOG" RELEASE_TAG=repo REPO_DIR=./repo "$@" bash "$ROOT/ci/publish-release" > "$W/out.txt" 2>&1 ); }
ups() { grep -c '^UP .*\.xbps$' "$GHLOG"; }
# the next workflow run starts by downloading the whole release into an empty binpkgs (build.yml: gh release download)
nextrun() { rm -f "$BIN"/*.xbps "$BIN"/*.sig2 "$BIN"/*-repodata; cp "$FAKE_RELEASE"/* "$BIN"/ 2>/dev/null; rm -f "$BIN/last-build.log"; : > "$GHLOG"; }
has() { [ -e "$FAKE_RELEASE/$1" ]; }
gone() { [ ! -e "$FAKE_RELEASE/$1" ]; }
X() { echo "$1.x86_64.xbps"; }          # file name of a package version

echo "1. first publish (empty release): everything goes up, the index LAST"
newcase 1; for v in foo-1.0_1 foo-1.1_1 bar-2.0_1; do mkpkg "$BIN" "$v"; done; index "$BIN"
publish; rc=$?
eq "exit 0" 0 "$rc"
check "all 3 packages uploaded" test "$(ups)" = 3
check "signatures uploaded" has "$(X foo-1.1_1).sig2"
check "repodata uploaded" has x86_64-repodata
eq "repodata is the very last upload" "UP x86_64-repodata" "$(grep '^UP' "$GHLOG" | tail -n1)"
check ".xbps files come before .sig2 files" bash -c "grep '^UP' '$GHLOG' | awk '/\\.xbps\$/ { if (s) bad=1 } /sig2\$/ { s=1 } END { exit bad }'"

echo "2. nothing new: no package is re-uploaded, signatures and index still are"
nextrun; publish; rc=$?
eq "exit 0" 0 "$rc"
eq "no .xbps re-uploaded" 0 "$(ups)"
check "index uploaded again" grep -q '^UP x86_64-repodata' "$GHLOG"
check "output says what it skipped" grep -q '3 already on the release' "$W/out.txt"

echo "3. two new versions arrive: only they are uploaded; versions beyond the newest 3 (and their signatures) are deleted"
newcase 3; for v in foo-1.0_1 foo-1.1_1 foo-1.2_1 bar-2.0_1; do mkpkg "$BIN" "$v"; done; index "$BIN"
publish >/dev/null
echo "log of an earlier run" > "$FAKE_RELEASE/last-build.log"
nextrun
mkpkg "$BIN" foo-1.3_1; mkpkg "$BIN" foo-1.4_1; index "$BIN"
publish; rc=$?
eq "exit 0" 0 "$rc"
eq "only the two new packages uploaded" "UP $(X foo-1.3_1) UP $(X foo-1.4_1)" "$(grep '^UP .*\.xbps$' "$GHLOG" | sort | paste -sd' ')"
check "foo 1.0 package deleted" gone "$(X foo-1.0_1)"
check "foo 1.0 signature deleted" gone "$(X foo-1.0_1).sig2"
check "foo 1.1 package deleted" gone "$(X foo-1.1_1)"
check "foo 1.1 signature deleted" gone "$(X foo-1.1_1).sig2"
check "foo 1.2 kept (newest 3: 1.2 1.3 1.4)" has "$(X foo-1.2_1)"
check "foo 1.3 kept" has "$(X foo-1.3_1)"
check "foo 1.4 (indexed) kept" has "$(X foo-1.4_1)"
check "bar untouched" has "$(X bar-2.0_1)"
check "last-build.log untouched" has last-build.log
check "repodata untouched" has x86_64-repodata
eq "exactly 4 deletions logged (2 versions x package+signature)" 4 "$(grep -c '^DEL' "$GHLOG")"
echo "3b. a run later: the pruned files are gone from the release AND are not downloaded again, so they are not re-uploaded"
nextrun; publish >/dev/null
eq "no .xbps uploaded" 0 "$(ups)"
eq "no more deletions" 0 "$(grep -c '^DEL' "$GHLOG")"

echo "4. the version the INDEX points to is kept even when it is the oldest"
newcase 4; mkpkg "$BIN" foo-1.0_1; index "$BIN"
for v in foo-1.0_1 foo-1.1_1 foo-1.2_1 foo-1.3_1 foo-1.4_1 foo-1.5_1; do mkpkg "$W/other" "$v"; cp "$W/other/$(X "$v")" "$W/other/$(X "$v").sig2" "$FAKE_RELEASE/"; done
publish; rc=$?
eq "exit 0" 0 "$rc"
check "indexed foo 1.0 kept although it is the oldest" has "$(X foo-1.0_1)"
check "foo 1.1 deleted" gone "$(X foo-1.1_1)"
check "foo 1.2 deleted" gone "$(X foo-1.2_1)"
check "newest three kept" bash -c "[ -e '$FAKE_RELEASE/$(X foo-1.3_1)' ] && [ -e '$FAKE_RELEASE/$(X foo-1.4_1)' ] && [ -e '$FAKE_RELEASE/$(X foo-1.5_1)' ]"

echo "5. xbps cannot say which version the index has -> nothing of that package is deleted"
newcase 5; mkpkg "$BIN" foo-1.0_1; index "$BIN"
for v in ghost-1.0_1 ghost-1.1_1 ghost-1.2_1 ghost-1.3_1 ghost-1.4_1; do mkpkg "$W/other" "$v"; cp "$W/other/$(X "$v")" "$W/other/$(X "$v").sig2" "$FAKE_RELEASE/"; done
publish; rc=$?
eq "exit 0" 0 "$rc"
eq "no deletions" 0 "$(grep -c '^DEL' "$GHLOG")"
check "warns about it" grep -q 'ghost (x86_64): xbps could not say' "$W/out.txt"

echo "6. package names with dashes are not mixed up (noctalia / noctalia-greeter)"
newcase 6; for v in noctalia-5.7.0_1 noctalia-greeter-1.4.0_1 noctalia-greeter-1.5.0_1 noctalia-greeter-1.6.0_1 noctalia-greeter-1.7.0_1; do mkpkg "$BIN" "$v"; done; index "$BIN"
publish; rc=$?
eq "exit 0" 0 "$rc"
check "oldest noctalia-greeter deleted" gone "$(X noctalia-greeter-1.4.0_1)"
check "noctalia (a prefix of the other name) untouched" has "$(X noctalia-5.7.0_1)"
eq "only one package and its signature deleted" 2 "$(grep -c '^DEL' "$GHLOG")"

echo "7. a file on the release with a different size (broken earlier upload) is uploaded again"
newcase 7; mkpkg "$BIN" foo-1.0_1; index "$BIN"; publish >/dev/null
head -c 10 "$BIN/$(X foo-1.0_1)" > "$FAKE_RELEASE/$(X foo-1.0_1)"; : > "$GHLOG"
publish >/dev/null
eq "re-uploaded" "UP $(X foo-1.0_1)" "$(grep '\.xbps$' "$GHLOG")"
check "now the same as local" cmp -s "$BIN/$(X foo-1.0_1)" "$FAKE_RELEASE/$(X foo-1.0_1)"

echo "8. the release cannot be listed -> upload everything, prune nothing, still exit 0"
newcase 8; for v in foo-1.0_1 foo-1.1_1 foo-1.2_1 foo-1.3_1 foo-1.4_1; do mkpkg "$BIN" "$v"; done; index "$BIN"
for v in foo-0.1_1 foo-0.2_1 foo-0.3_1; do mkpkg "$W/other" "$v"; cp "$W/other/$(X "$v")" "$FAKE_RELEASE/"; done
publish LIST_FAILS=1; rc=$?
eq "exit 0" 0 "$rc"
check "everything uploaded" test "$(ups)" = 5
eq "nothing deleted" 0 "$(grep -c '^DEL' "$GHLOG")"
check "says so" grep -q 'could not list the release' "$W/out.txt"

echo "9. an upload fails -> exit 1 and nothing is deleted"
newcase 9; for v in foo-1.0_1 foo-1.1_1 foo-1.2_1 foo-1.3_1 foo-1.4_1; do mkpkg "$BIN" "$v"; done; index "$BIN"
for v in foo-0.1_1 foo-0.2_1; do mkpkg "$W/other" "$v"; cp "$W/other/$(X "$v")" "$FAKE_RELEASE/"; done
publish UPLOAD_FAILS=repodata; rc=$?
eq "exit 1" 1 "$rc"
eq "nothing deleted" 0 "$(grep -c '^DEL' "$GHLOG")"
check "old files still there" has "$(X foo-0.1_1)"

echo "10. DRY_RUN changes nothing"
newcase 10; for v in foo-1.0_1 foo-1.1_1 foo-1.2_1 foo-1.3_1 foo-1.4_1; do mkpkg "$BIN" "$v"; done; index "$BIN"
publish DRY_RUN=1; rc=$?
eq "exit 0" 0 "$rc"
eq "release still empty" 0 "$(find "$FAKE_RELEASE" -type f | wc -l)"
check "says what it would delete" grep -q '(dry run)' "$W/out.txt"

echo "11. no index to publish -> refuses (exit 1) instead of uploading packages without one"
newcase 11; mkpkg "$BIN" foo-1.0_1
publish; rc=$?
eq "exit 1" 1 "$rc"
eq "nothing uploaded" 0 "$(grep -c '^UP' "$GHLOG")"

echo "12. warns when the release gets close to GitHub's 1000 asset limit"
newcase 12; mkpkg "$BIN" foo-1.0_1; index "$BIN"
publish ASSET_WARN=2 >/dev/null
check "warning printed" grep -q 'GitHub stops at 1000' "$W/out.txt"
newcase 13; mkpkg "$BIN" foo-1.0_1; index "$BIN"
publish >/dev/null
check "no warning below the limit" bash -c "! grep -q 'GitHub stops at 1000' '$W/out.txt'"

echo
echo "passed: $pass  failed: $fail"
[ "$fail" = 0 ]
