# Контентный формат v1 (Tiled → Godot / Go)

Статус: **зафиксирован** (Phase 1). Один и тот же формат читают Go (`internal/content`)
и Godot (`godot/app/content_catalog.gd`, `godot/world/level_loader.gd`).
Версия формата: `format_version: 1`.

Источник — `data/` из `sonya-adventures@cea9def` (ветка `refactor/architecture`),
скопированный в `content-src/`. Godot рантайм **не читает** `.tmx`/`.tsx`.

## 1. Единицы и система координат

* Логический мир Godot — нативные пиксели Tiled: тайл 16×16, карта `width×16` на `height×16`.
* Ось Y направлена вниз (как в Tiled и Godot). Камера `zoom=(3,3)` при viewport 1440×960
  видит 480×320 логических пикселей.
* Спавн: `x = (grid_x + 0.5) * 16`, `y = height_px - (grid_y + 0.5) * 16`,
  где `grid_x,grid_y` — `player_default_position` из Tiled (в Tiled Y вниз от верха).
* Tiled-объекты-тайлы (с `gid`): `x,y` — **нижний левый угол** тайла; центр в Godot:
  `cx = x + w/2`, `cy = y - h/2`. Объекты-прямоугольники (если встретятся) — `x,y` верхний
  левый угол: `cx = x + w/2`, `cy = y + h/2`.
* Ячейки tile-слоёв: тайл `(col,row)` занимает `[col*16,(col+1)*16) × [row*16,(row+1)*16)`.
* Конец уровня: `center_x >= end_x`, `end_x = width_px`.
* Падение: `center_y > fall_y`, `fall_y = height_px - tile_size/3`
  (в исходнике `fall_limit_y=16` масштабированных px = 16/3 нативных).
* Движущиеся платформы: исходные `change_x`,`change_y` — плитки за кадр 60 Гц в
  Arcade-масштабе ×3, поэтому `vx = change_x * 20`, `vy = -change_y * 20` (native px/s).
  Границы в Tiled заданы в Arcade Y-up нативных координатах: `boundary_top/bottom`
  переводятся в Y-down края: `top = height_px - boundary_top`,
  `bottom = height_px - boundary_bottom`; `left/right` без изменений.
  Отсутствующая/нулевая граница → `null`.

## 2. `godot/content/manifest.json`

```json
{
  "format_version": 1,
  "source": {"commit": "cea9def", "branch": "refactor/architecture", "data": "content-src"},
  "tile_size": 16,
  "levels": [
    {
      "number": 1,
      "file": "res://content/levels/map_01.json",
      "width": 50, "height": 40,
      "timer_seconds": 300,
      "coins_total": 63,
      "fruits_total": 17,
      "hearts_total": 1,
      "has_wall": true,
      "next_level": 2,
      "wall_cells": 37,
      "source_sha256": "<sha256 исходного map_1.tmx>"
    }
  ]
}
```

* `levels` отсортированы по `number`, номера непрерывны 1..23 (конвертер падает иначе).
* `next_level` = следующий номер или `0` для последнего.
* `has_wall` = в слое `Lvl Wall` есть хотя бы один непустой тайл.
* `hearts_total` — число объектов `Hearts` (нужно для валидации контента).
* Суммы по baseline: coins 2294, fruits 646, hearts 48, `timer_seconds` 8720.
* Копия файла также лежит в `internal/content/embedded/manifest.json` (go:embed).

### 2.1. `godot/content/build_info.json`

Генерируемый совместимостный дескриптор (в `manifest.json` хеша нет):

```json
{
  "schema": 1,
  "content_version": "1",
  "content_fingerprint": "<64 hex sha256>",
  "app_build_id": "0.2.0+protocol.2+cea9def"
}
```

* `content_fingerprint` — SHA-256 по **каноническому отсортированному** списку записей
  `<логический путь> NUL <sha256 содержимого файла> LF`. Входят: `content/gameplay.json`,
  `content/manifest.json`, все `content/levels/*.json` и все runtime-ассеты из
  `Output.Assets` (`assets/**`: шрифты, звуки, тайлсеты, coins, сгенерированные PNG
  палитр кошки). Не входят: PNG слоёв (`content/layers/**`), миникарты
  (`content/minimap/**`), Godot `.import`/`.uid` и сам `build_info.json`. Пути
  слаш-разделённые и не зависят от ОС; одно и то же содержимое на разных ОС даёт один
  fingerprint.
