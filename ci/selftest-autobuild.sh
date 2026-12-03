#!/bin/bash
# Self-test for ./autobuild with a fake builder and a fake xlocate (no network, no Void needed).
#   bash ci/selftest-autobuild.sh
cd "$(dirname "$0")/.." || exit 2
ROOT="$PWD"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "  ok   $*"; }
bad() { fail=$((fail + 1)); echo "  FAIL $*"; }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }

# fake builder: attempt N prints $C/log.N (else $C/log.last) and fails, unless $C/okall exists or
# $C/ok.N exists and the template contains the pattern inside it (then it "builds").
cat > "$T/runner" <<'EOF'
#!/bin/bash
n=$(( $(cat "$C/count" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$C/count"
if [ -f "$C/okall" ]; then echo "fake build ok"; exit 0; fi
if [ -f "$C/ok.$n" ] && grep -qE -f "$C/ok.$n" "$PKGS_DIR/$2/template"; then echo "fake build ok"; exit 0; fi
if [ -f "$C/log.$n" ]; then cat "$C/log.$n"; else cat "$C/log.last"; fi
exit 1
EOF
# fake xlocate: -S succeeds (unless $C/xl.broken); -F PATTERN greps $C/xl.db for the fixed string
cat > "$T/xlocate" <<'EOF'
#!/bin/bash
[ -f "$C/xl.broken" ] && exit 1
[ "$1" = "-S" ] && exit 0
[ "$1" = "-F" ] && grep -F -- "$2" "$C/xl.db"
exit 0
EOF
cat > "$T/fakeshlibs" <<'EOF'
#!/bin/bash
# fake ci/update-shlibs: appends $C/shlibs.add to $SHLIBS (if that file exists) and says so
[ -f "$C/shlibs.add" ] || exit 0
cat "$C/shlibs.add" >> "$SHLIBS"; echo changed > .shlibs_changed
EOF
chmod +x "$T/runner" "$T/xlocate" "$T/fakeshlibs"
cat > "$T/hints" <<'EOF'
msgfmt gettext
EOF

# setup <case>: fresh work dir with package "p" (template with both dependency lines)
setup() {
    W="$T/w.$1"; C="$W/c"; mkdir -p "$W/pkgs/p" "$W/tb" "$C"
    cat > "$W/pkgs/p/template" <<'EOF'
pkgname=p
version=1
revision=1
hostmakedepends="pkg-config"
makedepends="zlib-devel"
EOF
    echo "x86_64:p:1:1" > "$W/tb/x86_64"
    : > "$C/xl.db"
}
# shellcheck disable=SC2120
runit() { # [extra env...]
    ( cd "$W" && env C="$C" PKGS_DIR="$W/pkgs" TO_BUILD_DIR="$W/tb" REPORT="$W/report.txt" BUILD_RUNNER="$T/runner" \
        XLOCATE="$T/xlocate" HINTS_FILE="$T/hints" UPDATE_SHLIBS="$T/fakeshlibs" SHLIBS="$W/common/shlibs" RETRY_SLEEP=0 GITHUB_ENV="$W/env" "$@" bash "$ROOT/autobuild" > "$W/out.txt" 2>&1 )
}
tpl() { cat "$W/pkgs/p/template"; }
has() { grep -qE -- "$1" "$W/pkgs/p/template"; }
cnt() { cat "$C/count" 2>/dev/null || echo 0; }
rpt() { grep -qiE -- "$1" "$W/report.txt"; }
fl() { [ -s "$W/.failed" ]; }

echo "1. plain success"
setup 1; touch "$C/okall"; runit
check "built listed" grep -qx p "$W/.built"
check "no failure" test ! -s "$W/.failed"
check "template unchanged" test "$(tpl)" = "$(cat <<'EOF'
pkgname=p
version=1
revision=1
hostmakedepends="pkg-config"
makedepends="zlib-devel"
EOF
)"
check "BUILT_ANY exported" grep -q BUILT_ANY=true "$W/env"

echo "2. meson: Dependency \"libfoo\" not found -> exactly one -devel"
setup 2; echo 'meson.build:5:0: ERROR: Dependency "libfoo" not found, tried pkgconfig' > "$C/log.1"
echo 'libfoo-devel-1.0_1  /usr/lib/pkgconfig/libfoo.pc' > "$C/xl.db"; echo 'makedepends="libfoo-devel ' > "$C/ok.2"; runit
check "libfoo-devel added to makedepends" has '^makedepends="libfoo-devel '
check "2 attempts" test "$(cnt)" = 2
check "autofixed listed" grep -q '^p:' "$W/.autofixed"
check "AUTOFIXED exported" grep -q AUTOFIXED=true "$W/env"
check "built" grep -qx p "$W/.built"

echo "3. cmake: optional module missing first, REQUIRED one is the real error"
setup 3; cat > "$C/log.1" <<'EOF'
-- Checking for module 'optthing'
--   No package 'optthing' found
-- Checking for module 'libreq'
--   No package 'libreq' found
CMake Error at /usr/share/cmake/Modules/FindPkgConfig.cmake:619 (message):
  A required package was not found
EOF
printf 'libreq-devel-1_1  /usr/lib/pkgconfig/libreq.pc\noptthing-devel-1_1 /usr/lib/pkgconfig/optthing.pc\n' > "$C/xl.db"; echo 'libreq-devel' > "$C/ok.2"; runit
check "libreq-devel added (the required one)" has 'libreq-devel'
check "optional one not added" bash -c "! grep -q optthing-devel '$W/pkgs/p/template'"
check "built" grep -qx p "$W/.built"

echo "4. only OPTIONAL modules missing, real error is unrelated -> clean failure"
setup 4; cat > "$C/log.last" <<'EOF'
-- Checking for module 'optthing'
--   No package 'optthing' found
c++: error: something is broken
EOF
printf 'optthing-devel-1_1  /usr/lib/pkgconfig/optthing.pc\n' > "$C/xl.db"; runit
check "template unchanged" bash -c "! grep -q optthing '$W/pkgs/p/template'"
check "failed listed" fl
check "1 attempt only" test "$(cnt)" = 1
check "no BUILT" test ! -s "$W/.built"

echo "5. cmake config-mode package"
setup 5; cat > "$C/log.1" <<'EOF'
CMake Error at CMakeLists.txt:12 (find_package):
  By not providing "FindFoo.cmake" in CMAKE_MODULE_PATH this project has
  asked CMake to find a package configuration file provided by "Foo", but
  CMake did not find one.

  Could not find a package configuration file provided by "Foo" with any of
  the following names:

    FooConfig.cmake
    foo-config.cmake

  Add the installation prefix of "Foo" to CMAKE_PREFIX_PATH.
EOF
echo 'foo-devel-2_1  /usr/lib/cmake/Foo/FooConfig.cmake' > "$C/xl.db"; echo 'foo-devel' > "$C/ok.2"; runit
check "foo-devel added" has 'foo-devel'

echo "6. program msgfmt, two providers, hint breaks the tie -> hostmakedepends"
setup 6; echo 'sh: line 1: msgfmt: command not found' > "$C/log.1"
printf 'gettext-0.22_1  /usr/bin/msgfmt\nother-1_1  /usr/bin/msgfmt\n' > "$C/xl.db"; echo '^hostmakedepends="gettext ' > "$C/ok.2"; runit
check "gettext in hostmakedepends" has '^hostmakedepends="gettext '
check "makedepends untouched" has '^makedepends="zlib-devel"$'
check "built" grep -qx p "$W/.built"

echo "7. program, two providers, NO hint -> not applied"
setup 7; echo 'sh: line 1: frobnicate: command not found' > "$C/log.last"
printf 'a-1_1  /usr/bin/frobnicate\nb-1_1  /usr/bin/frobnicate\n' > "$C/xl.db"; runit
check "template unchanged" bash -c "! grep -qE 'a |b ' '$W/pkgs/p/template'"
check "report says why" rpt 'more than one package'
check "failed" fl

echo "8. program, single provider"
setup 8; echo '/bin/sh: 1: gperf: not found' > "$C/log.1"
echo 'gperf-3_1  /usr/bin/gperf' > "$C/xl.db"; echo '^hostmakedepends="gperf ' > "$C/ok.2"; runit
check "added to hostmakedepends" has '^hostmakedepends="gperf '

echo "9. meson 'Program not found'"
setup 9; echo "meson.build:20:8: ERROR: Program 'glib-compile-resources' not found or not executable" > "$C/log.1"
echo 'glib-devel-2_1  /usr/bin/glib-compile-resources' > "$C/xl.db"; echo '^hostmakedepends="glib-devel ' > "$C/ok.2"; runit
check "added to hostmakedepends (programs may come from -devel packages)" has '^hostmakedepends="glib-devel '
check "built" grep -qx p "$W/.built"

echo "10. already listed but error persists -> no endless loop"
setup 10; echo 'meson.build:5:0: ERROR: Dependency "zlib" not found' > "$C/log.last"
echo 'zlib-devel-1_1  /usr/lib/pkgconfig/zlib.pc' > "$C/xl.db"; runit
check "single attempt" test "$(cnt)" = 1
check "report says already listed" rpt 'already listed'

echo "11. same error comes back after the fix -> refused the second time, template restored"
setup 11; echo 'meson.build:5:0: ERROR: Dependency "libfoo" not found' > "$C/log.last"
echo 'libfoo-devel-1_1  /usr/lib/pkgconfig/libfoo.pc' > "$C/xl.db"; runit
check "two attempts" test "$(cnt)" = 2
check "template restored" bash -c "! grep -q libfoo '$W/pkgs/p/template'"
check "failed" fl

echo "12. network error twice, then success"
setup 12; echo 'curl: (6) Could not resolve host: x' > "$C/log.1"; echo 'curl: (6) Could not resolve host: x' > "$C/log.2"; touch "$C/ok.3"; echo 'pkgname' > "$C/ok.3"; runit
check "3 attempts" test "$(cnt)" = 3
check "built" grep -qx p "$W/.built"

echo "13. network error forever -> fails, marked as network failure"
setup 13; echo 'curl: (6) Could not resolve host: x' > "$C/log.last"; runit
check "4 attempts (1 + 3 retries)" test "$(cnt)" = 4
check ".network_failed lists it" test -s "$W/.network_failed"
check ".failed lists it" fl

echo "14. checksum error is never a network error"
setup 14; echo 'SHA256 hash is not valid for foo.tar.gz (curl: (22) 404)' > "$C/log.last"; runit
check "1 attempt" test "$(cnt)" = 1
check "not network_failed" test ! -s "$W/.network_failed"

echo "15. unrelated compiler error -> clean failure, template restored"
setup 15; echo 'foo.cpp:1:1: error: expected unqualified-id' > "$C/log.last"; runit
check "1 attempt" test "$(cnt)" = 1
check "failed" fl
check "report has error lines" rpt 'expected unqualified-id'

echo "16. unusual dependency name is refused (injection attempt)"
setup 16; echo 'meson.build:1:0: ERROR: Dependency "x/../$(touch pwned)" not found' > "$C/log.last"; runit
check "refused" rpt 'unusual'
check "nothing created" test ! -e "$W/pwned"

echo "17. xlocate unusable"
setup 17; touch "$C/xl.broken"; echo 'meson.build:5:0: ERROR: Dependency "libfoo" not found' > "$C/log.last"; runit
check "reported" rpt 'xlocate'
check "1 attempt" test "$(cnt)" = 1

echo "18. no package ships it"
setup 18; echo 'meson.build:5:0: ERROR: Dependency "libnone" not found' > "$C/log.last"; runit
check "reported" rpt 'no suitable package'

echo "19. template without makedepends line"
setup 19; sed -i '/^makedepends=/d' "$W/pkgs/p/template"; echo 'meson.build:5:0: ERROR: Dependency "libfoo" not found' > "$C/log.last"
echo 'libfoo-devel-1_1  /usr/lib/pkgconfig/libfoo.pc' > "$C/xl.db"; runit
check "reported" rpt 'no makedepends'
check "failed" fl

echo "20. MAX_DEP_FIXES=1: second fix refused"
setup 20; echo 'meson.build:5:0: ERROR: Dependency "liba" not found' > "$C/log.1"; echo 'meson.build:5:0: ERROR: Dependency "libb" not found' > "$C/log.last"
printf 'liba-devel-1_1  /usr/lib/pkgconfig/liba.pc\nlibb-devel-1_1  /usr/lib/pkgconfig/libb.pc\n' > "$C/xl.db"; runit MAX_DEP_FIXES=1
check "2 attempts" test "$(cnt)" = 2
check "reported limit" rpt 'giving up'
check "template restored" bash -c "! grep -q liba-devel '$W/pkgs/p/template'"

echo "21. missing header: suggestion only"
setup 21; echo 'a.cpp:3:10: fatal error: foo/bar.h: No such file or directory' > "$C/log.last"
echo 'libfoo-devel-1_1  /usr/include/foo/bar.h' > "$C/xl.db"; runit
check "suggested" rpt 'libfoo-devel'
check "template unchanged" bash -c "! grep -q libfoo '$W/pkgs/p/template'"

echo "22. .failed from an earlier step is preserved"
setup 22; echo "lintfail (x86_64)" > "$W/.failed"; touch "$C/okall"; runit
check "kept" grep -q lintfail "$W/.failed"

echo "23. '+' in a package name is matched literally"
setup 23; echo 'meson.build:5:0: ERROR: Dependency "gtk+-3.0" not found' > "$C/log.1"
echo 'gtk+3-devel-3_1  /usr/lib/pkgconfig/gtk+-3.0.pc' > "$C/xl.db"; echo 'gtk\+3-devel' > "$C/ok.2"; runit
check "added" has 'gtk\+3-devel'

echo "24. a regex-ish name must not match a different .pc (dot is literal)"
setup 24; echo 'meson.build:5:0: ERROR: Dependency "libx.y" not found' > "$C/log.last"
echo 'wrong-devel-1_1  /usr/lib/pkgconfig/libxzy.pc' > "$C/xl.db"; runit
check "wrong package not added" bash -c "! grep -q wrong-devel '$W/pkgs/p/template'"

echo "25. REAL autoconf/pkgconf log: two missing modules are both added in ONE pass"
setup 25; cp "$ROOT/ci/testdata/logs/autotools-pkgconf.log" "$C/log.1"
printf 'nopeone-devel-1_1  /usr/lib/pkgconfig/nopeone.pc\nnopetwo-devel-1_1  /usr/lib/pkgconfig/nopetwo.pc\n' > "$C/xl.db"; echo 'nopeone-devel' > "$C/ok.2"; runit
check "nopeone-devel added" has 'nopeone-devel'
check "nopetwo-devel added" has 'nopetwo-devel'
check "only 2 attempts (not one per module)" test "$(cnt)" = 2
check "built" grep -qx p "$W/.built"

echo "26. REAL cmake log: 'The following required packages were not found' list"
setup 26; cp "$ROOT/ci/testdata/logs/cmake-required-list.log" "$C/log.1"
echo 'pango-devel-1_1  /usr/lib/pkgconfig/pangocairo.pc' > "$C/xl.db"; echo 'pango-devel' > "$C/ok.2"; runit
check "pango-devel added" has 'pango-devel'
check "built" grep -qx p "$W/.built"

echo "27. REAL cmake log: find_package(OpenGL) -> looked up as opengl.pc"
setup 27; cp "$ROOT/ci/testdata/logs/cmake-opengl.log" "$C/log.1"
echo 'libglvnd-devel-1_1  /usr/lib/pkgconfig/opengl.pc' > "$C/xl.db"; echo 'libglvnd-devel' > "$C/ok.2"; runit
check "libglvnd-devel added" has 'libglvnd-devel'
check "built" grep -qx p "$W/.built"

echo "28. REAL cmake log: find_program(wayland-scanner) -> hostmakedepends"
setup 28; cp "$ROOT/ci/testdata/logs/cmake-find-program.log" "$C/log.1"
echo 'wayland-devel-1_1  /usr/bin/wayland-scanner' > "$C/xl.db"; echo '^hostmakedepends="wayland-devel ' > "$C/ok.2"; runit
check "wayland-devel in hostmakedepends" has '^hostmakedepends="wayland-devel '
check "makedepends untouched" has '^makedepends="zlib-devel"$'

echo "29. a missing Could-NOT-find with two possible packages is not guessed"
setup 29; cp "$ROOT/ci/testdata/logs/cmake-opengl.log" "$C/log.last"
printf 'a-devel-1_1  /usr/lib/pkgconfig/opengl.pc\nb-devel-1_1  /usr/lib/pkgconfig/opengl.pc\n' > "$C/xl.db"; runit
check "reported" rpt 'more than one package'
check "template unchanged" bash -c "! grep -qE '(^|[ \"])(a|b)-devel' '$W/pkgs/p/template'"
check "failed" fl

echo "30. nine missing modules in one log: all added (cap is 15, not 5)"
setup 30; : > "$C/log.1"; : > "$C/xl.db"; : > "$C/ok.2"
{ echo 'configure: error: Package requirements (m1 m2 m3 m4 m5 m6 m7 m8 m9) were not met:'; echo
  for i in 1 2 3 4 5 6 7 8 9; do echo "Package 'm$i', required by 'virtual:world', not found"; printf 'm%s-devel-1_1  /usr/lib/pkgconfig/m%s.pc\n' "$i" "$i" >> "$C/xl.db"; done; } > "$C/log.1"
echo 'm9-devel' > "$C/ok.2"; runit
check "all nine added" bash -c "[ \$(grep -o 'm[1-9]-devel' '$W/pkgs/p/template' | sort -u | wc -l) = 9 ]"
check "built after 2 attempts" test "$(cnt)" = 2

echo "31. one unknown + one known name: the known one is still applied"
setup 31; printf 'configure: error: Package requirements (good nothere) were not met:\n\nPackage '"'"'good'"'"', required by '"'"'virtual:world'"'"', not found\nPackage '"'"'nothere'"'"', required by '"'"'virtual:world'"'"', not found\n' > "$C/log.1"
echo 'good-devel-1_1  /usr/lib/pkgconfig/good.pc' > "$C/xl.db"; echo 'good-devel' > "$C/ok.2"; runit
check "good-devel added" has 'good-devel'
check "built" grep -qx p "$W/.built"
check "no leftover backup file" test ! -e "$W/pkgs/p/template.autobuild-bak"

echo "32. UNKNOWN PKG for a library our own package provides -> common/shlibs line added, build repeated"
setup 32; mkdir -p "$W/common"; : > "$W/common/shlibs"
printf '   SONAME: libhyprutils.so.14 <-> UNKNOWN PKG PLEASE FIX!\nERROR: p-1_1: cannot guess required shlibs, aborting!\n' > "$C/log.1"
echo 'libhyprutils.so.14 hyprutils-0.15.0_1' > "$C/shlibs.add"; echo 'pkgname' > "$C/ok.2"; runit
check "2 attempts" test "$(cnt)" = 2
check "line is in common/shlibs" grep -q '^libhyprutils.so.14 hyprutils-0.15.0_1' "$W/common/shlibs"
check "built" grep -qx p "$W/.built"
check "report names the action" rpt 'shlibs-updated'

echo "33. UNKNOWN PKG and nobody provides it -> clean failure with the reason"
setup 33; mkdir -p "$W/common"; : > "$W/common/shlibs"
printf '   SONAME: libghost.so.1 <-> UNKNOWN PKG PLEASE FIX!\n' > "$C/log.last"; runit
check "1 attempt" test "$(cnt)" = 1
check "failed" fl
check "report says why" rpt 'no package of this repo'
check "common/shlibs untouched" test ! -s "$W/common/shlibs"

echo "34. the library stays unknown although a line was added -> stops after MAX_SHLIB_FIXES"
setup 34; mkdir -p "$W/common"; : > "$W/common/shlibs"
printf '   SONAME: libloop.so.1 <-> UNKNOWN PKG PLEASE FIX!\n' > "$C/log.last"; echo 'libother.so.1 other-1_1' > "$C/shlibs.add"; runit
check "at most 1 + 2 attempts" test "$(cnt)" -le 3
check "failed" fl

echo "35. (claim 7) a package without -devel that ships the .pc file is accepted (wayland-protocols, glm)"
setup 35; echo 'meson.build:5:0: ERROR: Dependency "wayland-protocols" not found, tried pkgconfig' > "$C/log.1"
echo 'wayland-protocols-1.40_1  /usr/share/pkgconfig/wayland-protocols.pc' > "$C/xl.db"; echo 'makedepends="wayland-protocols ' > "$C/ok.2"; runit
check "wayland-protocols added to makedepends" has '^makedepends="wayland-protocols '
check "built" grep -qx p "$W/.built"

echo "36. -devel wins when both exist; -dbg is never chosen"
setup 36; echo 'meson.build:5:0: ERROR: Dependency "libbar" not found, tried pkgconfig' > "$C/log.1"
printf 'libbar-1_1  /usr/lib/pkgconfig/libbar.pc\nlibbar-devel-1_1  /usr/lib/pkgconfig/libbar.pc\nlibbar-dbg-1_1  /usr/lib/pkgconfig/libbar.pc\n' > "$C/xl.db"; echo 'makedepends="libbar-devel ' > "$C/ok.2"; runit
check "libbar-devel chosen" has '^makedepends="libbar-devel '
check "dbg not added" bash -c "! grep -q 'libbar-dbg' '$W/pkgs/p/template'"

echo "37. (claim 8) cmake lists two config names and only the lowercase one exists"
setup 37; cat > "$C/log.1" <<'EOF2'
CMake Error at CMakeLists.txt:12 (find_package):
  Could not find a package configuration file provided by "glm" with any of
  the following names:

    glmConfig.cmake
    glm-config.cmake

  Add the installation prefix of "glm" to CMAKE_PREFIX_PATH.
EOF2
echo 'glm-devel-1_1  /usr/lib/cmake/glm/glm-config.cmake' > "$C/xl.db"; echo 'glm-devel' > "$C/ok.2"; runit
check "glm-devel added although only the second name exists" has 'glm-devel'
check "built" grep -qx p "$W/.built"

echo "38. (claim 8) 'Could NOT find PkgConfig' means the pkg-config PROGRAM"
setup 38; cat > "$C/log.1" <<'EOF2'
CMake Error at /usr/share/cmake/Modules/FindPackageHandleStandardArgs.cmake:230 (message):
  Could NOT find PkgConfig (missing: PKG_CONFIG_EXECUTABLE)
EOF2
sed -i 's/^hostmakedepends="pkg-config"/hostmakedepends=""/' "$W/pkgs/p/template"
echo 'pkgconf-2_1  /usr/bin/pkg-config' > "$C/xl.db"; echo '^hostmakedepends="pkgconf ' > "$C/ok.2"; runit
check "pkgconf added to hostmakedepends" has '^hostmakedepends="pkgconf '

echo "39. (claim 9) listed in hostmakedepends does not block makedepends"
setup 39; sed -i 's/^hostmakedepends="pkg-config"/hostmakedepends="pkg-config libfoo-devel"/' "$W/pkgs/p/template"
echo 'meson.build:5:0: ERROR: Dependency "libfoo" not found, tried pkgconfig' > "$C/log.1"
echo 'libfoo-devel-1_1  /usr/lib/pkgconfig/libfoo.pc' > "$C/xl.db"; echo 'makedepends="libfoo-devel ' > "$C/ok.2"; runit
check "libfoo-devel added to makedepends too" has '^makedepends="libfoo-devel '
check "built" grep -qx p "$W/.built"

echo "40. (claim 9) already in makedepends and the error persists -> still refused"
setup 40; sed -i 's/^makedepends="zlib-devel"/makedepends="zlib-devel libfoo-devel"/' "$W/pkgs/p/template"
echo 'meson.build:5:0: ERROR: Dependency "libfoo" not found, tried pkgconfig' > "$C/log.last"
echo 'libfoo-devel-1_1  /usr/lib/pkgconfig/libfoo.pc' > "$C/xl.db"; runit
check "failed" fl
check "report says already listed" rpt 'already listed in makedepends'

echo
echo "passed: $pass  failed: $fail"
[ "$fail" = 0 ]
