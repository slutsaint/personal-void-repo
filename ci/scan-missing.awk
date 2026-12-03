# scan-missing.awk - find what a failed build log says is MISSING. Used by ./autobuild, tested against real tool
# output in ci/testdata/logs by ci/selftest-scan.sh.
#
# Input: a build log with colour codes already removed.
# Output, one line per distinct finding, in log order:  kind<TAB>name[<TAB>extra]
#   pc        <module>               a pkg-config module (a library)             -> makedepends
#   cmakecfg  <Pkg> <file.cmake>...  a cmake package configuration file (all names cmake tried, space separated) -> makedepends
#   find      <Name>                 cmake "Could NOT find <Name>" (module mode)  -> makedepends, looked up as <name>.pc
#   prog      <program>              a program that was not found                -> hostmakedepends
#   header    <foo.h>                a header that was not found                 -> suggestion only, never applied
#
# Why a file of its own: the wording of these errors changes between tool versions (cmake 3.x prints
# "The following required packages were not found:" as a list, pkgconf prints "Package 'x', required by ..., not found"
# AFTER the "were not met" line). Optional things (a module that is NOT required) print similar lines and must be ignored:
# a name is only reported when it is in a fatal message or in the list that belongs to one.

function emit(kind, a, b,    key) {
    key = kind SUBSEP a SUBSEP b
    if (key in seen) return
    seen[key] = 1
    if (b != "") print kind "\t" a "\t" b; else print kind "\t" a
}
function flushcfg() { if (cfgwant && cfgfiles != "") emit("cmakecfg", cfgpkg, cfgfiles); cfgwant = 0; cfgfiles = "" }
function modname(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]*[<>=!].*$/, "", s); sub(/[ \t].*$/, "", s); return s }

{ sub(/\r$/, "") }

# --- lists that belong to a fatal message -----------------------------------------------------------------------------
# cmake: "The following required packages were not found:" then a blank line, then "   - name" lines
/The following required packages were not found:?[ \t]*$/ { inlist = 1; listn = 0; next }
inlist {
    if ($0 ~ /^[ \t]*-[ \t]+[^ \t]/) { s = $0; sub(/^[ \t]*-[ \t]+/, "", s); emit("pc", modname(s)); listn++; next }
    if ($0 ~ /^[ \t]*$/) { if (listn > 0) inlist = 0; next }
    inlist = 0
}
# autotools / pkg-config: "Package requirements (a b) were not met:" followed by one line per missing module
# (pkgconf: "Package 'a', required by 'virtual:world', not found"; pkg-config 0.29: "No package 'a' found")
/Package requirements .*were not met:?[ \t]*$|^[ \t]*were not met:?[ \t]*$/ { inblock = 1; blockn = 0; next }
inblock {
    if (match($0, /No package .[^'"]+. found/)) {
        s = substr($0, RSTART, RLENGTH); sub(/^No package ./, "", s); sub(/. found$/, "", s); emit("pc", modname(s)); blockn++; next }
    if (match($0, /Package .[A-Za-z0-9._+-]+., required by .*not found/)) {
        s = substr($0, RSTART, RLENGTH); sub(/^Package ./, "", s); sub(/[,'"].*$/, "", s); emit("pc", s); blockn++; next }
    if ($0 ~ /^[ \t]*$/) { if (blockn > 0) inblock = 0; next }
    inblock = 0
}

# --- cmake blocks ---------------------------------------------------------------------------------------------------------
/^CMake Error/   { flushcfg(); err = 1 }
/^CMake Warning/ { err = 0 }

# older cmake: "No package 'x' found" / "Package 'x', required by ..., not found" first, THEN "A required package was not found"
# (a module that is not REQUIRED prints the first kind of line too, which is why the last one before the fatal line counts)
match($0, /No package .[^'"]+. found/) {
    s = substr($0, RSTART, RLENGTH); sub(/^No package ./, "", s); sub(/. found$/, "", s); lastpc = modname(s) }
match($0, /Package .[A-Za-z0-9._+-]+., required by .*not found/) {
    s = substr($0, RSTART, RLENGTH); sub(/^Package ./, "", s); sub(/[,'"].*$/, "", s); lastpc = s }
/A required package was not found/ { if (lastpc != "") emit("pc", lastpc); next }

# cmake config mode: which file did it look for?
match($0, /Could not find a package configuration file provided by "[^"]+"/) {
    if (err) { s = substr($0, RSTART, RLENGTH); sub(/^[^"]*"/, "", s); sub(/"$/, "", s); cfgpkg = s; cfgwant = 1; cfgfiles = "" }
    next }
# CMake lists every file name it tried (FooConfig.cmake, foo-config.cmake): collect ALL of them, space separated, so a
# library that ships only the lowercase variant is found too. The list ends at the first line that is not a file name.
cfgwant && /^[ \t]+[A-Za-z0-9._+-]+[Cc]onfig\.cmake[ \t]*$/ { s = $0; gsub(/[ \t]/, "", s); cfgfiles = (cfgfiles == "" ? s : cfgfiles " " s); next }
cfgwant && cfgfiles != "" { flushcfg() }

# cmake module mode: "  Could NOT find OpenGL (missing: ...)" inside an error (the optional "-- Could NOT find" status lines are no errors)
# "Could NOT find PkgConfig" is the pkg-config PROGRAM (there is no PkgConfig.pc to look up)
err && /^[ \t]+Could NOT find [A-Za-z0-9._+-]+/ { s = $0; sub(/^[ \t]+Could NOT find /, "", s); sub(/[ \t(].*$/, "", s)
    if (s == "PkgConfig") emit("prog", "pkg-config"); else emit("find", s); next }

# cmake find_program(): "  Could not find WSCAN using the following names: a, b"
err && /^[ \t]+Could not find [A-Za-z0-9_]+ using the following names:/ {
    s = $0; sub(/^.*following names:[ \t]*/, "", s); n = split(s, names, /,[ \t]*/)
    for (i = 1; i <= n; i++) { t = names[i]; gsub(/[ \t]/, "", t); if (t != "") emit("prog", t) }
    next }

# --- meson ------------------------------------------------------------------------------------------------------------------
match($0, /ERROR: Dependency "[^"]+" not found/) {
    s = substr($0, RSTART, RLENGTH); sub(/^ERROR: Dependency "/, "", s); sub(/" not found$/, "", s); emit("pc", s); next }
match($0, /ERROR: Program .[A-Za-z0-9._+-]+. not found/) {
    s = substr($0, RSTART, RLENGTH); sub(/^ERROR: Program ./, "", s); sub(/. not found$/, "", s); emit("prog", s); next }

# --- shell / make -------------------------------------------------------------------------------------------------------------
match($0, /[ :]([A-Za-z0-9._+-]+): (command )?not found[ ]*$/) {
    s = substr($0, RSTART, RLENGTH); sub(/^[ :]+/, "", s); sub(/: (command )?not found[ ]*$/, "", s)
    if (s !~ /^[0-9]+$/) emit("prog", s); next }

# --- compiler -----------------------------------------------------------------------------------------------------------------
match($0, /fatal error: [A-Za-z0-9._+\/-]+: No such file or directory/) {
    s = substr($0, RSTART, RLENGTH); sub(/^fatal error: /, "", s); sub(/: No such file.*$/, "", s); emit("header", s); next }

END { flushcfg() }
