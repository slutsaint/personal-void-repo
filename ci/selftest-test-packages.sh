#!/bin/bash
# Self-test for ci/test-packages with fake xbps-install / xbps-query / xbps-uhelper / ldd. No Void needed.
cd "$(dirname "$0")/.." || exit 2
ROOT="$PWD"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "  ok   $*"; }
bad() { fail=$((fail + 1)); echo "  FAIL $*"; }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }

mkdir -p "$T/bin"
cat > "$T/bin/xbps-install" <<'EOF'
#!/bin/bash
pk=(); while [ $# -gt 0 ]; do case "$1" in -R) shift ;; -*) ;; *) pk+=("$1") ;; esac; shift; done
bad=0; for p in "${pk[@]}"; do [ -f "$C/fail.install.$p" ] && { echo "ERROR: $p: broken, unresolvable shlib 'libjxl.so.0.12'"; bad=1; }; done
[ "$bad" = 1 ] && exit 1
for p in "${pk[@]}"; do touch "$C/installed.$p"; done; exit 0
EOF
cat > "$T/bin/xbps-query" <<'EOF'
#!/bin/bash
case "$1" in
  -p) [ -f "$C/$2.$3" ] && cat "$C/$2.$3" ;;
  -f) [ -f "$C/files.$2" ] && cat "$C/files.$2" ;;
esac; exit 0
EOF
cat > "$T/bin/xbps-uhelper" <<'EOF'
#!/bin/bash
# cmpver a b: 0 equal, 1 a newer, 255 a older
a="${2//_/.}"; b="${3//_/.}"
[ "$a" = "$b" ] && exit 0
[ "$(printf '%s\n%s\n' "$a" "$b" | sort -V | head -n1)" = "$a" ] && exit 255 || exit 1
EOF
cat > "$T/bin/ldd" <<'EOF'
#!/bin/bash
b="$(basename "$1")"; [ -f "$C/ldd.$b" ] && cat "$C/ldd.$b"; exit 0
EOF
chmod +x "$T/bin/"*

# setup <n> "<pkg:ver:rev[:deps]> ..." : template + built xbps file + defaults for each package
setup() {
    W="$T/w.$1"; C="$W/c"; mkdir -p "$W/pkgs" "$W/repo/binpkgs" "$W/root/usr/bin" "$W/common" "$C"
    : > "$W/.built"; : > "$W/.autofixed"; : > "$W/.failed"; : > "$W/env"
    local spec p v r d
    for spec in $2; do
        IFS=: read -r p v r d <<< "$spec"
        mkdir -p "$W/pkgs/$p"
        printf 'pkgname=%s\nversion=%s\nrevision=%s\nmakedepends="%s"\n' "$p" "$v" "$r" "${d//,/ }" > "$W/pkgs/$p/template"
        touch "$W/repo/binpkgs/$p-${v}_$r.x86_64.xbps"
        echo "$p" >> "$W/.built"
        echo "$p-${v}_$r" > "$C/pkgver.$p"
        printf '/usr/bin/%s\n' "$p" > "$C/files.$p"
        printf '\177ELF' > "$W/root/usr/bin/$p"
    done
    echo "# none" > "$W/smoke"
}
runit() {
    ( cd "$W" && env C="$C" PATH="$T/bin:$PATH" REPO_DIR="$W/repo" PKGS_DIR="$W/pkgs" COMMON_DIR="$W/common" REPORT="$W/report.txt" \
        SMOKE_FILE="$W/smoke" ROOT_PREFIX="$W/root" GITHUB_ENV="$W/env" bash "$ROOT/ci/test-packages" > "$W/out.txt" 2>&1 ); }
xb() { compgen -G "$W/repo/binpkgs/$1*" >/dev/null; }

echo "1. everything fine"
setup 1 "p1:1.0:1 p2:2.0:1 p3:3.0:1"; runit
check "exit/ran" grep -q 'passed:' "$W/out.txt"
check "nothing failed" test ! -s "$W/.failed"
check "all still built" test "$(wc -l < "$W/.built")" = 3
check "files kept" xb p2-2.0_1

