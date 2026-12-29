# Протоколы: Go sidecar ↔ Godot (JSON Lines v3) и LAN-кооператив (ENet)

Статус: **sidecar v3 зафиксирован**; LAN-контракт независим (`LAN_PROTOCOL = 2`,
обязательный DTLS).
Транспорт sidecar — stdin/stdout дочернего
процесса `sonya-server`; stdout зарезервирован под протокол: один UTF-8 JSON-объект на
строку, `\n` в конце. Логи и диагностика пишутся только в stderr.

Версия v3 добавила необязательный `checkpoint` в `session.create` для загрузки
одиночных сохранений с начала уровня; кооперативные методы не изменились.

| Версия sidecar | Версия приложения | Решение |
|---|---|---|
| v1 | 0.1.0 | Базовые одиночные `session.*` |
| v2 | 0.3.0 | LAN-кооператив: `coop.create`, `coop.command`, `coop.snapshot`, `player.left`, `hello` с `content_fingerprint`/`app_build_id` |
| v3 | 0.5.0 | Необязательный `checkpoint {level, score, lives}` в `session.create` |

LAN-контракт поверх ENet/UDP имеет собственную версию: с 0.3.0 — `LAN_PROTOCOL = 1`,
в текущей ветке — `LAN_PROTOCOL = 2` с обязательным DTLS и подтверждением лобби
фруктами (ADR-005). Он развивается независимо от версии sidecar-протокола.

Два независимых контракта:

1. **Sidecar JSON Lines v3** (§1–§7) — правила партии. Его использует одиночный режим
   (`session.*`) и Godot-хост LAN-игры для кооперативных правил (`coop.*`). Гости к
   Go-sidecar не подключаются.
2. **LAN-протокол поверх ENet/UDP** (§8–§14) — лобби, ввод, снимки мира и жизненный цикл
   матча между хостом и гостями. Это **не** JSON Lines и не sidecar-протокол.

Реализация: `internal/protocol/protocol.go`, `internal/game/coop.go`,
`internal/server/service.go`, `godot/net/net_protocol.gd`, `godot/net/network_session.gd`,
`godot/net/host_rules.gd`, `godot/net/loopback_transport.gd`, `godot/net/enet_transport.gd`,
`godot/net/lan_discovery.gd`. Тесты: `internal/game/coop_test.go`,
`internal/game/coop_content_test.go`, `internal/server/coop_test.go`,
`godot/tests/run_net_checks.gd`, `godot/tests/run_multiplayer_checks.gd`.

---

## 1. Конверт sidecar v3

Запрос:

```json
{"v":3,"id":123,"method":"coop.command","params":{"session_id":"coop-1","seq":7,"command":{"type":"pickups","player":2,"coins":2,"fruits":0,"hearts":0}}}
```

| Поле | Тип | Описание |
|---|---|---|
| `v` | int | Версия протокола. Обязательно `2`. Иное/отсутствие → `version_unsupported`. |
| `id` | int | Положительный идентификатор запроса, эхо в ответе. |
| `method` | string | Имя метода. |
| `params` | object | Параметры метода (может отсутствовать → `{}`). |

Успешный ответ: `{"id":123,"ok":true,"result":{...}}`.
Ошибка: `{"id":123,"ok":false,"error":{"code":"invalid_state","message":"..."}}`.
Повтор ошибки для закэшированного `seq` дополнительно содержит `"replayed": true`.

Если строку не удалось разобрать — `id: 0`, код `bad_request`. Если запрос разобран, но
`id` не положителен — `bad_request` с `id` из запроса (или 0).

Коды ошибок: `bad_request`, `version_unsupported`, `unknown_method`, `unknown_command`,
`invalid_params`, `invalid_state`, `session_not_found`, `seq_out_of_order`,
`queue_overflow`, `internal`.

Предыдущие версии не поддерживаются одновременно с версией 3: sidecar и Godot
поставляются вместе и переведены на `v=3` синхронно. Соло-методы (`session.*`) сохранили
имена; `session.create` получил необязательный `checkpoint` (см. §2).

Сервер обслуживает **одну активную сессию**: либо одиночную (`session.create`), либо
кооперативную (`coop.create`). Создание любой из них заменяет активную. `session.close`
закрывает активную сессию любого вида.

## 2. Методы

Полный упорядоченный список из `hello`:

```json
["hello","ping","session.create","session.command","session.snapshot","session.close","coop.create","coop.command","coop.snapshot"]
```

### `hello`

result:

```json
{
  "protocol": 3,
  "server_version": "0.6.0",
  "methods": ["hello","ping","session.create","session.command","session.snapshot","session.close","coop.create","coop.command","coop.snapshot"],
  "content_format": 1,
  "content_fingerprint": "aa77016d5c5c105d8b5c4a69d0a0847694e8c8056c9bee6a626c379016a5e8da",
  "app_build_id": "0.6.0+protocol.3+cea9def"
}
```

`content_fingerprint` и `app_build_id` берутся из встраиваемого
`internal/content/embedded/build_info.json` (копия `godot/content/build_info.json`).
Имена методов и поля fingerprint/build id проверяются клиентом при `initialize`.
Несовпадение `protocol`, `app_build_id` или `content_fingerprint` в LAN-рукопожатии
отклоняется до входа в лобби (см. §9).

### `ping` → `{"pong":true}`

### `session.*` (одиночная игра)

* `session.create` params `{"timer_enabled": bool}` (необязательно, по умолчанию `false`)
  и необязательный `checkpoint: {"level": int, "score": int, "lives": int}` (v3).
  Без checkpoint создаётся сессия `run-<N>` с `waiting_level`, `level` = `rules.start_level`
  (1), `score` = 0, `lives` = `rules.start_lives` (5), `max_lives` = 7. С checkpoint
  сессия стартует на указанном уровне с переданными общим счётом и жизнями, но
  счётчики монет/фруктов, стена и таймер уровня сбрасываются для новой попытки.
  Все три поля checkpoint обязательны и целочисленны; `level` обязан быть в манифесте,
  `score >= 0`, `1 <= lives <= max_lives`. Ошибка возвращает `invalid_params`.
  Формат `View` и команды — как в
  версии 1 (см. историю git или `docs/implementation-contract.md` §2.1): `level.ready`,
  `pause`, `resume`, `set_timer_enabled`, `pickups {coins,fruits,hearts}`,
  `player.fell`, `exit.reached`; одиночные жизни переносятся между уровнями.
