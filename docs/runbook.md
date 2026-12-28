# Runbook: запуск, сборка, проверки и диагностика

## 1. Окружение

| Инструмент | Версия | Примечание |
|---|---|---|
| Go | 1.27.5 | внешних модулей нет; `CGO_ENABLED=0` для sidecar |
| Godot | 4.8.stable | `godot` в PATH или `GODOT_BIN`; в этом окружении `/Users/beta86/Downloads/Godot.app/Contents/MacOS/Godot` |
| Python | не требуется | исходный проект остаётся отдельно для rollback |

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
* Логи sidecar пишутся в stderr (stdout занят протоколом). В окне терминала Godot и
  sidecar выводятся вместе; при запуске двойным кликом диагностика — в экране ошибки
  Godot.

## 3. Проверки

```bash
bash tools/test.sh
```

Порядок: `gofmt -l` → `go vet ./...` → `go test -race ./...` (~45 c) →
`go run ./cmd/sonya-convert -check` → `tools/build-server.sh` → `godot --headless --import`
→ `run_core_checks.gd`, `run_world_checks.gd`, `run_all.gd`.

Отдельные команды:

```bash
go test -race -count=1 ./...
go run ./cmd/sonya-convert -check
godot --headless --path godot --script res://tests/run_core_checks.gd
godot --headless --path godot --script res://tests/run_world_checks.gd
godot --headless --path godot --script res://tests/run_all.gd
# скриншоты (нужен дисплей):
godot --windowed --resolution 1440x960 --path godot --script res://tests/capture_screens.gd
```

Ожидаемые итоги: core 245/0, world 1210 assertions/0, integration 74/0. В логах допустимы
ERROR от намеренных `push_error` негативных тестов (`ContentCatalog: cannot load level
999`, `GameWorld: ... build failed`) и одно сообщение движка
`The process ... does not exist or is not a child...` после внешнего убийства sidecar.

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
5. Самопроверка пакета: `<runtime> --headless --main-pack game.pck --script
   res://checks/pack_check.gd` с `SONYA_SERVER_PATH=<пакет>/sonya-server`. Проверяет
   наличие всех JSON/текстур/шрифтов/звуков/кадров в PCK и реальную игру (меню → новая
   игра → сбор монеты через упакованный sidecar → пауза). Ожидаемо: `PACK CHECK SUMMARY:
   18 passed, 0 failed` и `PACK CHECK OK`.
6. Пакет переносится в `build/sonya-adventures-<version>-<os>-<arch>/`, создаётся
   `build/<пакет>.tar.gz`. Временные каталоги и логи удаляются (при ошибке — хвост лога
   в stderr, staging удаляется, `build/` не засоряется).

Запуск пакета:

```bash
build/sonya-adventures-0.2.0-macos-arm64/run.command   # macOS, двойной клик
build/sonya-adventures-0.2.0-macos-arm64/run.sh        # любой Unix / Git Bash
build\sonya-adventures-...-windows-x86_64\run.bat      # Windows
```

Лаунчер сам выставляет `SONYA_SERVER_PATH` на лежащий рядом sidecar и запускает
`runtime/... --main-pack game.pck`. Go/Python/Godot в системе не нужны; каталог можно
переносить целиком (в том числе в путь с пробелами). Проверка пакета вручную:

```bash
cd build/sonya-adventures-0.2.0-macos-arm64
./run.sh --headless --script res://checks/pack_check.gd   # PACK CHECK OK
./run.sh --windowed --resolution 1440x960                 # обычный запуск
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
самопроверка 18/0, запуск через лаунчеры). Sidecar кросс-компилируется под linux/amd64
и windows/amd64 (проверено сборкой), но упаковка и запуск на Linux/Windows в этом
окружении не выполнялись; нативный экспорт `tools/package.sh` не проверен — нет
шаблонов экспорта 4.8. Перед релизом прогоните `./build.sh` на целевых ОС и ручной
чек-лист из `docs/parity-report.md` §7.

## 6. Ручная отладка протокола

Sidecar можно запустить без Godot:

```bash
{ echo '{"v":1,"id":1,"method":"hello","params":{}}'
  echo '{"v":1,"id":2,"method":"session.create","params":{"timer_enabled":false}}'
} | ./godot/bin/sonya-server
```

Ответы — JSON-строки в stdout; ошибки — `{"id":N,"ok":false,"error":{"code":"...","message":"..."}}`.
Коды: `bad_request`, `version_unsupported`, `unknown_method`, `unknown_command`,
`invalid_params`, `invalid_state`, `session_not_found`, `seq_out_of_order`, `internal`.
Контракт: [protocol.md](protocol.md).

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

## 8. Откат

Исходный Python-проект `../sonya-adventures` не изменялся и остаётся работоспособным
(rollback). Переключение основного репозитория/ссылок — после приёмки на целевых ОС.
