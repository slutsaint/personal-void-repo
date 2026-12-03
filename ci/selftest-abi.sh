#!/bin/bash
# Self-test for the library-change machinery, against the REAL xbps tools and REAL .xbps packages built here:
#   ci/abi-scan  ci/check-abi  ci/shadow-check  ci/update-shlibs  ci/watch-official  ci/alert-note
# Needs xbps-create/xbps-rindex/xbps-install/xbps-query on PATH (ci/install-xbps-static gets them); without them every
# test is SKIPPED and the script exits 0 (it prints that loudly: a skipped test proves nothing) - unless REQUIRE_XBPS=1
# (set by CI), then missing tools are a failure (exit 1).
#   bash ci/selftest-abi.sh
cd "$(dirname "$0")/.." || exit 2
ROOT="$PWD"
for t in xbps-create xbps-rindex xbps-install xbps-query; do
    command -v "$t" >/dev/null 2>&1 || { echo "SKIPPED: $t not found, the xbps-based tests did not run"; [ "${REQUIRE_XBPS:-0}" = 1 ] && exit 1; exit 0; }
done
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export XB_SYNC_TRIES=1 ARCH=x86_64
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "  ok   $*"; }
bad() { fail=$((fail + 1)); echo "  FAIL $*"; }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (wanted '$2', got '$3')"; fi; }

