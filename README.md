# Приключения кошки Сони 2 — Go + Godot

**Текущая версия: 0.6.0** — история изменений в [CHANGELOG.md](CHANGELOG.md).

Миграция «Приключений кошки Сони» с Python/Arcade на **Go 1.27** (правила партии и
контентный конвейер) и **Godot 4.8** (клиент, мир, физика, UI). Исходный проект
`../sonya-adventures` (ветка `refactor/architecture`, коммит `cea9def`) остаётся
эталоном и не изменяется. План миграции — [plan.md](plan.md).

## Версии

| Версия | Дата | Решение |
|---|---|---|
| 0.6.0 | 2026-12-29 | Актуализация экрана настроек (убрана устаревшая подпись, добавлена наклейка-записка) и версионирование документации |
| 0.5.0 | 2026-12-29 | Сохранения одиночной игры, компактные карточки 3×2, добрые подписи поражения, sidecar protocol v3 |
| 0.4.0 | 2026-12-29 | Интерфейс «Стикербук Сони», HUD, пиктограммы и обновлённые экраны |
| 0.3.0 | 2026-12-29 | LAN-кооператив v1, палитры кошки, sidecar protocol v2 |
| 0.2.0 | 2026-12-28 | Видимая коллизия, исправления управления, сборка и упаковка |
| 0.1.0 | 2026-12-28 | Перенос на Go + Godot |

* **Go sidecar** (`cmd/sonya-server`) — локальный авторитетный сервис партии: очки, жизни,
  таймер 60 Гц, сбор предметов, снятие стены, переходы уровней, поражение и победа.
  Общается с Godot по JSON Lines через stdin/stdout (протокол **v3**): одиночные
  `session.*` и кооперативные `coop.*` правила (`CoopSession`). Протокол:
  [docs/protocol.md](docs/protocol.md).
* **Go конвертер** (`cmd/sonya-convert`) — офлайн-перевод Tiled `.tmx/.tsx` в JSON + PNG
  для Godot; Godot не читает `.tmx`. Формат: [docs/content-format.md](docs/content-format.md).
* **Godot-клиент** (`godot/`) — сцены, ввод, мир (`CharacterBody2D`, `AnimatableBody2D`,
  `RigidBody2D`), камера, HUD, миникарта, звук, экраны меню/настроек/результата.
  GDScript, Compatibility renderer, без autoload-синглтонов.
* **Интерфейс «Стикербук Сони» (вариант B из `../ui.md`, с 0.4.0)** — яркий альбомный визуальный
  язык для всех меню, LAN-экранов, диалогов и результатов: небо с солнцем, облаками,
  флажками и следами лапок; кремовые карточки-стикеры с толстой тёмно-синей обводкой
  и жёсткой тенью; коралловый primary, мятные и солнечные акценты. Пиктограммы,
  фокусные кольца, переключатели и рамка миникарты рисуются кодом; новых внешних
  ассетов нет. HUD остаётся тёмным и читаемым на любом уровне. Подробности, контраст
  и галерея — [docs/ui-stickerbook.md](docs/ui-stickerbook.md).
* **LAN-кооператив 2–4 игроков (с 0.3.0; шифрованный LAN-контракт — в текущей ветке)** —
  хост сам играет, физика мира остаётся в Godot
  на хосте, Go-процесс хоста считает правила; гости отправляют только ввод и рисуют
  снимки. Транспорт — ENet/UDP (порт 45454) + автопоиск и выдача сертификата лобби
  (UDP 45455). Игровой трафик идёт **только по DTLS**; на каждое лобби создаётся новый
  эфемерный сертификат, а гость сверяет последовательность из шести фруктов с экраном
  хозяина перед подключением. Шесть фруктов — короткая проверка, а не стойкая
  аутентификация; активная подмена хоста в LAN полностью не исключается и принята как
  остаточный риск. Открытого режима и отката нет (`LAN_PROTOCOL = 2`);
  старые сборки несовместимы, оба UDP-порта обязательны. Сетевой слой,
  сетевой мир (`godot/world/network_world.gd`) и оркестратор
  (`godot/app/network_flow.gd`), экраны лобби/подключения/паузы и кооперативные HUD
  и итоговая таблица реализованы; кнопки «Создать игру»/«Подключиться» в настройках
  подключены к оркестратору.
  Перед созданием лобби или переходом к подключению открывается модальный диалог
  «Имя персонажа»: имя видно в лобби, автопоиске, HUD, тегах над кошками и итоговой
  таблице; на экране подключения его можно изменить до начала соединения.
  Инструкция: [docs/lan-multiplayer.md](docs/lan-multiplayer.md); ADR:
  [docs/adr/ADR-004-lan-host-authority.md](docs/adr/ADR-004-lan-host-authority.md),
  [docs/adr/ADR-005-lan-encryption-and-host-pairing.md](docs/adr/ADR-005-lan-encryption-and-host-pairing.md).
