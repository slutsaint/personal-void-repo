## Personal Void Repo

My personal Void Linux package repo, packages are built and updated automatically

### Add it
```sh
echo "repository=https://github.com/slutsaint/personal-void-repo/releases/download/repo" | sudo tee /etc/xbps.d/10-mine.conf
sudo xbps-install -S
```
x86_64 glibc only. xbps asks you to import the signing key, check that the fingerprint is `d0:39:f9:69:5f:5b:66:bf:50:27:0b:a1:55:67:3b:69`.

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

New upstream releases are built automatically, then installed and checked on a clean Void before they are signed and published.