* `app_build_id` = `<AppVersion>+protocol.<ProtocolVersion>+<commit>` из
  `internal/buildinfo` и `source.commit` (для текущего контента —
  `0.2.0+protocol.2+cea9def`). Хеш платформенного бинарника не входит, поэтому
  Windows/Linux/macOS одной поставки совпадают.
* Копия пишется в `internal/content/embedded/build_info.json` (go:embed;
  `content.EmbeddedBuildInfo()`), её же отдаёт `hello` v2 sidecar. `sonya-convert -check`
  проверяет и `build_info.json` в обоих местах.
* Изменение любого входящего файла (включая палитру/цвет кадра) меняет fingerprint;
  повторная сборка из того же источника — нет.

## 3. `godot/content/gameplay.json`

```json
{
  "format_version": 1,
  "rules": {
    "coin_score": 50, "fruit_score": 100,
    "start_lives": 5, "max_lives": 7, "start_level": 1,
    "default_timer_enabled": false
  },
  "tick": {"hz": 60, "max_frame_time": 0.25, "max_steps": 8},
  "viewport": {"width": 1440, "height": 960, "camera_zoom": 3.0},
  "tile_size": 16,
  "fall_margin": 5.333333333333333,
  "physics": {
    "gravity": 500.0,
    "max_horizontal_speed": 71.93333333333334,
    "max_vertical_speed": 150.0,
    "move_accel_ground": 1250.0,
    "move_accel_air": 150.0,
    "jump_impulse_strong": 900.0,
    "jump_impulse_short": 128.57142857142858,
    "friction_wall": 0.7,
    "friction_ice": 0.07,
    "friction_sand": 0.17,
    "friction_item": 0.6,
    "push_impulse": 30.0
  },
  "player": {
    "sprite_prefix": "res://assets/tilesets/cat/cat",
    "palettes": [
      {"id": "orange", "title": "Рыжая", "sprite_prefix": "res://assets/tilesets/cat/cat",
       "colors": {"shadow": [190, 93, 27], "main": [207, 101, 29], "light": [223, 113, 38]}},
      {"id": "blue", "title": "Синяя", "sprite_prefix": "res://assets/tilesets/cat/blue/cat",
       "colors": {"shadow": [45, 92, 168], "main": [62, 123, 214], "light": [98, 160, 242]}},
      {"id": "violet", "title": "Фиолетовая", "sprite_prefix": "res://assets/tilesets/cat/violet/cat", "colors": {"…": "…"}},
      {"id": "green", "title": "Зелёная", "sprite_prefix": "res://assets/tilesets/cat/green/cat", "colors": {"…": "…"}},
      {"id": "pink", "title": "Розовая", "sprite_prefix": "res://assets/tilesets/cat/pink/cat", "colors": {"…": "…"}},
      {"id": "gold", "title": "Золотая", "sprite_prefix": "res://assets/tilesets/cat/gold/cat", "colors": {"…": "…"}}
    ],
    "walk_frames": 32, "idle_frames": 16,
    "idle_frame_seconds": 0.8333333333333334,
    "walk_distance": 7.0,
    "dead_zone": 0.1,
    "visual_scale": 0.8666666666666667,
    "body_size": 13.866666666666667,
    "hitboxes": {
      "idle": [
        [[1.0, 0.0], [4.0, 0.0], [8.0, 4.0], [8.0, 15.0], [7.0, 16.0], [-7.0, 16.0], [-9.0, 14.0], [-9.0, 10.0]],
        "… ещё 15 кадров idle0..idle15"
      ],
      "walk": [
        [[-4.0, 4.0], [6.0, 4.0], [9.0, 7.0], [9.0, 12.0], [5.0, 16.0], [-7.0, 16.0], [-11.0, 12.0], [-11.0, 11.0]],
        "… ещё 31 кадр walk0..walk31 (они же кадры прыжка/падения)"
      ]
    }
  },
  "coins": {
    "frames": 12,
    "frame_seconds": 0.3333333333333333,
    "texture_pattern": "res://assets/tilesets/coins/coin_%d.png"
  },
  "ui": {
    "title": "Приключения кошки Сони",
    "menu_background_color": [135, 206, 235, 255],
    "default_text_color": [0, 0, 0, 255],
    "font_hud": "res://assets/fonts/PixelOperator8.ttf",
    "font_menu": "res://assets/fonts/Roboto/Roboto-Bold.ttf",
    "menu_font_size": 20,
    "minimap": {
      "background_color": [239, 222, 205, 255],
      "width_part": 0.3,
      "pos_right": true, "pos_top": true,
      "layers": ["Background", "Platforms", "Water", "Foreground", "Sand", "Ice"],
      "marker_color": [255, 0, 255, 255]
    }
  },
  "audio": {
    "music": "res://assets/sounds/time_for_adventure.mp3",
    "jump": "res://assets/sounds/jump.wav",
    "music_volume": 1.0, "sound_volume": 1.0
  }
}
```

