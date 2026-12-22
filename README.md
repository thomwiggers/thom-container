# thom-container

Debian 13 development container for [Apple's `container`](https://github.com/apple/container),
with [my dotfiles](https://github.com/thomwiggers/home-manager-config) (Nix and
Home Manager), Claude Code and the GitHub CLI.

## Usage

```sh
container registry login ghcr.io   # only if the package is private
./install.sh                       # from a clone: symlinks bin/devbox
# or, without a clone:
curl -fsSL https://raw.githubusercontent.com/thomwiggers/thom-container/main/install.sh | zsh

devbox                      # current folder at /project, "private" profile
devbox -p work ~/src/foo    # other folder, "work" profile
devbox --pull               # pull the latest image first
devbox --attach             # new shell in the running container; fail if none
devbox --code               # open VS Code on /project in the running container (Remote-SSH)
devbox --reset              # wipe this folder's home (except ~/.claude, ~/.claude.json) and Nix store (asks first)
devbox --reset-all          # same, including Claude Code's history and settings
devbox --self-update        # update devbox itself (git pull, or re-download)
devbox -- claude            # run a command instead of a login shell
devbox --docker             # also start dockerd inside (grants all capabilities)
devbox -c 4 -m 16G          # 4 CPUs, 16 GiB (default: all CPUs, 8G); new containers only
devbox -p work --register-claude-token  # store a `claude setup-token` token for the profile
```

Running `devbox` again for the same folder and profile attaches a new shell
to the running container.

A folder can pick its profile with a `.thom-container-profile` file (profile
name on the first line) in it or any parent. Precedence: `-p`,
`$THOM_CONTAINER_PROFILE`, the file, then the default.

- **Home directory** (`/home/thom`) and **Nix store** (`/nix`) changes are
  persisted per profile and folder, in the container volume
  `dev-<profile>-<folder>-<hash>-state`. Nothing is shared between folders,
  so one folder's `home-manager switch` cannot leave another's links
  dangling. A container volume (ext4), because the store has paths
  differing only in case, which a case-insensitive macOS folder can't hold.
  One per folder, because Apple's runtime attaches a volume as a disk that
  only one running container can hold. The entrypoint binds the volume's
  `home/` over the home, seeded from the image on first start, and mounts
  its `nix/` as an overlay on the image's `/nix`, so `nix profile add` and
  Home Manager builds survive the container. `nix/` starts over when the
  image's `/nix` changes (its set of store paths, so not when a rebuild
  reuses the Nix layers), dropping what was added since. The home stays,
  and its Nix profile links are replaced by the image's. Nothing
  garbage-collects the store; run `nix-collect-garbage -d`.
  Inside, `$THOM_CONTAINER_PROFILE` says which profile is active.
- **Reset**: `--reset` empties the folder's `nix/` and its home except
  `~/.claude` and `~/.claude.json`; `--reset-all` deletes the volume. Both
  refuse while the folder's container runs. After the dotfiles switch, the
  entrypoint warns and suggests `devbox --reset` if `~/.nix-profile`
  dangles or `nix store ping` fails.
- **Old profile homes**: homes used to be shared per profile, in
  `~/.cache/thom-containers/<profile>`. When `devbox` creates a folder's
  volume (not after `--reset-all`) and that directory exists, it mounts it
  read-only. The new home copies Claude Code's state from it:
  `~/.claude.json`, and `~/.claude` without other folders' projects.
  Delete the directory once every folder has started.
- **Dotfiles**: the image is built without the age key. When
  `~/.config/age/keys.txt` exists on the host, it is mounted read-only and
  linked to the same path in the container, so the switch decrypts the
  secrets. The flake is checked out at `~/.config/home-manager`.
- **SSH agent** is forwarded with `container run --ssh`. The host's
  `~/.ssh/known_hosts` is mounted read-only as an extra `GlobalKnownHostsFile`.
- **Terminfo**: `devbox` sends `infocmp -x $TERM` from the host (Ghostty.app
  ships `xterm-ghostty`), and the entrypoint compiles it into `~/.terminfo`.
- **GitHub**: `devbox` passes the host's `gh auth token` in; the entrypoint
  runs `gh auth login --with-token` and unsets the variable. `~/.config/gh` is
  a tmpfs, so the token is never written to the persisted home. Pick an
  account per profile under `[host.github_users]` in `config.toml`; skip with
  `--no-gh`.
