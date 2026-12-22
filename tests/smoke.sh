#!/bin/zsh -f
# Smoke tests for the generated scripts, runnable on Linux and macOS without
# Apple's container: `container`, `sysctl`, `git`, `curl` and `nix` are
# replaced by stubs that log their arguments. zsh, so that on macOS the
# harness needs nothing beyond the system shell; the entrypoint tests need
# Linux and are skipped there.
#
# Usage: tests/smoke.sh   (render first: uv run render.py)
# No -e: a failing command under test should be reported, not abort the run.
setopt nounset pipefail
zmodload -F zsh/stat b:zstat
zmodload zsh/datetime

repo=${0:A:h:h}
# Resolved: macOS's TMPDIR is under the /var -> /private/var link.
work=${$(mktemp -d):A}
trap 'rm -rf "$work"' EXIT

failures=0
pass() { printf '  ok    %s\n' "$1"; }
fail() {
    printf '  FAIL  %s\n' "$1"
    printf '%s\n' "$2" | sed 's/^/        | /'
    failures=$((failures + 1))
}
# Permission bits in octal, like GNU `stat -c %a`.
perms() {
    local -a mode
    zstat -A mode +mode -- "$1" && printf '%o\n' $((mode[1] & 8#777))
}
summary() {
    echo
    if ((failures)); then
        echo "$failures check(s) failed"
        exit 1
    fi
    echo "all checks passed"
    exit 0
}
# check NAME OUTPUT [!]SUBSTRING...  (a leading ! means "must not contain")
check() {
    local name=$1 out=$2 pat
    shift 2
    for pat in "$@"; do
        if [[ $pat == !* ]]; then
            if grep -qF -- "${pat#!}" <<<"$out"; then
                fail "$name" "unexpected: ${pat#!}"$'\n'"$out"
                return
            fi
        elif ! grep -qF -- "$pat" <<<"$out"; then
            fail "$name" "missing: $pat"$'\n'"$out"
            return
        fi
    done
    pass "$name"
}

stub() {
    printf '#!/bin/sh\n%s\n' "$2" >"$work/bin/$1"
    chmod +x "$work/bin/$1"
}

mkdir -p "$work/bin" "$work/home/.config/age" "$work/My Proj"
: >"$work/home/.config/age/keys.txt"
mkdir -p "$work/home/.ssh"
echo "github.com ssh-ed25519 AAAA" >"$work/home/.ssh/known_hosts"
stub container 'if [ "$1" = volume ]; then echo "container $*" >&2; else echo "container $*"; fi; [ "$1" = list ] && echo "${LISTED:-}"; [ "$1" = inspect ] && { [ -n "${RUNNING:-}" ] || exit 1; }; [ "$1 $2" = "volume inspect" ] && { case " ${VOLUMES:-} " in *" $3 "*) ;; *) exit 1;; esac; }; [ "$1 $2" = "volume list" ] && printf "%s\n" ${VOLUMES:-}; [ "$1 $2" = "system status" ] && exit 1; [ "$1 $2 $3" = "system dns list" ] && echo "${DNS_DOMAINS:-}"; exit 0'
stub sysctl 'echo 10'
stub uname 'case "$1" in -s) echo Darwin ;; -m) echo arm64 ;; esac'
stub git 'echo "git $*"'
# Host side: `gh auth token [--user U]`. Container side: `gh auth login`
# echoes the token it read from stdin.
# Host knows xterm only; container-side tic echoes what it would compile.
stub infocmp '[ "$2" = xterm ] && echo fake-entry || exit 1'
stub tic 'echo "tic $* stdin=$(cat)"'
fake_terminfo=$(printf fake-entry | base64)
stub gh 'case "$1 $2" in
    "auth token") [ -n "${GH_FAIL:-}" ] && exit 1; [ "${3:-}" = --user ] && echo "tok-$4" || echo tok ;;
    "auth login") echo "gh $* stdin=$(cat)"; [ -z "${GH_FAIL:-}" ] ;;
esac'
# Keychain: find -w prints CLAUDE_TOKEN-<account> when CLAUDE_TOKEN is set,
# -i echoes the commands it read from stdin.
stub security 'case $1 in
    find-generic-password) [ -n "${CLAUDE_TOKEN:-}" ] || exit 44; [ "${6:-}" != -w ] || echo "$CLAUDE_TOKEN-$3" ;;
    -i) echo "security -i stdin=$(cat)" ;;
