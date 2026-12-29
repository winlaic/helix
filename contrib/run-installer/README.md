# Offline Helix installers

Download the `.run` for your OS and CPU. The installer contains `hx`, the matching
runtime, license, completions and build metadata. It uses `sh`, standard Unix
utilities, gzip-capable `tar`, and either `sha256sum` or `shasum`. Installation
does not require Python or a network connection. The Linux packages have been
tested with glibc 2.31. The macOS package targets Apple Silicon.

Check the download against the release's `SHA256SUMS` before running it as root.
The example below uses Linux x64. Substitute your own filename.

```sh
pkg=./helix-25.07.1-lxye.1-x86_64-linux.run
sh "$pkg" --check
```

| Scope | Install or update | Uninstall | Command |
| --- | --- | --- | --- |
| System (default) | `sudo sh "$pkg"` | `sudo sh "$pkg" --uninstall` | `/usr/local/bin/hx` |
| Current user | `sh "$pkg" --user` | `sh "$pkg" --user --uninstall` | `~/.local/bin/hx` |

The two scopes are independent. Each command links to `../lib/helix/hx` with
`runtime` next to the executable. Add the appropriate `bin` directory to your
`PATH` if needed. Use `command -v hx` to check which installation takes precedence.

Keep the installer or download it again for removal. Upgrades and uninstalls
leave user settings alone. If files in the managed installation have been
added, removed or edited, the installer moves the old tree into a private
`helix-backup.*/previous` directory under the same `lib` and prints its path.
Review the backup before deleting it. The installer refuses to overwrite an
unrelated command or installation. A replacement link is left alone on removal.

## Build and test

Start with trusted, verified `.tar.xz` releases containing `BUILD-INFO.json`.
Run from the repository root with Python 3.9+ and its standard library.

```sh
mkdir -p target/installers
python3 contrib/run-installer/build.py -o target/installers target/dist/helix-*.tar.xz > target/installers/SHA256SUMS
```

Run the regression suite as an unprivileged user with an installer matching the
test machine. It uses a temporary home directory. Test system-wide installation
and removal in a disposable VM.

```sh
sh contrib/run-installer/test.sh target/installers/helix-25.07.1-lxye.1-x86_64-linux.run
```