* `session.command` params `{"session_id","seq","command"}` (те же правила `seq`-кэша,
  что и в §4).
* `session.snapshot` params `{"session_id"}` → `{"view": View}`. Только для одиночной
  сессии; для кооперативной активной сессии вернёт `session_not_found`.
* `session.close` params `{"session_id"}` → `{"closed":true}`. Общий для solo/coop.

### `coop.create`

params:

```json
{"timer_enabled": false, "player_ids": [1, 2]}
```

* `timer_enabled` — необязательный bool (по умолчанию `false`).
* `player_ids` — обязательный массив **1..4** целых чисел из диапазона **1..4**, без
  повторов, обязательно содержит `1` (хозяин). Иначе — `invalid_params`.
* Создаёт кооперативную сессию `coop-<N>` (общий счётчик с `run-<N>`) на уровне 1,
  `status = waiting_level`, у каждого игрока `lives = start_lives`, `score = 0`,
  `connected = true`, `at_exit = false`, `eliminated = false`.
* result: `{"session_id":"coop-1","view": CoopView, "events": []}`. `events` — всегда
  пустой массив (не `null`).
* Заменяет активную сессию. При ошибке валидации активная сессия не меняется.

### `coop.command`

params: `{"session_id":"coop-1","seq":7,"command":{"type":"...", ...}}`.

`seq` — обязательное положительное целое, строго возрастающее в рамках сессии.
Кэшируются и успешные, и ошибочные ответы на конкретный `seq` (включая ошибки разбора
команды): повтор возвращает закэшированный ответ с `"replayed": true` и **не исполняет
команду повторно**. Если `seq` меньше или равен `last_seq` и отсутствует в кэше —
`seq_out_of_order`. `seq <= 0` или отсутствует — `invalid_params`.

result:

```json
{"view": { ... CoopView ... }, "events": [ ... ], "accepted": {"coins":2,"fruits":0,"hearts":0}}
```

`accepted` присутствует только в ответе на `pickups` и содержит фактически применённые
количества (сердца — в пределах лимита). `events` присутствует всегда (возможно пустой).

Команды `coop.command`:

| `type` | Поля | Разрешённое состояние | Эффект и события |
|---|---|---|---|
| `level.ready` | — | `waiting_level` | → `running`; таймер запускается, если включён. Если у уровня есть стена и `fruits_total == 0` — `unlock_wall`. Если активных игроков не осталось — `game_over/no_lives`. |
| `pause` | — | `running` | → `paused`; таймер остановлен. |
| `resume` | — | `paused` | → `running`; таймер продолжается. Применяет отложенный кворум выхода: может вернуть `waiting_level` (с `load_level`), `victory` или `game_over/no_lives`. |
| `pickups` | `player` int>0 (обязателен), `coins`,`fruits`,`hearts` int ≥ 0 (отсутствующие = 0) | `running`, игрок играет | Очки `coins*50 + fruits*100` — этому игроку; общие счётчики растут. Валидация остатка; `accepted.hearts = min(hearts, max_lives - lives)` (лишние сердца не расходуются). `unlock_wall`, когда собраны все фрукты (и стена есть, и ещё не снята). |
| `player.fell` | `player` | `running`, игрок играет | `lives--`; при >0 — событие `respawn` (с `player`), иначе `eliminated = true` и `player_eliminated`. Если активных не осталось — `game_over/no_lives`. |
| `exit.reached` | `player` | `running`, игрок играет | `at_exit = true`, событие `player_at_exit`. Когда **все подключённые не выбывшие** игроки на выходе — следующий уровень (`load_level`) или `victory` на последнем. |
| `player.left` | `player` | `waiting_level`, `running`, `paused` | `connected = false`, событие `player_left`. В `running` сразу пересчитывает кворум выхода/поражения; в `paused` — только при `resume`; в `waiting_level` меняет лишь ростер. Повторный уход и терминальные статусы — `invalid_state`. |

`player` вне ростера → `invalid_params`. Игрок из ростера, но не играющий
(`!connected`, `eliminated` или `at_exit`) → `invalid_state`. Неизвестный `type` или
`set_timer_enabled` (он только соло) → `unknown_command`. Любая ошибка не меняет
состояние и `revision` (атомарность). `pickups` с невалидными полями → `invalid_params`;
превышение остатка общих предметов → `invalid_state` без изменений.

### `coop.snapshot`

params `{"session_id":"coop-1"}` → `{"view": CoopView}`. Не меняет состояние и не
возвращает события. Для одиночной активной сессии / неизвестного id — `session_not_found`.
Сервер перед ответом уже учёл тики таймера.

## 3. `CoopView`

```json
{
  "session_id": "coop-1",
  "revision": 42,
  "status": "running",
  "reason": "",
  "level": 1,
  "next_level": 2,
  "coins": {"collected": 3, "total": 63},
  "fruits": {"collected": 0, "total": 17},
  "timer": {"enabled": true, "remaining_ms": 299500, "display": "05:00"},
  "wall_unlocked": false,
  "players": [
    {"id":1,"lives":5,"max_lives":7,"score":150,"at_exit":false,"eliminated":false,"connected":true},
    {"id":2,"lives":4,"max_lives":7,"score":100,"at_exit":true,"eliminated":false,"connected":true}
  ]
}
```

* `status`: `waiting_level` | `running` | `paused` | `game_over` | `victory`.
* `reason`: `""`, `no_lives`, `time_up`.
* `players` отсортирован по `id` по возрастанию. `at_exit` и `eliminated` одновременно
  не выставляются. Ушедший игрок остаётся в списке с `connected=false` и сохраняет очки.