esac'
stub ssh-add 'if [ -n "${AGENT_EMPTY:-}" ]; then echo "The agent has no identities."; exit 1; fi
echo "ssh-ed25519 AAAAkey1 first"; echo "ssh-ed25519 AAAAkey2 second"'
stub curl 'while [ $# -gt 1 ]; do [ "$1" = -o ] && { cp "$FAKE_DOWNLOAD" "$2"; exit 0; }; shift; done; exit 22'
command -v shasum >/dev/null || stub shasum 'sha256sum'

export PATH="$work/bin:$PATH" HOME="$work/home" SSH_AUTH_SOCK=/agent.sock TERM=xterm TZ=Europe/Amsterdam
unset COLORTERM THOM_CONTAINER_PROFILE THOM_CONTAINER_IMAGE THOM_CONTAINER_DOCKER \
    THOM_CONTAINER_NO_GH THOM_CONTAINER_GH_TOKEN CLAUDE_CODE_OAUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN_FILE_DESCRIPTOR
export TMPDIR="$work/tmp/"
mkdir -p "$TMPDIR"

devbox() { (cd "$work/My Proj" && zsh -f "$repo/bin/devbox" "$@" 2>&1); }
state="$work/home/.cache/thom-containers"
proj="$work/My Proj"
claude_dir=$(printf '%s' "$proj" | tr -c 'A-Za-z0-9' '-')
hash=$(printf '%s' "$proj" | shasum -a 256 | cut -c1-8)

echo "devbox"
out=$(devbox)
check "run with defaults" "$out" \
    "container run -i -e TERM=xterm " "--rm --init --name dev-private-my-proj-" \
    "--cpus 10 --memory 8G" \
    "--volume dev-private-my-proj-$hash-state:/run/devbox-state" \
    "container volume create dev-private-my-proj-$hash-state" \
    "!:/home/thom " "!--tmpfs" "!THOM_CONTAINER_RESET" "!/run/devbox-old-home" \
    "!volume delete" \
    "-e THOM_CONTAINER_CLAUDE_PROJECT=$claude_dir " \
    "--volume $proj:/project --workdir /project" \
    "-e THOM_CONTAINER_GH_TOKEN=tok " \
    "-e THOM_CONTAINER_TERMINFO=$fake_terminfo " \
    "--ssh" \
    "--volume $work/home/.config/age:/run/host-age:ro" \
    "--volume $work/home/.ssh/known_hosts:/run/host-ssh/known_hosts:ro" \
    "--cap-add CAP_SYS_ADMIN" \
    "-e THOM_CONTAINER_HOSTNAME=devbox-my-proj " \
    "-e THOM_CONTAINER_TZ=Europe/Amsterdam " \
    "ghcr.io/thomwiggers/thom-container:latest" \
    "!--cap-add ALL" \
    "ssh: thom@dev-private-my-proj-" ".devbox"
[[ ! -e $state/private ]] \
    && pass "no profile home created" || fail "no profile home created" "$state/private exists"
mkdir -p "$state/private"
out=$(devbox)
check "old home mounted read-only" "$out" "--volume $state/private:/run/devbox-old-home:ro"
out=$(VOLUMES=dev-private-my-proj-$hash-state devbox)
check "old home not mounted for an existing volume" "$out" "!/run/devbox-old-home" "container run"
out=$(VOLUMES=dev-private-my-proj-$hash-state devbox --reset-all <<<y)
check "old home not mounted after --reset-all" "$out" "container volume delete" "!/run/devbox-old-home" "container run"
out=$(VOLUMES=dev-private-my-proj-$hash-state devbox --reset <<<y)
check "old home not mounted after --reset" "$out" "THOM_CONTAINER_RESET=1" "!/run/devbox-old-home"
rm -rf "$state/private"
out=$(VOLUMES=dev-private-my-proj-$hash-nix devbox)
check "old per-folder volume removed" "$out" "Removing the unused Nix volume dev-private-my-proj-$hash-nix" "!warning: could not delete" "container run"

out=$(devbox -p work --docker .. -- ls -la)
check "profile, DIR, --docker and command" "$out" \
    "--name dev-work-" "-e THOM_CONTAINER_PROFILE=work" "--volume dev-work-" "--volume $work:/project" \
    "--cap-add ALL -e THOM_CONTAINER_DOCKER=1" "!CAP_SYS_ADMIN" \
    "-e THOM_CONTAINER_HOSTNAME=devbox-" "latest ls -la"

