# Runbook: запуск, сборка, проверки и диагностика

**Актуально для версии приложения 0.9.0.**

## 1. Окружение

| Инструмент | Версия | Примечание |
|---|---|---|
| Go | 1.27.5 | внешних модулей нет; `CGO_ENABLED=0` для sidecar |
| Godot | 4.8.stable | `godot` в PATH или `GODOT_BIN` с полным путём к бинарнику |
| Python | 3 (только stdlib) | генератор/проверка иконок `paw.png`, манифест релиза; для запуска игры не нужен |

Переменные: `SONYA_SERVER_PATH` — путь к бинарнику sidecar (переопределяет поиск);
`GODOT_BIN` — бинарник Godot для скриптов; `SONYA_VERSION` — версия для `-ldflags`
при сборке sidecar.

## 2. Запуск игры

```bash
cd sonya-adventures2
bash tools/build-server.sh            # -> godot/bin/sonya-server[.exe]
godot --headless --path godot --import # после изменения ассетов/контента (или впервые)
godot --path godot
```

* Dev-запуск ищет sidecar: `SONYA_SERVER_PATH` → каталог исполняемого файла Godot →
  `res://bin/sonya-server` (dev) → `res://../bin/sonya-server`.
* Экспортный запуск: sidecar лежит рядом с исполняемым файлом Godot (Linux/Windows) или в
  `SonyaAdventures.app/Contents/MacOS/` (macOS); путь с пробелами поддерживается.
* Проект стартует в полноэкранном режиме (как исходный `.env`, `FULLSCREEN=True`)
  1440×960; переключение — в «Настройках» или `--windowed --resolution 1440x960`.
* «Прозрачность интерфейса» в «Настройках» (0/10…10/10) меняет только альфу фона
  верхних плашек HUD, панели команды LAN и рамки миникарты:
  `1 − 0.8 × значение` (1.0…0.2; 1/10 → 0.92). Текст, иконки, акценты и рамки
  не зависят от настройки; значение сохраняется в файле настроек и сразу применяется
  к приостановленной партии.
* Настройки приложения лежат в `user://settings.json` рядом с папкой `user://saves/`
  (на macOS — `~/Library/Application Support/Godot/app_userdata/Приключения кошки Сони/settings.json`).
  Файл читается при запуске до первого кадра и `AudioService`,
  пишется через 400 мс после изменения и обязательно при штатном выходе; замена
  атомарная (`.tmp`/`.bak` в той же папке). `SONYA_SAVE_DIR=/path/saves` переносит
  настройки в соседний `/path/settings.json`, а `SONYA_SETTINGS_PATH=/path/settings.json`
  задаёт точный файл и имеет приоритет. Сбросить настройки можно кнопкой
  «Сбросить настройки» с подтверждением в «Настройках» (в активном LAN-матче кнопка
  скрыта) или удалением `settings.json` при закрытой игре; сохранения партий при этом
  не затрагиваются.
* Логи sidecar пишутся в stderr (stdout занят протоколом). В окне терминала Godot и
  sidecar выводятся вместе; при запуске двойным кликом диагностика — в экране ошибки
  Godot.

## 3. Проверки

```bash
bash tools/test.sh
```

Порядок: `gofmt -l` → `go vet ./...` → `go test -race ./...` →
`go run ./cmd/sonya-convert -check` → `tools/build-server.sh` → `godot --headless --import`
→ `python3 tools/release/gen_icons.py --check` → `python3 tools/release/check_icons.py`
→ `run_ui_kit_checks.gd`, `run_saves_checks.gd`, `run_data_dir_checks.gd`, `run_settings_checks.gd`, `run_core_checks.gd`, `run_world_checks.gd`,
`run_net_checks.gd`, `run_rules_checks.gd`, `run_multiplayer_checks.gd`, `run_lan_e2e_checks.gd`,
`run_lan_23levels_checks.gd`, `run_all.gd` (фактический список — в цикле
`tools/test.sh`; новые наборы подхватываются, если файл есть). Мастер папки данных не
мешает наборам: `tools/test.sh` выставляет `SONYA_SAVE_DIR`/`SONYA_SETTINGS_PATH`, а
`run_data_dir_checks.gd` сам изолирует bootstrap/данные во временных каталогах.

