# shellcheck shell=bash
# lib-git.sh - git with the workflow token for ONE command. Sourced by ci/commit-abi-bumps, ci/commit-shlibs,
# ci/propose-autofix.
#
# Why: build.yml checks out with persist-credentials: false, so no token sits in .git/config for the packages
# that are built and tested afterwards (some of that code is upstream code) to read. A step that really has to
# talk to GitHub gets the token in GH_TOKEN and passes it to that one git command, the same way actions/checkout
# does (an Authorization header on the command line), then it is gone again.
#
# The first -c empties the header list: if a checkout DID persist credentials, git would otherwise send two
# Authorization headers and GitHub answers "Duplicate header". Without GH_TOKEN this is plain git (tests, local use).

git_auth() {
    if [ -n "${GH_TOKEN:-}" ]; then
        local url="${GITHUB_SERVER_URL:-https://github.com}"
        git -c "http.${url}/.extraheader=" \
            -c "http.${url}/.extraheader=AUTHORIZATION: basic $(printf 'x-access-token:%s' "$GH_TOKEN" | base64 -w0)" \
            "$@"
    else
        git "$@"
    fi
}
