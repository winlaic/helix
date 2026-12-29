#!/bin/sh
# build.py fills the placeholders and appends a gzip-compressed tar stream.
set -eu
umask 022
export LC_ALL=C
unset CDPATH TAR_OPTIONS GZIP
version='@VERSION@'
platform='@PLATFORM@'
digest='@DIGEST@'
start=@START@

die() {
    printf 'Helix installer: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<EOF
Helix $version ($platform)
Usage: sh "$0" [--system | --user] [--uninstall]
       sh "$0" --check

  --system      Install under /usr/local (default, requires root)
  --user        Install under ~/.local without sudo
  --uninstall   Remove this installation and keep your configuration
  --check       Verify the embedded archive without installing
  -h, --help    Show this help

Rerun to update. Locally modified installations are backed up.
EOF
}

exists() { [ -e "$1" ] || [ -L "$1" ]; }
our_link() { [ -L "$link" ] && [ "$(readlink "$link")" = ../lib/helix/hx ]; }
sha() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$@"
    else
        shasum -a 256 "$@"
    fi
}

verify() {
    actual=$(sha)
    [ "${actual%% *}" = "$digest" ] || die "SHA-256 mismatch. Download the installer again."
}

# Never recursively discard an installation containing local additions or edits.
unchanged() (
    cd "$work/previous" || exit 1
    [ -f .helix-files ] && [ ! -L .helix-files ] || exit 1
    actual=$(sha < .helix-files) || exit 1
    [ "${actual%% *}" = "$manifest" ] || exit 1
    find . -print > "$work/list" || exit 1
    [ "$(wc -l < "$work/list")" -eq "$entries" ] || exit 1
    special=$(find . ! -type f ! -type d -print) || exit 1
    [ -z "$special" ] || exit 1
    sha -c .helix-files >/dev/null 2>&1
)

scope=
action=install
for arg do
    case "$arg" in
        --user|--system)
            [ -z "$scope" ] || die "Choose one installation scope."
            scope=$arg ;;
        --uninstall) action=uninstall ;;
        --check) [ "$#" -eq 1 ] || die "Use --check by itself."; action=check ;;
        --help|-h) usage; exit 0 ;;
        *) die "Unknown option $arg. See --help." ;;
    esac
done

if [ "$action" = check ]; then
    tail -n "+$start" < "$0" | verify
    printf 'Helix %s (%s) archive OK\n' "$version" "$platform"
    exit 0
fi

original_path=$PATH
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
if [ "$scope" = --user ]; then
    case ${HOME:-} in /*) ;; *) die "Set HOME to your absolute home directory." ;; esac
    [ -z "${SUDO_USER:-}" ] || [ "$(id -u)" != 0 ] || die "Run --user without sudo."
    prefix=$HOME/.local
else
    [ "$(id -u)" = 0 ] || die "System installation requires root. Use sudo or pass --user."
    prefix=/usr/local
fi
lib=$prefix/lib
bin=$prefix/bin
dest=$lib/helix
link=$bin/hx
for dir in "$prefix" "$lib" "$bin" "$dest"; do
    [ ! -L "$dir" ] || die "Refusing to follow a symlink at $dir"
done

if [ "$action" = install ]; then
    case "$(uname -s)/$(uname -m)" in
        Linux/x86_64|Linux/amd64) host=x86_64-linux ;;
        Linux/aarch64|Linux/arm64) host=aarch64-linux ;;
        Darwin/arm64|Darwin/aarch64) host=aarch64-macos ;;
        Darwin/x86_64)
            [ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" = 1 ] || die "Apple Silicon required."
            host=aarch64-macos ;;
        *) die "Unsupported operating system or CPU." ;;
    esac
    [ "$host" = "$platform" ] || die "This package is for $platform. Download $host instead."
    mkdir -p "$bin" "$lib"
elif ! exists "$dest"; then
    printf 'No managed installation at %s.\n' "$dest"
    exit 0
fi

# Serialize updates and stage on the same filesystem as the final directory.
lock=$lib/.helix-install.lock
mkdir "$lock" || die "Cannot lock $lock. Check permissions and concurrent installs."
work=
committed=no
created_link=no
cleanup() {
    status=$?
    trap - EXIT HUP INT TERM
    set +e
    if [ "$committed" = no ]; then
        if [ "$created_link" = yes ] && our_link; then rm "$link"; fi
        if [ -n "$work" ] && [ -d "$work/previous" ] && ! exists "$dest"; then
            mv "$work/previous" "$dest"
        fi
    fi
    if [ -n "$work" ]; then
        rm -rf "$work/new" "$work/payload" "$work/list" "$work/config.toml" "$work/helix.log"
        if [ -d "$work/previous" ]; then
            printf 'Previous installation preserved at %s/previous\n' "$work"
        else
            rmdir "$work"
        fi
    fi
    rmdir "$lock"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

installed=no
if exists "$dest"; then
    marker=$dest/.helix-install
    [ -d "$dest" ] && [ ! -L "$dest" ] && [ -f "$marker" ] && [ ! -L "$marker" ] &&
        read -r owner entries manifest < "$marker" &&
        [ "$owner" = winlaic/helix-v1 ] || die "Not a managed installation. Preserving $dest"
    installed=yes
fi
if [ "$action" = install ] && exists "$link"; then
    [ "$installed" = yes ] && our_link || die "Refusing to replace an existing command at $link"
fi

work=$(mktemp -d "$lib/helix-backup.XXXXXXXX")
if [ "$action" = install ]; then
    tail -n "+$start" < "$0" > "$work/payload"
    verify < "$work/payload"
    mkdir "$work/new"
    tar -xzf "$work/payload" -C "$work/new"
    [ -x "$work/new/hx" ] && [ -d "$work/new/runtime" ] || die "Incomplete archive."
    # Test the loader and libc before replacing a working installation.
    "$work/new/hx" --config "$work/config.toml" --log "$work/helix.log" --version >/dev/null ||
        die "Cannot run the bundled hx. Check OS compatibility and execute permissions."
fi

if [ "$installed" = yes ]; then
    mv "$dest" "$work/previous"
fi
if [ "$action" = uninstall ]; then
    if our_link; then rm "$link"; fi
    committed=yes
    printf 'Removed Helix from %s. User settings were kept.\n' "$dest"
else
    if ! our_link; then
        ln -s ../lib/helix/hx "$link"
        created_link=yes
    fi
    mv "$work/new" "$dest"
    committed=yes
    printf 'Installed Helix %s at %s\n' "$version" "$link"
    case ":$original_path:" in
        *:"$bin":*) ;;
        *) printf 'Add %s to PATH to run hx by name.\n' "$bin" ;;
    esac
fi
if [ "$installed" = yes ] && unchanged; then rm -rf "$work/previous"; fi
exit 0