- **Claude Code login**: the host's `claude` can only hand out a token for
  the account it is signed in to, so tokens are registered per profile by
  hand: run `claude setup-token` signed in to that profile's account, then
  `devbox -p <profile> --register-claude-token` and paste it. It goes in the
  login Keychain (service `thom-container-claude`, account = profile; delete
  with `security delete-generic-password -s thom-container-claude -a
  <profile>`). It is never put in an environment variable on the way in:
  `devbox` writes it to a private directory under `$TMPDIR`, mounted at
  `/run/host-claude`, and the entrypoint moves it to `/run/user/<uid>` (not
  persisted) and deletes the host's copy. Claude Code reads it from a file
  descriptor: the entrypoint (and the dotfiles' zshenv, for attach and ssh
  shells) opens it on fd 9 and exports
  `CLAUDE_CODE_OAUTH_TOKEN_FILE_DESCRIPTOR=9`, so no environment variable
  holds the token itself.
- **Claude Code** keeps its state in the folder's home. Every folder is
  mounted at `/project`, so its sessions are in `~/.claude/projects/-project`.
- **Ephemeral paths** (`~/.ssh/sockets`, `~/.config/gh`) are a fresh tmpfs
  per container, mounted by the entrypoint.
- **On every start** the entrypoint pulls the dotfiles and runs
  `home-manager switch` (without substituters when the pull fails). When the
  image has changed, the Nix profile links in the home are first replaced by
  the image's. Dotfiles whose links dangle are pointed at the image's copies
  before the switch, so they work even if it fails.
- **Hostname** is `devbox-<folder>`. `container run` has no `--hostname`, so
  the launcher adds `CAP_SYS_ADMIN` and the entrypoint sets it, then drops
  the capability before starting the shell.
- **Time zone** follows the Mac: the launcher passes `$TZ` or the zone
  `/etc/localtime` points to, and the entrypoint links the container's
  `/etc/localtime` to it (UTC if unknown). It is set when the container
  starts, so a running one keeps its zone.
- **SSH / VS Code**: the image runs `sshd` (key-only, user `thom`), and the
  entrypoint authorizes the public keys of the forwarded SSH agent
  (`ssh-add -L`). `devbox` prints `ssh: thom@<name>.devbox` when it starts a
  container; connect with `ssh` or VS Code's Remote-SSH, which installs its
  server in the persisted home. The container is `--rm` and ends with its
  main process, but when the shell or command exits the entrypoint waits
  while ssh sessions (VS Code) are open; Ctrl-C stops it anyway.
  See [SSH access](#ssh-access) for the one-time setup on the Mac.
- **Docker**: `--docker` adds `--cap-add ALL` and starts `dockerd`. Each Apple
  container is its own VM, so this doesn't loosen isolation from the Mac.
  Images live on the container's root filesystem and are lost on exit.

## SSH access

Containers are reachable from the Mac as `<container name>.devbox` through
`container`'s DNS service. One-time setup (the domain name is
`host.dns_domain` in `config.toml`):

```sh
sudo container system dns create devbox
# ~/.config/container/config.toml:
#   [dns]
#   domain = "devbox"
container system stop && container system start   # stops running containers
```

`install.sh` warns if the domain is not registered
(`container system dns list -q`). Then add this to `~/.ssh/config`; the
snippet is printed for every registered domain:

```sh
for d in $(container system dns list -q); do
    printf 'Host *.%s\n    User thom\n    StrictHostKeyChecking accept-new\n' "$d"
done
```

```
Host *.devbox
    User thom
    StrictHostKeyChecking accept-new
```

The host keys are ML-DSA-44+Ed25519 (`ssh-mldsa44-ed25519`) and, for clients
without it, ECDSA P-384. OpenSSH 10.6 clients support both but prefer P-384 by
default; to use the post-quantum key, put `ssh-mldsa44-ed25519` first in
`HostKeyAlgorithms`. macOS's own ssh rejects that name.

They are generated once per folder and kept in its home
(`~/.local/state/sshd`), so they stay valid across containers. If ssh says
the host key changed because it remembers a folder's old Ed25519 key, run
`ssh-keygen -R <name>.devbox`. Find the name
with `container ls` or the `ssh:` line `devbox` prints; in VS Code use
"Remote-SSH: Connect to Host…" with `dev-private-<folder>-<hash>.devbox`, or
run `devbox --code` from the folder (needs the `code` command in `PATH`;
override with `$THOM_CONTAINER_CODE`).

## Layout

`Containerfile`, `entrypoint.sh`, `bin/devbox` and `install.sh` are generated from
`templates/*.j2` and `config.toml` so paths stay in sync. Edit those, then:

```sh
uv run render.py          # regenerate
uv run render.py --check  # what CI runs
tests/smoke.sh            # stub-based tests of the scripts
```

Local build: `container build -f Containerfile -t ghcr.io/thomwiggers/thom-container:latest .`

## CI

`.github/workflows/build.yml` builds `linux/arm64` natively and pushes to
`ghcr.io/thomwiggers/thom-container` on `main`, weekly, and on demand.
Layer cache is stored in the registry (`:buildcache`). The Home Manager layer
is rebuilt whenever the dotfiles' `HEAD` changes.
