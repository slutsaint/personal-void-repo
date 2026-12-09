#!/bin/bash
# Self-test for the hardening helpers and the build report:
#   ci/lib-git.sh (git_auth)   ci/lib-untrusted.sh (untrusted)   autobuild's "void-packages:" line
# Real git, real setpriv (the untrusted tests need root, otherwise they say SKIPPED).
#   bash ci/selftest-hardening.sh
cd "$(dirname "$0")/.." || exit 2
ROOT="$PWD"
T="$(mktemp -d)"; chmod 755 "$T"; trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "  ok   $*"; }
bad() { fail=$((fail + 1)); echo "  FAIL $*"; }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (wanted '$2', got '$3')"; fi; }

echo "1. git_auth: the token goes to ONE command, never to disk"
# shellcheck source=ci/lib-git.sh
. ci/lib-git.sh
mkdir -p "$T/fake"; printf '%s\n' '#!/bin/bash' 'printf "%s\n" "$@" > "$T/args"' > "$T/fake/git"; chmod +x "$T/fake/git"
( export PATH="$T/fake:$PATH" T GH_TOKEN=""; git_auth push origin main )
eq "without a token it is plain git" "push origin main" "$(paste -sd' ' "$T/args")"
( export PATH="$T/fake:$PATH" T GH_TOKEN=s3cret; git_auth push origin main )
want="AUTHORIZATION: basic $(printf 'x-access-token:s3cret' | base64 -w0)"
check "the header carries the token the way actions/checkout sends it" grep -qxF "http.https://github.com/.extraheader=$want" "$T/args"
check "the header list is reset first (no duplicate Authorization)" grep -qxF "http.https://github.com/.extraheader=" "$T/args"
eq "the real arguments come last" "push origin main" "$(tail -n3 "$T/args" | paste -sd' ')"
check "the token never appears in clear text" bash -c "! grep -q s3cret '$T/args'"

# real git against a local server that records what it receives: a checkout that DID persist credentials
# must not make git send two Authorization headers (GitHub answers that with "Duplicate header")
git init -q "$T/repo"
cat > "$T/srv.py" <<'PY'
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        with open(sys.argv[2], "a") as f:
            f.write("REQUEST\n")
            for k, v in self.headers.items():
                if k.lower() == "authorization": f.write("AUTH " + v + "\n")
        self.send_response(404); self.end_headers()
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
port=$((20000 + RANDOM % 20000)); python3 "$T/srv.py" "$port" "$T/seen" & srv=$!
sleep 1
git -C "$T/repo" config "http.http://127.0.0.1:$port/.extraheader" "AUTHORIZATION: basic PERSISTED"
( cd "$T/repo" && GITHUB_SERVER_URL="http://127.0.0.1:$port" GH_TOKEN=s3cret git_auth ls-remote "http://127.0.0.1:$port/x.git" >/dev/null 2>&1 )
kill "$srv" 2>/dev/null
eq "a persisted header AND the token: exactly one Authorization header is sent" 1 "$(grep -c '^AUTH ' "$T/seen")"
check "and it is the token's, not the persisted one" grep -qxF "AUTH ${want#AUTHORIZATION: }" "$T/seen"
check "nothing was written into .git/config" bash -c "! grep -q 's3cret' '$T/repo/.git/config' && ! grep -q $(printf 'x-access-token:s3cret' | base64 -w0) '$T/repo/.git/config'"

echo "2. untrusted: upstream code is not run as root"
# shellcheck source=ci/lib-untrusted.sh
. ci/lib-untrusted.sh
if [ "$(id -u)" = 0 ] && command -v setpriv >/dev/null 2>&1; then
    eq "runs as uid 65534" 65534 "$(untrusted id -u)"
    eq "no supplementary groups (only its own group)" 65534 "$(untrusted id -G)"
    check "environment is scrubbed (no token, no workflow variables)" bash -c ". ci/lib-untrusted.sh; out=\$(GH_TOKEN=s3cret SIGN_KEY_B64=k GITHUB_TOKEN=t untrusted env); ! grep -qE 'GH_TOKEN|SIGN_KEY|GITHUB_TOKEN|s3cret' <<<\"\$out\""
    mkdir -p "$T/workspace"; echo trusted > "$T/workspace/sign"; chmod 755 "$T/workspace"; chmod 644 "$T/workspace/sign"
    untrusted sh -c "echo pwned > '$T/workspace/sign'; echo pwned > '$T/workspace/new'" 2>/dev/null
    eq "cannot change the scripts of later steps" trusted "$(cat "$T/workspace/sign")"
    check "cannot create files next to them either" test ! -e "$T/workspace/new"
    check "a failing command still reports failure" bash -c ". ci/lib-untrusted.sh; ! untrusted false"
    check "its output still reaches the caller" test "$(untrusted echo hello)" = hello
    ROOT_PREFIX=/x; eq "self-test mode (ROOT_PREFIX set): no switching" 0 "$(untrusted id -u)"; ROOT_PREFIX=
else
    echo "  SKIPPED: needs root and setpriv, the unprivileged-run tests did not run"
fi
check "as a normal user it just runs the command" bash -c ". ci/lib-untrusted.sh; ROOT_PREFIX=/x untrusted true"

echo "3. autobuild writes the void-packages commit into the report"
runab() { # [env...] -> report in $T/rep
    rm -rf "$T/w"; mkdir -p "$T/w" "$T/tb"; : > "$T/rep"
    ( cd "$T/w" && env TO_BUILD_DIR="$T/tb" REPORT="$T/rep" PKGS_DIR="$T/w/pkgs" SHLIBS="$T/w/shlibs" "$@" bash "$ROOT/autobuild" > "$T/ab.out" 2>&1 ); }
git init -q "$T/vp"; git -C "$T/vp" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "void-packages state"
sha="$(git -C "$T/vp" rev-parse HEAD)"
runab VOID_PACKAGES="$T/vp"
check "report carries the full commit hash and its date" grep -qE "^void-packages: $sha \([0-9]{4}-[0-9]{2}-[0-9]{2}\)\$" "$T/rep"
check "the placeholder is gone" bash -c "! grep -q 'pending' '$T/rep'"
check "it is also printed in the log" grep -q "void-packages commit: $sha" "$T/ab.out"
runab VOID_PACKAGES="$T/does-not-exist"
check "no checkout: says unknown instead of failing" grep -qx 'void-packages: unknown' "$T/rep"
chown -R 1234:1234 "$T/vp" 2>/dev/null
runab VOID_PACKAGES="$T/vp"
check "a checkout owned by the build user (other uid) is still read" grep -qE "^void-packages: $sha " "$T/rep"
GITHUB_STEP_SUMMARY="$T/sum" runab VOID_PACKAGES="$T/vp"
check "step summary gets the line too" grep -q "void-packages commit: $sha" "$T/sum"

echo
echo "passed: $pass  failed: $fail"
[ "$fail" = 0 ]
