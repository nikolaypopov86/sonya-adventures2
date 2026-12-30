# Sonya Adventures uninstall helper (Windows)

`tools/uninstaller` is a Go (stdlib only) helper installed as `uninstall.exe`
next to the game and in the Start Menu. The MSI (`msiexec /x`, ARP) removes
only the program; this helper additionally offers to delete the user's saves,
settings and bootstrap — only after an explicit choice, defaulting to keeping
them.

## Layout

| Path | Contents |
|---|---|
| `main_windows.go` (`//go:build windows`) | Console/GUI behavior: self-relaunch from temp, TaskDialog/MessageBox, msiexec, data handling, test flags |
| `main_other.go` (`//go:build !windows`) | Stub printing `Windows only` so `go build ./...`, `go vet ./...`, `go test ./...` pass on other hosts |
| `internal/data/` | Pure-Go, platform-independent logic + tests(bootstrap resolution, JSON parsing, data dir validation, marker, safe recursive delete) |

## Build

```sh
CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -trimpath \
  -ldflags "-s -w -X main.productCode={PRODUCT-CODE-OF-THE-MSI}" \
  -o uninstall.exe ./tools/uninstaller
```

`windows-msi.sh` adds `-H=windowsgui` so no console window flashes; the
command above without it also works (a console window appears). The product
code is the MSI's `Package/@ProductCode` (see `tools/release/wix/README.md`
for the UUIDv5 scheme); `--product-code` can override it.

## Interactive behavior

1. The helper copies itself into `%TEMP%\sonya-adventures-uninstaller-*` and
   starts the copy with `--relaunched --wait-pid <pid>`, then the original
   exits. The copy waits for the original (so `uninstall.exe` is not locked)
   and runs from there while `msiexec /x` removes the install folder.
   If relocation fails the helper continues in place (the MSI may then need a
   reboot to delete this exe).
2. A native dialog asks what to do with saves and settings:
   * "Удалить программу и оставить сохранения и настройки" — **default**;
   * "Удалить программу, сохранения и настройки";
   * "Отмена" — nothing is removed.
   `TaskDialogIndirect` (comctl32 v6, activated via a temporary manifest
   passed to `CreateActCtxW`) is used when available, with a
   `MessageBoxW` Yes/No/Cancel fallback.
3. `msiexec.exe /x {ProductCode} /qn /norestart` is run and waited for.
   Exit codes 0 and 3010 are success. On failure the error is shown and data
   is **not** deleted.
4. Only for the "delete data" choice: the bootstrap is parsed and validated,
   `.sonya-data.json` must exist, the data directory is deleted, then the
   bootstrap is removed. The bootstrap is removed last.

## Command line / test modes

```
uninstall.exe [--silent] [--keep-data|--delete-data] [--product-code GUID] [--bootstrap PATH]
uninstall.exe --test-mode --keep-data|--delete-data --bootstrap PATH
```

* `--test-mode` skips msiexec, dialogs and the self-relaunch; it only exercises
  data handling and is what `tools/release/windows/smoke.sh` runs headlessly.
  It **requires** `--bootstrap PATH` and exactly one of `--keep-data` /
  `--delete-data`. Exit code 0 on success, non-zero on validation failure;
  on failure nothing is deleted.
  * `--keep-data`: validates the bootstrap (schema, absolute `data_dir`, safe
    path) and reports what exists, changing nothing. A missing bootstrap is
    OK (reported), a malformed one is an error. The marker is not required
    for keep mode.
  * `--delete-data`: full delete path (same code as the interactive delete).
    A missing bootstrap is OK (idempotent). The marker is required.
* `--silent`: no dialogs. Without a decision flag the default is keep data.
  The helper still self-relaunches unless in test mode. stderr still receives
  the log; stdout receives the test-mode report.
* `--keep-data` / `--delete-data` without `--test-mode` skip the dialog and
  perform the real uninstall with that explicit choice (e.g.
  `--silent --delete-data` for scripted removal). Both together is an error.
* `--bootstrap PATH` overrides the bootstrap location for any mode.
* `--product-code GUID` overrides the ProductCode compiled in with
  `-X main.productCode=...`.
* Internal: `--relaunched`, `--wait-pid PID`.

