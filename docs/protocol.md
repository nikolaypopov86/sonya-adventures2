# Протокол Go sidecar ↔ Godot (JSON Lines, version 1)

Статус: **зафиксирован** (Phase 1). Транспорт — stdin/stdout дочернего процесса `sonya-server`.
stdout зарезервирован под протокол: один UTF-8 JSON-объект на строку, `\n` в конце.
Логи и диагностика пишутся только в stderr.

## 1. Конверт

Запрос:

```json
{"v":1,"id":123,"method":"session.command","params":{"session_id":"run-1","seq":7,"command":{"type":"pickups","coins":2,"fruits":0,"hearts":0}}}
```

| Поле | Тип | Описание |
|---|---|---|
| `v` | int | Версия протокола. Обязательно `1`. Иное → `version_unsupported`. |
| `id` | int | Положительный идентификатор запроса, уникален в рамках процесса. Эхо в ответе. |
| `method` | string | Имя метода. |
| `params` | object | Параметры метода (может отсутствовать → `{}`). |

Успешный ответ:

```json
{"id":123,"ok":true,"result":{...}}
```

Ошибка:

```json
{"id":123,"ok":false,"error":{"code":"invalid_state","message":"..."}}
```

Если строку не удалось разобрать, ответ имеет `id: 0` и код `bad_request`.
Если запрос разобран, но `id` не положителен — `bad_request` с `id` из запроса (или 0).

Коды ошибок: `bad_request`, `version_unsupported`, `unknown_method`, `unknown_command`,
`invalid_params`, `invalid_state`, `session_not_found`, `seq_out_of_order`,
`queue_overflow`, `internal`.

## 2. Методы

### `hello` → `{"protocol":1,"server_version":"0.2.0","methods":["hello","ping","session.create","session.command","session.snapshot","session.close"]}`

### `ping` → `{"pong":true}`

### `session.create`

params: `{"timer_enabled": bool}` (необязательно, по умолчанию `false`).

Создаёт новую сессию. Если активная сессия уже есть, она закрывается и заменяется
(сервер обслуживает одну активную сессию). Счётчик идентификаторов не сбрасывается,
формат `run-<N>`.

result:

```json
{"session_id":"run-1","view":{...},"events":[]}
```

Начальное состояние — `waiting_level`, `level` = `rules.start_level` (1), `score` = 0,
`lives` = `rules.start_lives` (5), `max_lives` = 7. Счётчики и таймер уровня берутся из
манифеста: `coins.total`, `fruits.total`, `timer.remaining_ms` = секунды уровня × 1000,
`timer.enabled` = переданный флаг. Таймер не идёт до `level.ready`.

### `session.command`

params: `{"session_id":"run-1","seq":7,"command":{"type":"<command>", ...}}`

`seq` — обязательное положительное целое, строго возрастающее в рамках сессии.

result:

```json
{"view":{...},"events":[...],"accepted":{"coins":2,"fruits":0,"hearts":0}}
```

* `accepted` присутствует только в ответе на `pickups` и содержит фактически применённые
  количества (для сердец — сколько принято с учётом лимита жизней).
* `events` присутствует всегда: массив (возможно пустой) одноразовых событий именно этой
  команды. Повтор с тем же `seq` возвращает закэшированный ответ и помечает его
  `"replayed": true`; события повторно не применяются на клиенте (клиент не должен
  отправлять команду с неясным исходом; повтор — только ручной/диагностический).
* Если `seq` меньше или равен `last_seq` и отсутствует в кэше → `seq_out_of_order`.
* Новый `seq` ≤ 0 или отсутствует → `invalid_params`.
* Кэшируются и успешные, и ошибочные ответы на конкретный `seq`.

Команды:

| `type` | Поля | Разрешённое состояние | Эффект и события |
|---|---|---|---|
| `level.ready` | — | `waiting_level` | → `running`; таймер запускается, если включён и остаток > 0. Если у уровня есть стена и `fruits_total == 0` — сразу `unlock_wall`. |
| `pause` | — | `running` | → `paused`; таймер остановлен. |
| `resume` | — | `paused` | → `running`; таймер продолжает идти, если включён. |
| `set_timer_enabled` | `enabled` bool (обязателен) | `waiting_level`, `running`, `paused` | Меняет флаг, не теряя остаток. В `running` при `true` таймер идёт, при `false` стоит. Отображение `--:--`, когда выключен. |
| `pickups` | `coins`, `fruits`, `hearts` int ≥ 0 (отсутствующие = 0) | `running` | Очки: `coins*50 + fruits*100`. Счётчики уровня растут. Отрицательное → `invalid_params` (без изменений). `coins > coins_total - collected` или `fruits > fruits_total - collected` → `invalid_state` (без изменений). `accepted.hearts = min(hearts, max_lives - lives)`; если жизни полны — 0. Когда `fruits_collected == fruits_total` и `has_wall` и стена ещё не снята → `wall_unlocked=true`, событие `unlock_wall` (ровно один раз за уровень). |
| `player.fell` | — | `running` | `lives = max(0, lives-1)`. Если 0 → `game_over`/`no_lives`, событие `{"type":"game_over","reason":"no_lives"}`. Иначе событие `{"type":"respawn"}`. |
| `exit.reached` | — | `running` | Если есть следующий уровень: `status=waiting_level`, `level=next`, счётчики уровня сбрасываются под метаданные следующего уровня, таймер сбрасывается на его `timer_seconds` (не идёт), `wall_unlocked=false`, событие `{"type":"load_level","level":N}`. Если следующего нет: `status=victory`, событие `{"type":"victory"}`. |