* **Цвет кошки (с 0.3.0)** — шесть палитр (`orange`, `blue`, `violet`, `green`, `pink`, `gold`),
  сгенерированных конвертером из исходных 48 кадров; выбор с предпросмотром в
  «Настройках» применяется к новой одиночной и сетевой игре (в памяти до выхода).
* **Сохранения одиночной игры (с 0.5.0)** — перед новой игрой обязательно вводится имя кошки;
  её цвет берётся из настроек в этот момент и фиксируется за сохранением. Прогресс
  автоматически пишется на входе в каждый уровень и перед штатным выходом в
  `user://saves/<id>/`: имя, цвет, уровень, общий счёт и жизни на входе в него, а
  также PNG-кадр старта уровня с кошкой того же цвета, увеличенный вдвое относительно
  первого игрового кадра. Кнопка «Загрузить» в главном меню открывает экран
  «Сохранения» в стикербуке: компактные карточки 3×2 (на экране помещаются шесть)
  с картинкой, именем, уровнем, накопленными очками, жизнями с сердечком,
  датой/временем и статусом; удаление с подтверждением и возврат в меню.
  При поражении вместо слова «поражение» карточка показывает «{имя} устала»,
  а экран проигрыша — «{имя} устала и ушла спать».
  Загрузка запускает текущий уровень с начала с сохранённым прогрессом до него;
  предметы и таймер внутри уровня не переносятся. Завершённые партии остаются в
  истории с пометкой и не загружаются. Сохранения относятся только к одиночной игре;
  LAN-режим их не читает и не изменяет. Прежняя кнопка «Продолжить» по-прежнему
  возвращает партию, приостановленную в текущем сеансе.
* **Прозрачность интерфейса** — бегунок «Прозрачность интерфейса» в «Настройках» того
  же вида, что громкость: 0/10 — плотные плашки (альфа 1.0), 10/10 — максимально
  прозрачные (альфа 0.2), по умолчанию 1/10 (альфа 0.92). Меняется только фон верхних
  плашек, панели команды и рамки миникарты; текст, иконки, акценты и карточки меню
  остаются непрозрачными. Значение применяется к новым мирам и к приостановленной
  партии сразу.
* **Сердца HUD** — иконки увеличены с 28 до 42 px (в 1.5 раза), шаг 44 px; плашка
  сердец расширена с 232 до 332 px (332×68) и по-прежнему прижата к правому краю.
  Соло Score/Lvl/Timer сдвинуты на 50 px влево, чтобы внешние поля до ресурсов и
  сердец оставались симметричными (110 px); LAN-строка и панель команды не менялись.
* **Имя персонажа в сетевой игре** — общий для клиента и хоста модуль
  `godot/net/player_name.gd` нормализует пробелы, проверяет алфавит (кириллица,
  латиница, цифры, пробел, дефис, апостроф), длину 1–16 символов и наличие буквы.
  Хост повторно проверяет `player_name` из `join_request` и при невалидном значении
  назначает «Гость N». Имя хранится в `App.preferences["player_name"]` в памяти процесса;
  одинаковые имена разрешены. Это отображаемая строка, а не аккаунт.

