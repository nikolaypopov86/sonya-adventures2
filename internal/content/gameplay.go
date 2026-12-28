package content

// Gameplay mirrors godot/content/gameplay.json (content format v1). The values
// are fixed by docs/content-format.md §3; they were calibrated from the Python
// source constants and are emitted identically on every run.
type Gameplay struct {
	FormatVersion int             `json:"format_version"`
	Rules         GameplayRules   `json:"rules"`
	Tick          GameplayTick    `json:"tick"`
	Viewport      GameplayView    `json:"viewport"`
	TileSize      int             `json:"tile_size"`
	FallMargin    float64         `json:"fall_margin"`
	Physics       GameplayPhysics `json:"physics"`
	Player        GameplayPlayer  `json:"player"`
	Coins         GameplayCoins   `json:"coins"`
	UI            GameplayUI      `json:"ui"`
	Audio         GameplayAudio   `json:"audio"`
}

type GameplayRules struct {
	CoinScore           int  `json:"coin_score"`
	FruitScore          int  `json:"fruit_score"`
	StartLives          int  `json:"start_lives"`
	MaxLives            int  `json:"max_lives"`
	StartLevel          int  `json:"start_level"`
	DefaultTimerEnabled bool `json:"default_timer_enabled"`
}

type GameplayTick struct {
	Hz           int     `json:"hz"`
	MaxFrameTime float64 `json:"max_frame_time"`
	MaxSteps     int     `json:"max_steps"`
}

type GameplayView struct {
	Width      int     `json:"width"`
	Height     int     `json:"height"`
	CameraZoom float64 `json:"camera_zoom"`
}

type GameplayPhysics struct {
	Gravity            float64 `json:"gravity"`
	MaxHorizontalSpeed float64 `json:"max_horizontal_speed"`
	MaxVerticalSpeed   float64 `json:"max_vertical_speed"`
	MoveAccelGround    float64 `json:"move_accel_ground"`
	MoveAccelAir       float64 `json:"move_accel_air"`
	// JumpImpulseStrong/Short are the speeds reached by applying the source
	// impulse (5400 and 5400/7, mass 2, Arcade scale 3) before the per-tick
	// max_vertical_speed clamp: 5400/2/3 = 900 px/s and 900/7 = 128.5714 px/s.
	// The impulse speed drives the displacement of the jump tick itself; from
	// the next tick on the vertical speed is clamped to MaxVerticalSpeed.
	// Baseline measured on the Python/Arcade original: strong jump apex
	// 38.75 native px, short jump apex 17.62 native px.
	JumpImpulseStrong float64 `json:"jump_impulse_strong"`
	JumpImpulseShort  float64 `json:"jump_impulse_short"`
	FrictionWall      float64 `json:"friction_wall"`
	FrictionIce       float64 `json:"friction_ice"`
	FrictionSand      float64 `json:"friction_sand"`
	FrictionItem      float64 `json:"friction_item"`
	PushImpulse       float64 `json:"push_impulse"`
}

type GameplayPlayer struct {
	SpritePrefix     string  `json:"sprite_prefix"`
	WalkFrames       int     `json:"walk_frames"`
	IdleFrames       int     `json:"idle_frames"`
	IdleFrameSeconds float64 `json:"idle_frame_seconds"`
	WalkDistance     float64 `json:"walk_distance"`
	DeadZone         float64 `json:"dead_zone"`
	VisualScale      float64 `json:"visual_scale"`
	BodySize         float64 `json:"body_size"`
	// Hitboxes holds the visible-pixel hit box of every animation frame
	// (see hitbox.go): convex polygons in texture pixels relative to the frame
	// centre, Y down. The Godot player collider switches to the polygon of the
	// currently displayed frame and mirrors it when facing left.
	Hitboxes *GameplayPlayerHitboxes `json:"hitboxes,omitempty"`
	// Palettes is the ordered list of selectable cat colors. Each entry names
	// the sprite prefix of its 48 frames; Colors carries the three fur tones so
	// the UI never duplicates palette constants from the Go content pipeline.
	Palettes []GameplayPalette `json:"palettes,omitempty"`
}

// GameplayPalette is one selectable cat color in gameplay.json.
type GameplayPalette struct {
	ID           string                `json:"id"`
	Title        string                `json:"title"`
	SpritePrefix string                `json:"sprite_prefix"`
	Colors       GameplayPaletteColors `json:"colors"`
}