Все значения — перенос соответствующих констант исходника (`core/settings.py`, `.env`,
`game/player.py`, `game/minimap.py`, `ui/hud.py`). Копия файла — в
`internal/content/embedded/gameplay.json`.

Примечание об интерфейсе (2026-12-29): после перехода на вариант C «Ночной лес» из
`../ui.md` экраны меню рисуются темой `godot/screens/ui_kit.gd`, а не значениями
`ui.menu_background_color`/`ui.font_menu`; ключи оставлены в контенте для совместимости
конвертера, `sonya-convert -check` и тестов. HUD использует `ui.font_hud` и собственные
тёмные плашки со светлым текстом `#F6F1E5`: цвета `ui.default_text_color` и
`text_color` карты на цвет текста HUD больше не влияют. «Прозрачность HUD» — пользовательская
настройка `App.preferences["hud_opacity"]` (0.2–1.0, по умолчанию 0.86), в `gameplay.json`
она не хранится.

`player.hitboxes.idle` (16 полигонов) и `player.hitboxes.walk` (32 полигона) — видимый
хитбокс каждого кадра анимации кота: выпуклые полигоны в **пикселях текстуры относительно
центра кадра 32×32** (Y вниз), вычисленные по alpha-каналу PNG алгоритмом Arcade «simple
hit box» (bbox непрозрачных пикселей со срезанными прозрачными углами). Godot умножает
точки на `visual_scale`, зеркалит по X при взгляде влево и переключает коллайдер
`ConvexPolygonShape2D` на полигон текущего кадра (idle/walk; кадры walk0/walk1 — прыжок и
падение). `body_size` остаётся высотой видимой idle-позы (16 px × `visual_scale`).

`player.palettes` — упорядоченный список шести выбираемых палитр (порядок:
`orange`, `blue`, `violet`, `green`, `pink`, `gold`): `id` — стабильный ASCII-идентификатор
для настроек и LAN-протокола, `title` — русское название для UI, `sprite_prefix` — префикс
кадров `{prefix}_idleN.png` / `{prefix}_walkN.png` (у `orange` это прежний
`res://assets/tilesets/cat/cat`), `colors.shadow/main/light` — три тона шерсти RGB 0..255
(используются UI для образцов). Старый `player.sprite_prefix` сохранён для совместимости
одиночного кода и равен префиксу `orange`. Палитры определяются в Go
(`internal/content/palette.go`, `DefaultPalettes()`), а не дублируются константами в
GDScript. Перекраска: из исходных 48 кадров точечно заменяются только три тона шерсти
(`#BE5D1B`, `#CF651D`, `#DF7126` → shadow/main/light палитры); контур `#222034`, крем
`#D8BBA7`, альфа-маска, размер 32×32 и силуэт не меняются. Выход — индексированный PNG
(`image.Paletted`, color type 3, ровно 6 цветов в фиксированном порядке: transparent,
outline, cream, shadow, main, light; bit depth ≤ 8), без полупрозрачных пикселей и без
неизвестных непрозрачных цветов (иначе — ошибка сборки). `Player.configure` берёт префикс
из `palettes` по `palette_id`; неизвестный id — `config_error`, а не тихий откат.