* Общие величины: `level`, `next_level`, счётчики монет/фруктов, стена, таймер, статус.
  Личные: `lives`, `max_lives`, `score`, `at_exit`, `eliminated`, `connected`.
* `timer.display` — `--:--` при выключенном таймере; `timer.remaining_ms` — целое ≥ 0.
* `revision` растёт на 1 при каждой успешной мутирующей команде (одна команда — один
  инкремент, даже если она вызвала переход уровня) и на каждый фиксированный шаг таймера,
  включая шаг истечения. Отклонённые команды и `coop.snapshot` её не меняют.

## 4. Правила кооператива

* **Уровень, таймер, счётчики, стена — общие.** Монета +50, фрукт +100 — собравшему
  игроку; жизни лечит только подобравший.
* **Жизни личные и сбрасываются на старте каждого уровня** до `start_lives` (5) у всех
  подключённых (включая ранее выбывших); `eliminated`/`at_exit` сбрасываются, очки
  сохраняются. Максимум `max_lives` (7). В отличие от соло, где жизни переносятся.
* **Сердце** принимается в пределах `max_lives - lives` конкретного игрока; недостающие
  («лишние») сердца не расходуются и отражаются в `accepted.hearts`. При полном здоровье
  `accepted.hearts = 0`.
* **Активные игроки** = `connected && !eliminated`. Кворум выхода — все активные имеют
  `at_exit`. Поражение `no_lives` — когда активных не осталось (последний упал, ушёл или
  кворум в `level.ready` не с кем собрать).
* Победа — после выхода с 23-го уровня; поражение по таймеру — `game_over/time_up`.
* **Приоритет фактов в одном тике хоста** — падение → выход → подбор (это правило хоста,
  см. §6; Go принимает команды по очереди `seq`).
* **Уход игрока** сохраняет его очки для итогов; цвета освобождаются только при возврате
  в лобби (вне этого протокола).
* **Терминальные** (`game_over`, `victory`) и `waiting_level` — кроме `level.ready`,
  `player.left` (только `waiting_level`), `session.close` — мутирующие команды
  отклоняются `invalid_state`.

## 5. События

События — одноразовые, возвращаются только в ответе на команду, которая их породила
(не в `coop.snapshot`; истечение таймера события не создаёт). Поле `player`
присутствует только у игровых событий кооператива.

| Событие | Поля |
|---|---|
| `unlock_wall` | `{"type":"unlock_wall"}` |
| `respawn` | `{"type":"respawn","player":2}` (в соло — без `player`) |
| `player_eliminated` | `{"type":"player_eliminated","player":2}` |
| `player_at_exit` | `{"type":"player_at_exit","player":2}` |
| `player_left` | `{"type":"player_left","player":3}` |
| `load_level` | `{"type":"load_level","level":3}` |
| `game_over` | `{"type":"game_over","reason":"no_lives"\|"time_up"}` |
| `victory` | `{"type":"victory"}` |

Повтор `seq` возвращает закэшированный ответ: данные `events` в нём повторяются, но
`replayed: true` сообщает клиенту, что применять их повторно нельзя.

## 6. Таймер, тикер и гонки (Go + хост-адаптер)

* Домен не читает системные часы: тикер сервиса 60 Гц вызывает `Tick(dt)` у активной
  сессии (solo или coop) под тем же мьютексом, что и `HandleLine`. Фиксированный шаг
  1/60 c, `min(dt, 0.25)`, не более 8 шагов за вызов; аккумуляция только в `running`.
  Шаг истечения: `status=game_over`, `reason=time_up`.
* **Хост-адаптер** (`godot/net/host_rules.gd`) — единственный канал мутаций от
  LAN-хоста к Go:
  * все мутации (факты, `pause`/`resume`, `level.ready`, `player.left`) идут через одну
    FIFO-очередь; в полёте не более одной; мутации не повторяются автоматически;
  * `coop.snapshot` опрашивается примерно 10 Гц **независимо от очереди**: read-only
    запрос получает приоритет над уже поставленными в очередь мутациями после завершения
    текущего запроса, но никогда не прерывает отправленный запрос
    (`SessionClient.send_coop_snapshot`; в очереди допускается не более одного
    ожидающего snapshot, повторный вызов получает `busy`);
  * после каждого ответа Go (команды и snapshot) проверяется `CoopView`: терминальный
    статус останавливает генерацию фактов и очищает очередь; `waiting_level` после
    выхода очищает факты старого уровня и запускает барьер; `paused`/`running`/смена
    состава — обновление представления без ошибки;
  * если отправленный факт получил `invalid_state`/`invalid_params`, мутация **не
    повторяется**: запрашивается свежий `coop.snapshot`. Если он объясняет отказ
    (терминал, переход уровня, пауза, уход/выбывание/выход игрока, смена состава) —
    применяется штатный результат. Если snapshot показывает тот же `running` и
    подходящего объяснения нет — это рассинхрон: адаптер эмитит `desync`, и матч должен
    быть аварийно завершён у всех. Три неудачных snapshot подряд при разборе гонки —
    тоже фатальная ошибка;
  * пока ответа Go нет, адаптер не даёт генерировать новые факты конкретному
    «занятому» игроку (это делает мир: не более одного ожидающего факта на игрока).
* Сервис не знает о LAN-поколениях: `generation`, `phase_revision`, `match_id` —
  понятия LAN-протокола (§8–§13).

## 7. Пример обмена (кооператив)