```
┌────────────────────────── Godot 4.8 (GDScript) ──────────────────────────┐
│ App (composition root: screens, PausedRun, preferences, errors)          │
│  screens/: main_menu, save_select, preferences, game_screen, error       │
│  saves/: SaveRecord, SaveStore, SoloRun, StartFrameRenderer              │
│  app/: ProcessSupervisor → SessionClient, InputRouter, AudioService,     │
│        ContentCatalog                                                    │
│  net/: net_protocol, net_transport, enet_transport, loopback_transport,  │
│        network_session, host_rules, lan_discovery (LAN-кооператив)       │
│  world/: GameWorld → LevelLoader, Player, Pickup, MovingPlatform,        │
│         DynamicItem, Camera2D, HUD, MiniMap                              │
└───────────────┬──────────────────────────────────────────────────────────┘
                │ stdin/stdout: JSON Lines, protocol v3 (session.* + coop.*)
                ▼
┌────────────────────────── Go sidecar ────────────────────────────────────┐
│ cmd/sonya-server → internal/server (1 активная сессия solo/coop, seq-кэш,│
│                  → internal/game (Session, CoopSession, правила, таймер) │
│                  → internal/content (embedded manifest + gameplay.json + │
│                                     build_info.json)                     │
└──────────────────────────────────────────────────────────────────────────┘
        ▲
        │ офлайн
┌───────┴──────────────────────────────────────────────────────────────────┐
│ cmd/sonya-convert: content-src (.tmx/.tsx/PNG/шрифты/звук) → godot/content│
│                    + godot/assets + internal/content/embedded           │
└──────────────────────────────────────────────────────────────────────────┘
```

## Требования

* Go 1.27.5 (внешних зависимостей нет).
* Godot 4.8.stable (`godot` в PATH или переменная `GODOT_BIN`).
* Python не нужен ни для запуска, ни для сборки.

## Быстрый старт

```bash
cd sonya-adventures2

# 1. Собрать Go-sidecar рядом с dev-проектом Godot (godot/bin/sonya-server)
bash tools/build-server.sh

# 2. Первый импорт ассетов Godot (создаёт .godot/ и *.import; уже может быть выполнен)
godot --headless --path godot --import

# 3. Запустить игру
godot --path godot
```

`godot` — это Godot 4.8 в PATH; иначе задайте `GODOT_BIN` с полным путём к бинарнику
Godot. Sidecar ищется в таком порядке:
переменная окружения `SONYA_SERVER_PATH` → рядом с исполняемым файлом Godot → `res://bin/`
(dev-сборка, `godot/bin/`) → `res://../bin/`.

Контент уже сгенерирован и лежит в репозитории (`godot/content`, `godot/assets`). Полный
цикл также запускается без Python: `content-src/` — снимок исходных данных, конвертер
собран из Go-модуля.

## Управление

| Действие | Клавиатура | Геймпад |
|---|---|---|
| Ходьба | A/D или ←/→ | D-pad ←/→ |
| Сильный прыжок (по нажатию; удержание не повторяет прыжок до нового нажатия) | W/↑ | D-pad вверх или A |
| Короткий прыжок | Пробел | B |
| Миникарта | N | Y |
| Назад / пауза в игре | Esc | Back |
| Подтверждение в меню | Enter | Start |

В меню и настройках работают мышь и клавиатура/геймпад (фокус Godot). Прыжок срабатывает
по нажатию: чтобы прыгнуть ещё раз, отпустите клавишу и нажмите снова (удержание не
перезапускает прыжок после приземления). Правила исходника сохранены: монета 50 очков, фрукт 100, старт с 5 жизни (максимум 7), сердце лечит до
максимума и не собирается при полном здоровье, все фрукты снимают стену `Lvl Wall`,
падение ниже карты отнимает жизнь и возвращает на старт без отката предметов/таймера,
выход за правый край — следующий уровень (23-й — победа), таймер включается настройкой
(`--:--`, когда выключен). «Продолжить» возвращает партию, приостановленную в текущем
сеансе; одиночный прогресс дополнительно автоматически сохраняется на диск и доступен
через «Загрузить» (см. описание сохранений выше).

## Структура репозитория