Отдельные команды:

```bash
go test -race -count=1 ./...
go run ./cmd/sonya-convert -check
godot --headless --path godot --script res://tests/run_ui_kit_checks.gd
godot --headless --path godot --script res://tests/run_core_checks.gd
godot --headless --path godot --script res://tests/run_saves_checks.gd
godot --headless --path godot --script res://tests/run_settings_checks.gd
godot --headless --path godot --script res://tests/run_data_dir_checks.gd
godot --headless --path godot --script res://tests/run_world_checks.gd
godot --headless --path godot --script res://tests/run_net_checks.gd
godot --headless --path godot --script res://tests/run_rules_checks.gd
godot --headless --path godot --script res://tests/run_multiplayer_checks.gd
godot --headless --path godot --script res://tests/run_lan_e2e_checks.gd
godot --headless --path godot --script res://tests/run_lan_23levels_checks.gd
godot --headless --path godot --script res://tests/run_all.gd
# скриншоты (нужен дисплей; 24 эталона 1440×960, «до» — в docs/screenshots/baseline/):
godot --windowed --resolution 1440x960 --path godot --script res://tests/capture_screens.gd
```

При прямом запуске наборов, создающих `App`, задавайте отдельные временные пути
`SONYA_SAVE_DIR` и `SONYA_SETTINGS_PATH` (как это делает `tools/test.sh`), чтобы не
затронуть реальные `user://saves` и `user://settings.json` разработчика.

Ориентиры на момент последней проверки (полный `tools/test.sh` — `ALL CHECKS PASSED`):
UI kit 77/0, saves 185/0, data dir 293/0, settings 125/0, core 259/0, world 1217 assertions/0, net 403/0, rules 1082/0, multiplayer
(сессия+мир+UI+бюджеты) 1181/0, LAN e2e 181/0, LAN 23 уровня 226/0, integration 74/0;
Go-тесты — `ok` по всем пакетам (`internal/game` включает кооператив и 23 уровня).
Точные числа растут вместе с тестами — смотрите итоговую строку каждого набора. В логах
допустимы ERROR от намеренных `push_error` негативных тестов (`ContentCatalog: cannot
load level 999`, `GameWorld: ... build failed`), одно сообщение движка
`The process ... does not exist or is not a child...` после внешнего убийства sidecar и
сообщения `Failed to open user://logs/...` в headless-песочнице, где `user://` недоступен.
Тест core с временным shell-скриптом использует `user://`, а при недоступности
пользовательского каталога (ограниченная CI-песочница) откатывается на игнорируемый
`godot/.tmp_tests/`, поэтому проходит и там.

Визуальный слой всех экранов вне уровня и HUD — «Стикербук Сони» (вариант B из
`../ui.md`): токены, контраст, компоненты и галерея описаны в
[ui-stickerbook.md](ui-stickerbook.md). `run_ui_kit_checks.gd` проверяет палитру и
WCAG-пары, шрифты, сгенерированные текстуры, стикер-компоненты, шесть палитр кошки,
вписывание итогов для четырёх игроков и размеры всех 24 PNG. При изменении интерфейса
сначала переснимите эталоны `capture_screens.gd`, затем запускайте UI kit и полный
`tools/test.sh`. На HiDPI-машине скрипт съёмки сам приводит кадр к 1440×960; прежние
скриншоты сохранены в `docs/screenshots/baseline/` для сравнения «до/после».

LAN-тесты (`run_net_checks.gd`, `run_rules_checks.gd`, `run_multiplayer_checks.gd`,
`run_lan_e2e_checks.gd`) работают без реальной сети: детерминированные тесты двигают
Loopback только через `Hub.advance(delta_ms)`; ENet smoke и e2e проверяют сокетную пару
на `127.0.0.1` с локальными Go sidecar'ами. Все перечисленные наборы, включая
`run_multiplayer_checks.gd` и `run_lan_e2e_checks.gd`, входят в цикл `tools/test.sh`.