```text
→ {"v":3,"id":1,"method":"hello","params":{}}
← {"id":1,"ok":true,"result":{"protocol":3,...,"content_fingerprint":"aa77...","app_build_id":"0.6.0+protocol.3+cea9def"}}
→ {"v":3,"id":2,"method":"coop.create","params":{"timer_enabled":false,"player_ids":[1,2]}}
← {"id":2,"ok":true,"result":{"session_id":"coop-1","view":{"session_id":"coop-1","revision":0,"status":"waiting_level","reason":"","level":1,"next_level":2,"coins":{"collected":0,"total":63},"fruits":{"collected":0,"total":17},"timer":{"enabled":false,"remaining_ms":300000,"display":"--:--"},"wall_unlocked":false,"players":[{"id":1,"lives":5,"max_lives":7,"score":0,"at_exit":false,"eliminated":false,"connected":true},{"id":2,"lives":5,"max_lives":7,"score":0,"at_exit":false,"eliminated":false,"connected":true}]},"events":[]}}
→ {"v":3,"id":3,"method":"coop.command","params":{"session_id":"coop-1","seq":1,"command":{"type":"level.ready"}}}
← {"id":3,"ok":true,"result":{"view":{"status":"running","revision":1,...},"events":[]}}
→ {"v":3,"id":4,"method":"coop.command","params":{"session_id":"coop-1","seq":2,"command":{"type":"pickups","player":2,"coins":1,"fruits":1,"hearts":0}}}
← {"id":4,"ok":true,"result":{"view":{"revision":2,"coins":{"collected":1,"total":63},"fruits":{"collected":1,"total":17},"players":[...,{"id":2,"score":150,...}]},"events":[],"accepted":{"coins":1,"fruits":1,"hearts":0}}}
→ {"v":3,"id":5,"method":"coop.command","params":{"session_id":"coop-1","seq":2,"command":{"type":"pickups","player":2,"coins":1}}}
← {"id":5,"ok":true,"result":{...,"replayed":true}}   // повтор seq 2, команда не исполнена повторно
→ {"v":3,"id":6,"method":"coop.snapshot","params":{"session_id":"coop-1"}}
← {"id":6,"ok":true,"result":{"view":{...}}}
```

## 8. LAN-контракт: транспорт и конверт

* Транспорт — ENet/UDP, порт игры по умолчанию **45454** (хост). Автопоиск — отдельный
  UDP-порт **45455** (§14). Клиенты подключаются только в IPv4 одной локальной сети.
* Сообщение — компактный UTF-8 JSON-объект `{"t":"<type>", ...поля}` (без вложенного
  `params`). Максимальный размер сообщения — **16384 байта** (`NetProtocol.MAX_MESSAGE_BYTES`).
  Декодер отклоняет пустые/слишком большие payload, невалидный UTF-8, не-объекты,
  отсутствующий/пустой/не-строковый `t`. Неизвестные поля игнорируются.
* Числа в JSON приходят числами с плавающей точкой; целочисленные поля принимаются как
  целые (int или float с целым значением), bool отвергается как число.
* **Каналы ENet:**

| Канал | Режим | Сообщения |
|---|---|---|
| 0 `CH_CONTROL` | reliable ordered | рукопожатие/лобби/жизненный цикл: `join_request`, `join_accepted`, `join_rejected`, `lobby_state`, `set_ready`, `request_color`, `start_match`, `load_level`, `level_loaded`, `run_started`, `paused`, `resumed`, `leave`, `ping`, `pong` |
| 1 `CH_FAST` | unreliable ordered | `input_state` (гость → хост), `snapshot` (хост → гость) |
| 2 `CH_EVENT` | reliable ordered | `jump_request`, `game_event`, `match_ended`, `match_cancelled`, `result_ack` |

* Транспортный шов `NetTransport` (`godot/net/net_transport.gd`): сигналы
  `message_received(peer_id, channel, payload)`, `peer_connected`, `peer_disconnected`,
  `connection_failed`; методы `host(port, max_clients, security := {})`,
  `join(address, port, security := {})`, `close()`,
  `poll(delta)`, `send(peer_id, channel, payload, reliable)`, `connected_peers()`,
  `local_port()`, `is_active()`.
  * `enet_transport.gd` — боевой адаптер на `ENetConnection`/`ENetPacketPeer` с
    обязательным DTLS: хост передаёт эфемерную identity `{key, cert}`, гость —
    закреплённый `{cert_pem, sequence}`; `security` без сертификата отклоняется.
    `cert_pem` содержит один сертификат лобби; `sequence` обязательна, состоит из шести
    индексов 0..11 и должна совпадать с последовательностью, выведенной из этого
    сертификата. Иначе защищённое подключение не запускается.
    `service(0)` возвращает один четырёхэлементный массив события, опрашивается до
    `EVENT_NONE`; peer_id назначает транспорт (гость видит хост как 1). Канал 0/2 —
    `FLAG_RELIABLE`, канал 1 — unreliable sequenced (`flags = 0`, не
    `FLAG_UNSEQUENCED`). Отправитель берётся из ENet-события, а не из тела сообщения.
    `TLSOptions.client_unsafe` запрещён; у клиента есть собственный таймаут DTLS.
  * `loopback_transport.gd` — детерминированный транспорт для тестов; время двигает
    только `Hub.advance(delta_ms)`. Надёжные каналы 0/2 — FIFO без потерь/дублей;
    ненадёжный канал 1 — посев (`seed_value`), `loss`, `duplicate`, `jitter_ms` и
    переупорядочивание. `latency_ms` — базовая односторонняя задержка.
* Сеть: игровой трафик обязательно идёт по DTLS с закреплённым эфемерным сертификатом
  лобби; пароля у лобби нет. Подтверждение фруктами — не пароль и не контроль доступа.

## 9. Рукопожатие и лобби

Сообщения клиент → хост (все на `CH_CONTROL`, кроме отмеченных):