`physics.jump_impulse_strong` / `jump_impulse_short` — скорости, которые даёт импульс
исходника до ограничения `max_vertical_speed`: сильный `5400/2/3 = 900` px/s, короткий
`(5400/7)/2/3 = 128.5714` px/s. На тике прыжка тело перемещается с этой скоростью
(сильный: 15 px при 60 Гц), затем скорость ограничивается `max_vertical_speed = 150` px/s
и применяется гравитация (порядок шага как в Pymunk: перемещение, затем скорость). Замер на
Python/Arcade-оригинале: сильный прыжок 38.75 px, короткий 17.62 px.

## 4. `godot/content/levels/map_NN.json`

```json
{
  "format_version": 1,
  "number": 1,
  "width": 50, "height": 40, "tile_size": 16,
  "width_px": 800, "height_px": 640,
  "timer_seconds": 300,
  "text_color": [0, 0, 0, 255],
  "has_wall": true,
  "spawn": {"x": 24.0, "y": 584.0},
  "end_x": 800.0,
  "fall_y": 634.6666666666666,
  "minimap_texture": "res://content/minimap/map_01.png",
  "render_layers": [
    {
      "name": "Background", "order": 0,
      "texture": "res://content/layers/map_01/01_Background.png",
      "opacity": 1.0, "tint": [255, 255, 255, 255]
    }
  ],
  "collision": [
    {
      "class": "solid", "material": "normal",
      "x": 608.0, "y": 119.0, "w": 16.0, "h": 9.0,
      "points": [[610, 119], [622, 119], [624, 121], [624, 126], [622, 128], [610, 128], [608, 126], [608, 121]]
    }
  ],
  "pickups": {
    "coins":  [{"id": 17, "x": 312.0, "y": 120.0, "sprite": {"texture": "res://assets/tilesets/coins/coin_0.png", "region": [0, 0, 16, 16]}}],
    "fruits": [{"id": 1, "x": 345.0, "y": 599.0, "sprite": {"texture": "res://assets/tilesets/fruit.png", "region": [0, 48, 16, 16]}}],
    "hearts": [{"id": 89, "x": 391.5, "y": 119.0, "sprite": {"texture": "res://assets/tilesets/heart_16x16.png", "region": [0, 0, 16, 16]}}]
  },
  "moving_platforms": [
    {
      "id": 2, "x": 232.0, "y": 376.0, "w": 16.0, "h": 16.0,
      "vx": 0.0, "vy": -40.0, "static": false,
      "bounds": {"left": null, "right": null, "top": 368.0, "bottom": 456.0},
      "sprite": {"texture": "res://assets/tilesets/platforms.png", "region": [0, 16, 16, 16]},
      "hitbox": [[-6, -8], [6, -8], [8, -6], [8, -1], [6, 1], [-6, 1], [-8, -1], [-8, -6]]
    }
  ],
  "dynamic_items": [
    {"id": 160, "x": 168.0, "y": 56.0, "w": 16.0, "h": 16.0,
     "sprite": {"texture": "res://assets/tilesets/world_tileset.png", "region": [0, 112, 16, 16]},
     "hitbox": [[-2, -6], [2, -6], [4, -4], [4, 7], [3, 8], [-3, 8], [-4, 7], [-4, -4]]}
  ]
}
```

### 4.1. `render_layers`

* Порядок — порядок `<layer>` в `.tmx` (он же z-порядок Arcade). `order` = 0,1,2,...
* `texture` — заранее «испечённый» PNG слоя размером `width_px × height_px` (RGBA).
  Визуал игры в Godot — эти текстуры; тайлы повторно не собираются.
* Слой `Dynamic Items` **не входит** в `render_layers`: его тайлы рисуются как
  `RigidBody2D`-спрайты из `dynamic_items` (иначе была бы вторая неподвижная копия).