## 4. Контент

```bash
go run ./cmd/sonya-convert                     # перегенерировать godot/content, assets, embedded
go run ./cmd/sonya-convert -check              # проверить без записи (exit 1 при расхождении)
go run ./cmd/sonya-convert -write-lock         # пересчитать content-src/source.lock
bash tools/sync-content.sh                     # скопировать ../sonya-adventures/data и пересобрать
```

* `-check` совместим с `godot --import`: служебные `*.import`/`*.uid` рядом с ассетами и
  контентом игнорируются; лишние «ручные» файлы в сгенерированных каталогах считаются
  расхождением.
* Если ассеты менялись, после генерации выполните `godot --headless --path godot --import`.
* Исходный `.tmx` Godot не читает; в `godot/assets` не копируются `.tsx`, `.tmx` и
  шаблоны карт.

## 5. Сборка и упаковка в build/

### 5.1. Основной путь: `./build.sh` (не требует export templates)

```bash
./build.sh                     # build/sonya-adventures-<version>-<os>-<arch>/ + .tar.gz
./build.sh --clean             # удалить build/ перед сборкой
./build.sh --no-verify         # пропустить headless-самопроверку пакета
./build.sh --no-archive        # не создавать .tar.gz
GODOT_BIN=/path/to/Godot ./build.sh
SONYA_VERSION=0.3.0 ./build.sh
```

Шаги скрипта:

1. `go run ./cmd/sonya-convert` + `-check` — контент пересобран из `content-src` и сверен.
2. `CGO_ENABLED=0 go build` sidecar под хост (`linux/amd64`, `windows/amd64`, `darwin/arm64`).
3. `godot --headless --path godot --import`, затем `--export-pack "<preset>" game.pck`:
   в PCK попадают сцены, скрипты (`app/`, `screens/`, `world/`, `checks/`), все PNG
   слоёв/миникарт, tilesets, шрифты, звуки и JSON (`content/*.json`,
   `content/levels/*.json`); `tests/*` и `bin/*` исключены.
4. Копируется портативный runtime Godot (macOS — `Godot.app` целиком, Linux/Windows —
   исполняемый файл `runtime/Godot[.exe]`), пишутся лаунчеры `run.sh`, `run.command`
   (macOS), `run.bat` (Windows) и `README.txt`.
5. Самопроверка пакета: `<runtime> --headless --main-pack game.pck -- --pack-check` с
   `SONYA_SERVER_PATH=<пакет>/sonya-server`. Аргумент `--pack-check` (после `--`) читает
   `App`: он изолирует данные, стартует в главном меню и запускает
   `res://checks/pack_check.gd`. Release-шаблоны Godot 4.8 не поддерживают `--script`
   (его нет в `--help` экспортированного бинарника), поэтому проверка сделана режимом
   самой игры и одинаково работает в `build.sh`, AppImage/`.deb`, MSI и `.app`. Проверяет
   наличие всех JSON/текстур/шрифтов/звуков/кадров в PCK и реальную игру (меню → новая
   игра → сбор монеты через упакованный sidecar → пауза; также проверяются все 6 палитр
   кошки × 48 кадров в PCK и совпадение `content_fingerprint`/`app_build_id` из `hello` v3
   с `content/build_info.json`). `pack_check.gd` сам изолирует данные во временном
   каталоге через `SONYA_SAVE_DIR`/`SONYA_SETTINGS_PATH`/`SONYA_BOOTSTRAP_PATH` (env
   override отключает мастер первой папки данных, реальные сохранения не читаются) и
   удаляет его после прогона; `build.sh` передаёт те же переменные явно. Ожидаемо:
   `PACK CHECK SUMMARY: 25 passed, 0 failed` и `PACK CHECK OK`.