| Сообщение | Поля | Разрешение/обработка |
|---|---|---|
| `join_request` | `protocol` (int = 2), `app_build_id`, `content_fingerprint`, `preferred_color`, необязательный `player_name` (string) | Только от ещё не присоединённого peer. Вне `LOBBY` → `join_rejected{code:"match_started"}`. Проверка совместимости `NetProtocol.check_compat` (приоритет: `version_mismatch`, затем `build_mismatch`, затем `content_mismatch`; пустые поля — mismatch). Полный ростер (≥4 подключённых) → `lobby_full`. Иначе хост назначает свободный `player_id` из 2..4 и цвет: предпочтительный, если валиден и свободен, иначе первый свободный из `orange, blue, violet, green, pink, gold`. `player_name` хост нормализует и проверяет заново (1–16 кодовых точек, ≤ 64 байт UTF-8, кириллица/латиница/цифры/пробел/дефис/апостроф, минимум одна буква): валидное значение становится `label` игрока, отсутствующее/нестроковое/невалидное — fallback `"Гость {player_id}"`. Имя не отклоняет подключение и не обязано быть уникальным. |
| `set_ready` | `ready` bool | Только в `LOBBY`; меняет готовность гостя, рассылает `lobby_state`. Хозяин готов всегда. |
| `request_color` | `color` string | Только в `LOBBY`. Занятый/неизвестный цвет → этому гостю `join_rejected{code:"color_taken"\|"bad_request", message, lobby_state}` и `lobby_state`. Свободный — меняет цвет и рассылает `lobby_state`. |
| `leave` | — | Штатный уход. См. §11. |
| `input_state` | `generation`, `phase_revision`, `seq`, `held_mask` | `CH_FAST`. Принимается только в фазе `RUNNING`, при совпадении `generation`/`phase_revision` и `seq > last_seq` для этого игрока. Маска: бит 0 `move_left`, бит 1 `move_right`, бит 2 `toggle_map`. Отправитель сопоставляется с `player_id` по таблице соединения. |
| `jump_request` | `generation`, `phase_revision`, `event_id`, `kind` | `CH_EVENT`. Только в `RUNNING` с текущими `generation`/`phase_revision`; `kind` ∈ `jump_strong`/`jump_short`; дедупликация по `(player_id, generation, phase_revision, event_id)`. Событие потребляется один раз на следующем тике (`take_host_input`). |
| `level_loaded` | `generation`, `level` | Только в `STARTING`/`LOADING_NEXT` с текущими `generation` и уровнем барьера. |
| `ping` | `nonce` | Хост отвечает `pong {nonce}`. |
| `result_ack` | `generation`, `match_id` | Только в `FINISHING`; подтверждает финальный экран. |
| `pong` | `nonce` | Ответ на ping хоста; обновляет `last_seen`. |

Сообщения хост → клиент:

| Сообщение | Канал | Поля |
|---|---|---|
| `join_accepted` | control | `player_id`, `assigned_color`, `lobby_state` |
| `join_rejected` | control | `code`, `message` (+ `lobby_state` для отказа по цвету в лобби). Коды: `version_mismatch`, `build_mismatch`, `content_mismatch`, `lobby_full`, `match_started`, `color_taken`, `bad_request` |
| `lobby_state` | control | Полный снимок: `revision` (int, растёт), `players` ([{`player_id`,`label`,`color`,`ready`,`host`}], только подключённые, по возрастанию id), `options {timer_enabled}`, `status:"lobby"`, `host_label`; необязательный `reason` при возврате в лобби после отмены старта. Устаревший `revision ≤ текущего` гость игнорирует. |
| `start_match` | control | `match_id`, `generation`, `roster` ([{`player_id`,`label`,`color`,`host`}]), `timer_enabled`, `protocol` |
| `load_level` | control | `generation`, `level`, `roster`, `timer_enabled`. Гость принимает `generation ≥ текущего` (на следующем уровне хост заранее увеличивает поколение) и переходит в локальную фазу `LOADING`. |
| `run_started` | control | `generation`, `server_tick`, `phase_revision` |
| `snapshot` | fast | Схема §12 |
| `game_event` | event | `event_seq`, `server_tick`, `generation`, `phase_revision`, `type`, дополнительные поля события |
| `paused` | control | `generation`, `server_tick`, `phase_revision` |
| `resumed` | control | `generation`, `server_tick`, `phase_revision` |
| `match_ended` | event | `match_id`, `generation`, `reason`, `players` (итоговые данные, формирует оркестратор) |
| `match_cancelled` | event | `match_id`, `generation`, `reason`, `players`. В лобби при закрытии хоста: `match_id:""`, `generation`, `reason:"host_closed_lobby"`, `players:[]` |
| `ping` / `pong` | control | `nonce` |

Идентичность: `player_id` — 1 (хозяин, фиксирован), гости 2..4; подписи «Хозяин»,
«Гость 2..4». Сетевой peer id (ENet/loopback) не равен `player_id` и живёт в таблице
соединения хоста. Гость принимает сообщения только от peer id 1 (хост); хост — только
от соединений, прошедших `join_request`. Гость, не принятый в лобби, в него не попадает.

## 10. Фазы (FSM)

Хост (`NetworkSession.get_phase()`):

```text
LOBBY ──host_start_match──► STARTING ──all_loaded + host_run_started──► RUNNING
RUNNING ──host_pause_confirmed──► PAUSED ──host_resume_confirmed──► RUNNING
RUNNING|PAUSED ──host_begin_next_level──► LOADING_NEXT ──all_loaded + host_run_started──► RUNNING
STARTING ──host_cancel_start (уход/таймаут гостя, ошибка хоста/Go)──► LOBBY
STARTING|RUNNING|PAUSED|LOADING_NEXT ──host_finish──► FINISHING ──все result_ack или 2 с──► CLOSED
LOBBY ──host_close_lobby──► CLOSED
```

Гость: `JOINING` (ожидание `join_accepted`/`join_rejected`) → `LOBBY` → `STARTING`
(`start_match`) → `LOADING` (`load_level`) → `RUNNING` (`run_started`) ↔ `PAUSED`
(`paused`/`resumed`); на следующем уровне `RUNNING|PAUSED` → `LOADING` (`load_level`) →
`RUNNING`; финал — `FINISHED` (поглощающая фаза после `match_ended`/`match_cancelled`).
При отмене первого старта (`lobby_state` с новым `revision` в фазах `STARTING`/`LOADING`)
гость возвращается в `LOBBY` и эмитит `returned_to_lobby(reason)`.