* `opacity` — атрибут `<layer opacity>` (по умолчанию 1.0).
* `tint` — `<layer tintcolor="#rrggbb">` → `[r,g,b,255]`, по умолчанию `[255,255,255,255]`.
  Godot применяет `modulate = Color(r/255, g/255, b/255, (a/255)*opacity)`.
* HTML-экранирование имён не требуется; имена файлов — `<index>_<Name без пробелов>.png`
  (например `03_LvlWall.png`), индекс = позиция среди всех `<layer>` в порядке XML.
* GID-флаги: биты 0x80000000 (H), 0x40000000 (V), 0x20000000 (D, транспонирование)
  учитываются при «выпечке»; 0x10000000 (hex-поворот) для ортогональных карт не
  используется и должен приводить к ошибке, если встретится.
* Слой `Lvl Wall` может быть скрыт Godot после `unlock_wall` (у него `opacity=0.01`).

### 4.2. `collision`

* Классы: `solid` (Platforms), `ice` (Ice), `sand` (Sand), `edge` (Edge), `lvl_wall` (Lvl Wall).
* Приоритет при пересечении ячеек разных слоёв: `lvl_wall` > `edge` > `ice` > `sand` > `solid`.
  Ячейка получает ровно один класс; `material`: `normal` для solid/edge/lvl_wall,
  `ice` для ice, `sand` для sand.
* **Коллизия строится по видимым пикселям тайла, а не по полной ячейке 16×16.** На каждую
  ячейку с непустым тайлом — один выпуклый полигон `points` (абсолютные координаты уровня
  в пикселях, Y вниз): хитбокс Arcade «simple hit box» отрисованного изображения тайла
  (alpha-канал, прозрачные поля и углы срезаны). Например, тонкие платформы `platforms`
  видимы только в верхних 9 px ячейки → полигон высотой 9, а не 16; нижние 7 прозрачных
  пикселей больше не блокируют прыжок. Полностью прозрачный тайл коллайдера не создаёт.
* Для каждого полигона выводятся `x,y,w,h` — AABB (тоже в пикселях уровня) — и `points` —
  вершины полигона в порядке обхода без замыкающей дублирующей точки.
* Записи отсортированы детерминированно (по строкам, затем столбцам; одна запись на
  видимую ячейку). Объединения соседних ячеек в прямоугольники больше нет: это теряло бы
  срезанные прозрачные углы/поля.
* Godot использует `ConvexPolygonShape2D` из `points`: `solid`/`edge` → слой
  `world_static`; `ice` → `ice`; `sand` → `sand`; `lvl_wall` → отдельный статический body,
  отключаемый при `unlock_wall`. Для старого контента без `points` остаётся fallback на
  `RectangleShape2D` по `x,y,w,h`.
* Контрольные суммы: 23 карты → 9775 полигонов, из них 957 с высотой < 16 (950 `solid`
  16×9 + 1 `edge` 16×9 + несколько 16×8/16×7/8×14) и 2 с шириной < 16; один полностью
  прозрачный тайл слоя `Platforms` пропущен.

### 4.3. `pickups`

* `coins` — объекты слоя `Coins`, `fruits` — `Fruits`, `hearts` — `Hearts`.
* `id` = Tiled object id; `x,y` — центр в координатах Godot.
* `sprite.region` — `[px, py, w, h]` в изображении tileset; для монет текстура —
  `coins/coin_0.png` (анимация в Godot берёт кадры по шаблону из `gameplay.json`).
* `len(coins)`, `len(fruits)`, `len(hearts)` обязаны совпадать с манифестом.

### 4.4. `moving_platforms`

* `id` = Tiled object id, `static = (vx == 0 && vy == 0)`.
* `x,y` — центр спрайта в Godot; `w,h` — размер; `vx,vy` — скорость native px/s.
* `bounds.{left,right,top,bottom}` — предельные **края** платформы в координатах Godot
  (left/right — X, top/bottom — Y), `null` = ограничения нет. Проверка Godot:
  `right != null && vx > 0 && right_edge > right → vx = -vx`;
  `left != null && vx < 0 && left_edge < left → vx = -vx`;
  `top != null && vy < 0 && top_edge < top → vy = -vy`;
  `bottom != null && vy > 0 && bottom_edge > bottom → vy = -vy`.
