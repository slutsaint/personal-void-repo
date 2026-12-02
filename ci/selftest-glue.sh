#!/bin/bash
# Self-test for ci/lint-templates, ci/failure-kind and ci/alert-issue (fake xlint and fake gh).
cd "$(dirname "$0")/.." || exit 2
ROOT="$PWD"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "  ok   $*"; }
bad() { fail=$((fail + 1)); echo "  FAIL $*"; }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }
mkdir -p "$T/bin"
cat > "$T/xlint" <<'EOF'
#!/bin/bash
grep -q 'BAD' "$1" && { echo "$1:17: license LGPL-3.0-only should not be installed"; exit 1; }; exit 0
EOF
cat > "$T/bin/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$GHLOG"
case "$1 $2" in "issue list") [ -n "$OPEN_ISSUE" ] && echo "$OPEN_ISSUE" ;; esac
exit 0
EOF
chmod +x "$T/xlint" "$T/bin/gh"

echo "A. lint: a broken template only drops that package"
W="$T/a"; mkdir -p "$W/pkgs/good" "$W/pkgs/bad" "$W/.to_build"; echo 'x=1' > "$W/pkgs/good/template"; echo 'BAD' > "$W/pkgs/bad/template"
printf 'x86_64:bad:1:1\nx86_64:good:1:1\n' > "$W/.to_build/x86_64"; : > "$W/env"
( cd "$W" && TO_BUILD="bad good" PKGS_DIR=./pkgs REPORT=r.txt XLINT="$T/xlint" GITHUB_ENV="$W/env" bash "$ROOT/ci/lint-templates" > out.txt 2>&1 )
check "bad recorded as failed" grep -qx 'bad (lint)' "$W/.failed"
check "bad recorded in .lint_failed" grep -qx bad "$W/.lint_failed"
check "good not failed" bash -c "! grep -q good '$W/.failed'"
check "bad removed from build list" bash -c "! grep -q bad '$W/.to_build/x86_64'"
check "good kept in build list" grep -q good "$W/.to_build/x86_64"
check "TO_BUILD exported without bad" grep -qx 'TO_BUILD=good' "$W/env"
check "report names the problem" grep -q LGPL "$W/r.txt"
check "an ::error:: annotation is printed" grep -q '::error::bad' "$W/out.txt"

echo "A2. lint: nothing fails"
W="$T/a2"; mkdir -p "$W/pkgs/g" "$W/.to_build"; echo 'x=1' > "$W/pkgs/g/template"; echo 'x86_64:g:1:1' > "$W/.to_build/x86_64"; : > "$W/env"
( cd "$W" && TO_BUILD="g" PKGS_DIR=./pkgs REPORT=r.txt XLINT="$T/xlint" GITHUB_ENV="$W/env" bash "$ROOT/ci/lint-templates" > out.txt 2>&1 )
check ".failed empty" test ! -s "$W/.failed"
check "TO_BUILD unchanged" grep -qx 'TO_BUILD=g' "$W/env"

echo "B. failure-kind (the retry decision)"
fk() { ( cd "$T/fk" && bash "$ROOT/ci/failure-kind" ); }
mkdir -p "$T/fk"; cd "$T/fk" || exit 2
: > .failed; : > .network_failed;                                  check "nothing failed -> none"    test "$(fk)" = none
printf 'a (x86_64)\n' > .failed;                                   check "real build error -> real"  test "$(fk)" = real
printf 'a (x86_64)\n' > .failed; printf 'a (x86_64)\n' > .network_failed; check "only network -> network" test "$(fk)" = network
printf 'a (x86_64)\nb (x86_64)\n' > .failed;                       check "network + real -> real"    test "$(fk)" = real
printf 'bad (lint)\n' > .failed; : > .network_failed;              check "lint failure -> real (never retried)" test "$(fk)" = real
rm -f .failed .network_failed;                                     check "no files at all -> none"   test "$(fk)" = none
cd "$ROOT" || exit 2

echo "C. alert issue"
al() { ( cd "$T" && env PATH="$T/bin:$PATH" GHLOG="$T/gh.log" OPEN_ISSUE="$OPEN" BUILD_RESULT="$1" FINAL="$2" FAILED="$3" RUN_URL=http://run bash "$ROOT/ci/alert-issue" >/dev/null 2>&1 ); }
: > "$T/gh.log"; OPEN=""; al failure true "hyprlang (x86_64)"
check "final failure, no issue yet -> create" grep -q 'issue create' "$T/gh.log"
check "issue body names the package" grep -q 'hyprlang' "$T/gh.log"
: > "$T/gh.log"; OPEN=7; al failure true "x (x86_64)"
check "final failure, issue open -> edit (no new email)" grep -q 'issue edit 7' "$T/gh.log"
check "...and no second issue" bash -c "! grep -q 'issue create' '$T/gh.log'"
: > "$T/gh.log"; OPEN=7; al failure false "x"
check "failure that will be retried -> silent" bash -c "! grep -qE 'issue (create|edit)' '$T/gh.log'"
: > "$T/gh.log"; OPEN=7; al success false ""
check "success, issue open -> close" grep -q 'issue close 7' "$T/gh.log"
: > "$T/gh.log"; OPEN=""; al success false ""
check "success, no issue -> nothing" bash -c "! grep -qE 'issue (create|close|edit)' '$T/gh.log'"
: > "$T/gh.log"; OPEN=7; al cancelled true ""
check "cancelled -> nothing" bash -c "! grep -qE 'issue (create|close|edit)' '$T/gh.log'"

echo
echo "passed: $pass  failed: $fail"
[ "$fail" = 0 ]