Детали переходов:

* `host_start_match()` (только `LOBBY`): требуется ≥2 подключённых и все подключённые
  гости готовы; ошибки в ответе: `not_in_lobby`, `not_enough_players`, `not_ready`.
  Хост увеличивает `generation`, создаёт `match_id` (`match-<N>`), переходит в
  `STARTING`, шлёт `start_match` и `load_level` (уровень 1) всем подключённым гостям,
  эмитит `host_match_started(match_id, generation, roster, timer_enabled, level)`.
  С этого момента новые `join_request` получают `match_started`.
* Барьер загрузки: мир хоста готов → `host_level_loaded(generation, level)`; каждый
  гость шлёт `level_loaded`. Когда загружены хост и все подключённые гости, эмитится
  `all_loaded(generation, level)`. Оркестратор отправляет Go `level.ready` и только после
  успешного ответа вызывает `host_run_started()`. Тот переводит фазу в `RUNNING`,
  увеличивает `phase_revision`, обнуляет `server_tick` и `event_seq`, рассылает
  `run_started {generation, server_tick:0, phase_revision}` и эмитит `run_started`.
* `host_pause_confirmed()`/`host_resume_confirmed()` (после подтверждения Go) переводят
  `RUNNING↔PAUSED`, каждый раз увеличивая `phase_revision`; `server_tick` не сбрасывается;
  удержание ввода гостей и накопленные прыжки очищаются; шлётся `paused`/`resumed`.
  Снимки публикуются только в `RUNNING` (`host_publish_snapshot` иначе возвращает `false`).
* `host_begin_next_level(level, timer_enabled)` (только `RUNNING`/`PAUSED`): увеличивает
  `generation`, сбрасывает `server_tick` в 0, очищает ввод и барьер, переходит в
  `LOADING_NEXT`, шлёт `load_level`, эмитит `level_load_requested`; `phase_revision`
  увеличится при следующем `host_run_started()`.
* `host_cancel_start(reason)` (только `STARTING`): увеличивает `generation`, возвращает
  `LOBBY`, очищает `match_id`, отбрасывает отключённых гостей (их цвета свободны), сбрасывает
  готовность оставшихся гостей, публикует новый `lobby_state` (с `reason`) и эмитит
  `start_aborted(reason)`. Ростер во время `STARTING` не догружается.
* `host_finish(kind, reason, players)`: `kind` ∈ `"ended"` (победа/поражение) |
  `"cancelled"` (хост прервал матч; не победа и не поражение). Разрешён из `STARTING`,
  `RUNNING`, `PAUSED`, `LOADING_NEXT`. Переход в `FINISHING`, рассылка
  `match_ended`/`match_cancelled` по каналу `CH_EVENT`, ожидание `result_ack` от каждого
  подключённого гостя или 2 с, затем закрытие транспорта, фаза `CLOSED`, сигнал
  `match_closed`. Если гостей нет — закрытие сразу. Отключившийся в `FINISHING` гость
  исключается из ожидания.
* `host_close_lobby(reason)` (только `LOBBY`): шлёт `match_cancelled` с пустым `match_id`
  и переходит в `CLOSED`; транспорт держится ещё 300 мс, чтобы надёжные сообщения успели
  дойти, затем закрывается (`match_closed`).
* Гость после `match_ended`/`match_cancelled` (при совпадении `match_id` и `generation`)
  переходит в `FINISHED`, сохраняет финальный результат, шлёт `result_ack`; повторное
  финальное событие вызывает только повторный `result_ack`. После `FINISHED` все прочие
  сообщения матча игнорируются, а разрыв ENet хостом не стирает итоговый экран.

## 11. Уход, ошибки и таймауты

| Событие | Поведение |
|---|---|
| Уход гостя/разрыв/молчание в `LOBBY` | Игрок удаляется из ростера, цвет освобождается, публикуется `lobby_state`, эмитится `peer_left(player_id, reason)`. |
| Уход/разрыв/таймаут **любого** гостя в `STARTING` | Первый старт отменяется целиком: `peer_left`, `host_cancel_start(reason)` → `LOBBY`, `generation++`, сброс готовности, новый `lobby_state`, `start_aborted`. Оставшиеся не догружаются. |
| Таймаут загрузки 10 с в `STARTING` | Незагрузившиеся гости помечаются отключёнными (`loading_timeout(id)`, `peer_left(id,"load_timeout")`), затем отмена первого старта (`host_cancel_start("load_timeout")`). Если не загрузился только хост — это зона оркестратора (ошибка сборки мира хоста отменяет старт). |
| Уход в `RUNNING`/`PAUSED`/`LOADING_NEXT` | `peer_left`; остальные продолжают. В `RUNNING`/`PAUSED` оркестратор отправляет Go `player.left` (в `paused` кворум применится на `resume`). В `LOADING_NEXT` ушедший исключается из барьера; таймаут 10 с для незагрузившегося гостя — `loading_timeout(id)` + `peer_left(id,"load_timeout")` + `_check_barrier` с остальными. |
| Таймаут молчания 5 с | Хост: гость считается ушедшим (`peer_left(..., "timeout")`) — в любой фазе матча/лобби. Гость: если 5 с нет сообщений от хоста → `session_closed("host_timeout")`, транспорт закрывается. |
| Таймаут рукопожатия 5 с | Хост: неотвеченные подключившиеся peer'ы (без `join_request`) удаляются из учёта (disconnect, если транспорт это умеет). Гость: нет `join_accepted`/`join_rejected` за 5 с → `transport_error("join_timeout")`, `session_closed("join_timeout")`. |
| Таймаут собственной загрузки гостя 10 с | Пока гость не отправил `level_loaded`: `transport_error("level_load_timeout")`, `session_closed("level_load_timeout")`, закрытие. После отправки `level_loaded` этот таймер не действует. |
| Ожидание ввода 250 мс | Если для игрока 250 мс нет нового принятого `input_state`, его удержание считается нулевым (разрыв из-за этого не происходит). |
| `paused` | Снимки не идут; keepalive — `ping`/`pong` каждую 1 с в обе стороны, поэтому пауза не рвёт соединение. Ввод в `paused`/`LOADING` хостом игнорируется и обнуляется; после `resumed` нужен свежий пакет с новой `phase_revision`. |
| Финальный ack | 2 с или все `result_ack`; после этого ENet закрывается. |