// GameplayPaletteColors are the RGB fur tones of a palette (0..255).
type GameplayPaletteColors struct {
	Shadow [3]int `json:"shadow"`
	Main   [3]int `json:"main"`
	Light  [3]int `json:"light"`
}

// GameplayPlayerHitboxes is the per-frame hit box table of the cat sprite.
type GameplayPlayerHitboxes struct {
	Idle [][][2]float64 `json:"idle"`
	Walk [][][2]float64 `json:"walk"`
}

type GameplayCoins struct {
	Frames         int     `json:"frames"`
	FrameSeconds   float64 `json:"frame_seconds"`
	TexturePattern string  `json:"texture_pattern"`
}

type GameplayMinimap struct {
	BackgroundColor [4]int   `json:"background_color"`
	WidthPart       float64  `json:"width_part"`
	PosRight        bool     `json:"pos_right"`
	PosTop          bool     `json:"pos_top"`
	Layers          []string `json:"layers"`
	MarkerColor     [4]int   `json:"marker_color"`
}

type GameplayUI struct {
	Title               string          `json:"title"`
	MenuBackgroundColor [4]int          `json:"menu_background_color"`
	DefaultTextColor    [4]int          `json:"default_text_color"`
	FontHUD             string          `json:"font_hud"`
	FontMenu            string          `json:"font_menu"`
	MenuFontSize        int             `json:"menu_font_size"`
	Minimap             GameplayMinimap `json:"minimap"`
}

type GameplayAudio struct {
	Music       string  `json:"music"`
	Jump        string  `json:"jump"`
	MusicVolume float64 `json:"music_volume"`
	SoundVolume float64 `json:"sound_volume"`
}

// defaultGameplay returns the fixed gameplay configuration of format v1.
func defaultGameplay() Gameplay {
	return Gameplay{
		FormatVersion: formatVersion,
		Rules: GameplayRules{
			CoinScore:           50,
			FruitScore:          100,
			StartLives:          5,
			MaxLives:            7,
			StartLevel:          1,
			DefaultTimerEnabled: false,
		},
		Tick: GameplayTick{
			Hz:           60,
			MaxFrameTime: 0.25,
			MaxSteps:     8,
		},
		Viewport: GameplayView{
			Width:      1440,
			Height:     960,
			CameraZoom: 3.0,
		},
		TileSize:   TileSize,
		FallMargin: 5.333333333333333,
		Physics: GameplayPhysics{
			Gravity:            500.0,
			MaxHorizontalSpeed: 71.93333333333334,
			MaxVerticalSpeed:   150.0,
			MoveAccelGround:    1250.0,
			MoveAccelAir:       150.0,
			JumpImpulseStrong:  900.0,
			JumpImpulseShort:   128.57142857142858,
			FrictionWall:       0.7,
			FrictionIce:        0.07,
			FrictionSand:       0.17,
			FrictionItem:       0.6,
			PushImpulse:        30.0,
		},
		Player: GameplayPlayer{
			SpritePrefix:     "res://assets/tilesets/cat/cat",
			WalkFrames:       32,
			IdleFrames:       16,
			IdleFrameSeconds: 0.8333333333333334,
			WalkDistance:     7.0,
			DeadZone:         0.1,
			VisualScale:      0.8666666666666667,
			BodySize:         13.866666666666667,
			Palettes:         gameplayPalettes(DefaultPalettes()),
		},
		Coins: GameplayCoins{
			Frames:         12,
			FrameSeconds:   0.3333333333333333,
			TexturePattern: "res://assets/tilesets/coins/coin_%d.png",
		},
		UI: GameplayUI{
			Title:               "Приключения кошки Сони",
			MenuBackgroundColor: [4]int{135, 206, 235, 255},
			DefaultTextColor:    [4]int{0, 0, 0, 255},
			FontHUD:             "res://assets/fonts/PixelOperator8.ttf",
			FontMenu:            "res://assets/fonts/Roboto/Roboto-Bold.ttf",
			MenuFontSize:        20,
			Minimap: GameplayMinimap{
				BackgroundColor: [4]int{239, 222, 205, 255},
				WidthPart:       0.3,
				PosRight:        true,
				PosTop:          true,
				Layers:          []string{"Background", "Platforms", "Water", "Foreground", "Sand", "Ice"},
				MarkerColor:     [4]int{255, 0, 255, 255},
			},
		},
		Audio: GameplayAudio{
			Music:       "res://assets/sounds/time_for_adventure.mp3",
			Jump:        "res://assets/sounds/jump.wav",
			MusicVolume: 1.0,
			SoundVolume: 1.0,
		},
	}
}