В `game_over`/`victory` любая мутирующая команда возвращает `invalid_state`, кроме
`session.close`. Неизвестный `type` → `unknown_command`.

### `session.snapshot`

params: `{"session_id":"run-1"}` → result `{"view":{...}}`. Не меняет состояние и не
возвращает события. Сервер перед ответом уже учёл тики таймера. Опрос — 5–10 Гц.

### `session.close`

params: `{"session_id":"run-1"}` → result `{"closed":true}`. Сессия освобождается;
поле `ok` остаётся `true`. Неизвестный `session_id` → `session_not_found`.

## 3. View

```json
{
  "session_id": "run-1",
  "revision": 42,
  "status": "running",
  "reason": "",
  "level": 1,
  "next_level": 2,
  "score": 150,
  "lives": 5,
  "max_lives": 7,
  "coins": {"collected": 3, "total": 63},
  "fruits": {"collected": 0, "total": 17},
  "timer": {"enabled": true, "remaining_ms": 299500, "display": "05:00"},
  "wall_unlocked": false
}
```

* `status`: `waiting_level` | `running` | `paused` | `game_over` | `victory`.
* `reason`: `""`, `no_lives`, `time_up`. Устанавливается при `game_over`.
* `level`: текущий (в `waiting_level` — тот, который клиент должен загрузить).
* `next_level`: номер следующего уровня или `0`, если текущий последний.
* `timer.display`: `--:--` при выключенном таймере; иначе `MM:SS`, секунды округляются
  вверх (`math.ceil(remaining - 1e-9)`), как в исходном `CountdownTimer.format`.
* `timer.remaining_ms`: целое, `round(remaining*1000)`, не меньше 0.
* `revision` монотонно растёт при каждом изменении наблюдаемого состояния
  (успешная мутирующая команда, каждый фиксированный шаг таймера, истечение времени).

## 4. События

| Событие | Поля |
|---|---|
| `unlock_wall` | `{"type":"unlock_wall"}` |
| `respawn` | `{"type":"respawn"}` |
| `load_level` | `{"type":"load_level","level":2}` |
| `game_over` | `{"type":"game_over","reason":"no_lives"}` |
| `victory` | `{"type":"victory"}` |

Истечение таймера по тикам тикера не порождает события: клиент узнаёт о нём из
`view.status == "game_over"` и `view.reason == "time_up"` при следующем снимке
(или из ответа на команду, если истечение произошло до её обработки).

## 5. Таймер и тикер

* Домен не читает системные часы: `Session.Tick(dt)` вызывается сервисным тикером 60 Гц
  или тестом.
* Тикер измеряет реальный интервал, передаёт его в `Session.Tick(dt)`. Внутри — аккумулятор
  фиксированного шага 1/60 c (как `FixedStepClock` исходника): `min(dt, 0.25)`,
  не более 8 шагов за вызов, лишний долг отбрасывается. Таймер уменьшается на 1/60 c
  за шаг. Аккумуляция идёт только в `running`; `pause`/`resume`/смена уровня сбрасывают
  аккумулятор.
* При первом шаге, на котором остаток стал 0: `status=game_over`, `reason=time_up`,
  дальше шаги не выполняются. Повторно время не истекает.

## 6. Транспорт и жизненный цикл

* Сервер обрабатывает один активный запрос за раз (сериализовано мьютексом), тикер
  обновляет сессию под тем же мьютексом.
* Клиент держит не более одной команды «в полёте»; очередь ограничена (≤ 64).
  `pickups` объединяются за физический тик клиента.
* EOF на stdin → сервер штатно завершается (код 0), тикер остановлен. SIGINT/SIGTERM —
  такой же штатный выход.
* Godot не перезапускает команду с неясным исходом. Таймаут/смерть процесса/закрытый
  канал → мир ставится на паузу, пользователь видит понятную ошибку, доступна только
  новая сессия/выход в меню.

## 7. Пример обмена

```text
→ {"v":1,"id":1,"method":"hello","params":{}}
← {"id":1,"ok":true,"result":{"protocol":1,"server_version":"0.2.0","methods":["hello","ping","session.create","session.command","session.snapshot","session.close"]}}
→ {"v":1,"id":2,"method":"session.create","params":{"timer_enabled":false}}
← {"id":2,"ok":true,"result":{"session_id":"run-1","view":{"session_id":"run-1","revision":0,"status":"waiting_level","reason":"","level":1,"next_level":2,"score":0,"lives":5,"max_lives":7,"coins":{"collected":0,"total":63},"fruits":{"collected":0,"total":17},"timer":{"enabled":false,"remaining_ms":300000,"display":"--:--"},"wall_unlocked":false},"events":[]}}
→ {"v":1,"id":3,"method":"session.command","params":{"session_id":"run-1","seq":1,"command":{"type":"level.ready"}}}
← {"id":3,"ok":true,"result":{"view":{"session_id":"run-1","revision":1,"status":"running", ...},"events":[]}}
→ {"v":1,"id":4,"method":"session.command","params":{"session_id":"run-1","seq":2,"command":{"type":"pickups","coins":2,"fruits":1,"hearts":0}}}
← {"id":4,"ok":true,"result":{"view":{"session_id":"run-1","revision":2,"status":"running","score":200, ...},"events":[],"accepted":{"coins":2,"fruits":1,"hearts":0}}}
```