6. Пакет переносится в `build/sonya-adventures-<version>-<os>-<arch>/`, создаётся
   `build/<пакет>.tar.gz`. Временные каталоги и логи удаляются (при ошибке — хвост лога
   в stderr, staging удаляется, `build/` не засоряется).

Запуск пакета:

```bash
build/sonya-adventures-0.9.0-macos-arm64/run.command   # macOS, двойной клик
build/sonya-adventures-0.9.0-macos-arm64/run.sh        # любой Unix / Git Bash
build\sonya-adventures-...-windows-x86_64\run.bat      # Windows
```

Лаунчер сам выставляет `SONYA_SERVER_PATH` на лежащий рядом sidecar и запускает
`runtime/... --main-pack game.pck`. Go/Python/Godot в системе не нужны; каталог можно
переносить целиком (в том числе в путь с пробелами). Проверка пакета вручную:

```bash
cd build/sonya-adventures-0.9.0-macos-arm64
./run.sh --headless -- --pack-check                       # PACK CHECK OK (данные изолированы во временном каталоге)
./run.sh --windowed --resolution 1440x960                 # обычный запуск (при первом запуске — мастер папки данных)
```

### 5.2. Нативный экспорт (когда установлены export templates 4.8)

```bash
bash tools/build-server.sh                          # хост -> godot/bin/
bash tools/build-server.sh linux amd64              # godot/bin/linux-amd64/sonya-server
bash tools/build-server.sh windows amd64            # godot/bin/windows-amd64/sonya-server.exe
bash tools/build-server.sh darwin arm64             # godot/bin/darwin-arm64/sonya-server
bash tools/package.sh linux                         # сервер + экспорт Godot + копия sidecar
bash tools/package.sh windows
bash tools/package.sh macos
```

`tools/package.sh` требует установленных **export templates Godot 4.8** (Editor → Manage
Export Templates, или `~/Library/Application Support/Godot/export_templates/4.8.stable/`).
Пресеты — в `godot/export_presets.cfg` (`Linux`, `Windows Desktop`, `macOS`), результат —
в `build/<платформа>/`: исполняемый файл, `.pck` (если не встроен), sidecar рядом
(для macOS — в `Contents/MacOS` .app).

**Статус упаковки:** `./build.sh` проверен на macOS arm64 (пакет 135 МБ + архив 80 МБ,
самопроверка 25/0, запуск через лаунчеры). Sidecar кросс-компилируется под linux/amd64
и windows/amd64 (проверено сборкой), но упаковка и запуск на Linux/Windows в этом
окружении не выполнялись; нативный экспорт `tools/package.sh` не проверен — нет
шаблонов экспорта 4.8. Перед релизом прогоните `./build.sh` на целевых ОС и ручной
чек-лист из `docs/parity-report.md` §7.

### 5.3. Релизные установщики: `tools/release.sh`

```bash
# macOS: .pkg/.dmg/.app.zip нативно + Linux/Windows в Docker (нужны export templates 4.8)
tools/release.sh --targets all
tools/release.sh --targets macos --sign --require-signing
tools/release.sh --targets linux,windows --sign

# Linux-раннер: Linux/Windows собираются напрямую (в контейнере — то же самое)
tools/release.sh --targets linux,windows --skip-tests

# Сервисные режимы
tools/release.sh --bump                    # синхронизировать версию по internal/buildinfo.AppVersion
tools/release.sh --targets none --manifest-only
tools/release.sh --targets all --output dist/0.9.0 --clean
```

Результат — `dist/<версия>/`: `sonya-adventures-<v>-windows-x86_64.msi`,
`sonya-adventures-<v>-macos-universal.pkg|.dmg|.app.zip`,
`sonya-adventures-<v>-linux-x86_64.AppImage`,
`sonya-adventures-<v>-linux-amd64.deb`, `sonya-adventures-uninstall.sh`,
`SHA256SUMS`, `release-manifest.json` (+ `.asc` при GPG-подписи). Каталог `dist/`
не коммитится. Флаги: `--targets`, `--output`, `--sign`, `--require-signing`,
`--skip-tests`, `--skip-docker` (macOS-only), `--clean`, `--bump`,
`--manifest-only`, `--skip-manifest`, `--draft` (совместимость).