# mkpkg <repo dir> <name-ver_rev> "<provides>" "<requires>" "<dependencies>"
mkpkg() {
    local repo="$1" pv="$2" p="$3" r="$4" d="$5" root
    root="$(mktemp -d -p "$T")"; mkdir -p "$root/usr/lib"; : > "$root/usr/lib/${pv%%-[0-9]*}.dat"
    mkdir -p "$repo"
    ( cd "$repo" && xbps-create -A x86_64 -n "$pv" -s "$pv" ${p:+--shlib-provides "$p"} ${r:+--shlib-requires "$r"} ${d:+-D "$d"} "$root" >/dev/null ) || echo "mkpkg failed for $pv"
}
index() { xbps-rindex -a "$1"/*.xbps >/dev/null 2>&1; }

# the "official Void" repository: glibc, libjxl 0.13, hyprutils 0.11 (+ hyprpicker linked against it), vim
OFF="$T/off"
mkpkg "$OFF" glibc-2.40_1 "libc.so.6" "" ""
mkpkg "$OFF" libjxl-0.13.0_1 "libjxl.so.0.13" "libc.so.6" "glibc>=2.40_1"
mkpkg "$OFF" hyprutils-0.11.0_1 "libhyprutils.so.10" "libc.so.6" "glibc>=2.40_1"
mkpkg "$OFF" hyprpicker-0.4.0_1 "" "libhyprutils.so.10 libc.so.6" "hyprutils>=0.11.0_1 glibc>=2.40_1"
mkpkg "$OFF" vim-9_1 "" "libc.so.6" "glibc>=2.40_1"
index "$OFF"
export OFFICIAL_REPOS="$OFF"

G="glibc>=2.40_1"
tab() { tr '\t' '@'; }

echo "1. abi-scan: the libjxl case with real packages"
OWN="$T/own1"
mkpkg "$OWN" noctalia-5.6.0_1 "" "libjxl.so.0.12 libc.so.6" "$G"
mkpkg "$OWN" nordend-0.13.6_1 "" "libjxl.so.0.12 libc.so.6" "$G"
mkpkg "$OWN" fine-1_1 "" "libc.so.6" "$G"
index "$OWN"
out="$(bash ci/abi-scan "$OWN" 2>/dev/null | tab)"
check "noctalia reported with its soname" grep -qx 'stale@noctalia@libjxl.so.0.12' <<< "$out"
check "nordend reported" grep -qx 'stale@nordend@libjxl.so.0.12' <<< "$out"
check "the healthy package is not reported" bash -c "! grep -q fine <<< '$out'"

echo "2. abi-scan: everything fine -> no output"
OWN="$T/own2"; mkpkg "$OWN" fine-1_1 "" "libc.so.6" "$G"; index "$OWN"
eq "no findings" "" "$(bash ci/abi-scan "$OWN" 2>/dev/null)"

echo "3. abi-scan: a library provided by ANOTHER package of the same repo counts as provided"
OWN="$T/own3"
mkpkg "$OWN" libfoo-1_1 "libfoo.so.1" "libc.so.6" "$G"
mkpkg "$OWN" useslibfoo-1_1 "" "libfoo.so.1 libc.so.6" "libfoo>=1_1 $G"
index "$OWN"
eq "no findings" "" "$(bash ci/abi-scan "$OWN" 2>/dev/null)"

echo "4. abi-scan: stale because ANOTHER own package changed its soname"
OWN="$T/own4"
mkpkg "$OWN" libfoo-2_1 "libfoo.so.2" "libc.so.6" "$G"
mkpkg "$OWN" useslibfoo-1_1 "" "libfoo.so.1 libc.so.6" "libfoo>=1_1 $G"
index "$OWN"
check "dependent reported" grep -qx 'stale@useslibfoo@libfoo.so.1' <(bash ci/abi-scan "$OWN" 2>/dev/null | tab)

echo "5. abi-scan: a missing dependency is 'unusable', not 'stale'"
OWN="$T/own5"; mkpkg "$OWN" ghostuser-1_1 "" "libc.so.6" "ghost>=1_1 $G"; index "$OWN"
out="$(bash ci/abi-scan "$OWN" 2>/dev/null | tab)"
check "reported as unusable with the dependency" grep -q '^unusable@ghostuser@missing dependency: .*ghost' <<< "$out"

echo "6. abi-scan: repository without an index -> a private one is made from the newest file of each package"
OWN="$T/own6"; mkpkg "$OWN" noctalia-5.5.0_1 "" "libjxl.so.0.12 libc.so.6" "$G libjxl>=0.12.0_1"; mkpkg "$OWN" noctalia-5.6.0_1 "" "libjxl.so.0.13 libc.so.6" "$G libjxl>=0.13.0_1"
eq "newest version is fine, old one is ignored" "" "$(bash ci/abi-scan "$OWN" 2>/dev/null)"
if [ -e "$OWN/x86_64-repodata" ]; then bad "abi-scan must not write an index into the repository"; else ok "no index left behind"; fi

echo "7. abi-scan: official repositories unreachable -> 'skipped', exit 3, nothing claimed"
out="$(OFFICIAL_REPOS="$T/does-not-exist" bash ci/abi-scan "$T/own1" 2>/dev/null)"; rc=$?
eq "exit 3" 3 "$rc"
check "says skipped" grep -q '^skipped' <<< "$out"

echo "8. shadow-check: your hyprutils replaces Void's and breaks official hyprpicker (the real failure)"
OWN="$T/own8"
mkpkg "$OWN" hyprutils-0.14.4_1 "libhyprutils.so.13" "libc.so.6" "$G"
mkpkg "$OWN" noctalia-5.6.0_1 "" "libc.so.6" "$G"
index "$OWN"
out="$(bash ci/shadow-check "$OWN" 2>/dev/null | tab)"
check "shadow line" grep -q '^shadow@hyprutils@hyprutils-0.14.4_1@hyprutils-0.11.0_1@libhyprutils.so.10' <<< "$out"
check "breaks line for hyprpicker" grep -qx 'breaks@hyprutils@hyprpicker@libhyprutils.so.10' <<< "$out"
check "noctalia (not in Void) is not mentioned" bash -c "! grep -q noctalia <<< '$out'"

echo "9. shadow-check: no false alarm when your package still provides the old soname too"
OWN="$T/own9"; mkpkg "$OWN" hyprutils-0.14.4_1 "libhyprutils.so.10 libhyprutils.so.13" "libc.so.6" "$G"; index "$OWN"
eq "nothing reported" "" "$(bash ci/shadow-check "$OWN" 2>/dev/null)"

echo "10. shadow-check: same soname as Void's -> nothing to check"
OWN="$T/own10"; mkpkg "$OWN" hyprutils-0.11.1_1 "libhyprutils.so.10" "libc.so.6" "$G"; index "$OWN"
eq "nothing reported" "" "$(bash ci/shadow-check "$OWN" 2>/dev/null)"

# ---------- check-abi ------------------------------------------------------------------------------------------------
# a work dir with a git history: pkgs/<name>/template + repo/binpkgs
setupw() { # <case> -> W
    W="$T/w.$1"; mkdir -p "$W/pkgs" "$W/repo/binpkgs"; ( cd "$W" && git init -q . && git config user.email t@t && git config user.name t )
}
tplw() { # name version revision
    mkdir -p "$W/pkgs/$1"; printf 'pkgname=%s\nversion=%s\nrevision=%s\n' "$1" "$2" "$3" > "$W/pkgs/$1/template"
}
commitw() { # subject [days ago]
    local d; d="$(date -d "${2:-0} days ago" -R)"
    ( cd "$W" && git add -A && GIT_AUTHOR_DATE="$d" GIT_COMMITTER_DATE="$d" git commit -q --allow-empty -m "$1" )
}
runabi() { ( cd "$W" && env REPO_DIR="$W/repo" PKGS_DIR="$W/pkgs" REPORT="$W/report.txt" "$@" bash "$ROOT/ci/check-abi" > "$W/out.txt" 2>&1 ); }
rev() { sed -n 's/^revision=//p' "$W/pkgs/$1/template"; }
mkstale() { mkpkg "$W/repo/binpkgs" "$1-1.0_1" "" "libjxl.so.0.12 libc.so.6" "$G"; }

echo "11. check-abi: stale package -> revision 1 -> 2, recorded"
setupw 11; mkstale noctalia; index "$W/repo/binpkgs"; tplw noctalia 1.0 1; commitw init; runabi
eq "revision bumped" 2 "$(rev noctalia)"
check "recorded in .abi_bumped" grep -q '^noctalia:' "$W/.abi_bumped"
check ".abi_ran exists" test -f "$W/.abi_ran"

echo "12. check-abi: healthy repo -> nothing touched"
setupw 12; mkpkg "$W/repo/binpkgs" fine-1.0_1 "" "libc.so.6" "$G"; index "$W/repo/binpkgs"; tplw fine 1.0 1; commitw init; runabi
eq "revision unchanged" 1 "$(rev fine)"
test ! -s "$W/.abi_bumped" && ok ".abi_bumped empty" || bad ".abi_bumped not empty"

echo "13. check-abi: template already differs from the published version -> not bumped (it is rebuilt anyway)"
setupw 13; mkstale noctalia; index "$W/repo/binpkgs"; tplw noctalia 1.1 1; commitw init; runabi
eq "untouched" 1 "$(rev noctalia)"

echo "14. check-abi: cooldown - bumped 2 hours ago -> waits"
setupw 14; mkstale noctalia; index "$W/repo/binpkgs"; tplw noctalia 1.0 1; commitw init; commitw "[abi-rebuild] noctalia" ; runabi
eq "untouched" 1 "$(rev noctalia)"
check "reported" grep -q 'cooldown' "$W/out.txt"

echo "15. check-abi: cooldown is per EXACT name (noctalia-greeter's bump must not delay noctalia)"
setupw 15; mkstale noctalia; index "$W/repo/binpkgs"; tplw noctalia 1.0 1; commitw init; commitw "[abi-rebuild] noctalia-greeter"; runabi
eq "noctalia is bumped" 2 "$(rev noctalia)"

echo "16. check-abi: a bump a day ago is outside the 20h cooldown"
setupw 16; mkstale noctalia; index "$W/repo/binpkgs"; tplw noctalia 1.0 1; commitw init 5; commitw "[abi-rebuild] noctalia" 1; runabi
eq "bumped again" 2 "$(rev noctalia)"

echo "17. check-abi: CAP - three bumps in a week and still stale -> no more bumps, alert file"
setupw 17; mkstale noctalia; index "$W/repo/binpkgs"; tplw noctalia 1.0 1; commitw init 9
commitw "[abi-rebuild] noctalia" 5; commitw "[abi-rebuild] noctalia" 3; commitw "[abi-rebuild] a noctalia b" 2; runabi
eq "untouched" 1 "$(rev noctalia)"
check "listed in .abi_stuck" grep -q '^noctalia:' "$W/.abi_stuck"
check "report explains" grep -q 'STILL stale' "$W/report.txt"

echo "18. check-abi: bumps older than the cap window do not count"
setupw 18; mkstale noctalia; index "$W/repo/binpkgs"; tplw noctalia 1.0 1; commitw init 20
commitw "[abi-rebuild] noctalia" 15; commitw "[abi-rebuild] noctalia" 12; commitw "[abi-rebuild] noctalia" 10; runabi
eq "bumped" 2 "$(rev noctalia)"
test ! -s "$W/.abi_stuck" && ok "no alert" || bad "alert raised"

echo "19. check-abi: a missing dependency is reported for a human, never 'fixed' by a bump"
setupw 19; mkpkg "$W/repo/binpkgs" ghostuser-1.0_1 "" "libc.so.6" "ghost>=1_1 $G"; index "$W/repo/binpkgs"; tplw ghostuser 1.0 1; commitw init; runabi
eq "untouched" 1 "$(rev ghostuser)"
check "in .abi_stuck" grep -q '^ghostuser:' "$W/.abi_stuck"

echo "20. check-abi: official repository unreachable -> does nothing, says so, no .abi_ran"
setupw 20; mkstale noctalia; index "$W/repo/binpkgs"; tplw noctalia 1.0 1; commitw init; runabi OFFICIAL_REPOS="$T/nope"
eq "untouched" 1 "$(rev noctalia)"
test ! -f "$W/.abi_ran" && ok "no .abi_ran (the alert issue is left alone)" || bad ".abi_ran exists"
check "report says skipped" grep -q 'skipped' "$W/report.txt"

echo "21. check-abi: stale package without a template here -> skipped quietly"
setupw 21; mkstale ghosttpl; index "$W/repo/binpkgs"; commitw init; runabi
test ! -s "$W/.abi_bumped" && ok "nothing bumped" || bad "bumped"

echo "22. check-abi: only revision= is changed in the template"
setupw 22; mkstale noctalia; index "$W/repo/binpkgs"; mkdir -p "$W/pkgs/noctalia"
printf 'pkgname=noctalia\nversion=1.0\nrevision=1\nmakedepends="a b"\nchecksum="abc"\n' > "$W/pkgs/noctalia/template"; commitw init; runabi
eq "only the revision line (line 3) differs" "3" "$(cd "$W" && git diff -U0 pkgs/noctalia/template | grep -E '^@@' | sed -E 's/^@@ -([0-9]+).*/\1/' | paste -sd,)"

echo "23. check-abi: a stale package does not need a git history (no .git) to be bumped"
setupw 23; mkstale noctalia; index "$W/repo/binpkgs"; tplw noctalia 1.0 1; rm -rf "$W/.git"; runabi
eq "bumped" 2 "$(rev noctalia)"

# ---------- update-shlibs --------------------------------------------------------------------------------------------
setups() { W="$T/s.$1"; mkdir -p "$W/pkgs" "$W/common" "$W/repo/binpkgs"; }
# shellcheck disable=SC2120
runs() { ( cd "$W" && env REPO_DIR="$W/repo" PKGS_DIR="$W/pkgs" SHLIBS="$W/common/shlibs" "$@" bash "$ROOT/ci/update-shlibs" > "$W/out.txt" 2>&1 ); }
tpls() { mkdir -p "$W/pkgs/$1"; : > "$W/pkgs/$1/template"; }

echo "24. update-shlibs: new soname added, old soname of the same library pruned, other lines kept"
setups 24; tpls hyprutils; tpls hyprlang
printf '# comment\nlibhyprutils.so.13 hyprutils-0.14.4_1\nlibhyprlang.so.2 hyprlang-0.6.8_3\n' > "$W/common/shlibs"
mkpkg "$W/repo/binpkgs" hyprutils-0.14.4_1 "libhyprutils.so.13" "" ""
mkpkg "$W/repo/binpkgs" hyprutils-0.15.0_1 "libhyprutils.so.14" "" ""
mkpkg "$W/repo/binpkgs" hyprlang-0.6.8_3 "libhyprlang.so.2" "" ""
runs
check "new soname added with the new pkgver" grep -qx 'libhyprutils.so.14 hyprutils-0.15.0_1' "$W/common/shlibs"
check "old soname pruned" bash -c "! grep -q 'libhyprutils.so.13' '$W/common/shlibs'"
check "unrelated line kept" grep -qx 'libhyprlang.so.2 hyprlang-0.6.8_3' "$W/common/shlibs"
check "comment kept" grep -qx '# comment' "$W/common/shlibs"
check ".shlibs_changed set" test -s "$W/.shlibs_changed"

echo "25. update-shlibs: second run changes nothing (idempotent)"
cp "$W/common/shlibs" "$W/before"; runs
check "file identical" cmp -s "$W/common/shlibs" "$W/before"
test ! -s "$W/.shlibs_changed" && ok ".shlibs_changed empty" || bad ".shlibs_changed set"

echo "26. update-shlibs: --dry-run prints but does not write"
setups 26; tpls hyprutils; : > "$W/common/shlibs"; mkpkg "$W/repo/binpkgs" hyprutils-0.15.0_1 "libhyprutils.so.14" "" ""
runs; rm -f "$W/common/shlibs"; : > "$W/common/shlibs"
( cd "$W" && REPO_DIR="$W/repo" PKGS_DIR="$W/pkgs" SHLIBS="$W/common/shlibs" bash "$ROOT/ci/update-shlibs" --dry-run > "$W/out.txt" 2>&1 )
check "says it would add" grep -q 'added   libhyprutils.so.14' "$W/out.txt"
test ! -s "$W/common/shlibs" && ok "file not written" || bad "file was written"

echo "27. update-shlibs: a line mapped to a DIFFERENT package is reported, not rewritten"
setups 27; tpls mine; printf 'libx.so.1 other-1_1\n' > "$W/common/shlibs"; mkpkg "$W/repo/binpkgs" mine-1_1 "libx.so.1" "" ""
runs
check "conflict reported" grep -q 'conflict libx.so.1' "$W/out.txt"
check "line untouched" grep -qx 'libx.so.1 other-1_1' "$W/common/shlibs"

echo "28. update-shlibs: a package without a template here is ignored"
setups 28; : > "$W/common/shlibs"; mkpkg "$W/repo/binpkgs" foreign-1_1 "libforeign.so.1" "" ""
runs
test ! -s "$W/common/shlibs" && ok "nothing added" || bad "added a line for a foreign package"

echo "29. update-shlibs: a pruned line is only removed when the SAME package provides another soname of that library"
setups 29; tpls hyprutils; printf 'libhyprutils.so.13 hyprutils-0.14.4_1\n' > "$W/common/shlibs"
mkpkg "$W/repo/binpkgs" hyprutils-0.15.0_1 "libother.so.1" "" ""
runs
check "line kept (nothing provably replaces it)" grep -qx 'libhyprutils.so.13 hyprutils-0.14.4_1' "$W/common/shlibs"

echo "30. update-shlibs: empty repository -> does nothing"
setups 30; printf 'liba.so.1 a-1_1\n' > "$W/common/shlibs"; runs
check "file untouched" grep -qx 'liba.so.1 a-1_1' "$W/common/shlibs"

# ---------- fake gh for alert-note / watch-official ------------------------------------------------------------------
cat > "$T/gh" <<'GH'
#!/bin/bash
echo "gh $*" >> "$C/gh.log"
case "$1 $2" in
    "issue list") [ -f "$C/issue.open" ] && cat "$C/issue.open" ;;
    "run list")   cat "$C/recent" 2>/dev/null || echo 0 ;;