* Валидация: при `change_x != 0` нужно `boundary_right > boundary_left >= 0`;
  при `change_y != 0` нужно `boundary_top > boundary_bottom >= 0`. Нулевая скорость по
  оси обнуляет и соответствующую компоненту скорости. Объекты с нулевой скоростью
  остаются статичными (но присутствуют в массиве).
* `hitbox` — выпуклый полигон видимой части тайла в пикселях относительно центра спрайта
  (Y вниз), тот же Arcade hit box, что и у статичных слоёв. Godot строит из него
  `ConvexPolygonShape2D`; `w,h` и `bounds` по-прежнему относятся к полному кадру 16×16
  (как `sprite.right/top` в исходнике). Объект должен иметь размер тайла 16×16, а его
  тайл — видимые пиксели; иначе конвертер падает с ошибкой.

### 4.5. `dynamic_items`

* По одному элементу на каждую непустую ячейку слоя `Dynamic Items`, в порядке
  row-major; `id = row * width + col`. `x,y` — центр ячейки.
* `hitbox` — выпуклый полигон видимой части тайла относительно центра элемента (Y вниз).
  Godot создаёт из него `ConvexPolygonShape2D` для `RigidBody2D` (прозрачные пиксели
  тайла не сталкиваются). Полностью прозрачный тайл в `Dynamic Items` — ошибка конвертера.

### 4.6. Миникарта

* `godot/content/minimap/map_NN.png` — композит слоёв из
  `gameplay.ui.minimap.layers` в указанном порядке на фоне
  `ui.minimap.background_color`, масштаб 4 px на тайл (например, 80×60 → 320×240).
  Godot растягивает текстуру до размера миникарты.

## 5. Ассеты

`godot/assets/` повторяет структуру `content-src/`:

```text
assets/tilesets/**             (все png из content-src: cat/cat_*.png, coins/coin_*.png, …)
assets/tilesets/cat/blue/**    (сгенерировано: 16 idle + 32 walk = 48 PNG)
assets/tilesets/cat/violet/**  (48 PNG)
assets/tilesets/cat/green/**   (48 PNG)
assets/tilesets/cat/pink/**    (48 PNG)
assets/tilesets/cat/gold/**    (48 PNG)
assets/fonts/**                (PixelOperator8*.ttf, seguiemj.ttf, Roboto/*)
assets/sounds/**               (time_for_adventure.mp3, jump.wav)
assets/misc/**                 (empty.png, grey_check.png, paw.png)
```

Пути в JSON — `res://assets/...` или `res://content/...`. Файлы `.tsx`,
`app.tiled-*`, шаблоны карт и `.tmx` в `godot/assets` не копируются. Пять новых
каталогов палитр (240 PNG) генерируются конвертером и входят в `Output.Assets` (321
ассет: 81 исходный + 240 палитр); `orange` использует исходные `assets/tilesets/cat/cat_*`.
Godot `*.import/*.uid` рядом с ассетами и контентом создаёт `godot --import`, и
`sonya-convert -check`/синхронизация их не трогают.

## 6. `content-src/` и `source.lock`

* `content-src/` — снимок `data/` из исходника: `maps/map_1.tmx … map_23.tmx`
  (без `_map_.tmx` и `_template*.tmx`), `tilesets/**`, `fonts/**`, `sounds/**`,
  `misc/**`, `app.tiled-project` не нужен. `app.tiled-session` не входит.
* `content-src/source.lock` — JSON:

```json
{
  "format_version": 1,
  "source": {"repo": "sonya-adventures", "branch": "refactor/architecture", "commit": "cea9def"},
  "files": [{"path": "maps/map_1.tmx", "sha256": "…", "size": 1234}, ...]
}
```

  `files` отсортированы по `path`. `--check` проверяет соответствие файлов lock-файлу.