out=$(TZ=:America/New_York devbox)
check "passes TZ without the colon" "$out" "-e THOM_CONTAINER_TZ=America/New_York "

if [[ $(readlink /etc/localtime 2>/dev/null) == */zoneinfo/?* ]]; then
    out=$(TZ='' devbox)
    check "falls back to /etc/localtime" "$out" \
        "-e THOM_CONTAINER_TZ=$(readlink /etc/localtime | sed 's|.*zoneinfo/||') "
fi

out=$(unset TZ; devbox 2>&1)
check "works with TZ unset" "$out" "!TZ: parameter not set"

out=$(TZ=UTC0 devbox)
check "TZ without a zone name falls back to /etc/localtime" "$out" "!THOM_CONTAINER_TZ=UTC0"

out=$(RUNNING=1 devbox)
check "attaches to running container" "$out" \
    "container exec -i -e TERM=xterm -e THOM_CONTAINER_PROFILE=private -e SSH_AUTH_SOCK=/var/host-services/ssh-auth.sock -e HOME=/home/thom --user thom --workdir /project dev-private-my-proj-" \
    "/usr/bin/zsh -l" "!container run" "!THOM_CONTAINER_GH_TOKEN" "!THOM_CONTAINER_TERMINFO"

out=$(devbox --attach) && fail "--attach without a container fails" "exit 0" \
    || check "--attach without a container fails" "$out" "no running container" "!container run"
out=$(RUNNING=1 devbox --attach -- ls)
check "--attach with a running container" "$out" "container exec" "dev-private-my-proj-" " ls" "!container run"

out=$(devbox -c 4 --memory 16G)
check "--cpus and --memory" "$out" "--cpus 4 --memory 16G"
out=$(THOM_CONTAINER_CPUS=0 THOM_CONTAINER_MEMORY=4096M devbox --cpus 2)
check "size flags override the environment" "$out" "--cpus 2 --memory 4096M"
out=$(RUNNING=1 devbox -m 16G)
check "size flags warn when attaching" "$out" "already running" "container exec" "!container run"
out=$(devbox -m 16) && fail "rejects memory without unit" "exit 0" \
    || check "rejects memory without unit" "$out" "memory needs a unit" "!container run"
out=$(devbox -c two) && fail "rejects non-numeric CPUs" "exit 0" \
    || check "rejects non-numeric CPUs" "$out" "CPUs must be a whole number" "!container run"

stub code 'echo "code $*"'
out=$(RUNNING=1 devbox --code)
check "--code opens VS Code over Remote-SSH" "$out" \
    "code --remote ssh-remote+thom@dev-private-my-proj-" ".devbox /project" "!container run" "!container exec"
out=$(devbox --code) && fail "--code without a container fails" "exit 0" \
    || check "--code without a container fails" "$out" "no running container" "!code --remote"
out=$(RUNNING=1 devbox --code --attach) && fail "--code with --attach fails" "exit 0" \
    || check "--code with --attach fails" "$out" "cannot be combined"
out=$(RUNNING=1 THOM_CONTAINER_CODE=nope devbox --code) && fail "--code without the code command fails" "exit 0" \
    || check "--code without the code command fails" "$out" "'nope' not found"

echo "profile file"
printf '  work  \n' >"$proj/.thom-container-profile"
out=$(devbox)
check "profile from file" "$out" "--name dev-work-" "-e THOM_CONTAINER_PROFILE=work"
mkdir -p "$proj/sub"
out=$(cd "$proj/sub" && zsh -f "$repo/bin/devbox" 2>&1)
check "profile file found in a parent" "$out" "--name dev-work-"
out=$(THOM_CONTAINER_PROFILE=private devbox)
check "env beats profile file" "$out" "--name dev-private-"
out=$(devbox -p private)
check "-p beats profile file" "$out" "--name dev-private-"
printf 'nope\n' >"$proj/.thom-container-profile"
out=$(devbox) && fail "unknown profile in file" "exit 0" \
    || check "unknown profile in file" "$out" "unknown profile 'nope'"
rm "$proj/.thom-container-profile"

echo "--reset"
out=$(LISTED=dev-private-other-1 devbox --reset <<<y)
check "--reset ignores other folders' containers" "$out" "container run" "!are running"
out=$(RUNNING=1 devbox --reset </dev/null) && fail "--reset refuses while this folder runs" "exit 0" \
    || check "--reset refuses while this folder runs" "$out" "is running" "!container run" "!container exec"