При закрытии/выходе освобождаются ENet-peer, discovery-сокет, таймеры, Go-процесс и
колбэки (ответственность оркестратора/экранов; сам `NetworkSession.shutdown()` закрывает
транспорт и снимает сигналы).

## 12. Снимок мира (канал 1, `schema = 1`)

```json
{
  "t": "snapshot",
  "schema": 1,
  "server_tick": 120,
  "generation": 2,
  "phase_revision": 3,
  "rules_revision": 17,
  "players": [
    {"id":1,"x":123.5,"y":456.0,"vx":10.0,"vy":0.0,"facing":1,"anim":"walk","frame":4,"palette":"orange","alive":true}
  ],
  "platforms": [{"id":0,"x":100.0,"y":200.0}],
  "items": [{"id":0,"x":80.0,"y":90.0,"rot":0.0}],
  "collected_pickups": ["coin:3","fruit:1"],
  "shared_state": {
    "level":1,"coins":3,"fruits":1,"timer_ms":299500,"timer_enabled":true,
    "wall_unlocked":false,"status":"running","reason":"","match_id":"match-1"
  },
  "rules_state": {
    "players": [{"id":1,"lives":5,"max_lives":7,"score":150,"at_exit":false,"eliminated":false,"connected":true}]
  }
}
```

* `players[].anim` ∈ `"idle"`/`"walk"`; `frame` ≥ 0; `palette` — id палитры;
  `alive` — кошка жива и должна отображаться. `collected_pickups` — строковые id
  собранных предметов (`kind:id`).
* `shared_state` и `rules_state` — общие и личные правила из последнего `CoopView`
  (хост не вычисляет их сам; `timer_ms` и статус берутся из Go).
* `server_tick` — монотонная шкала в пределах `generation` (растёт с каждым снимком;
  пауза его не сбрасывает; событие несёт тик, в котором возникло). `rules_revision` —
  `CoopView.revision`. `phase_revision` увеличивается при каждом переходе в `RUNNING`
  (старт/новый уровень/возобновление) и при паузе.
* Валидация (`NetProtocol.validate_snapshot`) проверяет все обязательные ключи, типы и
  диапазоны (целые неотрицательные `server_tick`/`generation`/`phase_revision`/
  `rules_revision`; массивы `players`/`platforms`/`items`/`collected_pickups`; поля
  игроков: `id`, `x`,`y`,`vx`,`vy`,`facing`,`frame`,`palette`,`anim`,`alive`;
  `shared_state`: `level ≥ 1`, `coins/fruits ≥ 0`, `timer_ms`, bool-флаги, строки
  `status`/`reason`/`match_id`; `rules_state.players`: `id,lives,max_lives,score`,
  `at_exit,eliminated,connected`, `0 ≤ lives`, `max_lives ≥ 1`). Лишние поля допустимы.
  Сообщения, не прошедшие валидацию, отбрасываются до доступа к полям.
* **Новый `game_event`:** `event_seq` (начинается с 1, монотонный в пределах
  `generation`), `server_tick`, `generation`, `phase_revision`, `type` + поля события.
  `type` — прикладной тип (например, `pickup_taken`, `wall_unlocked`, `player_fell`,
  `player_respawned`, `player_eliminated`, `player_at_exit`); хост-отправитель
  `NetworkSession.host_send_event` эти типы не валидирует. Гость применяет событие только
  при текущих `generation`/`phase_revision` в фазе `RUNNING` и новом `event_seq`.

## 13. Фильтрация и приём на стороне хоста/гостя

**Гость** (`NetworkSession._guest_on_message`):

* принимает только сообщения от peer id 1 (хост); всё остальное игнорируется;
* `snapshot` — только канал 1, только в фазе `RUNNING`, при совпадении `generation` и
  `phase_revision`, `server_tick > последнего применённого`, `rules_revision ≥
  последнего применённого`, `server_tick ≥ тика последнего увиденного события`. Иначе
  снимок отбрасывается (старые/повторные/чужие поколения не «воскрешают» состояние);
* `game_event` — только канал 2, фаза `RUNNING`, совпадение `generation`/`phase_revision`,
  `event_seq > последнего`; повтор не применяется. Тик события поднимает нижнюю границу
  для будущих снимков (`server_tick ≥ last_event_tick`);
* `paused` — только из `RUNNING` с текущим `generation`; `resumed` — только из `PAUSED`
  с текущим `generation`; после `resumed` старые снимки и ввод с прежним
  `phase_revision` отбрасываются;
* в `FINISHED` поглощаются все сообщения матча, кроме повторного финального события
  (только повторный `result_ack`);
* `join_accepted`/`join_rejected` обрабатываются в `JOINING`; `lobby_state` — в
  `LOBBY` (а также как признак отмены первого старта в `STARTING`/`LOADING`) и только с
  большим `revision`; `start_match` — из `LOBBY`/`STARTING` с проверкой `protocol`;
  `load_level` — из `RUNNING`/`PAUSED`/`STARTING`/`LOADING` с `generation ≥ текущего`;
  `run_started` — только из `LOADING`/`STARTING` с текущим `generation`.

**Хост** (`NetworkSession._host_on_message`):

* Компактная запись на проводе: высокочастотные `input_state` и `jump_request`
  кодируются однобуквенными ключами (`t=i/j`, `g/r/s/m/e/k`), чтобы уложиться в
  бюджет 64 Б на `input_state`; `NetProtocol.decode` разворачивает их обратно в
  канонические поля (`type` → `input_state`/`jump_request`, `generation`, …), поэтому
  вся остальная логика и тесты работают с каноническими именами. Остальные сообщения
  передаются с каноническими именами полей.
