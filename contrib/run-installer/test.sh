#!/bin/sh
# Run against a trusted .run package built for this host. No sudo required.
set -eu

fail() {
    printf 'FAIL %s\n' "$*" >&2
    exit 1
}

[ "$#" -eq 1 ] || fail "Usage: sh $0 path/to/helix.run"
[ -f "$1" ] || fail "Missing installer $1"
# The no-argument test must never have permission to install system-wide.
uid=$(command -p id -u)
[ "$uid" != 0 ] || fail "Run the installer tests as an unprivileged user"

tmp=$(CDPATH= cd -P "${TMPDIR:-/tmp}" && pwd -P)
work=$(mktemp -d "$tmp/helix-run.XXXXXXXX")
trap 'cd / && rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
run="$work/Helix installer.run"
cp "$1" "$run"
cd "$work"
export HOME="$work/home with spaces"
export XDG_CONFIG_HOME="$HOME/.config" XDG_CACHE_HOME="$HOME/.cache"
export XDG_DATA_HOME="$HOME/.local/share" XDG_STATE_HOME="$HOME/.local/state"
unset CARGO_MANIFEST_DIR HELIX_RUNTIME
link=$HOME/.local/bin/hx
dir=$HOME/.local/lib/helix
config=$XDG_CONFIG_HOME/helix/config.toml
mkdir -p "$HOME/.local/bin" "$HOME/.local/lib" "$XDG_CONFIG_HOME/helix"
printf '# Keep my settings\n' > "$config"
printf 'neighbor\n' > "$HOME/.local/bin/other"

reject() {
    if "$@" > output 2>&1; then
        cat output >&2
        fail "Unexpected success running $*"
    fi
}

absent() {
    [ ! -e "$1" ] && [ ! -L "$1" ] || fail "Unexpected path $1"
}

no_backup() {
    for path in "$HOME"/.local/lib/helix-backup.*; do absent "$path"; done
}

expect_backup() {
    if ! sh "$run" --user "$@" > output 2>&1; then
        cat output >&2
        fail "Could not back up a customized package"
    fi
    set -- "$HOME"/.local/lib/helix-backup.*
    [ "$#" -eq 1 ] && [ -x "$1/previous/hx" ] || fail "Missing or ambiguous backup"
    grep -F "$1" output || fail "Installer did not report the backup location"
    backup=$1/previous
}

check_install() {
    [ -L "$link" ] && [ -x "$dir/hx" ] || fail "Missing hx executable or link"
    case $(readlink "$link") in
        "$dir/hx"|../lib/helix/hx) ;;
        *) fail "Unexpected hx link target" ;;
    esac
    [ -f "$dir/runtime/queries/rust/highlights.scm" ] || fail "Missing runtime"
    "$link" --version > output
    grep -E '^helix [0-9]+\.[0-9]+' output || fail "Unexpected version"
    "$link" --health rust > output
    grep -F 'Tree-sitter parser: ✓' output || fail "Cannot load Rust grammar"
    grep -F 'Highlight queries: ✓' output || fail "Cannot load Rust queries"
}

sh "$run" --help > output
grep -q -e '--user' output || fail "Missing user install help"
sh "$run" --check
reject sh "$run"
grep -Eiq 'root|sudo' output || fail "Expected a privilege error"
reject sh "$run" --user --unknown-option
absent "$link"
absent "$dir"

# Foreign files, dangling links and unmanaged installation directories.
printf 'existing command\n' > "$link"
reject sh "$run" --user
[ "$(cat "$link")" = 'existing command' ] || fail "Overwrote an unrelated command"
absent "$dir"
rm "$link"
ln -s "$HOME/missing" "$link"
reject sh "$run" --user
[ "$(readlink "$link")" = "$HOME/missing" ] || fail "Overwrote a dangling link"
absent "$dir"
rm "$link"
mkdir "$dir"
printf 'private file\n' > "$dir/hx"
reject sh "$run" --user
reject sh "$run" --user --uninstall
[ "$(cat "$dir/hx")" = 'private file' ] || fail "Changed an unmanaged directory"
absent "$link"
mv "$dir" "$work/other install"

sh "$run" --user
check_install
# Damage the archive footer without changing the shell script or file size.
cp "$run" broken.run
size=$(wc -c < broken.run)
dd if=/dev/zero of=broken.run bs=1 seek=$((size - 32)) count=32 conv=notrunc 2>/dev/null
reject sh broken.run --check
reject sh broken.run --user
check_install
no_backup

# A pristine upgrade or uninstall must not leave a backup.
sh "$run" --user
check_install
no_backup
sh "$run" --user --uninstall
absent "$link"
absent "$dir"
no_backup

# Check additions, deletions and edits independently. Release each verified
# test backup to bound disk usage on small test machines.
sh "$run" --user
printf 'private notes\n' > "$dir/my notes"
expect_backup
[ "$(cat "$backup/my notes")" = 'private notes' ] || fail "Lost a user file on upgrade"
absent "$dir/my notes"
rm -rf "${backup%/previous}"

query=runtime/queries/rust/highlights.scm
mv "$dir/$query" original.scm
expect_backup
absent "$backup/$query"
cmp original.scm "$dir/$query"
check_install
rm -rf "${backup%/previous}"

printf '\n; local customization\n' >> "$dir/$query"
expect_backup --uninstall
grep -q 'local customization' "$backup/$query" || fail "Lost edits on uninstall"
absent "$link"
absent "$dir"
rm -rf "${backup%/previous}"

# A user may have redirected hx after installation.
sh "$run" --user
rm "$link"
ln -s "$HOME/.local/bin/other" "$link"
reject sh "$run" --user
[ -x "$dir/hx" ] || fail "Failed upgrade removed the previous installation"
sh "$run" --user --uninstall
absent "$dir"
no_backup
[ "$(readlink "$link")" = "$HOME/.local/bin/other" ] || fail "Changed a replacement link"
[ "$(cat "$link")" = 'neighbor' ] || fail "Changed a replacement link target"
[ "$(cat "$config")" = '# Keep my settings' ] || fail "Changed user configuration"
printf 'PASS %s\n' "$1"
