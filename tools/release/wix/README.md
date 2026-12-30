# Windows MSI sources (WiX Toolset v5.0.2)

`tools/release/windows-msi.sh` builds the MSI from these files:

| File | Purpose |
|---|---|
| `Product.wxs` | Package, directories, components, shortcuts, ARP properties, feature |
| `ui.wxs` | Custom EULA-free dialog flow built from the WixUI extension's dialogs, including the install-folder page with the "Место на диске" (DiskCost) button |
| `ui_ru.wxl` | Complete Russian localization; WixUI part derived from WiX v5.0.2 `WixUI_ru-ru.wxl`, product strings added at the end |

## Pinned toolchain

* **WiX Toolset 5.0.2** (last v5 release). Builds pass `-ext WixToolset.UI.wixext/5.0.2`.
* **Wine** is required on Linux/macOS: the Windows `wix.exe` is run through
  Wine. The WiX CLI itself still needs Windows APIs (MSI database writing via
  `msi.dll` and path validation that hardcodes `C:\`); installing the `wix`
  dotnet tool natively on Linux/macOS fails with
  `WIX0389: The Directory/@Name attribute's value, '...', is not a relative path`
  (upstream wixtoolset/issues#7154, #9362). Do not "fix" this by removing
  `Directory/@Name` — packing still fails without Windows `msi.dll`.
* Container recipe that was verified locally (macOS, Wine 11.15):

  1. Official self-contained CLI, no Windows .NET SDK needed:
     `wix-cli-x64.msi` from the `v5.0.2` GitHub release,
     SHA-256 `097383b2773bdd3d76a6a2cd3f4de6357bae59172e1b6fa5ad87ce062074e8d0`.
  2. In an initialized 64-bit Wine prefix:
     `xvfb-run -a wine msiexec /i wix-cli-x64.msi /qn /norestart`
     installs `C:\Program Files\WiX Toolset v5.0\bin\wix.exe`.
  3. Wrapper `/usr/local/bin/wix`: `exec wine '<that wix.exe>' "$@"`
     (set `WINEPREFIX`, `WINEDEBUG=-all`).
  4. `wix extension add -g WixToolset.UI.wixext/5.0.2` once, with network.
     It downloads only `WixToolset.UI.wixext` into
     `%USERPROFILE%\.wix\extensions` (or `WIX_EXTENSIONS`). The
     `wix-cli-x64.msi` does **not** bundle extensions, so this step is
     required for offline builds.
  5. Set `WIX_BIN=/usr/local/bin/wix`. The script calls
     `$WIX_BIN extension add -g ...` (best effort, warning only) and then
     `$WIX_BIN build ...`, converting paths with `winepath -w`.

  On a Windows runner use the normal WiX 5.0.2 CLI (`WIX_BIN=wix`); the script
  converts paths with `cygpath -m`, so the same script works on
  `windows-latest` without source changes.

* **rcedit** (env `RCEDIT_BIN`, default `rcedit` on PATH) is used to embed
  `icon.ico` (+ version strings) into the exported game exe when Godot did not
  embed them, and to embed the icon into `uninstall.exe`. On Linux/macOS it is
  run through Wine (`WINE_BIN`, default `wine` then `wine64`). The container
  supplies `/opt/rcedit/rcedit-x64.exe` plus a `rcedit` wrapper.

## Package identity

* **UpgradeCode: `{62DFC676-F1E8-4EB5-B4C9-C979AD5B1D0D}`** — permanent,
  never change it. It is the namespace for the ProductCode derivation too.
* **ProductCode**: new for each version, deterministic:
  `UUIDv5(namespace = UpgradeCode, name = "sonya-adventures2-<VERSION>")`,
  upper-case, in braces. Example: version `0.9.0` →
  `{2255177D-437E-5564-B462-0A358DCD20FF}`. `windows-msi.sh` computes it once
  and passes the same value to WiX (`-d ProductCode=...`) and to the Go
  uninstaller (`-X main.productCode=...`).
* `MajorUpgrade AllowSameVersionUpgrades="yes"`; a newer version replaces the
  older one. User data lives outside `INSTALLDIR` and the MSI never removes it.

Fixed component GUIDs (do not change): game exe + shortcuts
`{01F1BC8F-40ED-4F33-8BC5-371D3FB5CDDB}`, sidecar
`{A3C60BE0-004B-4A87-9535-FC00FD79DB72}`, uninstaller
`{D1E616A2-860D-4FA8-9DA5-27089421F90F}`, icon file
`{60DE6402-D777-4315-940B-B5EBAE355961}`, README
`{6AF146F7-0A26-45F8-82C9-7E6A805BF6D9}`, desktop shortcut
`{660F03A2-B1D0-4612-9CFD-E5B70C40E3C6}`.

## Build variables

| Variable | Values | Meaning |
|---|---|---|
| `Version` | required, `0.8.0.0` | four-part numeric version (`version4_from` of `VERSION`) |
| `ProductCode` | required, `{GUID}` | per-version ProductCode (see above) |
| `StageDir` | required, absolute path | staged payload: `sonya-adventures.exe`, `sonya-server.exe`, `uninstall.exe`, `icon.ico`, optional `README.txt` |
| `PerMachine` | `0` (default) / `1` | `0`: `Scope="perUser"`, `%LOCALAPPDATA%\Programs\Sonya Adventures`, no UAC, ALLUSERS unset. `1`: `Scope="perMachine"`, `ProgramFiles64Folder`, ALLUSERS=1 (WiX emits it), UAC. |
| `DesktopShortcut` | `0` (default) / `1` | adds the optional desktop-shortcut component (registry keypath under HKCU/HKLM) |
| `IncludeReadme` | `0` (default) / `1` | installs `README.txt` from the stage |

Equivalent of the script's core command:

```bash
wix build -arch x64 \
  -ext WixToolset.UI.wixext/5.0.2 \
  -culture ru-RU -loc tools/release/wix/ui_ru.wxl \
  -d Version=0.9.0.0 \
  -d 'ProductCode={2255177D-437E-5564-B462-0A358DCD20FF}' \
  -d 'StageDir=C:/path/to/stage' \
  -d PerMachine=0 -d DesktopShortcut=0 -d IncludeReadme=0 \
  -o out.msi \
  tools/release/wix/Product.wxs tools/release/wix/ui.wxs
```

`-arch x64` is what makes the package x64 (WiX 5.0.2 has no
`Package/@Platform`/`@Bitness`); every component uses `Bitness="always64"`.
The ProductCode attribute is `Package/@ProductCode` (not `Id`).

## Layout, shortcuts, ARP

* per-user: `%LOCALAPPDATA%\Programs\Sonya Adventures`; per-machine:
  `%ProgramFiles%\Sonya Adventures`; both configurable through
  `WIXUI_INSTALLDIR`/`INSTALLDIR` in the UI.
* Payload: `sonya-adventures.exe`, `sonya-server.exe`, `uninstall.exe`,
  `icon.ico`, optional `README.txt`. The game exe is the key path of its
  component.
* Start Menu folder `Sonya Adventures` with two shortcuts: the game and
  "Удалить Sonya Adventures" (target: `uninstall.exe`). Icons come from the
  `Icon` table entry `AppIcon` (from `icon.ico`). The folder is removed on
  uninstall (`RemoveFolder`).
* Optional desktop shortcut: separate component behind `DesktopShortcut=1`.
* ARP: `Package@Name="Sonya Adventures"`, `Manufacturer`, `Version`,
  `ARPPRODUCTICON="AppIcon"`, `ARPNOREPAIR=1`, `ARPNOMODIFY=1` (set by
  `ui.wxs`), `DisplayIcon` set to `[INSTALLDIR]sonya-adventures.exe` by a
  type-51 `SetProperty` action after `CostFinalize` (WIX1077: a Property value
  cannot contain `[INSTALLDIR]` directly).
* No `RemoveFolder`/condition touches user data: saves, `settings.json`, the
  `.sonya-data.json` marker and `bootstrap.json` are outside the install dir.
  `msiexec /x` (ARP) removes only the program. Data is deleted only by
  `uninstall.exe` after the explicit "удалить сохранения и настройки" choice
  (see `tools/uninstaller/README.md`).

## UI flow (custom, no EULA)

The stock `WixUI_InstallDir` sequence in 5.0.2 is
`Welcome -> LicenseAgreement -> InstallDir -> VerifyReady` and always shows a
license screen, and `InstallDirDlg` has no way to open `DiskCostDlg`. This
product has no EULA and the plan requires a required-space view, so `ui.wxs`
reuses the extension's dialogs with its own flow:

```
WelcomeDlg -> SonyaInstallDirDlg --(Изменить)--> BrowseDlg
                     |-- "Место на диске" --> DiskCostDlg (VolumeCostList)
                     v
               VerifyReadyDlg (confirmation) -> ProgressDlg -> ExitDialog
```

`SonyaInstallDirDlg` is a copy of the WiX 5.0.2 `InstallDirDlg` layout plus the
DiskCost button. The maintenance flow (repair/remove, if launched by hand)
stays `MaintenanceWelcomeDlg -> MaintenanceTypeDlg -> VerifyReadyDlg`;
ARP hides Modify/Repair. `WixUIValidatePath_X64` (from the UI extension) is
referenced through the folder-validation publishes.

Localization: the official `WixToolset.UI.wixext` 5.0.2 package embeds only
`en-us`, but WiX's source tree ships `WixUI_ru-ru.wxl` (MS-RL). That file is
copied into `ui_ru.wxl` (provenance comment at the top, copyright retained)
and extended with the product strings (`DowngradeErrorMessage`,
`FeatureDescription`, `InstallDirDlgDiskCost`, shortcut descriptions). Built
with `-culture ru-RU`. The MSI is codepage 1251, `Language="1049"`.
(`wix msi decompile` under Wine with an en-US ANSI code page shows the Russian
strings as Latin look-alikes; the MSI itself is correct — use a cp1251-aware
reader or a Russian Windows to view them.)

## Signing

`windows-msi.sh` signs `sonya-server.exe`, `uninstall.exe`,
`sonya-adventures.exe` (in the stage) and then the MSI when `RELEASE_SIGN=1`
and a certificate is provided:
`WINDOWS_CERT_PFX` (path) or `WINDOWS_CERT_PFX_BASE64`, with
`WINDOWS_CERT_PASSWORD`; optional `WINDOWS_TIMESTAMP_URL`
(default `http://timestamp.digicert.com`), `WINDOWS_SIGNING_TOOL=auto|signtool|osslsigncode`,
`SIGNTOOL_BIN`. Windows prefers signtool, elsewhere osslsigncode (PE + MSI).
Missing secrets/tools: warning + unsigned MSI, or a hard failure when
`RELEASE_REQUIRE_SIGNING=1`. Verification is best-effort (self-signed certs
may fail chain checks); `record_artifact` gets `signed=true` only if the MSI
signature command succeeded.

## Smoke test

`bash tools/release/windows/smoke.sh <msi> [--per-machine]` — full checks on
Windows (Git Bash + PowerShell: ARP, Start Menu .lnk targets, installed-game
`pack_check.gd`, uninstaller keep/delete modes, `msiexec /x`); a reduced
filesystem/data-handling mode under Wine. See the header of `smoke.sh`.

## What was verified where

* WiX 5.0.2 (Windows CLI under Wine 11.15) built the per-user and
  per-machine/desktop/readme variants with no warnings.
* Decompiled MSI: no `LicenseAgreementDlg`; Welcome → `SonyaInstallDirDlg` →
  `VerifyReadyDlg`; DiskCost button → `DiskCostDlg`.
* Installed/uninstalled under Wine: per-user install put files in the chosen
  `INSTALLDIR`, ARP showed DisplayName/DisplayVersion/Publisher/
  UninstallString, shortcuts were created, data handling via
  `uninstall.exe --test-mode` passed (keep, delete, idempotent, no-marker
  refusal), `msiexec /x` removed ARP + shortcuts and left user data.
  Wine's `msiexec /x` leaves the program files behind (Wine limitation; the
  smoke's Windows branch checks their removal strictly).
* Not verified here: a native `windows-latest` run and a real Godot export
  (the local integration run used a stub Godot that returns a PE with
  icon/version resources). The `smoke.sh` PowerShell branch and the
  `check_pe.py`/rcedit fallback path were written/validated by inspection and
  piecewise (rcedit under Wine adds icon+version; `check_pe.py` detects both).
