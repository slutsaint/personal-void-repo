#!/bin/bash
# Checks ci/scan-missing.awk against REAL tool output (ci/testdata/logs).
#   bash ci/selftest-scan.sh
cd "$(dirname "$0")/.." || exit 2
pass=0; fail=0
L=ci/testdata/logs
expect() { # log expected-output (tabs written as @)
    local got; got="$(awk -f ci/scan-missing.awk "$L/$1" | tr '\t' '@' | paste -sd'|')"
    if [ "$got" = "$2" ]; then pass=$((pass + 1)); echo "  ok   $1 -> ${got:-(nothing)}"
    else fail=$((fail + 1)); echo "  FAIL $1: wanted '$2' got '$got'"; fi
}
expect cmake-required-list.log   'pc@pangocairo'
expect cmake-opengl.log          'find@OpenGL'
expect cmake-find-program.log    'prog@wayland-scanner'
expect cmake-config-module.log   'cmakecfg@Foo@FooConfig.cmake foo-config.cmake'
expect cmake-config-config.log   'cmakecfg@Foo@FooConfig.cmake foo-config.cmake'
expect cmake-optional-ok.log     ''
expect meson-dependency.log      'pc@wayland-protocols-nope'
expect meson-program.log         'prog@msgfmt-nope'
expect autotools-pkgconf.log     'pc@nopeone|pc@nopetwo'

# synthetic variants of wording that real tools print in other versions
t="$(mktemp)"; trap 'rm -f "$t"' EXIT
printf 'checking for x... no\nconfigure: error: Package requirements (foo bar) were not met:\n\nNo package '"'"'foo'"'"' found\nNo package '"'"'bar'"'"' found\n\nConsider adjusting the PKG_CONFIG_PATH\n' > "$t"
got="$(awk -f ci/scan-missing.awk "$t" | tr '\t' '@' | paste -sd'|')"
if [ "$got" = 'pc@foo|pc@bar' ]; then pass=$((pass + 1)); echo "  ok   pkg-config 0.29 wording"; else fail=$((fail + 1)); echo "  FAIL pkg-config 0.29 wording: $got"; fi
printf -- "-- Checking for module 'opt'\n--   No package 'opt' found\n-- Could NOT find Foo (missing: FOO_LIBRARY)\nsomething else failed\n" > "$t"
got="$(awk -f ci/scan-missing.awk "$t" | paste -sd'|')"
if [ -z "$got" ]; then pass=$((pass + 1)); echo "  ok   optional lines alone report nothing"; else fail=$((fail + 1)); echo "  FAIL optional lines reported: $got"; fi
printf 'a.c:1:10: fatal error: foo/bar.h: No such file or directory\n' > "$t"
got="$(awk -f ci/scan-missing.awk "$t" | tr '\t' '@')"
if [ "$got" = 'header@foo/bar.h' ]; then pass=$((pass + 1)); echo "  ok   header"; else fail=$((fail + 1)); echo "  FAIL header: $got"; fi
printf 'pc x\npc x\n' > "$t"; printf 'meson.build:1:0: ERROR: Dependency "a" not found\nmeson.build:1:0: ERROR: Dependency "a" not found\n' > "$t"
got="$(awk -f ci/scan-missing.awk "$t" | grep -c .)"
if [ "$got" = 1 ]; then pass=$((pass + 1)); echo "  ok   duplicates are reported once"; else fail=$((fail + 1)); echo "  FAIL duplicates: $got"; fi

echo; echo "passed: $pass  failed: $fail"; [ "$fail" = 0 ]
