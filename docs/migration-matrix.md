# Таблица миграции параметров `.env` и `Settings`

Исходник: `sonya-adventures/.env` + `core/settings.py` (коммит `cea9def`).
Каждый перенесённый параметр имеет потребителя в Go или Godot; неиспользуемые ключи
не переносятся «на всякий случай».

## 1. Ключи `.env`

| Ключ исходника | Значение | Куда перенесено | Потребитель |
|---|---|---|---|
| `LOG_LEVEL` | INFO | не переносится | Go пишет диагностику в stderr; отдельного уровня логирования в рантайме нет |
| `VOLUME_MUSIC` | 1.0 | `gameplay.audio.music_volume` | `AudioService` (шина Music), начальное значение `preferences.music_volume` |
| `VOLUME_SOUND` | 1.0 | `gameplay.audio.sound_volume` | `AudioService` (шина SFX), `preferences.sound_volume` |
| `PLAYER_SPRITE` | cat | `gameplay.player.sprite_prefix`, `walk_frames=32`, `idle_frames=16` | `world/player.gd`. Вариант `knight` не переносится: его спрайтов нет в `data/` исходника |
| `PLAYER_SPRITE_DEFAULT_POSITION` | 1,6 | не используется как отдельный параметр | Все 23 карты имеют свойство `player_default_position`; конвертер требует его наличия и падает без него. Fallback исходника в Godot не нужен |
| `SPRITE_IMAGE_SIZE` | 16 | `gameplay.tile_size`, `manifest.tile_size` | конвертер, `LevelLoader` |
| `SPRITE_SCALING_PLAYER` | 2.6 | `gameplay.player.visual_scale = 2.6/3 ≈ 0.8667`, `body_size` | `world/player.gd` |
| `SPRITE_SCALING_TILES` | 3 | `gameplay.viewport.camera_zoom = 3`; все игровые величины переведены в нативные пиксели Tiled (÷3) | `world/game_world.gd` (камера), конвертер |
| `WINDOW_WIDTH`, `WINDOW_HEIGHT` | 1440, 960 | `godot/project.godot` (`window/size/viewport_*`), `gameplay.viewport.width/height` | Godot, HUD/миникарта |
| `FULLSCREEN` | True | `preferences.fullscreen = true`, `project.godot window/size/mode=3` | `App.apply_fullscreen`, экран настроек |
| `VSYNC` | True | `preferences.vsync = true`, `project.godot vsync_mode` | `App.apply_vsync`, экран настроек |
| `ANTIALIASING`, `SAMPLES` | True, 4 | не переносятся | 2D-пиксель-арт рендерится с nearest-фильтром; MSAA выборки не имеют потребителя |
| `GRAVITY_CONST` | 500 | `gameplay.physics.gravity = 500` (нативные px/s²; исходник: 500×3/3) | `world/player.gd`, `project.godot physics/2d/default_gravity=500` (для dynamic items) |
| `DEFAULT_DUMPING` | 1.0 | не параметр | В Pymunk 1.0 = отсутствие затухания; в Godot `linear_damp=0` |
| `PLAYER_DUMPING` | 0.4 | не переносится | В исходнике `Settings` его не читает (мёртвый ключ) |
| `ICE_FRICTION` | 0.07 | `gameplay.physics.friction_ice` | `world/player.gd` (замедление на льду) |
| `SAND_FRICTION` | 0.17 | `gameplay.physics.friction_sand` | `world/player.gd` (замедление на песке) |
| `BASE_LVL` | 1 | `gameplay.rules.start_level` | Go `game.Rules.StartLevel` (через embedded `gameplay.json`) |
| `BASE_LIFE_POINTS` | 5 | `gameplay.rules.start_lives` | Go `game.Rules.StartLives` |
| `MENU_BACKGROUND_COLOR` | 135,206,235 | `gameplay.ui.menu_background_color` (совместимость), clear color в `project.godot` | Фактический фон меню/настроек/лобби — небо-альбом «Стикербука Сони» (`SKY #78D6E6` в `screens/ui_kit.gd`) |
| `MINIMAP_BACKGROUND_COLOR` | 239,222,205 | `gameplay.ui.minimap.background_color` | конвертер (фон `content/minimap/*.png`) |
| `MINIMAP_WIDTH_PART` | 0.3 | `gameplay.ui.minimap.width_part` | `world/minimap.gd` |
| `MINIMAP_SPRITE_LISTS` | Background,Platforms,Water,Moving Sprites,Foreground,Sand,Ice | `gameplay.ui.minimap.layers` (без `Moving Sprites`) | конвертер запекает перечисленные tile-слои; `Moving Sprites` рисуются маркерами в `world/minimap.gd` |
| `MINIMAP_POS_X` | 1 | `gameplay.ui.minimap.pos_right = true` | `world/minimap.gd` |
| `MINIMAP_POS_Y` | 1 | `gameplay.ui.minimap.pos_top = true` | `world/minimap.gd` |
| `TIMER_SECONDS` | 120 | не переносится | Исходник берёт время уровня из свойства `seconds` карты (`LevelWorld.timer_seconds`), глобальное значение не используется |
| `TIMER_ON` | 0 | `gameplay.rules.default_timer_enabled = false` | `preferences.timer_enabled`, команда `session.create {timer_enabled}` |
| `FONT_NAME` | Pixel Operator 8 | `gameplay.ui.font_hud` (совместимость) | HUD использует `PixelOperator8-Bold.ttf` из `ui_kit.gd` для чисел и Roboto SemiBold для кооперативных строк |
| `FONT_COLOR` | 0,0,0,255 | `gameplay.ui.default_text_color` (совместимость) | В HUD текст всегда светлый `#FFF8E7` на тёмных плашках; `text_color` карты оставлен в данных для совместимости |
| `MENU_FONT_NAMES` | Roboto Bold | `gameplay.ui.font_menu` (совместимость) | «Стикербук Сони» использует Roboto Regular/SemiBold/Bold и PixelOperator8-Bold через `ui_kit.gd` |
| `MENU_FONT_SIZE` | 20 | `gameplay.ui.menu_font_size` (совместимость) | Размеры ролей (заголовки, карточки, подписи) заданы в `ui_kit.gd`; исходный ключ сохранён для совместимости |

