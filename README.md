## Personal Void Repo

My personal Void Linux package repo, packages are built and updated automatically

### Add it
```sh
echo "repository=https://github.com/slutsaint/personal-void-repo/releases/download/repo" | sudo tee /etc/xbps.d/10-mine.conf
sudo xbps-install -S
```

### Packages
| Package | Upstream |
|---|---|
| noctalia | noctalia-dev/noctalia |
| noctalia-greeter | noctalia-dev/noctalia-greeter |
| nordend | pankaspe/nordend-fm |
| hyprgraphics | hyprwm/hyprgraphics (pinned 0.5.x) |
| hyprutils | hyprwm/hyprutils (pinned 0.14.x) |
| hyprlang | hyprwm/hyprlang (pinned 0.6.x) |
| hyprlock | hyprwm/hyprlock (pinned 0.9.x) |

New upstream releases are built automatically and are UNTESTED.

### How the build works

Every push to `main` that touches `pkgs/`, `common/`, `ci/` or the build scripts, a daily schedule (05:23 UTC) and the
hourly upstream check all end up in `build.yml`:

1. **Library-change check** (`ci/check-abi`, which uses `ci/abi-scan`): the real xbps solver is asked, in a dry run next
   to the official repository, whether every published package can still be installed. A package that needs a
   library nobody provides any more (the `libjxl` 0.12 -> 0.13 problem) gets its `revision` bumped, committed as
   `[abi-rebuild] <pkg>`. At most once per 20 h per package (matched by exact name) and at most 3 times per week:
   a package that is still stale after that is not fixed by rebuilding, so it is left alone and ONE issue labelled
   `abi-stuck` is opened. Packages that cannot be installed for another reason (missing dependency) go to the same issue.
   `ci/shadow-check` warns (issue `shadowing`) when one of your packages replaces an official one and drops a
   library official packages still need (e.g. your hyprutils vs. Void's hyprpicker).
2. **Lint**: each template that has to be built is checked on its own; a broken one only drops that package.
3. **Build** (`autobuild`): non-root, no signing key. A missing build dependency is added only when it is unambiguous
   (library via `.pc`/cmake config file in exactly one `-devel` package; program via `ci/program-hints` or a single
   provider). Everything the log names is added in one pass (up to 15). Headers are only suggested in the report.
   If xbps-src says "UNKNOWN PKG PLEASE FIX" for a library that one of your built packages provides, `ci/update-shlibs`
   writes the `common/shlibs` line from the package itself and the build is repeated.
4. **Test** (`ci/test-packages`): the new packages are installed on a clean Void; version, shared libraries,
   `common/shlibs` sonames and `ci/smoke` are checked. A package that fails (and anything of this run that uses it) is
   **not published**.
   After the test, `ci/update-shlibs` keeps `common/shlibs` in step with what the built packages really provide
   (adds new sonames, removes replaced ones) and commits it as `[shlibs]`; if a soname changed, a follow-up run is
   started so the dependents are rebuilt.
5. **Sign + publish**: main branch only; the only step that sees the signing key.
6. **Alerts**: one issue labelled `build-failing` while a build is broken for good; closed by the next green run.

**Hourly watcher** (`watch.yml`, `ci/watch-official`): no container, no downloads of packages, no build. It fetches
only the two repository indexes and runs the same solver check; if something is stale it starts `build.yml`
(at most once per 3 h). The xbps tools come from Void's static build (`ci/install-xbps-static`).

Auto-fixed templates are **never pushed to main by the robot**: they go to a branch `autofix/run-<id>` with a pull
request (needs Settings > Actions > General > "Allow GitHub Actions to create and approve pull requests").

Try a change without publishing anything: push a branch named `test/<anything>`; steps 1-4 run, nothing is signed
or published. Lint failures are never retried; only infrastructure failures are (max 3 runs).

Self-tests of these scripts: `for t in ci/selftest-*.sh; do bash $t; done` (also run by the `selftest` job).