Проверка артефактов и целостности:

```bash
cd dist/0.9.0
shasum -a 256 -c SHA256SUMS          # macOS; на Linux — sha256sum -c SHA256SUMS
python3 -m json.tool release-manifest.json | head -40
# подпись macOS (при наличии сертификатов)
codesign --verify --deep --strict "Sonya Adventures.app"
spctl -a -vv "Sonya Adventures.app"
xcrun stapler validate sonya-adventures-0.9.0-macos-universal.pkg
# подпись Windows
osslsigncode verify -in sonya-adventures-0.9.0-windows-x86_64.msi
# GPG (Linux)
gpg --verify sonya-adventures-0.9.0-linux-x86_64.AppImage.asc sonya-adventures-0.9.0-linux-x86_64.AppImage
```

Полный конвейер (Docker-образ, секреты CI, smoke-тесты, чек-лист чистых VM,
troubleshooting) — в [release-build.md](release-build.md). В текущем окружении
без Docker/export templates реальные установщики не собирались: проверены Go/Godot
тесты, иконки, Python-логика манифеста/версий и синтаксис скриптов.

### 5.4. Папка данных, первый запуск и удаление

* Первый запуск без `bootstrap.json`: мастер «Где хранить сохранения и настройки?»
  предлагает прежний `user://`, проверяет права/свободное место (≥64 МиБ), считает
  существующие сохранения и пишет `bootstrap.json` + `.sonya-data.json` только после
  «Продолжить». Примеры расположения bootstrap:
  * Windows `%APPDATA%\SonyaAdventures\bootstrap.json`;
  * macOS `~/Library/Application Support/SonyaAdventures/bootstrap.json`;
  * Linux `${XDG_CONFIG_HOME:-~/.config}/sonya-adventures/bootstrap.json`.
* Формат: `{"schema_version": 1, "data_dir": "/абсолютный/путь"}`. Внутри папки —
  `saves/`, `settings.json`, `.sonya-data.json`. Повреждённый primary заменяется
  валидным `.bak`; невалидный bootstrap открывает мастер с диагностикой; пропавшая
  папка — экран восстановления (данные не удаляются, путь можно выбрать заново).
* Dev/test override: `SONYA_SAVE_DIR`/`SONYA_SETTINGS_PATH` (приоритет, мастер не
  показывается), `SONYA_BOOTSTRAP_PATH` (только путь файла bootstrap).
* «Настройки» → «Папка данных» → «Изменить…»: перенос через staging с проверкой
  размеров/SHA-256, атомарное обновление bootstrap, при ошибке старая папка активна;
  папка с данными не сливается (предлагается использовать её данные или отмена);
  во время партии/паузы/LAN — кнопка disabled, в сетевом контексте строки нет.
* Удаление: Windows `uninstall.exe`/ARP; macOS `Uninstall Sonya Adventures.app`;
  Linux `sonya-adventures-uninstall.sh` / `sonya-adventures-uninstall` / `apt remove`.
  По умолчанию данные остаются; удаление данных — только явным выбором и после
  проверки маркера/пути. Тестовые режимы удалителей:
  `uninstall.exe --test-mode --keep-data|--delete-data --bootstrap PATH`,
  `uninstall --test-mode --app-path PATH (--keep-data|--delete-data) [--bootstrap PATH]`,
  `sonya-adventures-uninstall.sh --keep-data|--delete-data`.
* Проверки: `bash tools/test.sh` (включая `run_data_dir_checks.gd` и иконки),
  `go test ./tools/uninstaller/...`.

## 6. Ручная отладка протокола

Sidecar можно запустить без Godot:

```bash
{ echo '{"v":3,"id":1,"method":"hello","params":{}}'
  echo '{"v":3,"id":2,"method":"session.create","params":{"timer_enabled":false}}'
} | ./godot/bin/sonya-server
```

Кооператив (хост LAN-игры, правила на стороне Go):

```bash
{
  echo '{"v":3,"id":1,"method":"coop.create","params":{"timer_enabled":false,"player_ids":[1,2]}}'
  echo '{"v":3,"id":2,"method":"coop.command","params":{"session_id":"coop-1","seq":1,"command":{"type":"level.ready"}}}'
  echo '{"v":3,"id":3,"method":"coop.command","params":{"session_id":"coop-1","seq":2,"command":{"type":"pickups","player":2,"coins":1,"fruits":1,"hearts":0}}}'
  echo '{"v":3,"id":4,"method":"coop.snapshot","params":{"session_id":"coop-1"}}'
  echo '{"v":3,"id":5,"method":"session.close","params":{"session_id":"coop-1"}}'
} | ./godot/bin/sonya-server
```

Ответы — JSON-строки в stdout; ошибки — `{"id":N,"ok":false,"error":{"code":"...","message":"..."}}`.
Коды: `bad_request`, `version_unsupported`, `unknown_method`, `unknown_command`,
`invalid_params`, `invalid_state`, `session_not_found`, `seq_out_of_order`, `internal`.
`v` обязательно равен `2`; сервер обслуживает одну активную сессию (соло или coop);
`coop.create` заменяет активную. Повтор `seq` возвращает закэшированный ответ с
`"replayed":true`. Контракт и LAN-протокол: [protocol.md](protocol.md).

## 6a. LAN-кооператив: эксплуатация и диагностика

* Порты (UDP): **45454** — игровой ENet-порт хоста (меняется при создании лобби);
  **45455** — фиксированный порт автопоиска LAN и выдачи сертификата лобби (отвечает
  только хост с открытым лобби). В брандмауэре частной сети разрешите приложению входящие
  UDP 45454/45455. Оба порта обязательны: при занятом 45455 защищённое лобби не
  создаётся, ручной ввод `IP:порт` этого не обходит; при занятом игровом порте создание
  невозможно — смените порт.
* Discovery — вспомогательный механизм: broadcast `255.255.255.255:45455`, запрос раз в
  1 с, запись живёт 3 с. На том же сокете обслуживается unicast-запрос сертификата
  лобби; `enabled` управляет только broadcast-ответами. Гостевой Wi-Fi с изоляцией
  клиентов, разные VLAN/подсети и направленные broadcast-адреса интерфейсов не
  поддерживаются. Ручной IPv4-адрес — равный резерв; DNS/имена хостов не используются.
* Несколько лобби в одной LAN: гостю показывается список найденных записей (дедупликация
  по `address:port`); на разных компьютерах может быть несколько хостов со своим портом
  игры и своим эфемерным сертификатом.
* Проверка без физической сети: `run_net_checks.gd` (Loopback + ENet smoke на
  `127.0.0.1` с DTLS + identity-сервер/клиент и UDP discovery на localhost),
  `run_multiplayer_checks.gd` (Loopback с
  потерями/джиттером/задержкой, мир, экраны и замеры бюджета), `run_lan_e2e_checks.gd`
  (два App, реальный DTLS/ENet и Go sidecar на localhost: сверка фруктов → лобби → партия →
  пауза → настройки поверх паузы и идущего матча → следующий уровень → отмена → итоги) и
  `run_lan_23levels_checks.gd` (test-only ускоритель всех 23
  уровней через реальный сетевой цикл + Go). Реальная матрица 2–4 ПК, Wi‑Fi/hotspot,
  firewall, задержка ввода на проводной LAN и 15-минутный soak — ручной release-гейт M7;
  автотесты его не заменяют. Замеры бюджета на headless-машине разработчика (ориентиры,
  не замена профайлеру): снимок худшего случая ≤ 2819 Б, `input_state` 46 Б,
  `jump_request` 58 Б, хост-тик с 4 кошками на map_10/map_13 p95 ≈ 0.2–0.4 мс,
  кодирование снимка p95 ≤ 0.05 мс, применение снимка гостем p95 ≈ 0.12 мс.