```text
plan.md                         исходный план миграции
go.mod                          модуль github.com/nikolaypopov86/sonya-adventures2 (без зависимостей)
cmd/sonya-server/               JSONL sidecar (stdin/stdout, логи в stderr)
cmd/sonya-convert/              Tiled → Godot конвертер (--check, --write-lock, --sync-source)
internal/buildinfo/             AppVersion, ProtocolVersion (общие для sidecar и контента)
internal/game/                  Session, CoopSession, правила, CountdownTimer, FixedStepClock
internal/protocol/              конверт JSON-RPC-подобных сообщений, коды ошибок
internal/server/                Service (HandleLine/Tick) и Run (EOF, тикер 60 Гц)
internal/content/               парсер TMX/TSX, запекание слоёв, манифест, go:embed ассеты
content-src/                    снимок data/ исходника + source.lock (SHA-256)
godot/
  project.godot, main.tscn      проект 1440×960, окно, физика 60 Гц, Compatibility
  app/                          App, ProcessSupervisor, SessionClient, InputRouter,
                                InputSetup, AudioService, ContentCatalog, NetworkFlow
  screens/                      главное меню, сохранения (save_select, save_card),
                                настройки, диалог имени персонажа, лобби,
                                подключение, игровой экран, результат, ошибка;
                                ui_kit.gd и sticker_*.gd — тема «Стикербук Сони»
  saves/                        SaveRecord, SaveStore, SoloRun, SaveTime,
                                StartFrameRenderer (запись и миграция миниатюр)
  world/                        GameWorld, NetworkWorld, LevelLoader, Player, Pickup,
                                MovingPlatform, DynamicItem, HUD, MiniMap, CameraFraming,
                                текстуры/слои
  content/                      сгенерированные JSON, PNG слоёв и миникарт
  assets/                       шрифты, звуки, tilesets (копии из content-src)
  bin/sonya-server              собранный sidecar для dev-запуска (darwin/arm64)
  net/                          LAN-протокол, транспорт (ENet/Loopback), сессия лобби/матча,
                                адаптер правил хоста, LAN discovery, политика имён
  tests/                        headless-проверки и e2e-сценарий
docs/                           protocol.md, content-format.md, lan-multiplayer.md,
                                parity-report.md, runbook.md, migration-matrix.md,
                                ui-stickerbook.md, ADR-001..004, screenshots/
build.sh                        сборка + упаковка всего в build/ (без export templates)
tools/                          build-server.sh, sync-content.sh, test.sh, package.sh
build/                          результат ./build.sh: переносимый пакет + .tar.gz
```

## Контентный конвейер

```bash
# Проверить, что сгенерированные файлы совпадают с content-src (ничего не пишет)
go run ./cmd/sonya-convert -check

# Перегенерировать content/assets/embedded JSON
go run ./cmd/sonya-convert

# Обновить content-src из исходника и перегенерировать всё
bash tools/sync-content.sh        # или: go run ./cmd/sonya-convert -sync-source ../sonya-adventures/data
```

Конвертер детерминирован: одинаковый вход даёт побайтно одинаковые выходы; `-check`
работает из любой рабочей директории. Генерируются 23 JSON уровней, 182 PNG слоёв,
23 миникарты, 321 ассет (81 исходный + 240 PNG пяти новых палитр кошки по 48 кадров),
`manifest.json`, `gameplay.json` (с `player.palettes`) и их go:embed-копии, а также
`content/build_info.json` (`content_fingerprint` и `app_build_id`) и его go:embed-копия.
Итоги сверены с baseline: 2294 монеты, 646 фруктов, 48 сердец, суммарно 8720 с таймеров,
37 объектов `Moving Sprites` (14 с ненулевой скоростью), 280 ячеек `Dynamic Items`,
лёд на картах 2, 9, 16; песок на 6, 15, 17.

## Проверки

```bash
bash tools/test.sh
```

Скрипт последовательно запускает: `gofmt`-контроль, `go vet ./...`, `go test -race ./...`,
`sonya-convert -check`, сборку sidecar, `godot --headless --import` и headless-наборы
`run_ui_kit_checks.gd`, `run_saves_checks.gd`, `run_core_checks.gd`, `run_world_checks.gd`, `run_net_checks.gd`,
`run_rules_checks.gd`, `run_multiplayer_checks.gd`, `run_lan_e2e_checks.gd`,
`run_lan_23levels_checks.gd`, `run_all.gd`:

| Набор | Команда | Что проверяет |
|---|---|---|
| Go unit/race | `go test -race ./...` | соло-правила, `CoopSession` (все правила, кворум/отложенный кворум, гонки с тикером, 23 уровня на реальном манифесте, рандомизированные инварианты), `coop.*` через `HandleLine` (seq-кэш/replay, валидация, конкурентность), конвертер/палитры/`build_info`/`--check` |
| Godot UI kit | `godot --headless --path godot --script res://tests/run_ui_kit_checks.gd` | токены «Стикербука Сони», контраст ролевых пар, шрифты, сгенерированные текстуры слайдера/переключателя, кнопка с глифом и двойным фокусным кольцом, бейдж, шесть палитр и стикеров кошки, вписывание итогов для 4 игроков, размеры 21 эталонного скриншота 1440×960 |
| Godot saves | `godot --headless --path godot --script res://tests/run_saves_checks.gd` | `SaveRecord`/`SaveStore` (версионные картинки, атомарные метаданные, восстановление из резерва, сбой записи, битые записи), форматирование локального времени, имя и цвет новой партии, автосохранение входа в уровень, переход уровня, сброс без начисления наград, загрузка после свежего запуска, повтор завершённой записи и её удаление, удаление текущей приостановленной партии, экран сохранений, очки/сердечки на карточках и компоновка шести карточек 3×2 без прокрутки |
| Godot core | `godot --headless --path godot --script res://tests/run_core_checks.gd` | InputSetup/InputRouter, ContentCatalog, AudioService, SessionClient v3 с реальным sidecar (очередь, таймауты, отказ), App-сценарии: меню, PausedRun, result, ошибки, восстановление, настройки/цвет/прозрачность HUD, живое применение к приостановленному миру |
| Godot world | `godot --headless --path godot --script res://tests/run_world_checks.gd` | загрузка всех 23 карт, коллизии/слои, предметы, HUD/миникарта (включая прозрачность интерфейса и рамки миникарты), контроллер игрока, палитры, платформы, dynamic items, unlock/respawn/detach |
| Godot net | `godot --headless --path godot --script res://tests/run_net_checks.gd` | LAN-протокол (`LAN_PROTOCOL=2`, encode/decode/схема снимка/совместимость, `player_name`), политика имени, Loopback с потерями/джиттером/дублями, эфемерная идентичность и сверка шести фруктов, проверка сертификата и обязательной последовательности, identity-пакеты, UDP-сервер/клиент, DTLS-транспорт на localhost, отказ при неверном сертификате, некорректных данных, без `sequence`/security и без fallback, LAN discovery |
| Godot LAN-сессия, мир и UI | `godot --headless --path godot --script res://tests/run_multiplayer_checks.gd` | `NetworkSession` (лобби, имена/цвета/дубликаты/fallback, совместимость, готовность/барьер, поколения и фильтрация снимков/событий, ввод/прыжки, пауза, уходы/таймауты, загрузка следующего уровня, финал с `result_ack`, fault injection), `NetworkWorld`, экраны лобби/подключения/итогов/паузы, показ фруктов хостом, экран сверки с отменой по умолчанию, гейт подтверждения до запуска ENet, ошибки сертификата/рукопожатия, отсутствие цифрового кода и Unicode-эмодзи, отмена имени без сетевых побочных эффектов |
| Godot LAN-правила | `godot --headless --path godot --script res://tests/run_rules_checks.gd` | `HostRulesAdapter` против фейкового `SessionClient` (FIFO, один запрос в полёте, приоритетный `coop.snapshot`, очистка очереди, гонки `invalid_state`/`invalid_params`, desync), `SessionClient` v3 (hello/`coop.*`/seq/приоритет/busy), короткий прогон с реальным Go sidecar |
| Godot LAN e2e | `godot --headless --path godot --script res://tests/run_lan_e2e_checks.gd` | два экземпляра App в одном headless-процессе, реальный DTLS/ENet на `127.0.0.1` и реальные Go sidecar'ы: ввод имён, показ фруктов хостом, получение сертификата гостем, гейт подтверждения до ENet, одинаковые фрукты у хоста и гостя, готовность/старт, снимки/реплика, пауза с keepalive >5 с, второй уровень, отмена матча с `result_ack`, сохранение итоговой таблицы, возврат в меню и очистка, новое лобби с новым сертификатом и новой последовательностью, повторный запуск соло |
| Godot LAN 23 уровня | `godot --headless --path godot --script res://tests/run_lan_23levels_checks.gd` | test-only ускоритель (только в тестах): все 23 уровня через реальный сетевой цикл — `exit.reached` → кворум Go → `generation++` → барьер загрузки → пересборка миров хоста/гостя → снапшоты; финал — победа и итоговые таблицы у обоих; ручной прогон 23 уровней остаётся в M7 |
| Godot e2e | `godot --headless --path godot --script res://tests/run_all.gd` | реальный App + GameWorld + sidecar: сбор монет/сердец/фруктов, стена, падение, пауза/продолжение, таймер, переход уровня, поражение, победа на всех 23 уровнях, краш sidecar и восстановление |