echo "2. group install fails -> only the guilty package and its dependents are dropped"
setup 2 "old:1:2 lib:1:1 app:1:1:lib"; touch "$C/fail.install.lib" "$C/fail.install.old"; runit
check "old rejected" grep -q '^old ' "$W/.failed"
check "reason mentions shlib" grep -q 'unresolvable shlib' "$W/report.txt"
check "old file deleted" bash -c "! compgen -G '$W/repo/binpkgs/old-*'"
check "dependent app dropped too" grep -q '^app ' "$W/.failed"
check ".built is empty" test ! -s "$W/.built"
check "BUILT_ANY=false exported" grep -q BUILT_ANY=false "$W/env"

echo "2b. one bad package, an independent one stays published"
setup 2b "good:1:1 bad:1:1"; touch "$C/fail.install.bad"; runit
check "good kept in .built" grep -qx good "$W/.built"
check "good file kept" xb good-1_1
check "bad dropped" grep -q '^bad ' "$W/.failed"

echo "3. wrong version installed (official package won)"
setup 3 "lib:2:1 app:1:1:lib"; echo "lib-0.11.0_1" > "$C/pkgver.lib"; runit
check "lib rejected" grep -q '^lib ' "$W/.failed"
check "dependent rejected" grep -q '^app ' "$W/.failed"

echo "4. ldd finds a missing library"
setup 4 "good:1:1 badlink:1:1"; echo "	libjxl.so.0.12 => not found" > "$C/ldd.badlink"; runit
check "badlink rejected" grep -q '^badlink ' "$W/.failed"
check "good kept" grep -qx good "$W/.built"

echo "5. common/shlibs says it provides a soname it does not"
setup 5 "lib:1:1"; echo "libx.so.5 lib-1_1" > "$W/common/shlibs"; echo "libx.so.6" > "$C/shlib-provides.lib"; runit
check "soname moved: reported" grep -q 'libx.so.5' "$W/report.txt"
check "soname moved: NOT rejected (update-shlibs repairs the line)" test ! -s "$W/.failed"
check "soname moved: package file kept" xb lib-1_1
check "soname moved: still in .built" grep -qx lib "$W/.built"
check "soname moved: drift recorded" grep -q '^lib: libx.so.5 -> libx.so.6' "$W/.shlibs_drift"

echo "5b. common/shlibs says a library it does not provide at all"
setup 5b "lib:1:1"; echo "libx.so.5 lib-1_1" > "$W/common/shlibs"; echo "liby.so.1" > "$C/shlib-provides.lib"; runit
check "other library: rejected" grep -q '^lib ' "$W/.failed"
check "other library: file deleted" bash -c "! compgen -G '$W/repo/binpkgs/lib-*'"

echo "6. common/shlibs asks for a newer version than built"
setup 6 "lib:1.0:1"; echo "libx.so.5 lib-1.1_1" > "$W/common/shlibs"; echo "libx.so.5" > "$C/shlib-provides.lib"; runit
check "reported" grep -q 'asks for' "$W/report.txt"

echo "7. common/shlibs fine (older minimum), and a package without a line"
setup 7 "lib:1.2:1 other:1:1"; echo "libx.so.5 lib-1.1_1" > "$W/common/shlibs"; echo "libx.so.5" > "$C/shlib-provides.lib"; runit
check "no failures" test ! -s "$W/.failed"

echo "8. smoke: missing file blocks, failing run only warns"
setup 8 "a:1:1 b:1:1"; printf 'file a /usr/bin/nope\nrun b false\nfile b /usr/bin/b\n' > "$W/smoke"; runit
check "missing file blocks a" grep -q '^a ' "$W/.failed"
check "failing run does not block b" grep -qx b "$W/.built"
check "but warns" grep -q 'warning' "$W/out.txt"

echo "9. auto-fixed template of a rejected package leaves .autofixed"
setup 9 "a:1:1 b:1:1"; touch "$C/fail.install.a"; printf 'a: [added]\nb: [added]\n' > "$W/.autofixed"; runit
check "a removed" bash -c "! grep -q '^a:' '$W/.autofixed'"
check "b kept" grep -q '^b:' "$W/.autofixed"

echo "10. nothing built"
setup 10 ""; : > "$W/.built"; runit
check "exit ok" grep -q 'nothing was built' "$W/out.txt"

echo
echo "passed: $pass  failed: $fail"
[ "$fail" = 0 ]