out=$(devbox --reset <<<n) && fail "--reset aborts on no" "exit 0" \
    || check "--reset aborts on no" "$out" "aborted" "!container run"
out=$(VOLUMES="dev-private-my-proj-$hash-state dev-private-other-1-state" devbox --reset <<<y)
check "--reset passes the flag" "$out" "keeping ~/.claude, ~/.claude.json" \
    "-e THOM_CONTAINER_RESET=1" "!volume delete" "container run"
out=$(VOLUMES="dev-private-my-proj-$hash-state dev-private-other-1-state" devbox --reset-all <<<y)
check "--reset-all deletes the volume" "$out" "!keeping" \
    "container volume delete dev-private-my-proj-$hash-state" "!dev-private-other-1" \
    "!THOM_CONTAINER_RESET" "container run"
out=$(RUNNING=1 devbox --reset-all </dev/null) && fail "--reset-all refuses while this folder runs" "exit 0" \
    || check "--reset-all refuses while this folder runs" "$out" "is running" "!volume delete"
out=$(VOLUMES=dev-private-nix devbox)
check "old shared volume removed" "$out" \
    "Removing the unused Nix volume dev-private-nix" "!warning: could not delete" "container run"
mkdir -p "$state/private.nix/store/x"
chmod a-w "$state/private.nix/store/x" "$state/private.nix/store"
out=$(devbox)
check "old host-dir store removed" "$out" "Removing the unused Nix store"
[[ ! -e $state/private.nix ]] \
    && pass "old host-dir store gone" || fail "old host-dir store gone" "still there"

out=$(SSH_AUTH_SOCK='' devbox)
check "no SSH agent" "$out" "warning: SSH_AUTH_SOCK not set" "!--ssh" "!ssh: thom@"

mv "$work/home/.ssh/known_hosts" "$work/known_hosts.bak"
out=$(devbox)
check "no known_hosts on the host" "$out" "container run" "!/run/host-ssh"
mv "$work/known_hosts.bak" "$work/home/.ssh/known_hosts"

out=$(TERM=unknown-term devbox)
check "terminal unknown to the host" "$out" "container run" "!THOM_CONTAINER_TERMINFO"

out=$(devbox --no-gh)
check "--no-gh" "$out" "container run" "!THOM_CONTAINER_GH_TOKEN"

out=$(THOM_CONTAINER_NO_GH=1 devbox)
check "THOM_CONTAINER_NO_GH" "$out" "container run" "!THOM_CONTAINER_GH_TOKEN"

out=$(GH_FAIL=1 devbox)
check "host gh not logged in" "$out" \
    "warning: 'gh auth token' failed" "container run" "!THOM_CONTAINER_GH_TOKEN"

echo "Claude token"
out=$(devbox)
check "no Claude token registered" "$out" "container run" "!/run/host-claude"
out=$(CLAUDE_TOKEN=ctok devbox -p work)
check "passes the profile's Claude token in a file" "$out" \
    "--volume $work/tmp/devbox-claude." ":/run/host-claude " "!ctok"
claude_tmp=$(sed -n 's#.*--volume \([^ ]*\):/run/host-claude .*#\1#p' <<<"$out")
[[ $(cat "$claude_tmp/token") == ctok-work && $(perms "$claude_tmp") == 700 && $(perms "$claude_tmp/token") == 600 ]] \
    && pass "Claude token file is private" || fail "Claude token file is private" "$(ls -la "$claude_tmp" 2>&1)"
out=$(CLAUDE_TOKEN=ctok RUNNING=1 devbox)
check "attach does not pass the Claude token" "$out" "container exec" "!/run/host-claude" "!ctok"
# A token that was never picked up goes after 10 minutes; empty dirs go.
touch -t "$(strftime %Y%m%d%H%M.%S $((EPOCHSECONDS - 660)))" "$claude_tmp/token"
mkdir "$work/tmp/devbox-claude.empty"
out=$(devbox --no-gh)
[[ ! -e $claude_tmp && ! -e $work/tmp/devbox-claude.empty ]] \
    && pass "stale Claude token files removed" || fail "stale Claude token files removed" "$(ls -la "$work/tmp")"