Exit codes: `0` success/cancel, `1` runtime/validation failure, `2` bad command
line. Test mode never shows a message box; interactive failures are shown
with `MessageBox` and also written to stderr.

## Data safety

The shared logic lives in `internal/data`:

* Bootstrap location (same rules as the game):
  * `SONYA_BOOTSTRAP_PATH` (if set) — exact path;
  * Windows `%APPDATA%\SonyaAdventures\bootstrap.json`;
  * macOS `~/Library/Application Support/SonyaAdventures/bootstrap.json`;
  * Linux `${XDG_CONFIG_HOME:-~/.config}/sonya-adventures/bootstrap.json`.
* Bootstrap JSON: `{"schema_version": 1, "data_dir": "<absolute path>"}`.
  Other schema versions or a missing/blank `data_dir` are errors. Unknown
  fields are ignored; a UTF-8 BOM is tolerated.
* `ValidateDataDir` rejects: empty/relative paths; NUL; Windows device paths
  (`\\?\`, `\\.\`); filesystem/drive/UNC-share roots; the home directory, its
  parent and well-known folders directly below home (Documents, Desktop,
  Downloads, AppData, .config, .local/share, .ssh, .gnupg, ...); Windows,
  Program Files, ProgramData and everything inside them; `%LOCALAPPDATA%` and
  `%APPDATA%` themselves; `/etc`, `/usr`, `/System`, `/Library`,
  `/Applications`, `/bin`, `/opt`, `/proc`, `/var/lib`, ... and their
  descendants; `/tmp`, `/var`, `/private/tmp`, `/Users`, `/home`, `/Volumes`
  themselves. Subdirectories of the explicitly listed "exact only" locations
  (e.g. `/tmp/Test123/data`, `~/Documents/SonyaData`,
  `%LOCALAPPDATA%\Programs\...`) are allowed. Windows comparisons are
  case-insensitive and accept `/` separators and UNC paths.
* Deletion (only in delete mode):
  * the data directory must exist as a real directory (not a symlink, not a
    file);
  * its symlink-resolved path is validated again, so intermediate symlinks
    cannot redirect the delete;
  * `.sonya-data.json` must exist as a non-directory file in the data dir;
  * `SafeRemoveAll(root, target)` refuses targets that are equal to the
    allowed root, escape via `..`, share only a name prefix, or resolve
    outside the root through a symlinked parent; a symlink at the target
    itself is removed without following it;
  * the bootstrap is removed only after the data directory was removed;
  * if the data directory is already gone (or the bootstrap is missing) the
    operation succeeds and cleans up a dangling bootstrap (idempotent);
  * a failure leaves the bootstrap for a retry.
* Tests pass `DeleteOptions.AllowedRoot` (a `t.TempDir()`) so even a
  validation regression cannot delete anything outside the test sandbox.
  All tests only create/delete inside `t.TempDir()`.

## Tests

```sh
GOCACHE=/Users/beta86/study/deepseek/sonya-the-cat/.gocache go test ./tools/uninstaller/...
```

`internal/data/data_test.go` covers bootstrap paths for Windows/Linux/macOS
and the env override, JSON/schema errors, the validation allow/deny matrix for
all three OS rule sets, the marker, `SafeRemoveAll` boundaries/symlinks, the
whole delete flow (happy path, missing marker, invalid bootstrap, missing
pieces, non-directory/symlink data dir, allowed-root enforcement, symlink
escape), idempotency, and `VerifyBootstrap`.

Host: `go test ./tools/uninstaller/...` and `go vet ./...`.
Cross-compile: `GOOS=windows GOARCH=amd64 go vet ./tools/uninstaller/...` and
`CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -o /tmp/uninstall.exe ./tools/uninstaller`.

## Local verification evidence

Under Wine 11.15 on macOS, the cross-built `uninstall.exe` was run against a
`Z:\tmp\...` bootstrap:

* `--test-mode --keep-data` → exit 0; marker, saves, settings and bootstrap
  untouched.
* `--test-mode --delete-data` → exit 0; data directory and bootstrap removed.
* a second `--delete-data` → exit 0 (idempotent).
* `--delete-data` on a directory without `.sonya-data.json` → exit 1 with
  `data directory marker is missing ... refusing to delete it`; data and
  bootstrap untouched.

The TaskDialog / MessageBox UI path was not exercised in this environment.
