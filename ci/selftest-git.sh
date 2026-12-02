#!/bin/bash
# Self-test for ci/commit-abi-bumps and ci/propose-autofix against throw-away git repos and a fake gh.
cd "$(dirname "$0")/.." || exit 2
ROOT="$PWD"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "  ok   $*"; }
bad() { fail=$((fail + 1)); echo "  FAIL $*"; }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$GHLOG"
case "$1 $2" in "pr create") [ -n "$PR_FAILS" ] && exit 1 ;; esac
exit 0
EOF
chmod +x "$T/bin/gh"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

mk() { # case -> $W (work clone) + remote $R, main branch with pkgs a, b
    R="$T/$1.git"; W="$T/$1"; git init -q --bare -b main "$R"; git clone -q "$R" "$W" 2>/dev/null
    ( cd "$W" && git config user.name t && git config user.email t@t && mkdir -p pkgs/a pkgs/b \
      && printf 'version=1\nrevision=1\n' > pkgs/a/template && printf 'version=1\nrevision=1\nmakedepends="x"\n' > pkgs/b/template \
      && git add -A && git commit -qm init && git push -q origin HEAD:main ) 
}
remote_show() { git --git-dir="$R" show "$1" 2>/dev/null; }

echo "C. library-change bump is committed on main, and ONLY the bump"
mk c; ( cd "$W" && sed -i 's/^revision=1/revision=2/' pkgs/a/template && echo 'makedepends="y x"' >> pkgs/b/template && echo 'a: needs libold (revision 1 -> 2)' > .abi_bumped \
  && BRANCH=main bash "$ROOT/ci/commit-abi-bumps" > out.txt 2>&1 )
check "remote has an [abi-rebuild] commit" bash -c "git --git-dir='$R' log main --format=%s | grep -q '^\[abi-rebuild\] a'"
check "a: revision 2 on remote" bash -c "git --git-dir='$R' show main:pkgs/a/template | grep -q '^revision=2'"
check "b (not bumped): untouched on remote" bash -c "! git --git-dir='$R' show main:pkgs/b/template | grep -q 'y x'"
check "workspace still has b's other change" grep -q 'y x' "$W/pkgs/b/template"

echo "C2. nothing to bump -> nothing happens"
mk c2; ( cd "$W" && : > .abi_bumped && BRANCH=main bash "$ROOT/ci/commit-abi-bumps" > out.txt 2>&1 )
check "no commit" test "$(git --git-dir="$R" rev-list --count main)" = 1

echo "C3. remote moved on meanwhile -> rebase and push"
mk c3; ( cd "$T" && git clone -q "$R" other 2>/dev/null && cd other && git config user.name o && git config user.email o@o && echo hi > f && git add f && git commit -qm other && git push -q origin HEAD:main )
( cd "$W" && sed -i 's/^revision=1/revision=2/' pkgs/a/template && echo 'a: x' > .abi_bumped && BRANCH=main bash "$ROOT/ci/commit-abi-bumps" > out.txt 2>&1 )
check "both commits on remote" test "$(git --git-dir="$R" rev-list --count main)" = 3

echo "D. auto-fix goes to a branch + PR, never to main"
mk d; : > "$T/gh.log"; ( cd "$W" && sed -i 's/makedepends="x"/makedepends="libz-devel x"/' pkgs/b/template && echo 'b: [added-makedepends:libz-devel]' > .autofixed \
  && env PATH="$T/bin:$PATH" GHLOG="$T/gh.log" ON_MAIN=true RUN_ID=42 bash "$ROOT/ci/propose-autofix" > out.txt 2>&1 )
check "main on remote unchanged" test "$(git --git-dir="$R" rev-list --count main)" = 1
check "branch autofix/run-42 has the fix" bash -c "git --git-dir='$R' show autofix/run-42:pkgs/b/template | grep -q libz-devel"
check "pull request requested" grep -q 'pr create' "$T/gh.log"

echo "D2. not on main: nothing pushed"
mk d2; ( cd "$W" && sed -i 's/makedepends="x"/makedepends="libz-devel x"/' pkgs/b/template && echo 'b: [x]' > .autofixed && env PATH="$T/bin:$PATH" GHLOG="$T/gh.log" ON_MAIN=false bash "$ROOT/ci/propose-autofix" > out.txt 2>&1 )
check "no branch on remote" bash -c "! git --git-dir='$R' branch | grep -q autofix"

echo "D3. PR creation refused -> still succeeds and says how to fix it"
mk d3; ( cd "$W" && sed -i 's/makedepends="x"/makedepends="libz-devel x"/' pkgs/b/template && echo 'b: [x]' > .autofixed && env PATH="$T/bin:$PATH" GHLOG="$T/gh.log" PR_FAILS=1 ON_MAIN=true RUN_ID=9 bash "$ROOT/ci/propose-autofix" > out.txt 2>&1; echo "rc=$?" >> out.txt )
check "exit 0" grep -q 'rc=0' "$W/out.txt"
check "tells you how to fix" grep -q 'Allow GitHub Actions' "$W/out.txt"
check "branch was pushed anyway" bash -c "git --git-dir='$R' branch | grep -q autofix/run-9"

echo "D4. no autofix -> nothing"
mk d4; ( cd "$W" && : > .autofixed && env PATH="$T/bin:$PATH" GHLOG="$T/gh.log" ON_MAIN=true bash "$ROOT/ci/propose-autofix" > out.txt 2>&1 )
check "nothing proposed" grep -q 'no template was changed' "$W/out.txt"

echo
echo "passed: $pass  failed: $fail"
[ "$fail" = 0 ]