out=$(CLAUDE_TOKEN=x devbox -p work --register-claude-token <<<'  sk-ant-oat01-Ab_c-1  ')
check "--register-claude-token" "$out" \
    "security -i stdin=add-generic-password -U -a work -s thom-container-claude -w sk-ant-oat01-Ab_c-1" \
    "Stored the Claude token for profile 'work'" "!container run"
out=$(devbox --register-claude-token <<<'tok"; delete-keychain') && fail "--register-claude-token rejects odd input" "exit 0" \
    || check "--register-claude-token rejects odd input" "$out" "does not look like a token" "!security -i"
out=$(devbox --register-claude-token </dev/null) && fail "--register-claude-token needs a token" "exit 0" \
    || check "--register-claude-token needs a token" "$out" "no token given" "!security -i"
out=$(devbox --register-claude-token <<<tok) && fail "--register-claude-token checks the Keychain" "exit 0" \
    || check "--register-claude-token checks the Keychain" "$out" "security -i" "could not store the token"

out=$(devbox -p nope) && fail "rejects unknown profile" "exit 0" \
    || check "rejects unknown profile" "$out" "unknown profile 'nope'"

out=$(devbox --bogus) && fail "rejects unknown option" "exit 0" \
    || check "rejects unknown option" "$out" "unknown option: --bogus"

out=$(devbox --self-update)
check "self-update in a clone pulls" "$out" "Updating clone in $repo" "git -C $repo pull --ff-only"

cp "$repo/bin/devbox" "$work/devbox-copy"
printf '#!/bin/zsh -f\necho new\n' >"$work/new-devbox"
out=$(cd "$work" && FAKE_DOWNLOAD="$work/new-devbox" zsh -f "$work/devbox-copy" --self-update 2>&1)
check "self-update standalone replaces itself" "$out" "Updated $work/devbox-copy"
cmp -s "$work/new-devbox" "$work/devbox-copy" \
    && pass "standalone copy has new contents" \
    || fail "standalone copy has new contents" "content differs"

echo "install.sh"
out=$(zsh -f "$repo/install.sh" 2>&1)
check "install from clone" "$out" \
    "symlinked to $repo/bin/devbox" \
    "container system start --enable-kernel-install" \
    "container image pull ghcr.io/thomwiggers/thom-container:latest" \
    "!warning: devbox is meant for macOS"
[[ $(readlink "$work/home/.local/bin/devbox") == "$repo/bin/devbox" ]] \
    && pass "devbox symlink" || fail "devbox symlink" "$(ls -l "$work/home/.local/bin")"
[[ -d $state/private && -d $state/work ]] \
    && pass "profile homes created" || fail "profile homes created" "$(ls "$state")"

out=$(DNS_DOMAINS=devbox zsh -f "$repo/install.sh" --no-pull 2>&1)
check "install with the devbox DNS domain registered" "$out" "!is not registered" "!sudo container system dns create"
out=$(DNS_DOMAINS=other zsh -f "$repo/install.sh" --no-pull 2>&1)
check "install without the devbox DNS domain" "$out" \
    "DNS domain 'devbox' is not registered" "sudo container system dns create devbox" \
    "[dns]  domain = \"devbox\"" "container system stop"

rm -f "$work/home/.local/bin/devbox"
out=$(cd "$work" && FAKE_DOWNLOAD="$repo/bin/devbox" zsh -f -s -- --no-pull <"$repo/install.sh" 2>&1)
check "install piped from curl" "$out" "downloaded from" "!container image pull"
[[ -f $work/home/.local/bin/devbox && ! -L $work/home/.local/bin/devbox ]] \
    && pass "devbox downloaded" || fail "devbox downloaded" "$(ls -l "$work/home/.local/bin")"

if [[ $OSTYPE == darwin* ]]; then
    echo "entrypoint.sh: skipped (it only runs in the Debian image)"
    summary
fi

echo "entrypoint.sh (user stage)"
ep="$work/ep"
mkdir -p "$ep/home" "$ep/seed/.config" "$ep/key"
echo img1 >"$ep/seed/.thom-container-image"
echo nix1 >"$ep/seed/.thom-container-nix"
echo seeded >"$ep/seed/file"
echo hidden >"$ep/seed/.hidden"
echo secret >"$ep/key/keys.txt"
sed -e "s#^home_dir=.*#home_dir=$ep/home#" \
    -e "s#^home_seed=.*#home_seed=$ep/seed#" \
    -e "s#^key_src=.*#key_src=$ep/key/keys.txt#" \
    -e "s#^authorized_keys=.*#authorized_keys=$ep/authorized_keys#" \
    -e "s#^claude_token=.*#claude_token=$ep/claude-token#" \
    -e "s#^claude_src=.*#claude_src=$ep/host-claude/token#" \
    -e "s#^old_home=.*#old_home=$ep/old#" \
    "$repo/entrypoint.sh" >"$ep/entrypoint.sh"