Все перечисленные наборы, включая `run_ui_kit_checks.gd`, `run_saves_checks.gd`, `run_rules_checks.gd`,
`run_multiplayer_checks.gd`, `run_lan_e2e_checks.gd` и `run_lan_23levels_checks.gd`, входят
в цикл `tools/test.sh`. Детерминированные LAN-тесты
используют Loopback и не зависят от реальной сети; ENet smoke и e2e проверяют сокетную
пару на `127.0.0.1` (без внешней сети).

Скриншоты (реальный рендер, 1440×960): `godot --windowed --resolution 1440x960 --path godot
--script res://tests/capture_screens.gd` → `docs/screenshots/`. Скрипт также снимает
диалог имени (обычный и с ошибкой), лобби с именами, экран подключения, сетевой HUD,
общую паузу, итоговую таблицу и экран ошибки (`09_player_name_dialog.png`,
`10_lobby_named_host.png`–`17_error_overlay.png`), а также экран сохранений и
одиночный диалог имени (`18_save_select.png`, `19_solo_name_dialog.png`), карточку
сверки фруктов у гостя (`20_network_pairing_guest.png`) и лобби хозяина с двумя
игроками и блоком «Фрукты для сверки» (`21_lobby_host_fruits.png`), используя
два экземпляра App и
реальный ENet на localhost. Снимки «до» сохранены в `docs/screenshots/baseline/`.
На HiDPI-машине скрипт приводит кадр к 1440×960. Описание и таблица контраста —
[docs/ui-stickerbook.md](docs/ui-stickerbook.md).

Результаты последнего прогона и известные расхождения — в
[docs/parity-report.md](docs/parity-report.md). Запуск, упаковка и диагностика —
в [docs/runbook.md](docs/runbook.md). Таблица переноса `.env`/`Settings` —
в [docs/migration-matrix.md](docs/migration-matrix.md).

## Сборка и упаковка

```bash
# Полная сборка и упаковка для текущей ОС в build/ (нужен только Godot 4.8 и Go 1.27)
./build.sh                     # -> build/sonya-adventures-0.6.0-<os>-<arch>/ + .tar.gz
./build.sh --clean             # то же, но с очисткой build/ перед сборкой
./build.sh --no-verify         # без headless-самопроверки пакета
./build.sh --no-archive        # без .tar.gz

# Только sidecar под целевую платформу (CGO_ENABLED=0)
bash tools/build-server.sh                       # хост
bash tools/build-server.sh linux amd64           # godot/bin/linux-amd64/sonya-server
bash tools/build-server.sh windows amd64         # godot/bin/windows-amd64/sonya-server.exe
bash tools/build-server.sh darwin arm64          # godot/bin/darwin-arm64/sonya-server

# «Нативный» экспорт Godot (нужны установленные export templates 4.8)
godot --headless --path godot --export-release "Linux" ../build/linux/sonya-adventures.x86_64
```

`./build.sh` — основной способ получить готовый к запуску пакет **без export templates**.
Он делает: регенерацию контента из `content-src` и `-check`; сборку Go-sidecar
(`CGO_ENABLED=0`, хост); `godot --import`; упаковку всех ресурсов (сцены, скрипты, PNG
слоёв/миникарт, tilesets, шрифты, звуки, JSON-манифест/уровни/`gameplay.json`) в один
`game.pck` через `--export-pack`; копирование портативного runtime Godot (на macOS —
`Godot.app`, на Linux/Windows — исполняемый файл); лаунчеры; headless-самопроверку
упакованного пакета (`checks/pack_check.gd`: наличие всех ассетов, включая 6 палитр кошки × 48 кадров, и `content/build_info.json` в PCK + реальная игра
с упакованным sidecar); установку в `build/` и `.tar.gz`-архив.