## 2. Константы `core/settings.py`, `game/*.py`, `ui/*.py`, перенесённые без `.env`

| Константа исходника | Значение | Куда | Примечание |
|---|---|---|---|
| `MAX_LIFE_POINTS` | 7 | `gameplay.rules.max_lives`, Go `Rules.MaxLives` | сердца не выше 7 |
| `DEFAULT_COIN_SCORE` | 50 | `gameplay.rules.coin_score` | Go |
| `DEFAULT_FRUIT_SCORE` | 100 | `gameplay.rules.fruit_score` | Go |
| `DEFAULT_FIXED_STEP` | 1/60 | `gameplay.tick.hz = 60` | Go-аккумулятор, Godot `physics_ticks_per_second=60` |
| `DEFAULT_MAX_FRAME_TIME` | 0.25 | `gameplay.tick.max_frame_time` | Go `Rules.MaxFrameTime` |
| `DEFAULT_MAX_STEPS` | 8 | `gameplay.tick.max_steps` | Go `Rules.MaxSteps` |
| `fall_limit_y` | 16 (scaled px) | `gameplay.fall_margin = 16/3`, `level.fall_y = height_px − 16/3` | конвертер; условие `center_y > fall_y` |
| `player_max_horizontal_speed` | 83×2.6 = 215.8 scaled | `physics.max_horizontal_speed = 215.8/3 = 71.9333` | нативные px/s |
| `player_max_vertical_speed` | 150×3 = 450 scaled | `physics.max_vertical_speed = 150` | |
| `player_move_force_on_ground` | 2500×3 = 7500 scaled, масса 2 | `physics.move_accel_ground = 7500/2/3 = 1250` | ускорение px/s² |
| `player_move_force_in_air` | 300×3 = 900 scaled, масса 2 | `physics.move_accel_air = 900/2/3 = 150` | |
| `player_jump_impulse` | 1800×3 = 5400 scaled, масса 2 | `physics.jump_impulse_strong = 5400/2/3 = 900` px/s, `jump_impulse_short = (5400/7)/2/3 = 128.5714` px/s; на тике прыжка скорость не клипуется, затем `max_vertical_speed = 150` | эталон: сильный 38.75 px, короткий 17.62 px |
| `wall_friction` | 0.7 | `physics.friction_wall` | торможение на обычной поверхности |
| `dynamic_item_friction` | 0.6 | `physics.friction_item` | RigidBody2D |
| трение игрока в движении | 0 | — | при вводе ускорение без торможения |
| `player_mass` | 2.0 | `physics.player_mass` | справочно; кинематический контроллер |
| `push_impulse` | — (новое) | `physics.push_impulse = 30` | контролируемый импульс DynamicItem от игрока |
| `dead_zone` | 0.1 | `player.dead_zone` | анимация/фейсинг |
| `distance_to_change_texture` | 7×3 = 21 scaled | `player.walk_distance = 7` | нативные px |
| `idle_pic_counter_coef` | 50 | `player.idle_frame_seconds = 50/60 = 0.8333` | 16 кадров |
| `coin_frame_seconds` | 1/3 | `coins.frame_seconds`, `coins.frames=12` | |
| `minimap marker` | magenta | `ui.minimap.marker_color` | маркер игрока |
| размер окна HUD | 1440×960 | `gameplay.viewport` | HUD/миникарта в экранных координатах |

## 3. Что осталось в Go (источник — `manifest.json`)

Для каждого уровня Go получает из embedded-манифеста: `number`, `timer_seconds` (из
свойства `seconds` карты), `coins_total`, `fruits_total`, `hearts_total`, `has_wall`,
`next_level`. Правила и переходы уровней в GDScript не дублируются.