entry() {
    local cmd=("$@")
    [ $# -gt 0 ] || cmd=(echo DONE)
    (cd "$ep" && bash "$ep/entrypoint.sh" --user-stage "${cmd[@]}" 2>&1)
}

stub nix 'echo "nix $*"'
out=$(entry)
check "first start pulls and switches with key" "$out" \
    "seeding $ep/home" "git -C $ep/home/.config/home-manager reset -q -- machines/devbox-*" \
    "git -C $ep/home/.config/home-manager clean -qf -- machines/devbox-*" "!add -N" \
    "git -C $ep/home/.config/home-manager pull --ff-only" \
    "nix run $ep/home/.config/home-manager#home-manager -- switch --flake $ep/home/.config/home-manager#thom@linux-arm -b hm-bak" \
    "DONE" "!--offline" "!refreshing Nix profiles"
[[ $(cat "$ep/home/file") == seeded && $(cat "$ep/home/.hidden") == hidden && $(readlink "$ep/home/.config/age/keys.txt") == "$ep/key/keys.txt" ]] \
    && pass "home seeded, key linked" || fail "home seeded, key linked" "$(ls -la "$ep/home" "$ep/home/.config/age")"

# Rebuilt image with the same /nix: the persisted store, and the profile
# links into it, stay.
echo img2 >"$ep/seed/.thom-container-image"
ln -s /nix/store/old-profile "$ep/home/.nix-profile"
out=$(entry)
check "rebuilt image, same store" "$out" "DONE" "!refreshing Nix profiles"
[[ $(readlink "$ep/home/.nix-profile") == /nix/store/old-profile ]] \
    && pass "profile link kept" || fail "profile link kept" "$(readlink "$ep/home/.nix-profile")"

# Dangling Home Manager links are pointed at the image's before the switch,
# also without a store change (homes broken by an earlier version). Working
# links, other links and real files stay.
hm_old=/nix/store/old-home-manager-files hm_new=/nix/store/new-home-manager-files
mkdir -p "$ep/seed/.config/nix" "$ep/home/.config/nix"
for f in .config/nix/nix.conf .works .other .edited; do
    ln -s "$hm_new/$f" "$ep/seed/$f"
done
ln -s "$hm_old/.config/nix/nix.conf" "$ep/home/.config/nix/nix.conf"
ln -s "$ep/seed/file" "$ep/home/.works"
ln -s /elsewhere/other "$ep/home/.other"
echo mine >"$ep/home/.edited"
stub nix 'echo "nix $* conf=$(readlink '"$ep/home/.config/nix/nix.conf"') NIX_CONFIG=$NIX_CONFIG"; exit 1'
out=$(entry)
check "dangling dotfiles relinked before a failing switch" "$out" \
    "pointed 1 dangling dotfiles" "conf=$hm_new/.config/nix/nix.conf" \
    "NIX_CONFIG=extra-experimental-features = nix-command flakes" \
    "home-manager switch failed" "DONE" "!refreshing Nix profiles"
[[ $(readlink "$ep/home/.works") == "$ep/seed/file" && $(readlink "$ep/home/.other") == /elsewhere/other \
    && ! -L $ep/home/.edited && $(cat "$ep/home/.edited") == mine ]] \
    && pass "other links and files kept" || fail "other links and files kept" "$(ls -la "$ep/home")"
stub nix 'echo "nix $*"'

# Different /nix with a stale profile link in the persisted home; offline.
echo nix2 >"$ep/seed/.thom-container-nix"
ln -s /nix/store/new-profile "$ep/seed/.nix-profile"
rm "$ep/key/keys.txt"
stub git 'echo "git $*"; [ "$3" = pull ] && exit 1; exit 0'
out=$(entry)
check "new image, no key, offline" "$out" \
    "Nix store changed (nix1 -> nix2)" "refreshing Nix profiles" \
    "git -C $ep/home/.config/home-manager pull --ff-only" "dotfiles pull failed" \
    "nix run --offline $ep/home/.config/home-manager#home-manager -- switch" \
    "-b hm-bak --no-substitute" "DONE" "!seeding"
[[ $(readlink "$ep/home/.nix-profile") == /nix/store/new-profile ]] \
    && pass "stale profile link replaced" || fail "stale profile link replaced" "$(readlink "$ep/home/.nix-profile")"
[[ ! -e $ep/home/.config/age/keys.txt && ! -L $ep/home/.config/age/keys.txt ]] \
    && pass "stale key link removed" || fail "stale key link removed" "still there"

# Sanity check: a dangling ~/.nix-profile, or a store nix can't open,
# recommends --reset; a healthy one stays quiet.
out=$(entry)
check "dangling profile recommends --reset" "$out" "looks broken" "devbox --reset" "DONE"
mkdir -p "$ep/store/profile"
ln -sfn "$ep/store/profile" "$ep/home/.nix-profile"
out=$(entry)
check "healthy store stays quiet" "$out" "DONE" "!looks broken"
stub nix 'case $1 in store) exit 1;; esac; echo "nix $*"'
out=$(entry)
check "unreadable store recommends --reset" "$out" "looks broken" "devbox --reset" "DONE"
stub nix 'echo "nix $*"'

[[ $(cat "$ep/authorized_keys") == $'ssh-ed25519 AAAAkey1 first\nssh-ed25519 AAAAkey2 second' && $(perms "$ep/authorized_keys") == 600 ]] \
    && pass "agent keys authorized for sshd" || fail "agent keys authorized for sshd" "$(cat "$ep/authorized_keys" 2>&1)"
rm "$ep/authorized_keys"
out=$(AGENT_EMPTY=1 entry)
check "empty agent warns, start continues" "$out" "warning: no keys in the SSH agent" "DONE"
[[ ! -e $ep/authorized_keys ]] && pass "no authorized_keys without agent keys" || fail "no authorized_keys without agent keys" "exists"
out=$(SSH_AUTH_SOCK='' entry)
check "no agent socket warns, start continues" "$out" "warning: no keys in the SSH agent" "DONE"

out=$(THOM_CONTAINER_SKIP_APPLY=1 entry)
check "THOM_CONTAINER_SKIP_APPLY" "$out" "DONE" "!pull" "!nix run"

stub nix 'echo "nix $*"; exit 1'
out=$(entry)
check "failed switch does not stop the shell" "$out" "home-manager switch failed" "DONE"
stub nix 'echo "nix $*"'
stub git 'echo "git $*"'


out=$(THOM_CONTAINER_GH_TOKEN=secret entry sh -c 'echo "leak=${THOM_CONTAINER_GH_TOKEN:-none}"')
check "logs in to GitHub, token not leaked to the shell" "$out" \
    "gh auth login --hostname github.com --with-token stdin=secret" "leak=none"

out=$(GH_FAIL=1 THOM_CONTAINER_GH_TOKEN=secret entry)
check "gh login failure does not block start" "$out" "warning: gh auth login failed" "DONE"

mkdir -p "$ep/host-claude"
(umask 077 && echo ctok >"$ep/host-claude/token")
out=$(entry sh -c 'echo "fd=${CLAUDE_CODE_OAUTH_TOKEN_FILE_DESCRIPTOR:-none} read=$(cat <&9) env=$(env | grep -c ctok)"')
check "Claude token on a descriptor, not in the environment" "$out" "fd=9 read=ctok env=0"
[[ $(cat "$ep/claude-token") == ctok && $(perms "$ep/claude-token") == 600 && ! -e $ep/host-claude/token ]] \
    && pass "Claude token moved off the host" || fail "Claude token moved off the host" "$(ls -l "$ep/claude-token" "$ep/host-claude" 2>&1)"
rm "$ep/claude-token"
out=$(entry sh -c 'echo "fd=${CLAUDE_CODE_OAUTH_TOKEN_FILE_DESCRIPTOR:-none}"')
check "no Claude token, no descriptor" "$out" "fd=none"
out=$(entry sh -c 'echo "claude=${CLAUDE_CODE_OAUTH_TOKEN:-none}"')
check "no Claude token, none exported" "$out" "claude=none"
[[ ! -e $ep/claude-token ]] && pass "no Claude token file without a token" || fail "no Claude token file without a token" "exists"

# A copy error (here: an unreadable file) must warn, not stop the start.
rm "$ep/home/.thom-container-image"
echo nope >"$ep/seed/unreadable"
chmod 000 "$ep/seed/unreadable"
out=$(entry)
if ((EUID)); then
    check "seeding error is not fatal" "$out" "seeding $ep/home" "warning: some files could not be copied" "DONE"
else
    echo "  skip  seeding error is not fatal (root can read the file)"
fi
chmod 600 "$ep/seed/unreadable"

out=$(THOM_CONTAINER_PROFILE=work entry sh -c 'echo "profile=$THOM_CONTAINER_PROFILE"')
check "profile reaches the shell" "$out" "profile=work"

out=$(entry sh -c 'echo "profile=$THOM_CONTAINER_PROFILE"')
check "profile defaults to unknown" "$out" "profile=unknown"

out=$(entry)
check "no token, no login" "$out" "DONE" "!gh auth login" "!tic"

out=$(THOM_CONTAINER_TERMINFO=$fake_terminfo entry sh -c 'echo "leak=${THOM_CONTAINER_TERMINFO:-none}"')
check "installs host terminfo" "$out" "tic -x -o $ep/home/.terminfo - stdin=fake-entry" "leak=none"

stub tic 'exit 1'
out=$(THOM_CONTAINER_TERMINFO=$fake_terminfo entry)
check "terminfo failure does not block start" "$out" "warning: could not install terminfo" "DONE"


echo "entrypoint.sh (Claude state from the old profile home)"
fresh_home() { rm -rf "$ep/home"; mkdir -p "$ep/home"; }
mkdir -p "$ep/old/.claude/projects/-Users-x-proj" "$ep/old/.claude/projects/-Users-x-other"
echo hist >"$ep/old/.claude/history.jsonl"
echo sess >"$ep/old/.claude/projects/-Users-x-proj/s.jsonl"
echo other >"$ep/old/.claude/projects/-Users-x-other/o.jsonl"
echo '{"old":1}' >"$ep/old/.claude.json"

fresh_home
out=$(THOM_CONTAINER_CLAUDE_PROJECT=-Users-x-proj entry sh -c 'echo "leak=${THOM_CONTAINER_CLAUDE_PROJECT:-none}"')
check "first start migrates Claude state" "$out" "copying Claude Code state from $ep/old" "seeding" "leak=none"
[[ -f $ep/home/.claude/history.jsonl && $(cat "$ep/home/.claude.json") == '{"old":1}' \
    && $(cat "$ep/home/.claude/projects/-project/s.jsonl") == sess \
    && ! -e $ep/home/.claude/projects/-Users-x-other && ! -e $ep/home/.claude/projects/-Users-x-proj ]] \
    && pass "only this folder's project, as -project" \
    || fail "only this folder's project, as -project" "$(cd "$ep/home" && find .claude .claude.json 2>&1)"

echo '{"new":1}' >"$ep/home/.claude.json"
rm "$ep/home/.claude/projects/-project/s.jsonl"
rm "$ep/home/.thom-container-image"
out=$(THOM_CONTAINER_CLAUDE_PROJECT=-Users-x-proj entry)
check "migration runs once" "$out" "!copying Claude" "DONE"
[[ $(cat "$ep/home/.claude.json") == '{"new":1}' && ! -e $ep/home/.claude/projects/-project/s.jsonl ]] \
    && pass "migrated state not overwritten" || fail "migrated state not overwritten" "$(cat "$ep/home/.claude.json")"

fresh_home
out=$(THOM_CONTAINER_CLAUDE_PROJECT=-Users-x-none entry)
check "migration without this folder's projects" "$out" "copying Claude Code state" "!state could not be copied" "!could not copy" "DONE"
[[ -f $ep/home/.claude/history.jsonl && ! -e $ep/home/.claude/projects/-project ]] \
    && pass "global Claude state copied" || fail "global Claude state copied" "$(cd "$ep/home" && find .claude 2>&1)"

fresh_home
out=$(THOM_CONTAINER_CLAUDE_PROJECT=../x entry)
check "bad project name" "$out" "warning: bad Claude project name" "DONE"
[[ ! -e $ep/home/.claude/projects/-project ]] \
    && pass "no -project for a bad name" || fail "no -project for a bad name" "exists"

mv "$ep/old" "$ep/old.away"
fresh_home
out=$(THOM_CONTAINER_CLAUDE_PROJECT=-Users-x-proj entry)
check "first start without old home" "$out" "seeding" "!copying Claude" "DONE"
mv "$ep/old.away" "$ep/old"

summary