* `input_state` — канал 1, только фаза `RUNNING`, совпадение `generation` и
  `phase_revision`, `seq > последнего принятого` для игрока; последняя маска хранится с
  отметкой времени, старше 250 мс — удержание нулевое; `take_host_input(player_id)`
  возвращает `{held:{move_left,move_right}, pressed:{jump_strong?, jump_short?}}`;
* `jump_request` — канал 2, только `RUNNING`, совпадение `generation`/`phase_revision`,
  дедупликация по `(player_id, generation, phase_revision, event_id)` (набор видимых
  event_id ограничен 256 последними), применяется один раз на следующем тике; при
  паузе/смене фазы/новом поколении накопленные прыжки очищаются;
* `level_loaded` — только `STARTING`/`LOADING_NEXT` с текущими `generation` и уровнем;
* `result_ack` — только `FINISHING` с текущими `match_id`/`generation`;
* чужие/неприсоединённые peer'ы не могут ни вводить, ни менять лобби; сообщения вне
  ожидаемого канала игнорируются.

## 14. Обнаружение в LAN (discovery, UDP 45455)

`godot/net/lan_discovery.gd`, отдельный слой от игрового ENet-соединения.

* Клиент шлёт `{"magic":"SONYA_LAN_DISCOVERY","type":"sonya_discovery_request"}` на
  broadcast `255.255.255.255:45455` раз в 1 с с эфемерного UDP-порта (`PacketPeerUDP.bind(0)`),
  поэтому несколько экземпляров на одной машине не конфликтуют. Направленные broadcast-адреса
  интерфейсов адаптер не вычисляет — резервом остаётся ручной ввод `IP:порт`.
* Хост отвечает unicast только когда discovery включён, лобби открыто и задан игровой
  порт. Ответ (≤ 1024 байт):

```json
{"magic":"SONYA_LAN_DISCOVERY","type":"sonya_discovery_response","protocol":2,"port":45454,
 "app_build_id":"0.6.0+protocol.3+cea9def","content_fingerprint":"aa77…",
 "players":2,"max_players":4,"timer_enabled":false,"host_label":"Хозяйка Соня",
 "encryption":"dtls"}
```

* Запись списка: `address` (берётся из адреса отправителя, не из тела), `port`, `protocol`,
  `app_build_id`, `content_fingerprint`, `players` (0..4), `max_players` (1..4),
  `timer_enabled` (bool), `host_label` (строка ≤ 64; хост передаёт сюда выбранное и
  нормализованное имя из `create_lobby`, fallback «Хозяин»), `last_seen_ms`. Все поля валидируются;
  дубликаты схлопываются по `address:port`; запись живёт 3 с без нового ответа
  (`now - last_seen > 3000` → удаляется). Сигналы: `games_changed(list)`,
  `discovery_error(message)`.
* UDP 45455 (discovery + выдача сертификата лобби) обязателен: занятый порт — ошибка
  `start_responder`, и защищённое лобби не создаётся. Ручной IP:порт этого не обходит.
  Автопоиск-бродкаст можно отключить, но identity-сервис на том же сокете — нельзя.
* На том же сокете хост отвечает на unicast identity-запрос (`SONYA_LAN_IDENTITY`):
  гость присылает `game_port` и одноразовый `nonce`, хост возвращает `nonce`,
  `host_label` и один сертификат лобби. Ответ проверяется до показа фруктов;
  последовательность в ответе не передаётся, а выводится гостём из сертификата.
  Неудачный ответ не создаёт ENet-соединение.
* Поля совместимости (`protocol`, `app_build_id`, `content_fingerprint`) для
  `join_request` берутся из `local_info`, который передаёт интегратор; источник истины —
  `godot/content/build_info.json` (генерируется конвертером, см. `content-format.md`).
  Имя гостя передаётся отдельным необязательным полем `player_name`: клиент уже
  нормализует его в диалоге, но хост всё равно применяет ту же политику
  `godot/net/player_name.gd` к входящему значению. Поле `player_name` аддитивное;
  отсутствие `player_name` безопасно обрабатывается fallback-подписью. Текущий
  `LAN_PROTOCOL` — 2: повышение связано с обязательным шифрованием (ADR-005).

## 15. Статус реализации на момент фиксации документа

Реализовано и покрыто автотестами:

* Go: `CoopSession`, `coop.*` (в v3 без изменений), `hello` с fingerprint/build id;
  `internal/server/coop_test.go`, `internal/game/coop*_test.go`.
* Godot: `net_protocol.gd`, `net_transport.gd`, `loopback_transport.gd`,
  `enet_transport.gd`, `lan_discovery.gd` (`run_net_checks.gd`);
  `network_session.gd` (`run_multiplayer_checks.gd`); `host_rules.gd` и приоритетный
  `coop.snapshot` в `session_client.gd` (`run_rules_checks.gd`).
* Сетевой мир (`godot/world/network_world.gd`), оркестратор
  (`godot/app/network_flow.gd`), экраны `lobby_screen.gd`, `network_join.gd`,
  `network_pause.gd`, кооперативные HUD/миникарта/итоговая таблица и выбор палитры в
  настройках реализованы и покрыты `run_multiplayer_checks.gd` (NetworkSession +
  NetworkWorld + UI/настройки + бюджетные замеры), `run_lan_e2e_checks.gd` (два App,
  реальный ENet и Go sidecar на localhost: лобби → старт → пауза → следующий уровень →
  отмена → `result_ack` → возврат в меню) и `run_lan_23levels_checks.gd` (тестовый
  ускоритель: все 23 уровня через реальный сетевой цикл + Go, финал — победа).
  Кнопки «Создать игру»/«Подключиться» в настройках вызывают
  `App.request_network_create/join` и открывают соответствующие экраны. Все
  перечисленные наборы запускаются циклом `tools/test.sh`.