* Хост-процесс Go для LAN — отдельный `SessionClient` хоста (`NetworkFlow`), а не
  одиночный `session_client` App; при создании/закрытии лобби и матча процесс и сокеты
  должны освобождаться (проверяйте, что не остаётся слушающего UDP-порта или второго
  sidecar).
* Настройки во время LAN-матча (ручная проверка на двух машинах): хост — Esc → «Пауза» →
  «Настройки», гостя при этом оставляет на паузе; гость — Esc → «Настройки» в идущем
  матче, кошка стоит, остальные играют. Убедитесь, что «Игра с таймером», палитра, порт,
  «Создать игру»/«Подключиться» неактивны и снабжены пояснениями, громкость/HUD/экран
  применяются сразу и только локально, «Назад»/Esc возвращают в сетевое окно, а не в
  меню; проверьте паузу/возобновление хозяином, переход уровня и конец матча при
  открытых настройках.
* Согласованность сборки: у хоста и гостей должны совпадать `protocol` LAN (2),
  `app_build_id` и `content_fingerprint` из `content/build_info.json` (встроенная копия
  sidecar — `internal/content/embedded/build_info.json`). После изменения палитр/контента
  или `ProtocolVersion` перегенерируйте контент (`go run ./cmd/sonya-convert`) и
  пересоберите sidecar (`bash tools/build-server.sh`), иначе `-check` и `hello` разойдутся.
* Клиентские библиотеки net (`godot/net/*.gd`) не используют autoload/MultiplayerAPI:
  ENet-адаптер работает на `ENetConnection`/`ENetPacketPeer` с обязательным DTLS и
  требует вызова `poll(delta)`.

## 7. Типовые проблемы

| Симптом | Причина / решение |
|---|---|
| Экран ошибки «sonya-server binary not found» | Не собран sidecar (`bash tools/build-server.sh`) или не совпадает платформа; задайте `SONYA_SERVER_PATH`. |
| Ошибки загрузки текстур/шрифтов после обновления контента | Не выполнен `godot --headless --path godot --import`. |
| `-check` ругается после правки контента вручную | Сгенерированные файлы не редактируются руками; запустите `go run ./cmd/sonya-convert`. |
| Экран ошибки после убийства/падения sidecar | Ожидаемо: мир остановлен, «Продолжить» недоступно; вернитесь в меню и начните новую игру (запустится новый процесс). |
| Ошибка `Export template not found` | Установите export templates 4.8 (см. §5). |
| Одно ERROR `The process ... does not exist...` в логе | Безвредно: проверка liveness уже завершившегося дочернего процесса после краша. |
| «Продолжить» пропало после поражения/победы/новой игры | Так задумано: терминальное состояние освобождает `PausedRun`, новая игра создаёт новую сессию. |
| Таймер показывает `--:--` | Таймер выключен в настройках (по умолчанию как в `.env`: `TIMER_ON=0`). |
| Автопоиск LAN не находит хост | Проверьте одну подсеть/отсутствие изоляции клиентов и UDP 45455; используйте ручной ввод `IP:порт` хоста. |
| «Несовместимая версия/сборка/контент» при входе | У хоста и гостей разные `protocol`/`app_build_id`/`content_fingerprint`: нужна одна поставка; пересоберите контент и sidecar. |
| После LAN-теста остался занятый UDP-порт | Убедитесь, что лобби/матч закрыты штатно (транспорт, discovery-сокет, Go-процесс освобождены); до `NetworkFlow` закрывайте приложение целиком. |

## 8. Откат

Исходный Python-проект `../sonya-adventures` не изменялся и остаётся работоспособным
(rollback). Переключение основного репозитория/ссылок — после приёмки на целевых ОС.