esac
exit 0
GH
chmod +x "$T/gh"
setupg() { C="$T/g.$1"; mkdir -p "$C"; : > "$C/gh.log"; }
gh_calls() { grep -c "$1" "$C/gh.log"; }
runnote() { ( PATH="$T:$PATH" C="$C" RUN_URL=http://run bash "$ROOT/ci/alert-note" "$@" > "$C/out.txt" 2>&1 ); }

echo "31. alert-note: opens an issue when there are details"
setupg 31; echo "pkg: still stale" > "$C/details"; runnote abi-stuck "title" "$C/details"
eq "one issue created" 1 "$(gh_calls 'issue create')"
eq "label created" 1 "$(gh_calls 'label create')"

echo "32. alert-note: updates the open issue instead of opening another"
setupg 32; echo 7 > "$C/issue.open"; echo "pkg: still stale" > "$C/details"; runnote abi-stuck "title" "$C/details"
eq "no new issue" 0 "$(gh_calls 'issue create')"
eq "open issue edited" 1 "$(gh_calls 'issue edit 7')"

echo "33. alert-note: closes the open issue when there is nothing to report"
setupg 33; echo 7 > "$C/issue.open"; : > "$C/details"; runnote abi-stuck "title" "$C/details"
eq "issue closed" 1 "$(gh_calls 'issue close 7')"

echo "34. alert-note: nothing to report and nothing open -> does nothing"
setupg 34; : > "$C/details"; runnote abi-stuck "title" "$C/details"
eq "only the list call" 0 "$(gh_calls 'issue close')"

# ---------- watch-official -------------------------------------------------------------------------------------------
runwatch() { ( PATH="$T:$PATH" C="$C" OWN_REPO_URL="$1" GITHUB_REPOSITORY=x/y RUN_URL=http://run WATCH_MIN_GAP_HOURS=3 env "${@:2}" bash "$ROOT/ci/watch-official" > "$C/out.txt" 2>&1 ); }

echo "35. watch-official: stale package + no recent build -> starts the build workflow"
setupg 35; echo 0 > "$C/recent"; runwatch "$T/own1"
eq "workflow started" 1 "$(gh_calls 'workflow run build.yml')"

echo "36. watch-official: a build ran recently -> does not start another"
setupg 36; echo 1 > "$C/recent"; runwatch "$T/own1"
eq "not started" 0 "$(gh_calls 'workflow run')"
check "says why" grep -q 'not starting another' "$C/out.txt"

echo "37. watch-official: healthy repository -> starts nothing"
setupg 37; echo 0 > "$C/recent"; runwatch "$T/own2"
eq "not started" 0 "$(gh_calls 'workflow run')"

echo "38. watch-official: official repo unreachable -> warning, exit 0, starts nothing, closes nothing"
setupg 38; echo 0 > "$C/recent"; echo 5 > "$C/issue.open"; runwatch "$T/own1" OFFICIAL_REPOS="$T/nope"; rc=$?
eq "exit 0" 0 "$rc"
eq "not started" 0 "$(gh_calls 'workflow run')"
eq "no issue closed" 0 "$(gh_calls 'issue close')"
check "warning printed" grep -q '::warning::' "$C/out.txt"

echo "39. watch-official: shadowing found -> opens the 'shadowing' issue"
setupg 39; echo 0 > "$C/recent"; runwatch "$T/own8"
eq "shadowing issue created" 1 "$(gh_calls 'issue create --label shadowing')"

echo "40. watch-official: DRY_RUN never calls gh to change anything"
setupg 40; runwatch "$T/own1" DRY_RUN=1
eq "no workflow run" 0 "$(gh_calls 'workflow run')"
eq "no issue" 0 "$(gh_calls 'issue create')"

# ---------- the repository read over HTTP (what the hourly watcher really does) and an un-indexed folder ----------------
if command -v python3 >/dev/null 2>&1 && command -v curl >/dev/null 2>&1; then
    PORT=$((20000 + RANDOM % 20000))
    ( cd "$T/own1" && exec python3 -m http.server "$PORT" --bind 127.0.0.1 >/dev/null 2>&1 ) & SRV=$!
    trap 'kill $SRV 2>/dev/null; rm -rf "$T"' EXIT
    for _ in 1 2 3 4 5 6 7 8 9 10; do curl -fsS "http://127.0.0.1:$PORT/x86_64-repodata" -o /dev/null 2>/dev/null && break; sleep 0.5; done

    echo "41. abi-scan over http: only the index is downloaded, the libjxl case is still found"
    out="$(bash ci/abi-scan "http://127.0.0.1:$PORT" 2>/dev/null | tab)"
    check "noctalia reported" grep -qx 'stale@noctalia@libjxl.so.0.12' <<< "$out"

    echo "42. watch-official on a remote URL starts the build (it used to say 'nothing stale' without reading anything)"
    setupg 42; echo 0 > "$C/recent"; runwatch "http://127.0.0.1:$PORT"
    eq "workflow started" 1 "$(gh_calls 'workflow run build.yml')"

    echo "43. a repository URL that cannot be reached -> warning, exit 0, nothing started"
    setupg 43; echo 0 > "$C/recent"; runwatch "http://127.0.0.1:9"; rc=$?
    eq "exit 0" 0 "$rc"
    eq "not started" 0 "$(gh_calls 'workflow run')"
    check "warning printed" grep -q '::warning::' "$C/out.txt"
    kill "$SRV" 2>/dev/null
else
    echo "SKIPPED: python3/curl missing, the http tests (41-43) did not run"
fi

echo "44. shadow-check on a folder WITHOUT an index (what the build job passes) still finds the hyprpicker break"
OWN="$T/own44"; mkpkg "$OWN" hyprutils-0.14.4_1 "libhyprutils.so.13" "libc.so.6" "$G"      # deliberately not indexed
out="$(bash ci/shadow-check "$OWN" 2>/dev/null | tab)"
check "breaks line for hyprpicker" grep -qx 'breaks@hyprutils@hyprpicker@libhyprutils.so.10' <<< "$out"

echo "45. no official repository configured on the machine -> falls back to OFFICIAL_DEFAULT"
out="$(env -u OFFICIAL_REPOS XB_DEFAULT_REPO="$OFF" bash ci/abi-scan "$T/own1" 2>/dev/null | tab)"
check "still works" grep -qx 'stale@noctalia@libjxl.so.0.12' <<< "$out"
# ---------- fixes of the review of the first version ------------------------------------------------------------------
# a tiny web server for "the repository is a URL" (the hourly watcher reads your GitHub release that way)
SRV_PIDS=""
serve() { # <dir> -> echoes the URL
    local port; port="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
    ( cd "$1" && exec python3 -m http.server "$port" --bind 127.0.0.1 >/dev/null 2>&1 ) &
    SRV_PIDS="$SRV_PIDS $!"
    for _ in 1 2 3 4 5 6 7 8 9 10; do curl -fsS -o /dev/null "http://127.0.0.1:$port/" 2>/dev/null && break; sleep 0.3; done
    echo "http://127.0.0.1:$port"
}
trap 'kill $SRV_PIDS 2>/dev/null; rm -rf "$T"' EXIT

if command -v python3 >/dev/null 2>&1 && command -v curl >/dev/null 2>&1; then
echo "41. (claim 3) a repository served over HTTP is checked like a local one"
URL="$(serve "$T/own1")"
out="$(bash ci/abi-scan "$URL" 2>/dev/null | tab)"
check "noctalia found through the URL" grep -qx 'stale@noctalia@libjxl.so.0.12' <<< "$out"
check "nordend found through the URL" grep -qx 'stale@nordend@libjxl.so.0.12' <<< "$out"
check "healthy package not reported" bash -c "! grep -q fine <<< '$out'"
check "same answer as the local directory" test "$out" = "$(bash ci/abi-scan "$T/own1" 2>/dev/null | tab)"

echo "42. (claims 3/4) a SIGNED repository over HTTP: the key question must not break the check"
if command -v openssl >/dev/null 2>&1; then
    SIG="$T/own_signed"; mkdir -p "$SIG"; cp "$T"/own1/*.xbps "$SIG"/
    openssl genrsa -out "$T/key.pem" 2048 2>/dev/null
    xbps-rindex -a "$SIG"/*.xbps >/dev/null 2>&1
    xbps-rindex --sign --signedby "test <t@t>" --privkey "$T/key.pem" "$SIG" >/dev/null 2>&1
    xbps-rindex --sign-pkg --privkey "$T/key.pem" "$SIG"/*.xbps >/dev/null 2>&1
    SURL="$(serve "$SIG")"
    out="$(bash ci/abi-scan "$SURL" 2>/dev/null | tab)"
    check "signed repo: noctalia found" grep -qx 'stale@noctalia@libjxl.so.0.12' <<< "$out"
    check "signed repo: shadow-check runs too" bash -c "bash ci/shadow-check '$SURL' >/dev/null 2>&1"
    # the mechanism, so a future xbps that stops asking is noticed: plain -y with nothing on stdin
    R="$(mktemp -d -p "$T")"; mkdir -p "$R/etc/xbps.d" "$R/var/db/xbps"
    check "(documents the cause) xbps-install -Sy with closed stdin fails on the key question" bash -c "! xbps-install -S -y -r '$R' -C '$R/etc/xbps.d' -R '$SURL' </dev/null >/dev/null 2>&1"
else
    echo "  skip openssl missing"
fi
else
    echo "  skip python3/curl missing (tests 41-42)"
fi

echo "43. (claim 2) a machine without any xbps configuration falls back to the default official repository"
if ls /usr/share/xbps.d/*.conf /etc/xbps.d/*.conf >/dev/null 2>&1 && grep -qh '^[[:space:]]*repository=' /usr/share/xbps.d/*.conf /etc/xbps.d/*.conf 2>/dev/null; then
    echo "  skip this machine has its own xbps repository configuration"
else
    out="$(unset OFFICIAL_REPOS; XB_DEFAULT_REPO="$OFF" bash ci/abi-scan "$T/own1" 2>/dev/null | tab)"
    check "default repository used: libjxl case still found" grep -qx 'stale@noctalia@libjxl.so.0.12' <<< "$out"
    out="$(unset OFFICIAL_REPOS; XB_DEFAULT_REPO="$T/nowhere" bash ci/abi-scan "$T/own1" 2>/dev/null | tab)"
    check "unreachable default -> skipped line, not a crash" grep -q '^skipped@' <<< "$out"
fi

# a git repository with automatic-rebuild commits, for the watcher
gitw() { # <dir> <commit subject>...
    local d="$1"; shift; mkdir -p "$d"
    ( cd "$d" && { [ -d .git ] || git init -q; for m in "$@"; do git -c user.name=t -c user.email=t@t commit -q --allow-empty -m "$m"; done; } )
}
runwatch_in() { ( cd "$1" && PATH="$T:$PATH" C="$C" OWN_REPO_URL="$2" GITHUB_REPOSITORY=x/y RUN_URL=http://run WATCH_MIN_GAP_HOURS=3 env "${@:3}" bash "$ROOT/ci/watch-official" > "$C/out.txt" 2>&1 ); }

echo "44. (claim 10) stale packages that were already rebuilt 3 times in 7 days -> no build is started"
setupg 44; echo 0 > "$C/recent"
gitw "$T/g44" "start" "[abi-rebuild] noctalia nordend" "[abi-rebuild] noctalia nordend" "[abi-rebuild] noctalia nordend"
runwatch_in "$T/g44" "$T/own1" ABI_COOLDOWN_HOURS=0
eq "no build started" 0 "$(gh_calls 'workflow run')"
check "says it gave up and why" grep -q 'did not fix it' "$C/out.txt"

echo "45. (claim 10) rebuilt within the cooldown -> waits, no build"
setupg 45; echo 0 > "$C/recent"
gitw "$T/g45" "start" "[abi-rebuild] noctalia nordend"
runwatch_in "$T/g45" "$T/own1"
eq "no build started" 0 "$(gh_calls 'workflow run')"
check "says it waits" grep -q 'waiting' "$C/out.txt"

echo "46. (claim 10) only ONE of the stale packages is stuck -> the other still gets its build"
setupg 46; echo 0 > "$C/recent"
gitw "$T/g46" "start" "[abi-rebuild] noctalia" "[abi-rebuild] noctalia" "[abi-rebuild] noctalia"
runwatch_in "$T/g46" "$T/own1" ABI_COOLDOWN_HOURS=0
eq "build started for nordend" 1 "$(gh_calls 'workflow run build.yml')"
check "mentions noctalia as stuck" grep -q 'noctalia is stale and' "$C/out.txt"

echo "47. (claim 10) exact names: bumps of noctalia-greeter do not count for noctalia"
setupg 47; echo 0 > "$C/recent"
gitw "$T/g47" "start" "[abi-rebuild] noctalia-greeter" "[abi-rebuild] noctalia-greeter" "[abi-rebuild] noctalia-greeter"
runwatch_in "$T/g47" "$T/own1" ABI_COOLDOWN_HOURS=0
eq "build started" 1 "$(gh_calls 'workflow run build.yml')"

echo "48. (claim 1) install-xbps-static: default directory is writable without root, tools end up on the PATH"
if command -v curl >/dev/null 2>&1 && command -v tar >/dev/null 2>&1 && command -v xz >/dev/null 2>&1; then
    FT="$T/fake-static"; mkdir -p "$FT/usr/bin"
    for t in install query rindex create; do printf '#!/bin/sh\necho fake\n' > "$FT/usr/bin/xbps-$t.static"; chmod +x "$FT/usr/bin/xbps-$t.static"; done
    ( cd "$FT" && tar -cJf "$T/xbps-static.tar.xz" usr )
    RT="$T/runner-temp"; mkdir -p "$RT"; : > "$T/gh_path"; had_opt=0; [ -e /opt/xbps ] && had_opt=1
    out="$(env -i PATH=/usr/bin:/bin HOME="$T" RUNNER_TEMP="$RT" GITHUB_PATH="$T/gh_path" XBPS_STATIC_URL="file://$T/xbps-static.tar.xz" bash ci/install-xbps-static 2>&1)"; rc=$?
    eq "exit 0" 0 "$rc"
    check "installed under RUNNER_TEMP, not /opt" test -x "$RT/xbps-static/bin/xbps-install"
    check "all four tools linked without the .static suffix" test -x "$RT/xbps-static/bin/xbps-create"
    check "directory added to GITHUB_PATH" grep -qx "$RT/xbps-static/bin" "$T/gh_path"
    check "nothing created in /opt" test "$([ -e /opt/xbps ] && echo 1 || echo 0)" = "$had_opt"
    out="$(env -i PATH=/usr/bin:/bin HOME="$T" TMPDIR="$T/tmpd" XBPS_STATIC_URL="file://$T/xbps-static.tar.xz" bash ci/install-xbps-static "/proc/nope" 2>&1)"; rc=$?
    eq "an unwritable directory -> exit 1 with a clear message" 1 "$rc"
    check "message names the directory" grep -q 'cannot create /proc/nope' <<< "$out"
else
    echo "  skip curl/tar/xz missing"
fi

echo "49. (claim 11) check-abi matches the package name exactly (foo does not pick up foo-2d)"
OWN="$T/own49"; mkdir -p "$T/w49/pkgs/foo" "$T/w49/repo"
mkpkg "$OWN" foo-2d-9_1 "" "libjxl.so.0.12 libc.so.6" "$G"; mkpkg "$OWN" foo-1_1 "" "libjxl.so.0.12 libc.so.6" "$G"; index "$OWN"
mkdir -p "$T/w49/repo/binpkgs"; cp "$OWN"/*.xbps "$OWN"/*-repodata "$T/w49/repo/binpkgs/" 2>/dev/null
printf 'pkgname=foo\nversion=1\nrevision=1\n' > "$T/w49/pkgs/foo/template"
( cd "$T/w49" && REPO_DIR="$T/w49/repo" PKGS_DIR="$T/w49/pkgs" REPORT="$T/w49/r.txt" bash "$ROOT/ci/check-abi" >/dev/null 2>&1 )
eq "foo bumped normally (published foo-1_1 matched, not foo-2d-9_1)" "revision=2" "$(grep '^revision=' "$T/w49/pkgs/foo/template")"

echo
echo "passed: $pass  failed: $fail"
[ "$fail" = 0 ]
