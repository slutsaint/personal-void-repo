# shellcheck shell=bash
# lib-untrusted.sh - run a command that touches freshly built upstream code as nobody, not as root.
# Sourced by ci/test-packages.
#
# Why: test-packages runs `ldd` on every ELF file a package ships and the "run" lines of ci/smoke
# (hyprlock --version ...). glibc's ldd can execute the file it inspects, and the smoke lines are the program itself.
# That is upstream code, and the test step runs as root next to the checkout and the scripts of the later sign step.
# As nobody (uid 65534, no groups, a bare environment) it can read the installed files and nothing else.
#
# Only when running as root and not in the self-tests (ROOT_PREFIX set: the test files live in a root-only temp
# directory and the tools are fakes from PATH). No setpriv (it is in util-linux, installed by build.yml): the
# command still runs, as before, but loudly.

untrusted() {
    if [ "$(id -u)" = 0 ] && [ -z "${ROOT_PREFIX:-}" ]; then
        if command -v setpriv >/dev/null 2>&1; then
            setpriv --reuid=65534 --regid=65534 --clear-groups -- \
                env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=/nonexistent LANG=C "$@"
            return
        fi
        echo "::warning::setpriv not found: running '$1' as root (install util-linux)" >&2
    fi
    "$@"
}