Состав пакета `build/sonya-adventures-<version>-<os>-<arch>/`:

```text
game.pck          все ресурсы игры одним файлом
sonya-server[.exe] Go-sidecar
runtime/          портативный Godot 4.8 (macOS: Godot.app; Linux/Windows: Godot)
run.sh            лаунчер (Linux/macOS/Git Bash): выставляет SONYA_SERVER_PATH и запускает
run.command       двойной клик в Finder (macOS)
run.bat           лаунчер для cmd.exe (Windows)
README.txt        краткая инструкция
```

Запуск: `build/sonya-adventures-.../run.command` (macOS, двойной клик) или `./run.sh`;
Go/Python/Godot в системе не нужны; интернет не используется. Полный лог сборки
печатается в консоль; при ошибке скрипт показывает хвост соответствующего лога.

`export_presets.cfg` включает `content/*.json` и `content/levels/*.json` через
`include_filter`; PNG/TTF/аудио попадают в PCK как импортированные ресурсы.
Для «нативного» экспорта без вложенного runtime установите export templates 4.8 и
используйте `tools/package.sh <linux|windows|macos>` (сборка sidecar, `--export-release`,
копирование sidecar рядом с бинарником; для macOS — в `Contents/MacOS` .app).

**Проверено в этом окружении:** macOS arm64: `./build.sh` (14 с) → пакет 135 МБ + архив
80 МБ, самопроверка пакета 23/0, запуск `run.sh`/`run.command` (headless и оконный),
все автотесты. **Не проверено:** упаковка/запуск на Linux и Windows и «чистая» машина —
в окружении нет этих ОС и export templates; скрипт поддерживает их по `uname`, но
прогон нужен на целевых платформах (см. parity-report).

## Известные отличия от исходника

Полный список — в [docs/parity-report.md](docs/parity-report.md); кратко:

* Визуальные tile-слои запекаются конвертером в PNG и рисуются `Sprite2D`, а не
  `TileMapLayer` (ADR-003); коллизии — объединённые прямоугольники из JSON.
* Иконки HUD (монета/фрукт/сердце) — текстуры, а не emoji; переключатели настроек —
  стандартные `CheckButton` Godot.
* Физика — кинематический контроллер `CharacterBody2D`, откалиброванный по константам
  исходника; высота прыжка совпадает с замером Python-эталона (сильный 38.75 px,
  короткий 17.62 px), но покадрового совпадения с Pymunk нет (цель ±5–10% по остальным
  метрикам). Коллизия считается по видимым пикселям: полигоны тайлов (Arcade simple hit
  box), `hitbox` платформ/dynamic items и полигон видимого кадра кошки с зеркалированием
  при взгляде влево.
* При падении sidecar/ошибке транспорта мир встаёт, показывается экран ошибки; продолжить
  такую партию в памяти нельзя, но сохранение с последнего входа в уровень остаётся
  доступным для загрузки (в одиночной игре).
* LAN-кооператив (2–4 игрока, IPv4, DTLS поверх ENet/UDP) разрешён ADR-004 и ADR-005:
  физика остаётся в Godot на хосте, Go считает правила; интернет-мультиплеер, античит, хост-миграция и
  вход в идущий матч — вне объёма. Автосохранение есть только у одиночной игры;
  LAN-матчи не сохраняются. Авторитарная физика в Go для выделенного сервера — вне
  объёма (ADR-002).
* Имя персонажа — отображаемая строка, а не аккаунт: одинаковые имена разрешены,
  уникальность и модерация не проверяются. В v1 допустимы кириллица, латиница, цифры,
  пробел, дефис и апостроф (1–16 символов, хотя бы одна буква); сетевое имя и остальные
  настройки хранятся в памяти до выхода из приложения. После входа в лобби имя не
  меняется — только на экране подключения до начала соединения. Имя кошки в
  одиночной игре хранится в записи сохранения и не меняет сетевое имя.
