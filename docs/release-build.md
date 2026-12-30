# Сборка релиза и установщики

Этот документ описывает релизный конвейер проекта «Приключения кошки Сони 2»
(версия 0.9.0): какие артефакты получаются, как их собрать одной командой, как
устроены установщики, папка данных, удалители, подпись и проверки. Исходный план —
`../build-and-pack.md` (в репозитории — вне дерева исходников).

Пользовательская часть (где лежат сохранения, как удалить игру) кратко описана в
[README.md](../README.md#сборка-и-установка); повседневные команды — в
[runbook.md](runbook.md).

## 1. Артефакты

Всё пишется в `dist/<версия>/` (каталог в `.gitignore`, не коммитится):

| Платформа | Файл | Содержимое |
|---|---|---|
| Windows x86_64 | `sonya-adventures-<v>-windows-x86_64.msi` | `sonya-adventures.exe` (PCK встроен), `sonya-server.exe`, `uninstall.exe`, `icon.ico`, ярлык в меню «Пуск», запись в «Установка и удаление программ»; опционально ярлык на рабочем столе |
| macOS universal | `sonya-adventures-<v>-macos-universal.pkg` | `Sonya Adventures.app` (arm64+x86_64, universal sidecar в `Contents/MacOS`), `Uninstall Sonya Adventures.app`, установка для всех/текущего пользователя |
| macOS universal | `sonya-adventures-<v>-macos-universal.dmg` | `.app`, ссылка на `/Applications`, `Uninstall Sonya Adventures.app`, `README.txt` |
| macOS universal | `sonya-adventures-<v>-macos-universal.app.zip` | `.app` для тестировщиков (`ditto`, с сохранённой подписью) |
| Linux x86_64 | `sonya-adventures-<v>-linux-x86_64.AppImage` | `usr/bin/sonya-adventures` + `usr/bin/sonya-server`, `.desktop`, иконки hicolor, AppStream |
| Linux amd64 | `sonya-adventures-<v>-linux-amd64.deb` | `/opt/sonya-adventures`, `/usr/bin/sonya-adventures`, `/usr/bin/sonya-adventures-uninstall`, `.desktop`, hicolor, AppStream, `DEBIAN/control` |
| Linux | `sonya-adventures-uninstall.sh` | автономный удалитель рядом с AppImage |
| Все | `SHA256SUMS` | SHA-256 всех файлов `dist/` (кроме самого файла), включая манифест |
| Все | `release-manifest.json` | версия, commit, `app_build_id`, `content_fingerprint`, статус подписи, минимальные ОС, SHA-256 `paw.png` и сгенерированных иконок, артефакты и файлы |
| Опционально | `*.asc` | GPG detached signatures для AppImage/`.deb` (Linux) |

Имя каждого артефакта содержит версию, платформу и архитектуру. Версия берётся из
`internal/buildinfo.AppVersion` (сейчас `0.9.0`), а не из ручного аргумента.

Иконка всех артефактов (`.exe`, `.msi`, `.app`, `.pkg`, `.dmg`, `.deb`, AppImage,
ярлыки, ARP, удалители) строится только из `paw.png` в корне репозитория
([README.md](../README.md#сборка-и-установка)).

## 2. Одной командой

Требования к машине сборки:

* **Везде:** Go 1.27.5, Python 3 (только stdlib), git.
* **Linux-раннер/контейнер:** Godot 4.8 + export templates 4.8, `dpkg-deb`,
  appimagetool/linuxdeploy, WiX 5.0.2 + Wine + rcedit — всё это уже есть в
  `tools/release/docker/Dockerfile`.
* **macOS:** Godot 4.8 + export templates 4.8, Xcode CLI tools (`codesign`, `pkgbuild`,
  `productbuild`, `hdiutil`, `lipo`, `xcrun notarytool`, `ditto`), Docker — только если
  на macOS собираются Linux/Windows-артефакты.

```bash
# Всё для текущей платформы: на macOS — .app/.pkg/.dmg/... нативно + Linux/Windows в Docker
tools/release.sh --targets all

# Только macOS (нативный раннер)
tools/release.sh --targets macos [--sign] [--require-signing]

# Только Linux/Windows (Linux-раннер или macOS+Docker)
tools/release.sh --targets linux,windows

# Выход в другой каталог / с очисткой
tools/release.sh --targets all --output dist/0.9.0 --clean

# Синхронизировать версию по AppVersion (project.godot, export_presets.cfg, build_info.json)
tools/release.sh --bump

# Пересобрать release-manifest.json + SHA256SUMS из готового dist/ (и CI publish job)
tools/release.sh --targets none --manifest-only [--sign] [--require-signing]

# Для CI: собрать артефакты, но не писать общий манифест (его сведёт publish job)
tools/release.sh --targets linux,windows --skip-manifest --sign
```

Флаги: `--targets linux,windows,macos|all`, `--output DIR`, `--sign`,
`--require-signing`, `--skip-tests`, `--skip-docker` (macOS-only: не запускать
Linux/Windows в Docker), `--clean`, `--bump`, `--manifest-only`, `--skip-manifest`,
`--draft` (совместимость, ни на что не влияет), `-h|--help`.

Что делает оркестратор:

1. Читает версию из `buildinfo.go` и сверяет её с `godot/project.godot`,
   `godot/export_presets.cfg`, `godot/content/build_info.json` и встроенной копией
   `internal/content/embedded/build_info.json`. При расхождении падает с подсказкой
   `--bump`. `--bump` обновляет маркеры (версия 4-частная для ресурсов Windows,
   префикс `app_build_id`; `content_fingerprint` не меняется).
2. Если не `--skip-tests`: проверяет иконки (`gen_icons.py --check`,
   `check_icons.py`) и запускает `tools/test.sh` (gofmt/vet/go test -race,
   `sonya-convert -check`, импорт Godot, все headless-наборы, включая
   `run_data_dir_checks.gd`).
3. Собирает платформы:
   * на Linux — напрямую `tools/release/linux.sh` и `tools/release/windows-msi.sh`;
   * на macOS — нативно `tools/release/macos.sh`, а Linux/Windows в Docker-образе
     (если не `--skip-docker`): образ тегируется хэшем `Dockerfile` и кешируется,
     репозиторий и `dist/` монтируются по тем же абсолютным путям, запуск идёт от
     uid/gid пользователя с `HOME=/tmp`;
   * macOS-артефакты на не-macOS невозможны: `--targets macos` на Linux/Windows
     завершается ошибкой, `--targets all` пропускает macos с предупреждением.
4. Пишет `release-manifest.json` и `SHA256SUMS` (кроме `--skip-manifest`).
   `--require-signing` требует, чтобы каждый артефакт был записан как `signed=true`.

Каждый платформенный скрипт собирает всё во временном staging-каталоге, проверяет
содержимое smoke-скриптами и только после этого переносит готовые файлы в `DIST_DIR`
и добавляет JSON-фрагменты в `MANIFEST_PARTS_DIR`
(`build/release-parts/<версия>/`).

## 3. Версия и иконки

* Единственный источник версии — `internal/buildinfo.AppVersion`.
  `tools/release/version_tool.py check|bump --root . --version X` — общая логика для
  оркестратора и для ручной синхронизации.
* Иконки: `tools/release/gen_icons.py` (Python 3 stdlib, без Pillow) читает только
  `paw.png` (32×32, 8-bit grayscale+alpha; поддерживаются будущие большие
  PNG/RGBA-исходники) и детерминированно пишет:
  * `godot/paw.png` — побайтовая копия исходника (`application/config/icon`);
  * `godot/icons/icon.ico` — PNG-записи 16/24/32/48/64/128/256;
  * `godot/icons/icon.icns` — PNG-чанки 16…1024 с @2x (icp4/icp5/icp6/ic07…ic10 ×1,
    ic11/ic12/ic13/ic14 ×2);
  * `godot/icons/hicolor/<size>/apps/sonya-adventures.png` для 16/24/32/48/64/128/256/512
    (RGBA; 32 px пиксельно равен исходнику; масштабирование только nearest-neighbor).
  Команды: `python3 tools/release/gen_icons.py` (перегенерировать),
  `python3 tools/release/gen_icons.py --check` (побайтовая сверка с повтором
  генерации), `python3 tools/release/check_icons.py` (размеры, альфа, ICO/ICNS,
  ссылки в `project.godot`/`export_presets.cfg`). Обе проверки входят в
  `tools/test.sh` и `tools/release.sh`; расхождение с `paw.png` ловится CI.
* Пресеты `godot/export_presets.cfg`:
  * все три — `binary_format/embed_pck=true`, `exclude_filter="tests/*,bin/*"`
    (`checks/pack_check.gd` остаётся в PCK);
  * Linux — `x86_64`, иконка ставится в hicolor AppDir/`.deb`;
  * Windows Desktop — `application/icon="res://icons/icon.ico"`,
    `application/modify_resources=true`, `icon_interpolation=0` (nearest),
    `company_name/product_name="Sonya Adventures"`, версии `0.9.0.0`, `codesign/enable=false`
    (подпись выполняется релизным скриптом);
  * macOS — `binary_format/architecture="universal"`,
    `application/icon="res://icons/icon.icns"`, `bundle_identifier="com.sonya.adventures2"`,
    `short_version/version` из версии релиза, `codesign/codesign=0` (подпись внешняя).

## 4. Docker-образ (Linux + Windows)

`tools/release/docker/Dockerfile` — многостадийный образ на фиксированном
`debian:12-slim@sha256:…` (glibc 2.36 → совместимость с Debian 12, Ubuntu 22.04/24.04,
свежими Fedora). Версии и SHA-256 скачиваемых инструментов зафиксированы в `ARG` и
проверяются при сборке образа; сеть нужна только на этапе `docker build`, сама сборка
офлайн.

Стадии:

* **`base`** — общее: Go 1.27.5 (`GOTOOLCHAIN=local`, `CGO_ENABLED=1` + `gcc`/
  `libc6-dev`, чтобы работал `go test -race`; sidecar и кросс-сборки явно
  переопределяют `CGO_ENABLED=0`), Godot 4.8-stable
  (headless-capable) и export templates 4.8 в
  `XDG_DATA_HOME=/opt/godot-data/godot/export_templates/4.8.stable`; appimagetool
  1.9.1 и linuxdeploy (AppImage type 2, `APPIMAGE_EXTRACT_AND_RUN=1`), `dpkg-deb`,
  `fakeroot`, `desktop-file-utils`, `appstream`, `zip/unzip`, `xz`, `zstd`, `file`,
  `binutils`, `gnupg`, `osslsigncode`, `python3`. **Без Wine/WiX.**
* **`linux`** — финальная стадия по умолчанию (`docker build -f Dockerfile .` или
  `--target linux`): только инструменты для AppImage/`.deb` + sanity-check. Её
  используют CI job `linux` и `tools/release.sh --targets linux`, поэтому проблемы
  Wine/WiX не блокируют Linux-сборку.
* **`wine`** (`--target wine`): `base` + Wine 8.0 (`wine`, `wine64`, `xvfb`, `xauth`) +
  **WiX 5.0.2 (Windows CLI)** + **rcedit 2.0.0**. Официальный `wix-cli-x64.msi`
  ставится в Wine-префикс `/opt/wineprefix`, обёртка `/usr/local/bin/wix` принимает
  Linux-пути и конвертирует их через `winepath`; расширения
  `WixToolset.UI.wixext/5.0.2` и `WixToolset.Util.wixext/5.0.2` предзакешированы в
  `WIX_EXTENSIONS=C:/wix-extensions`. `rcedit` (`/usr/local/bin/rcedit`) встраивает
  иконку/версию в PE, если Godot не сделал это сам. Причина Wine-стадии: WiX 5.0.2 не
  умеет собирать MSI своим Linux-.NET-билдом (нужна Windows `msi.dll`,
  wixtoolset/issues#7154/#9362). Обёртки `wix`/`rcedit` при запуске под
  `--user uid:gid` и `HOME=/tmp` копируют префикс в принадлежащий пользователю каталог
  кеша. Стадия нужна для локальной сборки MSI в Docker на macOS (`--targets all`); в CI
  MSI собирается нативно на `windows-latest`.
  **Важно:** `WINEDLLOVERRIDES=mscoree,mshtml=` ломает самораспаковывающийся .NET-хелпер
  WiX 5 (`wix.exe` молча выходит с кодом 53). Override применяется только к
  `wineboot`/`msiexec` при установке MSI в образ, а `wine-env.sh` его сбрасывает.

Сборка и запуск:

```bash
# Linux-инструменты (стадия по умолчанию, без Wine/WiX)
docker build --target linux -f tools/release/docker/Dockerfile -t sonya-adventures-release:linux .

# С Wine + WiX для MSI внутри Docker (локально на macOS)
docker build --target wine -f tools/release/docker/Dockerfile -t sonya-adventures-release:wine .

docker run --rm \
  -v "$PWD:/workspace" -w /workspace \
  --user "$(id -u):$(id -g)" -e HOME=/tmp \
  -e GOCACHE=/tmp/gocache -e GOPATH=/tmp/go \
  -e RELEASE_SIGN=0 -e RELEASE_REQUIRE_SIGNING=0 \
  sonya-adventures-release:linux \
  bash tools/release.sh --targets linux --skip-tests

docker run --rm -v "$PWD:/workspace" -w /workspace \
  sonya-adventures-release:wine bash tools/release.sh --targets linux,windows --skip-manifest
```

`tools/release.sh` сам собирает нужную стадию (тег
`sonya-release-tools-<target>:<12 символов SHA-256 Dockerfile>`; для Linux — `--target
linux`, для Windows — `--target wine`) и запускает скрипты в контейнере; ручные
команды выше — для отладки.

## 5. Linux: AppImage и `.deb`

`tools/release/linux.sh` (запускается только на Linux):

* проверяет версию, иконки (`gen_icons.py` + `--check`), собирает sidecar
  `linux/amd64` (`SONYA_SERVER_PATH` не нужен — sidecar лежит рядом с исполняемым
  файлом), импортирует проект и делает `--export-release "Linux"` во staging
  (PCK встроен);
* **AppDir** `usr/bin/sonya-adventures`, `usr/bin/sonya-server`, `AppRun` (запускает
  `usr/bin/sonya-adventures`, сохраняя аргументы), `usr/share/applications/sonya-adventures.desktop`,
  `usr/share/icons/hicolor/<size>x<size>/apps/sonya-adventures.png` (16…512 из
  `godot/icons/hicolor/<size>/`), `usr/share/metainfo/com.sonya.adventures2.appdata.xml`;
  сборка `appimagetool` → `sonya-adventures-<v>-linux-x86_64.AppImage`;
* **smoke** (`tools/release/linux/smoke.sh`, `RUN_SMOKE=1`): распаковка AppImage,
  проверка состава/иконки/desktop/AppStream, запуск упакованной игры
  `--headless -- --pack-check` (и `--headless --quit`), проверка
  sidecar рядом; `SMOKE_PACK_CHECK=0` отключает тяжёлый pack_check, `RUN_SMOKE=0` —
  весь smoke;
* **`.deb`**: staging с `DEBIAN/control` (`Package: sonya-adventures`, `Version`,
  `Architecture: amd64`, `Installed-Size` в КиБ считается по `du -sk` фактического
  staging, `Depends` — минимальные системные библиотеки Godot 4.8/GL/ALSA/Pulse,
  `Section: games`, `Homepage`, русское+английское `Description`),
  `DEBIAN/postinst` (обновление desktop/icon cache, если доступно), `DEBIAN/postrm`
  (обновление кешей; пользовательские данные не удаляются). Состав:
  `/opt/sonya-adventures/{sonya-adventures,sonya-server}`,
  `/usr/bin/sonya-adventures` (ссылка/лаунчер), `/usr/bin/sonya-adventures-uninstall`,
  `.desktop`, `hicolor`, `metainfo`. Сборка `dpkg-deb --root-owner-group --build`;
* smoke `.deb`: `dpkg-deb -I/-x`, проверка control/Installed-Size/файлов/иконки,
  `ldd` (предупреждение о недостающих библиотеках), запуск распакованной игры
  headless;
* копирует `tools/uninstaller/linux-uninstall.sh` в `DIST_DIR` как
  `sonya-adventures-uninstall.sh` (chmod +x);
* GPG (если `RELEASE_SIGN=1` и `LINUX_GPG_KEY`): detached armored `.asc` для AppImage и
  `.deb`, проверка `gpg --verify`; подписанные артефакты записываются `signed=true`,
  сами `.asc` — отдельные артефакты `kind="signature"`.

Произвольный каталог установки `.deb` не поддерживает (FHS `/opt`); для переносимой
установки — AppImage, который пользователь кладёт куда угодно и запускает сам.

## 6. Windows: MSI и `uninstall.exe`

`tools/release/windows-msi.sh` (Linux-контейнер с WiX под Wine или Windows Git Bash с
нативным `wix.exe`):

* sidecar `windows/amd64`, `uninstall.exe` (`CGO_ENABLED=0 GOOS=windows GOARCH=amd64
  -ldflags "-s -w -X main.productCode=<GUID>" ./tools/uninstaller`);
* Godot `--export-release "Windows Desktop"` (PCK встроен; `.ico` и метаданные из
  пресета), при необходимости `rcedit` (под Wine) подставляет `icon.ico`/версию;
* свежий `ProductCode` (GUID v5 от постоянного `UpgradeCode` и версии) передаётся и в
  `wix build -d ProductCode=...`, и в `uninstall.exe`, поэтому хелпер удаляет именно
  установленный продукт. `UpgradeCode` постоянный:
  `{62DFC676-F1E8-4EB5-B4C9-C979AD5B1D0D}`; `ProductCode` = UUIDv5(namespace=UpgradeCode,
  name=`sonya-adventures2-<VERSION>`), например для 0.9.0 —
  `{2255177D-437E-5564-B462-0A358DCD20FF}`. Компонентные GUID и описание переменных —
  в `tools/release/wix/README.md`. `MajorUpgrade` с `AllowSameVersionUpgrades`
  сохраняет данные (они вне каталога установки);
* WiX-исходники — `tools/release/wix/`:
  * **по умолчанию per-user**: установка в `%LOCALAPPDATA%\Programs\Sonya Adventures`
    без UAC, папка установки изменяема в UI (`WIXUI_INSTALLDIR`);
  * **per-machine**: `MSI_SCOPE=perMachine` (UAC, `Program Files`);
  * **UI**: русские диалоги (свой `.wxl`) без EULA: Welcome → выбор папки установки
    (кнопка «Дисковое пространство» открывает DiskCost) → подтверждение;
    «Требуется на диске» и запрет установки при нехватке места (>10% запаса);
  * payload: `sonya-adventures.exe`, `sonya-server.exe`, `uninstall.exe`, `icon.ico`,
    README; ярлык в меню «Пуск» с иконкой `icon.ico`, опциональный ярлык на рабочем
    столе (`DESKTOP_SHORTCUT=1`), запись ARP (`DisplayName`, `Publisher`,
    `DisplayIcon`/`ProductIcon`, `DisplayVersion`, `ARPNOMODIFY`/`ARPNOREPAIR`);
  * никаких `RemoveFolder` для данных пользователя;
* подпись: при `RELEASE_SIGN=1` и наличии сертификата
  (`WINDOWS_CERT_PFX`/`WINDOWS_CERT_PFX_BASE64`, `WINDOWS_CERT_PASSWORD`,
  `WINDOWS_TIMESTAMP_URL`) подписываются `sonya-adventures.exe`, `sonya-server.exe`,
  `uninstall.exe` и итоговый `.msi` (`osslsigncode` в Linux/под Wine или `signtool` на
  Windows), с проверкой подписи; без секретов — предупреждение и `signed=false`, при
  `RELEASE_REQUIRE_SIGNING=1` — ошибка;
* smoke на Windows-раннере/под Wine: `msiexec /i ... /qn INSTALLDIR=...`, проверка
  файлов/ярлыка/ARP/иконки в PE, `uninstall.exe --test-mode --keep-data|--delete-data`
  на временных bootstrap/данных, `msiexec /x`, проверка сохранности данных по
  умолчанию.

`uninstall.exe` (`tools/uninstaller/main_windows.go` + общая логика
`tools/uninstaller/internal/data`):

* копирует себя во временную папку и перезапускается оттуда;
* нативный диалог: «Удалить программу и оставить сохранения и настройки» (по
  умолчанию) / «Удалить программу, сохранения и настройки» / «Отмена»; при выборе
  удаления данных спрашивается дополнительное подтверждение;
* запускает `msiexec /x <ProductCode> /qn`, ждёт завершения; при явном выборе удаляет
  папку данных (только после проверки абсолютности, запрета корня/дома/системных
  каталогов и маркера `.sonya-data.json`) и затем `bootstrap.json`. При ошибке данные
  не удаляются, показывается причина;
* тестовые флаги: `--test-mode --keep-data|--delete-data --bootstrap PATH`
  (и `--product-code GUID`, `--silent`), без `msiexec` — для smoke;
* при «оставить данные» `bootstrap.json` сохраняется: переустановка находит прежнюю
  папку.

## 7. macOS: `.app`, `.pkg`, `.dmg`

`tools/release/macos.sh` — только на macOS:

* sidecar: `darwin/arm64` + `darwin/amd64` → `lipo -create` → universal
  `Contents/MacOS/sonya-server` (`lipo -info`/`file`), рядом с игровым исполняемым
  файлом;
* Godot `--export-release "macOS"` (universal, PCK встроен, `icon.icns`), нормализация
  бандла `Sonya Adventures.app`: `Contents/MacOS/sonya-adventures`,
  `Contents/MacOS/sonya-server`, `Contents/Resources/icon.icns`,
  `CFBundleIdentifier=com.sonya.adventures2`, `CFBundleIconFile=icon.icns`,
  `CFBundleShortVersionString`/`CFBundleVersion`, `LSMinimumSystemVersion=11.0`,
  `NSHighResolutionCapable`, `LSApplicationCategoryType=public.app-category.games`;
  удаление отладочных файлов;
* **подпись** (при `RELEASE_SIGN=1` и доступных идентификаторах):
  `codesign --force --timestamp --options runtime --sign "$MACOS_SIGN_IDENTITY"` для
  sidecar и всех Mach-O внутри `.app`, затем для `.app`; проверка
  `codesign --verify --deep --strict` (и `spctl -a -vv` при наличии identity);
  без сертификатов — ad-hoc подпись (`codesign --force --sign -`), `signed=false` /
  `notarized=false` в манифесте и предупреждение;
* **нотаризация** (при наличии учётных данных): `xcrun notarytool submit --wait`
  (App Store Connect API key `MACOS_NOTARY_KEY_ID`/`MACOS_NOTARY_ISSUER_ID`/`MACOS_NOTARY_KEY`
  или Apple ID `MACOS_NOTARY_APPLE_ID`/`MACOS_NOTARY_PASSWORD`, либо keychain-профиль
  `MACOS_NOTARY_KEYCHAIN_PROFILE`), затем `xcrun stapler staple` для `.app`/`.pkg`/`.dmg`
  и `stapler validate`. `MACOS_INSTALLER_IDENTITY` — Developer ID Installer для
  `productsign`.
* `Uninstall Sonya Adventures.app` собирается из `tools/uninstaller/macos/` (shell-
  helper + `Info.plist` + `icon.icns`): диалог `osascript` «Оставить данные»
  (по умолчанию) / «Удалить данные» / «Отмена», удаление `.app` из `/Applications`
  и `~/Applications`; данные удаляются только после явного выбора и проверки
  пути/маркера; `bootstrap.json` сохраняется при «Оставить данные»;
  тестовый режим `--test-mode --app-path PATH (--keep-data|--delete-data) [--bootstrap PATH]`
  без диалогов;
* **`.pkg`**: `pkgbuild` компонентов (приложение + удалитель в `/Applications`),
  `preinstall` проверяет свободное место на целевом томе (~10% запаса) и завершается
  понятной ошибкой, `productbuild --distribution Distribution.xml` с русскими строками,
  установка для всех пользователей (`/Applications`) или только текущего
  (`~/Applications`); размер виден в Installer; при наличии identity —
  `productsign`, нотаризация и staple. Произвольный каталог стандартный Installer не
  предлагает — это явное ограничение, покрываемое `.dmg`;
* **`.dmg`**: `hdiutil create -format UDZO` из папки с `.app`, симлинком на
  `/Applications`, `Uninstall Sonya Adventures.app` и `README.txt`; проверка
  монтирования/состава/отмонтирования; при наличии сертификатов — подпись DMG,
  нотаризация и staple;
* **`.app.zip`**: `ditto -c -k --keepParent` из подписанного `.app`;
* smoke (`tools/release/macos/smoke.sh`): `pkgutil --expand-full`, проверка `.app`,
  `Uninstall ...app`, `Info.plist`/`Contents/Resources/icon.icns`, `lipo -info`
  (universal sidecar), `codesign --verify`, монтирование DMG, удалитель в test-mode
  keep/delete на временных каталогах; запуск приложения
  `Contents/MacOS/... --headless -- --pack-check` (если позволяет окружение раннера).

Минимальная версия macOS — из `export_presets.cfg`/`MACOS_MIN_SYSTEM_VERSION`
(11.0 для arm64; x86_64 — по пресету). Проверять на Apple Silicon и Intel/Rosetta.

## 8. Папка данных и первый запуск (пользовательская часть)

* При первом запуске (нет `bootstrap.json`) или если bootstrap невалиден/указывает на
  пропавшую папку, до главного меню показывается мастер «Где хранить сохранения и
  настройки?»: путь по умолчанию — прежний `user://`, кнопка «Обзор…», проверка прав и
  свободного места (минимум 64 МиБ), подсчёт существующих сохранений, предупреждение о
  старых данных, inline-ошибки. «Продолжить» создаёт папку, `saves/` и маркер
  `.sonya-data.json`, пишет bootstrap и запускает игру.
* Файл bootstrap (хранит только абсолютный путь):
  * Windows: `%APPDATA%\SonyaAdventures\bootstrap.json`
  * macOS: `~/Library/Application Support/SonyaAdventures/bootstrap.json`
  * Linux: `${XDG_CONFIG_HOME:-~/.config}/sonya-adventures/bootstrap.json`
  * разработка/тесты: `SONYA_BOOTSTRAP_PATH` (меняет только путь файла).
* В «Настройках» строка «Папка данных» позволяет перенести `settings.json` и `saves/` в
  пустую папку через staging с проверкой размеров/SHA-256 и только затем атомарно
  обновить bootstrap; при ошибке старая папка остаётся активной. Папка с данными не
  сливается автоматически — предлагается использовать её данные или отменить.
  Во время партии (включая приостановленную) и LAN-матча смена недоступна; в сетевом
  контексте строка скрыта. Старая папка не удаляется.
* `SONYA_SAVE_DIR` и `SONYA_SETTINGS_PATH` — dev/test override: мастер не
  показывается, bootstrap не требуется; `SONYA_BOOTSTRAP_PATH` мастер не включает.
* Форматы `SaveStore`/`SettingsStore` не изменились.

## 9. Удаление игры (сводка)

| Платформа | Как удалить | Данные по умолчанию |
|---|---|---|
| Windows | `uninstall.exe` (в каталоге установки/меню «Пуск») или ARP | остаются; удаляются только явным выбором в `uninstall.exe` |
| macOS | `Uninstall Sonya Adventures.app` из `/Applications` или `.dmg`; простое перетаскивание `.app` в корзину | остаются; удаляются только кнопкой «Удалить данные» |
| Linux `.deb` | `sonya-adventures-uninstall`, `apt remove sonya-adventures` | остаются; удаляются только явным выбором в удалителе |
| Linux AppImage | `sonya-adventures-uninstall.sh [путь-к-AppImage]` | остаются; удаляются только явным выбором |

Удалитель никогда не удаляет `/`, `$HOME`, системные каталоги и папку без маркера
`.sonya-data.json`; `bootstrap.json` удаляется только после успешного удаления данных
и сохраняется, если данные оставлены.

## 10. Подпись, нотаризация и секреты

Секреты CI (GitHub Actions secrets; никогда не печатаются в логах):

| Секрет | Назначение |
|---|---|
| `MACOS_SIGN_IDENTITY` | `Developer ID Application: …` (строкой или SHA-1), подпись `.app`/sidecar/удалителя |
| `MACOS_INSTALLER_IDENTITY` | `Developer ID Installer: …` для `.pkg` |
| `MACOS_TEAM_ID` | Apple Team ID |
| `MACOS_NOTARY_KEY_ID`, `MACOS_NOTARY_ISSUER_ID`, `MACOS_NOTARY_KEY` | App Store Connect API key для `notarytool` |
| `MACOS_CERT_P12_BASE64`, `MACOS_CERT_P12_PASSWORD`, `MACOS_KEYCHAIN_PASSWORD` | импорт сертификата в CI-keychain (workflow) |
| `WINDOWS_CERT_PFX_BASE64`, `WINDOWS_CERT_PASSWORD`, `WINDOWS_TIMESTAMP_URL` | Authenticode (PFX; файл также можно задать `WINDOWS_CERT_PFX`) |
| `LINUX_GPG_KEY` | ключ/отпечаток для GPG-подписи AppImage/`.deb` (опционально) |

Правила:

* `--sign` включает подпись, только если секреты доступны; без них сборка остаётся
  неподписанной с предупреждением и `signed: false`/`notarized: false` в манифесте.
* `--require-signing` делает отсутствие подписи (или недоступность обязательного
  инструмента/секрета) ошибкой.
* Манифест честно показывает `signing.all_signed`, `unsigned_artifacts`,
  `not_notarized_macos_artifacts` и флаги каждого артефакта.
* Неподписанные приложения блокируются SmartScreen/Gatekeeper — инструкция не
  предлагает отключать защиту ОС; для распространения нужны сертификаты (вне объёма
  репозитория).

## 11. Манифест и целостность

`release-manifest.json` (schema 1) содержит:

```json
{
  "schema_version": 1,
  "name": "sonya-adventures",
  "version": "0.9.0",
  "commit": "<short sha>",
  "app_build_id": "0.9.0+protocol.3+<label>",
  "content_fingerprint": "<sha256>",
  "generated_at": "<UTC>",
  "signing": {"requested": false, "require_signing": false, "all_signed": true,
              "unsigned_artifacts": [], "not_notarized_macos_artifacts": []},
  "minimum_os": {"windows": "10 (x86_64)", "macos": "11.0 (universal: arm64 + x86_64)",
                 "linux": "glibc 2.36+ (Debian 12 / Ubuntu 22.04+), x86_64"},
  "icon_source": {"path": "paw.png", "sha256": "…"},
  "icons": [{"path": "godot/icons/icon.ico", "size": 5573, "sha256": "…"}, …],
  "artifacts": [{"name": "…msi", "platform": "windows", "arch": "x86_64", "kind": "msi",
                 "size": 123, "sha256": "…", "signed": false, "notarized": false,
                 "required_bytes": 123}],
  "files": [{"name": "…", "size": 123, "sha256": "…"}]
}
```

`SHA256SUMS` — строки `sha256␠␠имя` для всех файлов `dist/` (кроме самого
`SHA256SUMS`), включая `release-manifest.json`. Проверка на пользовательской машине:

```bash
# macOS
shasum -a 256 -c SHA256SUMS
# Linux
sha256sum -c SHA256SUMS
# Windows (PowerShell)
Get-FileHash .\sonya-adventures-*.msi -Algorithm SHA256
```

`tools/release/manifest.py` падает, если:

* в `dist/` есть файл без фрагмента `record_artifact` или с нулевым размером;
* фрагмент ссылается на отсутствующий файл или размер/SHA-256 не совпадают;
* платформа неполна (windows: msi; linux: appimage+deb+uninstaller; macos: pkg+dmg+appzip);
* `--require-signing`, а какой-то артефакт записан как `signed=false`.

## 12. Автотесты и smoke-проверки

* `tools/test.sh` (продолжает работать как раньше, мастер не мешает благодаря
  env-override в наборах): gofmt, `go vet ./...`, `go test -race ./...`,
  `sonya-convert -check`, sidecar хоста, `godot --import`, проверки иконок
  (`gen_icons.py --check`, `check_icons.py`), затем headless-наборы:
  `run_ui_kit_checks.gd` (77), `run_saves_checks.gd`, `run_data_dir_checks.gd` (293),
  `run_settings_checks.gd` (125), `run_core_checks.gd`, `run_world_checks.gd`,
  `run_net_checks.gd`, `run_rules_checks.gd`, `run_multiplayer_checks.gd`,
  `run_lan_e2e_checks.gd`, `run_lan_23levels_checks.gd`, `run_all.gd`.
* Go-тесты удалителя — `go test ./tools/uninstaller/...` (пути bootstrap, маркер,
  запреты путей, keep/delete, идемпотентность, ошибки доступа; тесты работают только
  внутри `t.TempDir()`); кросс-сборка `GOOS=windows GOARCH=amd64 go build ./tools/uninstaller`.
* Smoke Linux: `tools/release/linux/smoke.sh` (AppImage extract + `pack_check.gd`,
  `dpkg-deb` распаковка/проверка, `ldd`).
* Smoke macOS: `tools/release/macos/smoke.sh` (`pkgutil --expand-full`, монтирование
  DMG, `lipo -info`, `codesign --verify`, Info.plist/icon.icns, удалитель test-mode).
* Smoke Windows: `tools/release/windows/smoke.*` (установка MSI `/qn`, файлы, ARP,
  ярлык, PE-иконка, `uninstall.exe --test-mode`, `msiexec /x`); запускается на
  Windows-раннере или под Wine.
* `tools/release.sh --targets all --draft` — полный локальный прогон (macOS: нативно +
  Docker; Linux: в контейнере).
* Детерминизм: повторная сборка при тех же входах даёт тот же состав (подпись и
  timestamp-серверы — исключение).

## 13. CI (`.github/workflows/release.yml`)

Краткий пошаговый чек-лист публикации — [github-release.md](github-release.md).

Триггеры: `workflow_dispatch` (inputs `targets`, `sign`, `require_signing`) и тег
`v*`. Jobs (каждый запускается, если цель входит в `targets`; `publish` — только
для `all`/пустого `targets` или тега):

1. **`linux`** (`ubuntu-latest`): собирает образ
   `tools/release/docker/Dockerfile`, запускает в нём
   `tools/release.sh --targets linux --skip-manifest` (тесты + AppImage/.deb + GPG при
   наличии `LINUX_GPG_KEY`), загружает `dist/` и `build/release-parts/` как artifact.
2. **`windows`** (`windows-latest`): `setup-go` 1.27.5, `setup-python` 3.12, установка
   Godot 4.8 + export templates в `%APPDATA%\Godot\export_templates\4.8.stable`,
   `dotnet tool install --global wix --version 5.0.2` + `wix extension add
   WixToolset.UI.wixext/5.0.2`; запускает
   `rcedit` 2.0.0 (`RCEDIT_BIN`, встраивание иконки/версии в PE, если Godot не смог);
   запускает `bash tools/release.sh --targets windows --skip-tests --skip-manifest` с
   `PYTHON=python`, `WIX_BIN=wix`, `GODOT_BIN`; подпись — при наличии
   `WINDOWS_CERT_*`. Это основной путь для MSI в CI (нативный WiX не зависит от
   Wine). Загружает `windows` artifact.
3. **`macos`** (`macos-15-intel` по умолчанию — отдельный x64 hosted-пул;
   переопределяется переменной репозитория `MACOS_RUNNER` — например
   `self-hosted`, `macos-26`, `macos-15`): ставит Go 1.27.5 и Python 3.12
   (`setup-go`/`setup-python` только на GitHub-hosted)
   — для `tools/test.sh` и релизных скриптов), скачивает Godot 4.8 для macOS
   выбранной по `uname -m` архитектуры (`Godot_v4.8-stable_macos.x86_64.zip` или
   `..._macos.arm64.zip` — universal-редактора в релизе 4.8 нет, любой из них
   экспортирует universal `.app` из шаблонов) и export templates 4.8, импортирует
   сертификат в CI-keychain (если заданы `MACOS_CERT_P12_BASE64`,
   `MACOS_CERT_P12_PASSWORD`, `MACOS_KEYCHAIN_PASSWORD`), запускает
   `tools/release.sh --targets macos --skip-manifest` (переменные
   `MACOS_SIGN_IDENTITY`, `MACOS_INSTALLER_IDENTITY`, `MACOS_TEAM_ID`,
   `MACOS_NOTARY_*`), загружает `macos` artifact.
4. **`publish`** (`ubuntu-latest`, `needs: [linux, windows, macos]`): скачивает
   artifacts, запускает `tools/release.sh --targets none --manifest-only` (сводит
   `release-manifest.json` и `SHA256SUMS`), загружает финальный bundle; для тега `v*`
   создаёт/обновляет GitHub Release с файлами через `gh`.

Локально на macOS альтернативно работает `tools/release.sh --targets all` (macOS
нативно, Linux/Windows — в том же Docker-образе, где MSI собирается WiX под Wine).

Секреты передаются только job'ам сборки; в PR/недоверенных ветках workflow не
запускается (только тег/ручной запуск). Для подписанных сборок без сертификатов
используйте `require_signing=false` (неподписанные артефакты с явным статусом) или
настройте секреты выше.

## 14. Ручная приёмка на чистых машинах/VM

1. **Windows 10/11 (чистая VM):** запуск MSI, выбор папки установки, предупреждение
   о месте, установка без администратора (per-user), первый запуск → выбор папки
   данных, перезапуск → настройки/сохранения на месте, смена папки в «Настройках»,
   `uninstall.exe` с «оставить данные» и с «удалить данные», ARP-удаление, обновление
   поверх предыдущей версии.
2. **macOS Apple Silicon и Intel:** `.pkg` (системная/пользовательская установка,
   размер), `.dmg` (перетаскивание `.app` в произвольную папку), Gatekeeper, первый
   запуск, удалитель, удаление/сохранение данных, переустановка.
3. **Linux Ubuntu 22.04/24.04 и Fedora (чистые VM/контейнеры):** запуск AppImage из
   произвольного каталога, `.deb` установка/удаление, `.desktop`/иконка, выбор папки
   данных, оба режима удалителя, проверка glibc/библиотек.
4. **На всех ОС:** недостаток места/недоступная папка, отмена выбора, уже существующие
   сохранения, перенос данных, отсутствие прав, русский текст установщика,
   подписанные/неподписанные артефакты, проверка checksums.

## 15. Troubleshooting

* **WiX на Linux.** WiX 5.0.2 не собирает MSI нативно на Linux/macOS (нужна Windows
  `msi.dll`). В контейнере используется Windows-CLI под Wine (см. §4). Если Wine
  недоступен/нестабилен — запустите `tools/release/windows-msi.sh` на Windows-раннере с
  установленным WiX 5.0.2 (`dotnet tool install --global wix --version 5.0.2` или
  `wix-cli-x64.msi`), задав `WIX_BIN=wix.exe`; скрипт конвертирует пути
  (`winepath`/`cygpath`) и не требует правок. Обязательно проверьте MSI установкой на
  чистой Windows VM. Если `wix --version` под Wine молча завершается с кодом 53 —
  проверьте, что не выставлен `WINEDLLOVERRIDES=mscoree,mshtml=` (он отключает
  загрузчик .NET, нужный самораспаковывающемуся WiX 5); в образе overlay применяется
  только к `wineboot`/`msiexec`, а `wine-env.sh` сбрасывает переменную.
* **ProductCode/UpgradeCode.** `ProductCode` новый на версию (GUID v5 от постоянного
  `UpgradeCode` + версии) и один и тот же в WiX и в `uninstall.exe`; `UpgradeCode`
  никогда не меняется. Если сомневаетесь в установленном `uninstall.exe` — сравните
  код возврата `msiexec /x {ProductCode}` и записи ARP; данные лежат вне каталога
  установки и обновлением не удаляются.
* **macOS: «Couldn't load project data at path …/Contents/Resources. Is the pck
  file missing?».** Godot ищет PCK по имени исполняемого файла
  (`Contents/Resources/<CFBundleExecutable>.pck`). `macos.sh` переименовывает и
  исполняемый файл, и `.pck` в `sonya-adventures`, а `macos/smoke.sh` проверяет пару;
  при ручной перепаковке `.app` переименовывайте `.pck` вместе с exe.
* **Gatekeeper/SmartScreen.** Неподписанная сборка помечается `signed:false` в
  манифесте; не отключайте защиту ОС как «решение». Для macOS нужна Developer ID
  Application + Developer ID Installer, для Windows — Authenticode-сертификат и
  timestamp-сервер; нотаризация только на macOS (`notarytool`).
* **Windows: «failed to start sidecar process».** `sonya-server.exe` лежит рядом с
  `sonya-adventures.exe` в каталоге установки; `ProcessSupervisor` повторяет запуск
  после короткой паузы (антивирус может сканировать только что установленный exe) и
  при отказе Windows запускает копию из короткого временного каталога
  (`%TEMP%\sonya-sidecar-<pid>`). Если ошибка осталась, Windows блокирует запуск
  неподписанного `sonya-server.exe` (Defender/SmartScreen/Smart App Control,
  корпоративная политика). Проверьте: файл существует в каталоге установки; в
  «Свойствах» exe снят ли «Разблокировать»; «Безопасность Windows → Защита от вирусов
  и угроз → Журнал защиты»; запуск `sonya-server.exe` из `cmd` (должен молча ждать
  stdin). Решение для распространения — подписать сборку (`WINDOWS_CERT_*`), для
  теста — разрешить файл в защитнике. В логе Godot
  (`%APPDATA%\Godot\app_userdata\Приключения кошки Сони\logs\godot.log`) будет
  строка `Could not create child process: ...`. Если задан неверный
  `SONYA_SERVER_PATH`, приложение теперь сообщает «sonya-server binary not found:
  <путь>».
* **GitHub Actions: job `macos` не получает раннер («Waiting for a hosted runner»).**
  `macos-14` отключён GitHub, а arm64-пул (`macos-15`, `macos-26`) часто не
  выделяет раннер. Workflow по умолчанию использует `macos-15-intel` (отдельный
  x64-пул; редактор Godot x86_64 экспортирует universal `.app`). Метку можно
  переопределить переменной репозитория `MACOS_RUNNER` (Settings → Secrets and
  variables → Actions → Variables): `macos-26`, `macos-15` или `self-hosted`.
  Self-hosted раннер (labels `self-hosted`, `macOS`, `ARM64`) должен быть онлайн
  (`./run.sh` в `~/actions-runner`); на его машине нужны Go 1.27.5, Python 3 и
  Xcode CLT (lipo/codesign/pkgbuild/productbuild/hdiutil/ditto/pkgutil/plutil),
  Godot 4.8 + export templates workflow скачивает сам. `setup-go`/`setup-python`
  выполняются только на GitHub-hosted; на self-hosted их инструменты проверяет
  шаг «Check self-hosted toolchain» (иначе `setup-python` падает на
  `mkdir /Users/runner: Permission denied`, т.к. `AGENT_TOOLSDIRECTORY` не задан). Отмените зависший job и перезапустите
  workflow после изменения переменной/коммита; для тега пересоздайте тег на новом
  коммите (workflow берётся из коммита тега).
* **AppImage не запускается.** Нет FUSE — `./sonya-adventures-<v>-linux-x86_64.AppImage
  --appimage-extract-and-run` (переменная `APPIMAGE_EXTRACT_AND_RUN=1` уже
  выставляется в контейнере и smoke). Проверить `ldd` распакованного `usr/bin/...`;
  образ собран на Debian 12 (glibc 2.36).
* **Export templates не найдены.** Установите Godot 4.8 export templates (Editor →
  Manage Export Templates или распакуйте `Godot_v4.8-stable_export_templates.tpz` в
  `~/Library/Application Support/Godot/export_templates/4.8.stable/` на macOS,
  `~/.local/share/godot/export_templates/4.8.stable/` на Linux); без них
  `--export-release` и `tools/release.sh` (кроме `--bump`/`--manifest-only`) не
  работают. `./build.sh` — отдельный dev/portable путь без шаблонов.
* **manifest.py: «file in dist/ has no manifest fragment».** В `dist/` попал файл,
  который платформенный скрипт не записал через `record_artifact` (например, `.asc`
  без `kind=signature` или забытый лог); уберите лишний файл или добавьте запись.
* **Права на Go-кеш в песочнице.** Если `go test` падает на
  `~/Library/Caches/go-build` — задайте `GOCACHE=/путь/в/workspace/.gocache`.
* **Мастер данных не показывается/показывается неожиданно.** Мастер не появляется,
  если выставлены `SONYA_SAVE_DIR` или `SONYA_SETTINGS_PATH` (dev/test). Если
  bootstrap указывает на пропавшую папку, показывается экран восстановления; старые
  данные не удаляются, путь можно выбрать заново. Битый bootstrap даёт мастер с
  диагностикой (валидный `.bak` подхватывается как резерв).
* **Первый запуск после обновления.** По умолчанию мастер предзаполнен прежним
  каталогом `user://` (глобализованный `user://`) — существующие сохранения и
  `settings.json` продолжают использоваться, маркер создаётся в этой папке.
* **Подписанный, но не нотаризованный macOS-артефакт.** Проверьте
  `spctl -a -vv`/`stapler validate`; без `MACOS_NOTARY_*` нотаризация не выполняется
  (`notarized:false` в манифесте).

## 16. Ограничения и что не проверено в этом окружении

* В окружении, где готовилась реализация, **не было Docker и export templates
  4.8**: Docker-образ и реальный нативный экспорт `.app/.pkg/.dmg`/AppImage/`.deb` не
  запускались end-to-end. Проверены: синтаксис shell-скриптов, Python-логика
  иконок/манифеста/версий (включая `tools/release.sh --targets none --manifest-only`
  на полном наборе манифест-фрагментов), Go-тесты (включая удалитель), полный
  `tools/test.sh` — `ALL CHECKS PASSED` (`run_data_dir_checks.gd` — 293/0,
  `run_settings_checks.gd` — 125/0, `run_ui_kit_checks.gd` — 77/0, остальные
  наборы), съёмка скриншотов. Дополнительно выполнены сквозные прогоны
  `tools/release/windows-msi.sh` (реальные Go-rcedit-WiX под Wine, фейковый экспорт
  Godot; `smoke.sh` Wine-ветка — OK), `tools/release/macos.sh` (синтетический
  `.app`, реальные `pkgbuild`/`productbuild`/`ditto`, `hdiutil` эмулирован) и
  `tools/release/linux.sh` (заглушки go/godot/dpkg-deb/appimagetool) с проверкой
  манифест-фрагментов и веток подписи. Полный прогон
  `tools/release.sh --targets all --draft` и ручной чек-лист §14 нужно выполнить на
  машинах/VM с Docker, export templates и сертификатами.
* `.deb` ставит в `/opt/sonya-adventures`, `.pkg` — в `/Applications`/`~/Applications`;
  произвольный каталог установки — только AppImage/`.dmg`. Автообновления, магазинов
  приложений, Flatpak/Snap/RPM, Windows ARM64 и 32-битных сборок нет.
* Подпись/нотаризация требуют сертификатов и секретов вне репозитория; их получение и
  выпуск — вне объёма.
* Перегенерация скриншотов требует дисплея (`godot --windowed --resolution 1440x960
  --path godot --script res://tests/capture_screens.gd`); в headless-режиме скрипт не
  запускается. Скрипт изолирует съёмку от реальных сохранений разработчика.