* `source.lock` описывает только исходный `content-src/` и не влияет на
  `content_fingerprint` (тот считается по сгенерированным выходам и ассетам).

## 7. Конвертер `sonya-convert`

Флаги:

| Флаг | По умолчанию | Назначение |
|---|---|---|
| `-src` | `content-src` | каталог исходного контента |
| `-out` | `godot` | корень Godot-проекта (сюда `content/`, `assets/`) |
| `-go-out` | `internal/content/embedded` | куда положить `manifest.json`, `gameplay.json` и `build_info.json` для go:embed |
| `-check` | `false` | ничего не писать; перегенерировать в памяти/временный каталог и побайтно сравнить с существующими выходами + проверить `source.lock`; при расхождении/отсутствии файла — ошибка и exit 1 |
| `-write-lock` | `false` | пересчитать `content-src/source.lock` по фактическим файлам (обычный запуск проверяет lock) |
| `-sync-source` | `""` | путь к `data/` исходного проекта: скопировать разрешённые файлы в `-src` и пересчитать lock |

Требования:

* Одинаковый вход → побайтно одинаковые выходы (без времени, случайностей, зависимости от
  cwd и порядка обхода map). JSON — `json.MarshalIndent(…, "", "  ")` + `\n`.
  Сгенерированные PNG палитр детерминированы (одинаковые байты) и остаются
  индексированными (`image.Paletted`).
* Fail-fast с понятной ошибкой (имя карты/слоя/свойства): отсутствующий обязательный слой
  или свойство, неразрешённый tileset/картинка, GID вне диапазона/без tileset, некорректный
  спавн/цвет/секунды, ненулевая скорость без валидных границ, отсутствующая карта,
  разрыв нумерации, отсутствующие файлы ассетов.
* Обязательные слои карты: `Platforms`, `Edge`, `Lvl Wall`, `Dynamic Items`, `Moving Sprites`,
  `Coins`, `Fruits`, `Hearts`; опциональные `Ice`, `Sand` — только `<layer>`.
* Обязательные свойства карты: `player_default_position`, `seconds` (>0), `text_color`.
* Числа в JSON — обычные JSON-числа: целые значения могут печататься без `.0`
  (`300` вместо `300.0`), это нормально для обоих читателей.
* Служебные файлы Godot `*.import`/`*.uid` рядом с ассетами и контентом не считаются
  устаревшими: `-check` их игнорирует, синхронизация ассетов их сохраняет.
* При обычном запуске управляемые файлы в `godot/content/levels`,
  `godot/content/layers`, `godot/content/minimap` синхронизируются с ожидаемыми (устаревшие
  удаляются, `*.import`/`*.uid` сохраняются); `godot/assets` синхронизируется с выводом
  (исходные ассеты + сгенерированные палитры; лишние не-служебные файлы удаляются).
* Пишутся `godot/content/manifest.json`, `godot/content/gameplay.json`,
  `godot/content/build_info.json`, а в `-go-out` — те же три JSON для go:embed. `-check`
  сравнивает все из них побайтно и проверяет ассеты/PNG палитр.

Код: `cmd/sonya-convert`, пакеты `internal/content/tmx.go`, `bake.go`, `convert.go`,
`manifest.go`, `lock.go`, `embedded.go` (имена можно уточнять). `internal/content`
также предоставляет Go-API для сервера:

```go
func EmbeddedManifest() (*Manifest, error) // *Manifest реализует game.Manifest
func EmbeddedRules() (game.Rules, error)
func LoadManifest(path string) (*Manifest, error)
func EmbeddedBuildInfo() (BuildInfo, error) // Schema, ContentVersion, ContentFingerprint, AppBuildID
func ValidateBuildInfo(BuildInfo) error
func AppBuildID(source LockSource) string
```

`internal/content/palette.go`: `DefaultPalettes() []CatPalette`, `PaletteOrange = "orange"`;
`internal/content/buildinfo.go`: `BuildInfo`, `NewBuildInfo(fingerprint, source)`,
`contentFingerprint(...)`. Тесты палитр — `internal/content/palette_test.go`.
