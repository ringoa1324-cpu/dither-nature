extends Node2D
## 森のしずく 〜ディザリングの森〜
## 上から見るターン制ローグライク。ランダム生成の森を10階まで降り、
## 大樹の守り手を倒すとクリア、倒れたら最初から。
## 景色はすべてコード描画で、全画面シェーダー (dither.gdshader) が
## Bayer 8x8 のオーダード・ディザリング + 16色限定パレット量子化をかける。
## HUD / ボタン / ミニマップはシェーダーより上の CanvasLayer なので読めるまま。

const JpFont := preload("res://jp_font.gd")
const DitherShader := preload("res://dither.gdshader")
const MinimapScript := preload("res://minimap.gd")

const VIEW_W := 960.0
const VIEW_H := 540.0
const TILE := 36.0
const MAP_W := 44
const MAP_H := 30
const MAX_FLOOR := 10
const FOV_R := 8

# タイル種別
enum { T_TREE, T_ROCK, T_GRASS, T_PATH, T_WATER, T_FLOWER, T_TALL, T_STAIRS }
# 装飾 (通行可)
enum { D_NONE, D_MUSHROOM, D_STUMP, D_LANTERN, D_CRYSTAL, D_FERN }

# パレットの意味づけ (16色)。描画はこの16色と、その間の
# グラデーションだけを使い、シェーダーが最寄りの色へ丸める。
enum { INK, SKY1, SKY2, SKY3, GOLD, CREAM, MTN_F, MTN_N,
		FOREST, TREE, LEAF, GRASS, EARTH, TRUNK, WATER, FLOWER }

const PALETTES: Array = [
	{
		"name": "森の昼",
		"colors": ["17301f", "2e7fc2", "6fc3df", "cdeffd", "ffd75e", "fff3d6",
				"5b8a72", "2f6b4f", "1e4d33", "2e7d4f", "6fbf5a", "a8dd6e",
				"7a5230", "4a3220", "2a9db8", "e85d75"],
	},
	{
		"name": "夕焼け",
		"colors": ["2b1a2e", "4a3a7a", "c65d7b", "ffb37a", "ffd166", "ffe8c9",
				"7a4a6b", "54304f", "33203d", "3f4a3a", "7a7a45", "b58a4e",
				"6b3f2a", "3a241f", "7a5a8c", "ff6b6b"],
	},
	{
		"name": "夜明け",
		"colors": ["1c2b3a", "35507a", "7a9cc6", "f6d8a8", "ffcf87", "fff1d6",
				"5a7a8c", "3a5f5a", "23403a", "2f6b52", "5da271", "9fc97e",
				"6b4a33", "40302a", "4a8fb0", "e87a8a"],
	},
]

const ENEMY_DEFS := {
	"kinoko": {"name": "きのこん", "hp": 7, "atk": 2, "exp": 3},
	"bee": {"name": "はち", "hp": 5, "atk": 2, "exp": 3},
	"fox": {"name": "きつね", "hp": 9, "atk": 3, "exp": 5},
	"boar": {"name": "いのしし", "hp": 14, "atk": 4, "exp": 6},
	"kodama": {"name": "こだま", "hp": 8, "atk": 3, "exp": 6},
	"boss": {"name": "大樹の守り手", "hp": 70, "atk": 6, "exp": 40},
}
const WEAPONS := {
	"wand1": {"name": "枝の杖", "bonus": 2},
	"wand2": {"name": "花の杖", "bonus": 4},
	"wand3": {"name": "水晶の杖", "bonus": 7},
}

var font: Font
var rng := RandomNumberGenerator.new()
var state := "title"  # title / play / clear / dead
var time_sec := 0.0
var play_time := 0.0
var palette_idx := 0
var dither_on := true
var shader_mat: ShaderMaterial
var test_mode := false

# マップ
var tiles: Array = []        # tiles[y][x] -> int
var decor: Dictionary = {}   # Vector2i -> int
var rooms: Array = []        # Rect2i
var floor_num := 1
var stairs_pos := Vector2i(-1, -1)
var visible_tiles: Dictionary = {} # Vector2i -> true
var explored: Dictionary = {}

# プレイヤー
var player_pos := Vector2i(5, 5)
var player_vpos := Vector2.ZERO  # 描画用 (なめらか移動)
var player_lunge := Vector2.ZERO
var player_flash := 0.0
var facing := Vector2i(0, 1)
var hp := 24
var max_hp := 24
var level := 1
var exp_pt := 0
var base_atk := 4
var weapon := ""             # WEAPONS のキー、"" は素手
var berries := 2
var turn_count := 0
var kills := 0

var enemies: Array = []  # {pos, vpos, kind, hp, maxhp, atk, exp, lunge, flash, cd, summoned}
var items: Array = []    # {pos, kind} kind: berry/herb/wand1..3
var particles: Array = []  # {pos, vel, life, max_life, color, size, grav}
var floaters: Array = []   # {pos, text, life, color}
var log_lines: Array = []
var cam := Vector2(480, 270)

var status_label: Label
var log_label: Label
var palette_label: Label
var dither_button: Button
var minimap: Node2D
var title_ui: Array = []
var clear_ui: Array = []
var dead_ui: Array = []
var play_ui: Array = []
var clear_stats_label: Label
var dead_stats_label: Label
var audio_players: Array = []
var audio_idx := 0


func _ready() -> void:
	_load_font()
	_build_dither_layer()
	_build_ui()
	_build_audio()
	_apply_palette()
	# タイトル背景用に1階を生成して全開示
	rng.seed = 20261224
	_reset_stats()
	_generate_floor()
	for y in range(MAP_H):
		for x in range(MAP_W):
			explored[Vector2i(x, y)] = true
			visible_tiles[Vector2i(x, y)] = true
	cam = Vector2(MAP_W * TILE * 0.5, MAP_H * TILE * 0.5)
	state = "title"
	_refresh_ui()
	var args := OS.get_cmdline_user_args()
	if "--selftest" in args:
		test_mode = true
		_run_selftest.call_deferred()
	elif _arg_value(args, "--shot=") != "":
		_take_screenshot.call_deferred(args)


func _arg_value(args: PackedStringArray, prefix: String) -> String:
	for arg in args:
		if arg.begins_with(prefix):
			return arg.trim_prefix(prefix)
	return ""


func _load_font() -> void:
	var f := FontFile.new()
	f.data = Marshalls.base64_to_raw(JpFont.base64())
	f.antialiasing = TextServer.FONT_ANTIALIASING_GRAY
	font = f


func hash01(n: int) -> float:
	var x := sin(float(n) * 127.1 + 311.7) * 43758.5453
	return x - floor(x)


func tile_hash(p: Vector2i, salt: int) -> float:
	return hash01(p.x * 374761 + p.y * 668265 + floor_num * 97411 + salt * 144269)


# --- ディザリング層とUI -------------------------------------------------

func _build_dither_layer() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 10
	add_child(layer)
	var rect := ColorRect.new()
	rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	shader_mat = ShaderMaterial.new()
	shader_mat.shader = DitherShader
	rect.material = shader_mat
	layer.add_child(rect)


func pal() -> PackedColorArray:
	var out := PackedColorArray()
	for hex in PALETTES[palette_idx]["colors"]:
		out.append(Color.html(hex))
	return out


func c(idx: int, alpha: float = 1.0) -> Color:
	var col: Color = pal()[idx]
	col.a = alpha
	return col


func mixc(a: int, b: int, t: float, alpha: float = 1.0) -> Color:
	var col := pal()[a].lerp(pal()[b], clampf(t, 0.0, 1.0))
	col.a = alpha
	return col


func _apply_palette() -> void:
	shader_mat.set_shader_parameter("palette", pal())
	shader_mat.set_shader_parameter("dither_enabled", dither_on)
	if palette_label:
		palette_label.text = "色: " + PALETTES[palette_idx]["name"] + " (16色)"
	if dither_button:
		dither_button.text = "網点 " + ("ON" if dither_on else "OFF")
	queue_redraw()


func _make_label(parent: Node, text: String, size: int, color: Color,
		pos: Vector2, width: float, align := HORIZONTAL_ALIGNMENT_LEFT) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_override("font", font)
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	l.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.55))
	l.add_theme_constant_override("shadow_offset_x", 2)
	l.add_theme_constant_override("shadow_offset_y", 2)
	l.position = pos
	l.size = Vector2(width, size + 14)
	l.horizontal_alignment = align
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(l)
	return l


func _style(bg: Color, radius: int) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.corner_radius_top_left = radius
	s.corner_radius_top_right = radius
	s.corner_radius_bottom_left = radius
	s.corner_radius_bottom_right = radius
	s.content_margin_left = 10
	s.content_margin_right = 10
	s.content_margin_top = 6
	s.content_margin_bottom = 6
	return s


func _make_panel(parent: Node, pos: Vector2, size: Vector2) -> Panel:
	var panel := Panel.new()
	panel.position = pos
	panel.size = size
	panel.add_theme_stylebox_override("panel", _style(Color(0.04, 0.12, 0.08, 0.62), 14))
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(panel)
	return panel


func _make_button(parent: Node, text: String, pos: Vector2, size: Vector2,
		font_size: int) -> Button:
	var b := Button.new()
	b.text = text
	b.position = pos
	b.size = size
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_override("font", font)
	b.add_theme_font_size_override("font_size", font_size)
	b.add_theme_color_override("font_color", Color.html("fff3d6"))
	b.add_theme_stylebox_override("normal", _style(Color(0.05, 0.14, 0.1, 0.62), 16))
	b.add_theme_stylebox_override("hover", _style(Color(0.1, 0.26, 0.18, 0.78), 16))
	b.add_theme_stylebox_override("pressed", _style(Color(0.85, 0.55, 0.15, 0.9), 16))
	parent.add_child(b)
	return b


func _build_ui() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 20
	add_child(layer)

	# 左上: ステータス
	play_ui.append(_make_panel(layer, Vector2(14, 12), Vector2(316, 66)))
	status_label = _make_label(layer, "", 21, Color.html("fff3d6"), Vector2(30, 18), 290)
	status_label.size = Vector2(290, 58)
	play_ui.append(status_label)

	# 上中央: ログ
	play_ui.append(_make_panel(layer, Vector2(342, 12), Vector2(336, 66)))
	log_label = _make_label(layer, "", 16, Color(1, 1, 1, 0.95), Vector2(356, 18), 310)
	log_label.size = Vector2(310, 58)
	play_ui.append(log_label)

	# 右上: パレット名と切替ボタン
	_make_panel(layer, Vector2(692, 12), Vector2(254, 44))
	palette_label = _make_label(layer, "", 21, Color.html("fff3d6"),
			Vector2(692, 20), 254, HORIZONTAL_ALIGNMENT_CENTER)
	var pal_btn := _make_button(layer, "色かえ (P)", Vector2(692, 62), Vector2(122, 38), 18)
	pal_btn.pressed.connect(cycle_palette)
	dither_button = _make_button(layer, "網点 ON", Vector2(824, 62), Vector2(122, 38), 18)
	dither_button.pressed.connect(toggle_dither)

	# ミニマップ (右上ボタン下)
	minimap = Node2D.new()
	minimap.set_script(MinimapScript)
	minimap.position = Vector2(800, 108)
	minimap.set("game", self)
	layer.add_child(minimap)
	play_ui.append(minimap)

	# 下中央: 操作ヒント
	var hint := _make_label(layer,
			"WASD/矢印 移動・攻撃　Space 待機　Q 回復　P 色かえ　F 網点　R やり直し",
			16, Color(1, 1, 1, 0.92), Vector2(215, 508), 530, HORIZONTAL_ALIGNMENT_CENTER)
	play_ui.append(hint)

	# スマホ用十字ボタン + 待機 (左下)
	var bs := Vector2(56, 56)
	var up_btn := _make_button(layer, "↑", Vector2(74, 352), bs, 30)
	var left_btn := _make_button(layer, "←", Vector2(14, 412), bs, 30)
	var wait_btn := _make_button(layer, "待", Vector2(74, 412), bs, 24)
	var right_btn := _make_button(layer, "→", Vector2(134, 412), bs, 30)
	var down_btn := _make_button(layer, "↓", Vector2(74, 472), bs, 30)
	up_btn.pressed.connect(func() -> void: try_move(Vector2i(0, -1)))
	left_btn.pressed.connect(func() -> void: try_move(Vector2i(-1, 0)))
	right_btn.pressed.connect(func() -> void: try_move(Vector2i(1, 0)))
	down_btn.pressed.connect(func() -> void: try_move(Vector2i(0, 1)))
	wait_btn.pressed.connect(wait_turn)
	play_ui.append_array([up_btn, left_btn, wait_btn, right_btn, down_btn])

	# 回復ボタン (右下)
	var heal_btn := _make_button(layer, "回復 Q", Vector2(846, 462), Vector2(100, 56), 22)
	heal_btn.pressed.connect(use_heal)
	play_ui.append(heal_btn)

	# タイトル
	var dim := ColorRect.new()
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	dim.color = Color(0.03, 0.1, 0.07, 0.36)
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(dim)
	title_ui.append(dim)
	title_ui.append(_make_label(layer, "森のしずく", 76, Color.html("fff3d6"),
			Vector2(80, 78), 800, HORIZONTAL_ALIGNMENT_CENTER))
	title_ui.append(_make_label(layer, "〜 ディザリングの森 〜", 34, Color.html("ffd75e"),
			Vector2(80, 174), 800, HORIZONTAL_ALIGNMENT_CENTER))
	title_ui.append(_make_label(layer,
			"上から見るターン制ローグライク。16色と網点で描く森を10階まで降り、\n大樹の守り手を倒そう。倒れたら最初から。光る泉が次の階への入口です。",
			21, Color.WHITE, Vector2(110, 238), 740, HORIZONTAL_ALIGNMENT_CENTER))
	var start_btn := _make_button(layer, "森へ入る", Vector2(380, 332), Vector2(200, 60), 28)
	start_btn.pressed.connect(func() -> void: start_game())
	title_ui.append(start_btn)
	title_ui.append(_make_label(layer,
			"WASD/矢印: 移動・ぶつかって攻撃　Space: 待機　Q: 回復　P: 色かえ　F: 網点",
			17, Color(1, 1, 1, 0.92), Vector2(130, 424), 700, HORIZONTAL_ALIGNMENT_CENTER))

	# クリア
	var dim2 := ColorRect.new()
	dim2.set_anchors_preset(Control.PRESET_FULL_RECT)
	dim2.color = Color(0.03, 0.1, 0.07, 0.4)
	dim2.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(dim2)
	clear_ui.append(dim2)
	clear_ui.append(_make_label(layer, "クリア！", 68, Color.html("ffd75e"),
			Vector2(80, 110), 800, HORIZONTAL_ALIGNMENT_CENTER))
	clear_ui.append(_make_label(layer, "大樹の守り手が静かに眠り、森に光が戻りました。",
			24, Color.WHITE, Vector2(130, 204), 700, HORIZONTAL_ALIGNMENT_CENTER))
	clear_stats_label = _make_label(layer, "", 23, Color.html("fff3d6"),
			Vector2(130, 252), 700, HORIZONTAL_ALIGNMENT_CENTER)
	clear_ui.append(clear_stats_label)
	var again_btn := _make_button(layer, "もう一度 (R)", Vector2(370, 322), Vector2(220, 58), 26)
	again_btn.pressed.connect(func() -> void: start_game())
	clear_ui.append(again_btn)

	# 死亡 (パーマデス)
	var dim3 := ColorRect.new()
	dim3.set_anchors_preset(Control.PRESET_FULL_RECT)
	dim3.color = Color(0.05, 0.03, 0.08, 0.5)
	dim3.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(dim3)
	dead_ui.append(dim3)
	dead_ui.append(_make_label(layer, "倒れてしまった…", 60, Color.html("e85d75"),
			Vector2(80, 110), 800, HORIZONTAL_ALIGNMENT_CENTER))
	dead_ui.append(_make_label(layer, "森はまた姿を変えます。最初から挑戦しよう。",
			24, Color.WHITE, Vector2(130, 204), 700, HORIZONTAL_ALIGNMENT_CENTER))
	dead_stats_label = _make_label(layer, "", 23, Color.html("fff3d6"),
			Vector2(130, 252), 700, HORIZONTAL_ALIGNMENT_CENTER)
	dead_ui.append(dead_stats_label)
	var retry_btn := _make_button(layer, "最初から (R)", Vector2(370, 322), Vector2(220, 58), 26)
	retry_btn.pressed.connect(func() -> void: start_game())
	dead_ui.append(retry_btn)


func _refresh_ui() -> void:
	for n in title_ui:
		n.visible = state == "title"
	for n in clear_ui:
		n.visible = state == "clear"
	for n in dead_ui:
		n.visible = state == "dead"
	for n in play_ui:
		n.visible = state == "play"
	var weapon_name := "素手"
	if weapon != "":
		weapon_name = WEAPONS[weapon]["name"]
	status_label.text = "%d階  Lv%d   HP %d/%d\n攻撃 %d  木の実×%d  %s" % [
			floor_num, level, maxi(0, hp), max_hp, atk_total(), berries, weapon_name]
	log_label.text = "\n".join(log_lines.slice(maxi(0, log_lines.size() - 2)))
	if minimap:
		minimap.queue_redraw()


func add_log(msg: String) -> void:
	log_lines.append(msg)
	if log_lines.size() > 6:
		log_lines.pop_front()


# --- 音 (コード生成) ----------------------------------------------------

func _build_audio() -> void:
	for i in range(5):
		var p := AudioStreamPlayer.new()
		add_child(p)
		audio_players.append(p)


func _tone(notes: Array, note_dur: float, volume: float) -> AudioStreamWAV:
	var rate := 22050
	var total := int(rate * note_dur * notes.size())
	var data := PackedByteArray()
	data.resize(total)
	for i in range(total):
		var idx := mini(notes.size() - 1, int(i / (rate * note_dur)))
		var freq: float = notes[idx]
		var t := float(i) / rate
		var local := fmod(t, note_dur) / note_dur
		var env := sin(local * PI)
		var v := sin(TAU * freq * t) * env * volume
		data[i] = int(clampf(128.0 + v * 110.0, 0.0, 255.0))
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_8_BITS
	wav.mix_rate = rate
	wav.data = data
	return wav


func _play(notes: Array, note_dur: float, volume: float = 0.7) -> void:
	if test_mode:
		return
	var p: AudioStreamPlayer = audio_players[audio_idx]
	audio_idx = (audio_idx + 1) % audio_players.size()
	p.stream = _tone(notes, note_dur, volume)
	p.play()


# --- ゲーム進行 ---------------------------------------------------------

func _reset_stats() -> void:
	floor_num = 1
	hp = 24
	max_hp = 24
	level = 1
	exp_pt = 0
	base_atk = 4
	weapon = ""
	berries = 2
	turn_count = 0
	kills = 0
	play_time = 0.0
	log_lines.clear()


func start_game(seed_value: int = 0) -> void:
	if seed_value != 0:
		rng.seed = seed_value
	else:
		rng.randomize()
	_reset_stats()
	_generate_floor()
	state = "play"
	add_log("森の1階。光る泉を探して降りよう。")
	_refresh_ui()
	_play([523.0, 659.0, 784.0], 0.11, 0.55)
	queue_redraw()


func atk_total() -> int:
	var bonus := 0
	if weapon != "":
		bonus = int(WEAPONS[weapon]["bonus"])
	return base_atk + bonus


func exp_next() -> int:
	return 8 + (level - 1) * 7


func cycle_palette() -> void:
	palette_idx = (palette_idx + 1) % PALETTES.size()
	_apply_palette()
	_play([740.0, 988.0], 0.07, 0.45)


func toggle_dither() -> void:
	dither_on = not dither_on
	_apply_palette()
	_play([988.0, 740.0], 0.07, 0.45)


func _input(event: InputEvent) -> void:
	if event is InputEventKey:
		var k := event as InputEventKey
		if not k.pressed:
			return
		# 移動キーは押しっぱなし (echo) でも進める
		if state == "play":
			match k.keycode:
				KEY_W, KEY_UP:
					try_move(Vector2i(0, -1))
					return
				KEY_S, KEY_DOWN:
					try_move(Vector2i(0, 1))
					return
				KEY_A, KEY_LEFT:
					try_move(Vector2i(-1, 0))
					return
				KEY_D, KEY_RIGHT:
					try_move(Vector2i(1, 0))
					return
		if k.echo:
			return
		match k.keycode:
			KEY_P:
				cycle_palette()
			KEY_F, KEY_TAB:
				toggle_dither()
			KEY_R:
				if state != "title":
					start_game()
			KEY_Q:
				use_heal()
			KEY_SPACE:
				if state == "play":
					wait_turn()
				elif state == "title" or state == "clear" or state == "dead":
					start_game()
			KEY_ENTER, KEY_KP_ENTER:
				if state == "title" or state == "clear" or state == "dead":
					start_game()


# --- マップ生成 ---------------------------------------------------------

func in_map(p: Vector2i) -> bool:
	return p.x >= 0 and p.y >= 0 and p.x < MAP_W and p.y < MAP_H


func tile_at(p: Vector2i) -> int:
	if not in_map(p):
		return T_TREE
	return int(tiles[p.y][p.x])


func set_tile(p: Vector2i, t: int) -> void:
	if in_map(p):
		tiles[p.y][p.x] = t


func is_wall(p: Vector2i) -> bool:
	var t := tile_at(p)
	return t == T_TREE or t == T_ROCK


func is_walkable(p: Vector2i) -> bool:
	var t := tile_at(p)
	return t == T_GRASS or t == T_PATH or t == T_FLOWER or t == T_TALL or t == T_STAIRS


func enemy_at(p: Vector2i) -> Dictionary:
	for e in enemies:
		if e["pos"] == p:
			return e
	return {}


func _generate_floor() -> void:
	for attempt in range(40):
		if _generate_floor_once():
			break
	player_vpos = tile_center(player_pos)
	cam = _clamp_cam(player_vpos)
	_compute_fov()
	_refresh_ui()
	queue_redraw()


func _generate_floor_once() -> bool:
	tiles.clear()
	decor.clear()
	rooms.clear()
	enemies.clear()
	items.clear()
	particles.clear()
	floaters.clear()
	explored.clear()
	visible_tiles.clear()
	stairs_pos = Vector2i(-1, -1)
	for y in range(MAP_H):
		var row: Array = []
		for x in range(MAP_W):
			# 壁は木が主、深い階ほど岩が増える
			var rock_chance := 0.10 + float(floor_num) * 0.02
			row.append(T_ROCK if rng.randf() < rock_chance else T_TREE)
		tiles.append(row)

	# 空き地 (部屋) を置く
	var tries := 0
	while rooms.size() < 9 and tries < 300:
		tries += 1
		var w := rng.randi_range(5, 9)
		var h := rng.randi_range(4, 7)
		var x := rng.randi_range(1, MAP_W - w - 1)
		var y := rng.randi_range(1, MAP_H - h - 1)
		var r := Rect2i(x, y, w, h)
		var overlap := false
		for other in rooms:
			if r.grow(1).intersects(other):
				overlap = true
				break
		if overlap:
			continue
		rooms.append(r)
	if rooms.size() < 5:
		return false
	for r in rooms:
		for y in range(r.position.y, r.position.y + r.size.y):
			for x in range(r.position.x, r.position.x + r.size.x):
				var p := Vector2i(x, y)
				var v := rng.randf()
				if v < 0.13:
					set_tile(p, T_FLOWER)
				elif v < 0.24:
					set_tile(p, T_TALL)
				else:
					set_tile(p, T_GRASS)
	# 小道 (通路) で部屋をつなぐ
	for i in range(1, rooms.size()):
		var a: Vector2i = rooms[i - 1].get_center()
		var b: Vector2i = rooms[i].get_center()
		_carve_path(a, b)
	# 余分な近道を少し
	if rooms.size() > 4:
		_carve_path(rooms[0].get_center(), rooms[rooms.size() - 1].get_center())

	# 池: 部屋の中に水たまり (通行不可)。泉/開始地点とは離す
	var pond_count := rng.randi_range(1, 3)
	for i in range(pond_count):
		var r: Rect2i = rooms[rng.randi_range(0, rooms.size() - 1)]
		var cx := rng.randi_range(r.position.x + 1, r.position.x + r.size.x - 2)
		var cy := rng.randi_range(r.position.y + 1, r.position.y + r.size.y - 2)
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				if abs(dx) + abs(dy) <= 1 or rng.randf() < 0.4:
					var p := Vector2i(cx + dx, cy + dy)
					if r.has_point(p):
						set_tile(p, T_WATER)

	# 開始地点は最初の部屋、泉/ボスは一番遠い部屋
	player_pos = rooms[0].get_center()
	set_tile(player_pos, T_GRASS)
	var far_room: Rect2i = rooms[0]
	var far_dist := -1.0
	for r in rooms:
		var d := Vector2(r.get_center() - player_pos).length()
		if d > far_dist:
			far_dist = d
			far_room = r
	if floor_num < MAX_FLOOR:
		stairs_pos = far_room.get_center()
		set_tile(stairs_pos, T_STAIRS)

	# 装飾
	for y in range(MAP_H):
		for x in range(MAP_W):
			var p := Vector2i(x, y)
			if not is_walkable(p) or p == player_pos or p == stairs_pos:
				continue
			var v := rng.randf()
			if v < 0.030:
				decor[p] = D_MUSHROOM
			elif v < 0.048:
				decor[p] = D_STUMP
			elif v < 0.058:
				decor[p] = D_LANTERN
			elif v < 0.068:
				decor[p] = D_CRYSTAL
			elif v < 0.105:
				decor[p] = D_FERN

	# アイテム: 木の実/薬草と、ときどき杖
	var item_count := rng.randi_range(2, 4)
	for i in range(item_count):
		var p := _random_floor_tile(4)
		if p.x >= 0:
			items.append({"pos": p, "kind": "berry" if rng.randf() < 0.7 else "herb"})
	if floor_num >= 2 and rng.randf() < 0.55:
		var p := _random_floor_tile(6)
		if p.x >= 0:
			var kind := "wand1"
			if floor_num >= 7:
				kind = "wand3"
			elif floor_num >= 4:
				kind = "wand2"
			items.append({"pos": p, "kind": kind})

	# 敵
	var count := 4 + floor_num
	if floor_num == MAX_FLOOR:
		count = 5
		var boss_pos := far_room.get_center()
		set_tile(boss_pos, T_GRASS)
		enemies.append(_make_enemy("boss", boss_pos))
	for i in range(count):
		var p := _random_floor_tile(7)
		if p.x < 0:
			continue
		enemies.append(_make_enemy(_pick_enemy_kind(), p))

	# 到達可能性チェック (泉 or ボスまで歩けること)
	var goal := stairs_pos
	if floor_num == MAX_FLOOR:
		goal = far_room.get_center()
	var dist := _bfs_distances(player_pos)
	if not dist.has(goal):
		return false
	return true


func _carve_path(a: Vector2i, b: Vector2i) -> void:
	var p := a
	var guard := 0
	while p != b and guard < 300:
		guard += 1
		if tile_at(p) == T_TREE or tile_at(p) == T_ROCK:
			set_tile(p, T_PATH)
		elif rng.randf() < 0.16 and tile_at(p) == T_GRASS:
			set_tile(p, T_PATH)
		# 道幅をときどき2マスに
		if rng.randf() < 0.18:
			var side := p + Vector2i(0, 1)
			if is_wall(side):
				set_tile(side, T_PATH)
		if p.x != b.x and (p.y == b.y or rng.randf() < 0.55):
			p.x += signi(b.x - p.x)
		elif p.y != b.y:
			p.y += signi(b.y - p.y)
	if is_wall(b):
		set_tile(b, T_PATH)


func signi(v: int) -> int:
	if v > 0:
		return 1
	if v < 0:
		return -1
	return 0


func _random_floor_tile(min_dist: int) -> Vector2i:
	for i in range(200):
		var p := Vector2i(rng.randi_range(1, MAP_W - 2), rng.randi_range(1, MAP_H - 2))
		if not is_walkable(p) or p == player_pos or p == stairs_pos:
			continue
		if absi(p.x - player_pos.x) + absi(p.y - player_pos.y) < min_dist:
			continue
		if not enemy_at(p).is_empty():
			continue
		var taken := false
		for it in items:
			if it["pos"] == p:
				taken = true
		if taken:
			continue
		return p
	return Vector2i(-1, -1)


func _pick_enemy_kind() -> String:
	var pool: Array = ["kinoko", "kinoko", "bee"]
	if floor_num >= 2:
		pool.append("fox")
	if floor_num >= 3:
		pool.append("boar")
	if floor_num >= 5:
		pool.append("kodama")
		pool.append("bee")
	if floor_num >= 7:
		pool.append("boar")
		pool.append("fox")
	return pool[rng.randi_range(0, pool.size() - 1)]


func _make_enemy(kind: String, pos: Vector2i) -> Dictionary:
	var def: Dictionary = ENEMY_DEFS[kind]
	var scale_hp := 1.0 + float(floor_num - 1) * 0.16
	var ehp := int(round(float(def["hp"]) * (1.0 if kind == "boss" else scale_hp)))
	return {
		"pos": pos,
		"vpos": tile_center(pos),
		"kind": kind,
		"hp": ehp,
		"maxhp": ehp,
		"atk": int(def["atk"]) + (floor_num - 1) / 3,
		"exp": int(def["exp"]),
		"lunge": Vector2.ZERO,
		"flash": 0.0,
		"cd": rng.randi_range(0, 2),
		"summoned": false,
		"seed": rng.randi_range(0, 100000),
	}


func tile_center(p: Vector2i) -> Vector2:
	return Vector2((float(p.x) + 0.5) * TILE, (float(p.y) + 0.5) * TILE)


func _bfs_distances(from: Vector2i) -> Dictionary:
	var dist: Dictionary = {from: 0}
	var queue: Array = [from]
	var head := 0
	while head < queue.size():
		var p: Vector2i = queue[head]
		head += 1
		for dir in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
			var n: Vector2i = p + dir
			if dist.has(n) or not is_walkable(n):
				continue
			dist[n] = int(dist[p]) + 1
			queue.append(n)
	return dist


# --- 視界 (FOV) ----------------------------------------------------------

func _compute_fov() -> void:
	visible_tiles.clear()
	for dy in range(-FOV_R, FOV_R + 1):
		for dx in range(-FOV_R, FOV_R + 1):
			if dx * dx + dy * dy > FOV_R * FOV_R + FOV_R:
				continue
			var p := player_pos + Vector2i(dx, dy)
			if not in_map(p):
				continue
			if _los(player_pos, p):
				visible_tiles[p] = true
				explored[p] = true


func _los(a: Vector2i, b: Vector2i) -> bool:
	var steps := maxi(absi(b.x - a.x), absi(b.y - a.y))
	if steps == 0:
		return true
	for i in range(1, steps):
		var t := float(i) / float(steps)
		var p := Vector2i(roundi(lerpf(float(a.x), float(b.x), t)),
				roundi(lerpf(float(a.y), float(b.y), t)))
		if is_wall(p):
			return false
	return true


# --- ターン処理 ----------------------------------------------------------

func try_move(dir: Vector2i) -> void:
	if state != "play":
		return
	facing = dir
	var target := player_pos + dir
	var e := enemy_at(target)
	if not e.is_empty():
		_attack_enemy(e, dir)
		_end_turn()
		return
	if is_walkable(target):
		player_pos = target
		_play([330.0], 0.05, 0.25)
		_pickup_check()
		if state != "play":
			return
		if target == stairs_pos and floor_num < MAX_FLOOR:
			_next_floor()
			return
		_end_turn()
	else:
		_play([180.0], 0.06, 0.3)
		queue_redraw()


func wait_turn() -> void:
	if state != "play":
		return
	add_log("その場で様子を見た。")
	_end_turn()


func use_heal() -> void:
	if state != "play":
		return
	if berries <= 0:
		add_log("木の実を持っていない。")
		_refresh_ui()
		return
	if hp >= max_hp:
		add_log("HPは満タンだ。")
		_refresh_ui()
		return
	berries -= 1
	var heal := mini(9, max_hp - hp)
	hp += heal
	add_log("木の実を食べて HPが %d 回復した。" % heal)
	_spawn_particles(player_vpos, c(LEAF), 12, 60.0)
	_add_floater(player_vpos + Vector2(0, -26), "+%d" % heal, c(GRASS))
	_play([659.0, 880.0], 0.1, 0.5)
	_end_turn()


func _pickup_check() -> void:
	for i in range(items.size() - 1, -1, -1):
		var it: Dictionary = items[i]
		if it["pos"] != player_pos:
			continue
		items.remove_at(i)
		match String(it["kind"]):
			"berry":
				berries += 1
				add_log("木の実を拾った。(Qで回復)")
				_play([880.0, 1174.0], 0.08, 0.5)
			"herb":
				var heal := mini(6, max_hp - hp)
				hp += heal
				add_log("薬草を食べて HPが %d 回復した。" % heal)
				_play([659.0, 880.0], 0.1, 0.5)
			_:
				var kind := String(it["kind"])
				var new_bonus := int(WEAPONS[kind]["bonus"])
				var old_bonus := 0
				if weapon != "":
					old_bonus = int(WEAPONS[weapon]["bonus"])
				if new_bonus > old_bonus:
					weapon = kind
					add_log("%s を手に入れた！ 攻撃+%d" % [WEAPONS[kind]["name"], new_bonus])
				else:
					berries += 1
					add_log("%s は今の杖より弱いので、木の実と交換した。" % WEAPONS[kind]["name"])
				_play([784.0, 988.0, 1318.0], 0.09, 0.55)
		_spawn_particles(player_vpos, c(GOLD), 10, 55.0)


func _next_floor() -> void:
	floor_num += 1
	hp = mini(max_hp, hp + 2)
	_generate_floor()
	if floor_num == MAX_FLOOR:
		add_log("最深部… 大樹の守り手が待っている！")
		_play([196.0, 262.0, 392.0], 0.16, 0.6)
	else:
		add_log("%d階に降りた。泉の水で少し回復した。" % floor_num)
		_play([523.0, 784.0, 1046.0], 0.12, 0.55)
	_refresh_ui()


func _attack_enemy(e: Dictionary, dir: Vector2i) -> void:
	player_lunge = Vector2(dir) * 10.0
	var crit := rng.randf() < 0.12
	var dmg := atk_total() + rng.randi_range(0, 2)
	if crit:
		dmg = int(round(float(dmg) * 1.6))
	e["hp"] = int(e["hp"]) - dmg
	e["flash"] = 1.0
	e["lunge"] = Vector2(dir) * 7.0
	var ename := String(ENEMY_DEFS[e["kind"]]["name"])
	_add_floater(e["vpos"] + Vector2(0, -26), str(dmg), c(GOLD) if crit else Color.WHITE)
	_spawn_particles(e["vpos"], c(FLOWER), 8, 70.0)
	if crit:
		add_log("会心の一撃！ %sに %d ダメージ。" % [ename, dmg])
		_play([988.0, 1318.0], 0.08, 0.6)
	else:
		add_log("%sに %d ダメージ。" % [ename, dmg])
		_play([440.0, 330.0], 0.07, 0.5)
	if int(e["hp"]) <= 0:
		_kill_enemy(e)
	elif e["kind"] == "boss" and not bool(e["summoned"]) \
			and int(e["hp"]) <= int(e["maxhp"]) / 2:
		e["summoned"] = true
		add_log("守り手が仲間を呼んだ！")
		for dir2 in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
			var p: Vector2i = e["pos"] + dir2
			if is_walkable(p) and enemy_at(p).is_empty() and p != player_pos:
				enemies.append(_make_enemy("kinoko", p))
		_play([262.0, 196.0], 0.14, 0.6)


func _kill_enemy(e: Dictionary) -> void:
	var ename := String(ENEMY_DEFS[e["kind"]]["name"])
	enemies.erase(e)
	kills += 1
	_spawn_particles(e["vpos"], c(LEAF), 16, 85.0)
	_spawn_particles(e["vpos"], c(GOLD), 8, 60.0)
	add_log("%sを倒した！ 経験値+%d" % [ename, int(e["exp"])])
	_play([659.0, 988.0], 0.09, 0.5)
	if e["kind"] == "boss":
		_on_clear()
		return
	# ドロップ
	if rng.randf() < 0.22:
		items.append({"pos": e["pos"], "kind": "berry"})
		add_log("木の実を落とした。")
	exp_pt += int(e["exp"])
	while exp_pt >= exp_next():
		exp_pt -= exp_next()
		level += 1
		max_hp += 3
		base_atk += 1
		hp = mini(max_hp, hp + 7)
		add_log("レベル%dになった！ HPと攻撃が上がった。" % level)
		_add_floater(player_vpos + Vector2(0, -34), "Lv UP!", c(GOLD))
		_spawn_particles(player_vpos, c(GOLD), 20, 90.0)
		_play([523.0, 659.0, 784.0, 1046.0], 0.11, 0.6)


func _damage_player(raw: int, source: String) -> void:
	if state != "play":
		return
	var dmg := maxi(1, raw + rng.randi_range(-1, 1))
	hp -= dmg
	player_flash = 1.0
	_add_floater(player_vpos + Vector2(0, -28), "-%d" % dmg, c(FLOWER))
	_spawn_particles(player_vpos, c(FLOWER), 8, 70.0)
	add_log("%sの攻撃！ %d ダメージ。" % [source, dmg])
	_play([220.0, 165.0], 0.1, 0.55)
	if hp <= 0:
		hp = 0
		state = "dead"
		dead_stats_label.text = "%d階で倒れた　Lv%d　倒した敵 %d体　%dターン" % [
				floor_num, level, kills, turn_count]
		_play([392.0, 330.0, 262.0, 196.0], 0.2, 0.6)
		_refresh_ui()


func _on_clear() -> void:
	state = "clear"
	clear_stats_label.text = "Lv%d　倒した敵 %d体　%dターン　%d分%02d秒" % [
			level, kills, turn_count, int(play_time) / 60, int(play_time) % 60]
	for i in range(60):
		_spawn_particles(player_vpos + Vector2(rng.randf_range(-160, 160), rng.randf_range(-140, -20)),
				c(GOLD) if i % 2 == 0 else c(FLOWER), 1, 30.0)
	_play([523.0, 659.0, 784.0, 1046.0, 1318.0], 0.14, 0.65)
	_refresh_ui()


func _end_turn() -> void:
	if state != "play":
		_refresh_ui()
		return
	turn_count += 1
	var dist := _bfs_distances(player_pos)
	# 敵を行動させる (途中で増えた敵は次ターンから)
	var acting := enemies.duplicate()
	for e in acting:
		if state != "play":
			break
		if not enemies.has(e):
			continue
		_enemy_act(e, dist)
	_compute_fov()
	_refresh_ui()
	queue_redraw()


func _enemy_act(e: Dictionary, dist: Dictionary) -> void:
	var pos: Vector2i = e["pos"]
	var manhattan := absi(pos.x - player_pos.x) + absi(pos.y - player_pos.y)
	var kind := String(e["kind"])
	e["cd"] = int(e["cd"]) + 1
	if manhattan > 10 and kind != "boss":
		return  # 遠くの敵は動かない
	var ename := String(ENEMY_DEFS[kind]["name"])

	# 隣接したら攻撃 (きつねは逃げを優先)
	if manhattan == 1 and kind != "fox":
		e["lunge"] = Vector2(player_pos - pos) * 9.0
		_damage_player(int(e["atk"]), ename)
		return

	match kind:
		"kinoko":
			# 遅い: 2ターンに1回だけ動く
			if int(e["cd"]) % 2 == 0:
				_step_toward(e, dist)
		"bee":
			# 速い: 2マス動く。途中で隣接したら刺す
			for step in range(2):
				if absi(e["pos"].x - player_pos.x) + absi(e["pos"].y - player_pos.y) == 1:
					e["lunge"] = Vector2(player_pos - e["pos"]) * 9.0
					_damage_player(int(e["atk"]), ename)
					return
				if rng.randf() < 0.3:
					_step_random(e)
				else:
					_step_toward(e, dist)
		"fox":
			# 距離を保ち、離れたら木の実(?)を投げる
			if manhattan <= 2:
				_step_away(e, dist)
			elif manhattan <= 4 and _los(pos, player_pos) and int(e["cd"]) % 2 == 0:
				e["lunge"] = Vector2(player_pos - pos).normalized() * 8.0
				_spawn_particles(player_vpos, c(EARTH), 6, 60.0)
				_damage_player(int(e["atk"]), ename + "の投げ木の実")
			else:
				_step_toward(e, dist)
		"boar":
			# 同じ行/列で近ければ突進
			var aligned := pos.x == player_pos.x or pos.y == player_pos.y
			if aligned and manhattan >= 2 and manhattan <= 4 and _los(pos, player_pos):
				_step_toward(e, dist)
				if absi(e["pos"].x - player_pos.x) + absi(e["pos"].y - player_pos.y) == 1:
					e["lunge"] = Vector2(player_pos - e["pos"]) * 10.0
					_damage_player(int(e["atk"]) + 1, ename + "の突進")
				else:
					_step_toward(e, dist)
			else:
				_step_toward(e, dist)
		"kodama":
			# ときどき近くへふっと現れる
			if manhattan >= 5 and rng.randf() < 0.3:
				var spots: Array = []
				for dy in range(-2, 3):
					for dx in range(-2, 3):
						var p := player_pos + Vector2i(dx, dy)
						if is_walkable(p) and enemy_at(p).is_empty() and p != player_pos:
							spots.append(p)
				if not spots.is_empty():
					_spawn_particles(e["vpos"], c(SKY3), 10, 50.0)
					e["pos"] = spots[rng.randi_range(0, spots.size() - 1)]
					e["vpos"] = tile_center(e["pos"])
					_spawn_particles(e["vpos"], c(SKY3), 10, 50.0)
					add_log("こだまがふっと現れた！")
					return
			_step_toward(e, dist)
		"boss":
			if manhattan <= 3 and int(e["cd"]) % 3 == 0:
				e["lunge"] = Vector2(player_pos - pos).normalized() * 8.0
				_spawn_particles(player_vpos, c(TREE), 12, 80.0)
				_damage_player(int(e["atk"]) - 1, ename + "の根っこ")
			else:
				_step_toward(e, dist)


func _step_toward(e: Dictionary, dist: Dictionary) -> void:
	var pos: Vector2i = e["pos"]
	var best: Array = []
	var best_d := 999999
	for dir in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
		var n: Vector2i = pos + dir
		if not is_walkable(n) or n == player_pos or not enemy_at(n).is_empty():
			continue
		var d := int(dist.get(n, 999999))
		if d < best_d:
			best_d = d
			best = [n]
		elif d == best_d:
			best.append(n)
	if not best.is_empty():
		e["pos"] = best[rng.randi_range(0, best.size() - 1)]


func _step_away(e: Dictionary, dist: Dictionary) -> void:
	var pos: Vector2i = e["pos"]
	var best: Array = []
	var best_d := -1
	for dir in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
		var n: Vector2i = pos + dir
		if not is_walkable(n) or n == player_pos or not enemy_at(n).is_empty():
			continue
		var d := int(dist.get(n, 0))
		if d > best_d:
			best_d = d
			best = [n]
		elif d == best_d:
			best.append(n)
	if not best.is_empty():
		e["pos"] = best[rng.randi_range(0, best.size() - 1)]


func _step_random(e: Dictionary) -> void:
	var dirs := [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
	dirs.shuffle()
	for dir in dirs:
		var n: Vector2i = e["pos"] + dir
		if is_walkable(n) and n != player_pos and enemy_at(n).is_empty():
			e["pos"] = n
			return


# --- 演出 ---------------------------------------------------------------

func _spawn_particles(pos: Vector2, color: Color, count: int, speed: float) -> void:
	for i in range(count):
		var ang := rng.randf() * TAU
		var sp := speed * rng.randf_range(0.3, 1.0)
		particles.append({
			"pos": pos,
			"vel": Vector2(cos(ang), sin(ang)) * sp + Vector2(0, -30),
			"life": 0.0,
			"max_life": rng.randf_range(0.4, 0.9),
			"color": color,
			"size": rng.randf_range(2.0, 4.5),
			"grav": 130.0,
		})


func _add_floater(pos: Vector2, text: String, color: Color) -> void:
	floaters.append({"pos": pos, "text": text, "life": 0.0, "color": color})


func _process(delta: float) -> void:
	time_sec += delta
	if state == "play":
		play_time += delta
	# なめらか移動
	var target := tile_center(player_pos)
	player_vpos = player_vpos.lerp(target, minf(1.0, delta * 14.0))
	player_lunge = player_lunge.lerp(Vector2.ZERO, minf(1.0, delta * 10.0))
	player_flash = maxf(0.0, player_flash - delta * 4.0)
	for e in enemies:
		e["vpos"] = (e["vpos"] as Vector2).lerp(tile_center(e["pos"]), minf(1.0, delta * 10.0))
		e["lunge"] = (e["lunge"] as Vector2).lerp(Vector2.ZERO, minf(1.0, delta * 10.0))
		e["flash"] = maxf(0.0, float(e["flash"]) - delta * 4.0)
	# カメラ
	if state == "title":
		var center := Vector2(MAP_W * TILE * 0.5, MAP_H * TILE * 0.5)
		cam = _clamp_cam(center + Vector2(sin(time_sec * 0.11) * 190.0, cos(time_sec * 0.09) * 90.0))
	else:
		cam = _clamp_cam(cam.lerp(player_vpos, minf(1.0, delta * 8.0)))
	# パーティクル
	for i in range(particles.size() - 1, -1, -1):
		var p: Dictionary = particles[i]
		p["life"] = float(p["life"]) + delta
		if float(p["life"]) >= float(p["max_life"]):
			particles.remove_at(i)
			continue
		p["vel"] = (p["vel"] as Vector2) + Vector2(0, float(p["grav"])) * delta
		p["pos"] = (p["pos"] as Vector2) + (p["vel"] as Vector2) * delta
	for i in range(floaters.size() - 1, -1, -1):
		var f: Dictionary = floaters[i]
		f["life"] = float(f["life"]) + delta
		f["pos"] = (f["pos"] as Vector2) + Vector2(0, -34) * delta
		if float(f["life"]) > 0.9:
			floaters.remove_at(i)
	# 蛍のような光の粒
	if rng.randf() < delta * 2.2:
		var pos := cam + Vector2(rng.randf_range(-430, 430), rng.randf_range(-240, 240))
		particles.append({
			"pos": pos,
			"vel": Vector2(rng.randf_range(-14, 14), rng.randf_range(-20, -6)),
			"life": 0.0,
			"max_life": rng.randf_range(1.6, 3.0),
			"color": c(GOLD, 0.8),
			"size": rng.randf_range(1.6, 3.0),
			"grav": -6.0,
		})
	queue_redraw()


# --- 描画 ---------------------------------------------------------------

func _clamp_cam(p: Vector2) -> Vector2:
	return Vector2(
		clampf(p.x, VIEW_W * 0.5, MAP_W * TILE - VIEW_W * 0.5),
		clampf(p.y, VIEW_H * 0.5, MAP_H * TILE - VIEW_H * 0.5))


func _offset() -> Vector2:
	return Vector2(VIEW_W, VIEW_H) * 0.5 - cam


func _circle(pos: Vector2, r: float, col: Color) -> void:
	draw_circle(pos, r, col)


func _ellipse(pos: Vector2, rx: float, ry: float, col: Color) -> void:
	var pts := PackedVector2Array()
	for i in range(20):
		var a := TAU * float(i) / 20.0
		pts.append(pos + Vector2(cos(a) * rx, sin(a) * ry))
	draw_colored_polygon(pts, col)


func _poly(pts: Array, col: Color) -> void:
	var packed := PackedVector2Array()
	for p in pts:
		packed.append(p)
	draw_colored_polygon(packed, col)


func _line(a: Vector2, b: Vector2, col: Color, w: float = 2.0) -> void:
	draw_line(a, b, col, w, true)


func _draw() -> void:
	draw_rect(Rect2(0, 0, VIEW_W, VIEW_H), c(INK))
	if tiles.is_empty():
		return
	var off := _offset()
	var x0 := clampi(int((cam.x - VIEW_W * 0.5) / TILE) - 1, 0, MAP_W - 1)
	var x1 := clampi(int((cam.x + VIEW_W * 0.5) / TILE) + 1, 0, MAP_W - 1)
	var y0 := clampi(int((cam.y - VIEW_H * 0.5) / TILE) - 1, 0, MAP_H - 1)
	var y1 := clampi(int((cam.y + VIEW_H * 0.5) / TILE) + 1, 0, MAP_H - 1)

	# 1) 床と壁の土台、未探索の霧の森
	for y in range(y0, y1 + 1):
		for x in range(x0, x1 + 1):
			var p := Vector2i(x, y)
			var rect := Rect2(Vector2(p) * TILE + off, Vector2(TILE + 1, TILE + 1))
			if not explored.has(p):
				_draw_fog_tile(p, rect)
			else:
				_draw_tile(p, rect, off)
	# 2) 装飾・アイテム・泉
	for y in range(y0, y1 + 1):
		for x in range(x0, x1 + 1):
			var p := Vector2i(x, y)
			if not explored.has(p):
				continue
			var center := tile_center(p) + off
			if decor.has(p):
				_draw_decor(int(decor[p]), p, center)
			if tile_at(p) == T_STAIRS:
				_draw_spring(center)
	for it in items:
		if visible_tiles.has(it["pos"]):
			_draw_item(String(it["kind"]), tile_center(it["pos"]) + off)
	# 3) 木の樹冠と岩 (下の行ほど手前に重なる)
	for y in range(y0, y1 + 1):
		for x in range(x0, x1 + 1):
			var p := Vector2i(x, y)
			if not explored.has(p):
				continue
			var center := tile_center(p) + off
			if tile_at(p) == T_TREE:
				_draw_tree(p, center)
			elif tile_at(p) == T_ROCK:
				_draw_rock(p, center)
	# 4) 探索済みだが今見えていない場所を暗く
	if state != "title":
		for y in range(y0, y1 + 1):
			for x in range(x0, x1 + 1):
				var p := Vector2i(x, y)
				if explored.has(p) and not visible_tiles.has(p):
					draw_rect(Rect2(Vector2(p) * TILE + off, Vector2(TILE + 1, TILE + 1)),
							Color(0.02, 0.06, 0.05, 0.46))
		# プレイヤー周りのほのかな光
		var pc := player_vpos + off
		for i in range(4):
			_circle(pc, 150.0 - float(i) * 34.0, c(GOLD, 0.035))
	# 5) 敵とプレイヤー (y順)
	var actors: Array = []
	for e in enemies:
		if visible_tiles.has(e["pos"]) or state == "title":
			actors.append({"y": (e["vpos"] as Vector2).y, "enemy": e})
	actors.append({"y": player_vpos.y, "enemy": {}})
	actors.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["y"] < b["y"])
	for a in actors:
		if (a["enemy"] as Dictionary).is_empty():
			_draw_player(off)
		else:
			_draw_enemy(a["enemy"], off)
	# 6) パーティクルと浮き文字
	for p in particles:
		var life_t := float(p["life"]) / float(p["max_life"])
		var col: Color = p["color"]
		col.a *= 1.0 - life_t
		_circle((p["pos"] as Vector2) + off, float(p["size"]) * (1.0 - life_t * 0.5), col)
	for f in floaters:
		var pos := (f["pos"] as Vector2) + off
		var col: Color = f["color"]
		col.a = 1.0 - float(f["life"]) / 0.9
		draw_string_outline(font, pos + Vector2(-30, 0), String(f["text"]),
				HORIZONTAL_ALIGNMENT_CENTER, 60, 21, 6, Color(0, 0, 0, col.a * 0.7))
		draw_string(font, pos + Vector2(-30, 0), String(f["text"]),
				HORIZONTAL_ALIGNMENT_CENTER, 60, 21, col)


func _draw_fog_tile(p: Vector2i, rect: Rect2) -> void:
	# 未探索: 深い森の霧。濃淡のグラデーションに網点がかかる
	var h := tile_hash(p, 31)
	draw_rect(rect, mixc(INK, FOREST, 0.35 + h * 0.4))
	var center := rect.position + Vector2(TILE, TILE) * 0.5
	_circle(center + Vector2((h - 0.5) * 10.0, (tile_hash(p, 32) - 0.5) * 10.0),
			15.0 + h * 6.0, mixc(FOREST, TREE, h * 0.5, 0.75))


func _draw_tile(p: Vector2i, rect: Rect2, off: Vector2) -> void:
	var t := tile_at(p)
	var h := tile_hash(p, 1)
	var center := rect.position + Vector2(TILE, TILE) * 0.5
	match t:
		T_TREE, T_ROCK:
			# 壁の下地は暗い森床
			draw_rect(rect, mixc(FOREST, TREE, h * 0.6))
		T_GRASS, T_FLOWER, T_TALL:
			var base := mixc(TREE, LEAF, 0.45 + h * 0.5)
			if t == T_TALL:
				base = mixc(TREE, LEAF, 0.35 + h * 0.45)
			draw_rect(rect, base)
			# 濃淡のパッチ (グラデーション→網点)
			_circle(center + Vector2((h - 0.5) * 16.0, (tile_hash(p, 2) - 0.5) * 16.0),
					11.0 + h * 8.0, mixc(TREE, LEAF, 0.3 + h * 0.5, 0.5))
			_circle(center + Vector2((tile_hash(p, 3) - 0.5) * 18.0, -8.0),
					9.0, mixc(LEAF, GRASS, 0.55, 0.5))
			# 草の葉
			var blades := 7 if t == T_TALL else 3
			for i in range(blades):
				var bh := tile_hash(p, 10 + i)
				var bx := rect.position.x + 5.0 + bh * 26.0
				var by := rect.position.y + 12.0 + tile_hash(p, 20 + i) * 20.0
				var sway := sin(time_sec * 1.8 + bh * TAU + float(p.x)) * 2.0
				var bhgt := 13.0 if t == T_TALL else 8.0
				_line(Vector2(bx, by), Vector2(bx + sway, by - bhgt),
						mixc(LEAF, GRASS, bh), 2.0)
			if t == T_FLOWER:
				for i in range(6):
					var fh := tile_hash(p, 40 + i)
					var fp := rect.position + Vector2(6.0 + fh * 24.0,
							6.0 + tile_hash(p, 50 + i) * 24.0)
					var cols := [FLOWER, CREAM, GOLD]
					_circle(fp, 3.2, c(cols[i % 3]))
					_circle(fp, 1.3, c(CREAM) if i % 3 == 0 else c(GOLD))
		T_PATH:
			draw_rect(rect, mixc(EARTH, CREAM, 0.5 + h * 0.3).lerp(c(LEAF), 0.28))
			_circle(center, 13.0, mixc(EARTH, GOLD, 0.18, 0.45))
			for i in range(4):
				var sh := tile_hash(p, 60 + i)
				_ellipse(rect.position + Vector2(7.0 + sh * 22.0, 8.0 + tile_hash(p, 70 + i) * 20.0),
						3.5, 2.4, mixc(MTN_F, CREAM, sh * 0.5))
		T_WATER:
			draw_rect(rect, mixc(WATER, SKY1, h * 0.55))
			draw_rect(Rect2(rect.position, Vector2(TILE + 1, TILE * 0.45)),
					mixc(SKY2, WATER, 0.4, 0.55))
			# 岸の縁
			for dir in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
				if is_walkable(p + dir):
					var a := center + Vector2(dir) * (TILE * 0.5 - 2.0)
					var perp := Vector2(dir.y, dir.x) * TILE * 0.5
					_line(a - perp, a + perp, c(CREAM, 0.45), 2.0)
			# 水面のきらめき
			var tw := sin(time_sec * 2.4 + h * TAU * 3.0)
			if tw > 0.25:
				var sp := center + Vector2((h - 0.5) * 18.0, (tile_hash(p, 5) - 0.5) * 16.0)
				_line(sp - Vector2(6, 0), sp + Vector2(6, 0), c(SKY3, tw), 2.5)
		T_STAIRS:
			draw_rect(rect, mixc(LEAF, GRASS, 0.4))
			_circle(center, 17.0, mixc(MTN_F, CREAM, 0.3))


func _draw_spring(center: Vector2) -> void:
	# 光る泉 (次の階への入口)
	var pulse := 0.5 + 0.5 * sin(time_sec * 2.6)
	_circle(center, 21.0 + pulse * 3.0, c(GOLD, 0.22))
	_circle(center, 16.0, mixc(WATER, SKY2, 0.45))
	_circle(center, 11.0, mixc(SKY2, SKY3, 0.5 + pulse * 0.3))
	_circle(center, 5.5, c(CREAM))
	for i in range(5):
		var a := time_sec * 1.6 + TAU * float(i) / 5.0
		var sp := center + Vector2(cos(a), sin(a) * 0.7) * 19.0
		_circle(sp, 2.2, c(GOLD))


func _draw_tree(p: Vector2i, center: Vector2) -> void:
	var h := tile_hash(p, 81)
	_ellipse(center + Vector2(3, 9), 17.0, 7.0, c(INK, 0.35))
	if h < 0.34:
		# 針葉樹: 上から見た星形の樹冠
		for layer in range(3):
			var r := 19.0 - float(layer) * 5.0
			var pts: Array = []
			for i in range(16):
				var a := TAU * float(i) / 16.0 + h * 2.0
				var rr := r if i % 2 == 0 else r * 0.62
				pts.append(center + Vector2(cos(a), sin(a)) * rr)
			_poly(pts, mixc(FOREST, TREE, 0.25 + float(layer) * 0.3))
		_circle(center, 4.0, mixc(LEAF, GRASS, 0.5))
	else:
		# 広葉樹: 重なる丸い樹冠のグラデーション
		_circle(center, 18.0 + h * 3.0, mixc(FOREST, TREE, 0.45))
		_circle(center + Vector2(-6, -5), 13.0, mixc(TREE, LEAF, 0.45))
		_circle(center + Vector2(6, -3), 11.0, mixc(TREE, LEAF, 0.7))
		_circle(center + Vector2(-3, -9), 8.0, mixc(LEAF, GRASS, 0.45))
		_circle(center + Vector2(4, 4), 7.0, mixc(TREE, FOREST, 0.4, 0.8))
		# 実や花の点
		if h > 0.72:
			for i in range(4):
				var fh := tile_hash(p, 90 + i)
				_circle(center + Vector2((fh - 0.5) * 24.0, (tile_hash(p, 95 + i) - 0.5) * 20.0),
						2.4, c(FLOWER if h > 0.86 else GOLD))
	_circle(center + Vector2(0, 3), 2.4, c(TRUNK, 0.8))


func _draw_rock(p: Vector2i, center: Vector2) -> void:
	var h := tile_hash(p, 101)
	_ellipse(center + Vector2(3, 9), 16.0, 6.5, c(INK, 0.35))
	var pts: Array = []
	for i in range(7):
		var a := TAU * float(i) / 7.0 + h * 2.0
		var r := 13.0 + tile_hash(p, 110 + i) * 6.0
		pts.append(center + Vector2(cos(a) * r, sin(a) * r * 0.82))
	_poly(pts, mixc(MTN_N, MTN_F, 0.35 + h * 0.4))
	_poly([center + Vector2(-9, 4), center + Vector2(-2, -11),
			center + Vector2(7, -6), center + Vector2(3, 3)],
			mixc(MTN_F, CREAM, 0.35))
	# 苔
	_circle(center + Vector2(6, 5), 5.0, mixc(TREE, LEAF, 0.6, 0.85))
	_circle(center + Vector2(-7, -2), 3.6, mixc(LEAF, GRASS, 0.4, 0.85))


func _draw_decor(kind: int, p: Vector2i, center: Vector2) -> void:
	var h := tile_hash(p, 121)
	match kind:
		D_MUSHROOM:
			_ellipse(center + Vector2(0, 5), 8.0, 3.5, c(INK, 0.3))
			_circle(center + Vector2(-4, 2), 5.5, c(CREAM))
			_circle(center + Vector2(-4, 0), 6.5, c(FLOWER))
			_circle(center + Vector2(-6, -2), 1.8, c(CREAM))
			_circle(center + Vector2(-1, 1), 1.4, c(CREAM))
			_circle(center + Vector2(6, 4), 4.2, c(FLOWER))
			_circle(center + Vector2(5, 3), 1.2, c(CREAM))
		D_STUMP:
			_ellipse(center + Vector2(2, 6), 11.0, 4.5, c(INK, 0.3))
			_circle(center, 10.0, c(TRUNK))
			_circle(center, 8.0, mixc(EARTH, CREAM, 0.35))
			_circle(center, 5.2, mixc(EARTH, TRUNK, 0.4))
			_circle(center, 2.6, mixc(EARTH, CREAM, 0.5))
		D_LANTERN:
			_ellipse(center + Vector2(2, 8), 9.0, 4.0, c(INK, 0.3))
			_circle(center, 13.0 + sin(time_sec * 3.0 + h * TAU) * 2.0, c(GOLD, 0.16))
			draw_rect(Rect2(center + Vector2(-5, -2), Vector2(10, 12)), mixc(MTN_N, MTN_F, 0.5))
			draw_rect(Rect2(center + Vector2(-3.5, 1), Vector2(7, 6)), c(GOLD))
			_poly([center + Vector2(-9, -2), center + Vector2(0, -11),
					center + Vector2(9, -2)], mixc(MTN_N, INK, 0.35))
			_circle(center + Vector2(0, -11), 2.6, mixc(MTN_F, CREAM, 0.3))
		D_CRYSTAL:
			_ellipse(center + Vector2(2, 7), 10.0, 4.0, c(INK, 0.3))
			_poly([center + Vector2(-7, 7), center + Vector2(-3, -9),
					center + Vector2(1, 7)], mixc(SKY2, WATER, 0.35))
			_poly([center + Vector2(0, 7), center + Vector2(5, -13),
					center + Vector2(9, 7)], mixc(SKY3, SKY2, 0.4))
			_circle(center + Vector2(5, -13), 2.0, c(CREAM))
		D_FERN:
			for i in range(6):
				var a := -PI * 0.85 + PI * 0.7 * float(i) / 5.0
				var sway := sin(time_sec * 1.7 + h * TAU + float(i)) * 1.6
				var tip := center + Vector2(cos(a) * 13.0 + sway, sin(a) * 11.0 + 3.0)
				_line(center + Vector2(0, 4), tip, mixc(TREE, LEAF, 0.35 + 0.1 * float(i)), 2.6)


func _draw_item(kind: String, center: Vector2) -> void:
	var bob := sin(time_sec * 3.2 + center.x * 0.05) * 2.5
	var pos := center + Vector2(0, bob)
	_ellipse(center + Vector2(0, 9), 9.0, 3.6, c(INK, 0.32))
	_circle(pos, 13.0, c(GOLD, 0.18))
	match kind:
		"berry":
			_circle(pos + Vector2(-4, 2), 5.2, c(FLOWER))
			_circle(pos + Vector2(4, 2), 5.2, c(FLOWER))
			_circle(pos + Vector2(0, -3), 5.6, mixc(FLOWER, GOLD, 0.25))
			_circle(pos + Vector2(-2, -5), 1.7, c(CREAM))
			_poly([pos + Vector2(0, -8), pos + Vector2(7, -13), pos + Vector2(2, -6)], c(LEAF))
		"herb":
			for i in range(5):
				var a := -PI * 0.8 + PI * 0.6 * float(i) / 4.0
				_line(pos + Vector2(0, 6), pos + Vector2(cos(a) * 11.0, sin(a) * 12.0),
						mixc(LEAF, GRASS, 0.3 + 0.15 * float(i)), 3.4)
			_circle(pos + Vector2(0, -4), 3.0, c(CREAM))
		_:
			# 杖
			_line(pos + Vector2(-7, 10), pos + Vector2(5, -8), c(TRUNK), 4.0)
			var top := pos + Vector2(6, -10)
			if kind == "wand3":
				_poly([top + Vector2(0, -9), top + Vector2(6, 0),
						top + Vector2(0, 8), top + Vector2(-6, 0)], mixc(SKY3, SKY2, 0.35))
				_circle(top, 2.4, c(CREAM))
			elif kind == "wand2":
				for i in range(5):
					var a := TAU * float(i) / 5.0
					_circle(top + Vector2(cos(a), sin(a)) * 5.0, 4.0, c(FLOWER))
				_circle(top, 3.4, c(GOLD))
			else:
				_circle(top, 5.0, c(LEAF))
				_circle(top + Vector2(3, -3), 3.6, c(GRASS))


func _draw_player(off: Vector2) -> void:
	var moving := player_vpos.distance_to(tile_center(player_pos)) > 2.0
	var bob := sin(time_sec * (10.0 if moving else 2.6)) * (2.2 if moving else 1.1)
	var pos := player_vpos + off + player_lunge + Vector2(0, bob * 0.4)
	_ellipse(player_vpos + off + Vector2(0, 13), 12.0, 5.0, c(INK, 0.38))
	var f := Vector2(facing)
	# リュック (向いている反対側)
	_circle(pos - f * 8.0 + Vector2(0, 3), 8.0, mixc(EARTH, TRUNK, 0.35))
	_circle(pos - f * 8.0 + Vector2(0, 1), 5.5, mixc(EARTH, GOLD, 0.3))
	# 体: 赤いコート (輪郭つきで自然の中でも目立つ)
	_circle(pos, 14.5, c(INK))
	_circle(pos, 13.0, c(FLOWER))
	_circle(pos + Vector2(-4, -5), 8.0, mixc(FLOWER, GOLD, 0.28))
	# 顔
	var face := pos + f * 4.5 + Vector2(0, -2)
	_circle(face, 7.6, c(CREAM))
	# フード
	draw_arc(pos + Vector2(0, -2), 10.5, PI * 0.95, PI * 2.05, 18, mixc(FLOWER, INK, 0.3), 5.0, true)
	# 目 (向きで少し寄る)
	var eye_off := Vector2(f.x * 2.0, f.y * 1.2)
	_circle(face + Vector2(-3, 0) + eye_off, 1.5, c(INK))
	_circle(face + Vector2(3, 0) + eye_off, 1.5, c(INK))
	_circle(face + Vector2(-5.5, 3), 2.0, c(FLOWER, 0.65))
	_circle(face + Vector2(5.5, 3), 2.0, c(FLOWER, 0.65))
	# 金色マフラー
	draw_arc(pos + Vector2(0, 3), 9.0, PI * 0.12, PI * 0.88, 16, c(GOLD), 5.0, true)
	_line(pos + Vector2(7, 7), pos + Vector2(11, 14 + bob), c(GOLD), 4.5)
	if player_flash > 0.0:
		_circle(pos, 14.0, Color(1, 1, 1, player_flash * 0.65))


func _draw_enemy(e: Dictionary, off: Vector2) -> void:
	var kind := String(e["kind"])
	var seed := float(e["seed"])
	var speed := 7.0 if kind == "bee" else 3.0
	var bob := sin(time_sec * speed + seed) * (2.6 if kind == "bee" else 1.6)
	var pos := (e["vpos"] as Vector2) + off + (e["lunge"] as Vector2) + Vector2(0, bob * 0.5)
	var scale := 1.85 if kind == "boss" else 1.0
	_ellipse((e["vpos"] as Vector2) + off + Vector2(0, 13 * scale),
			12.0 * scale, 5.0 * scale, c(INK, 0.38))
	match kind:
		"kinoko":
			_circle(pos + Vector2(0, 5), 9.0, c(CREAM))
			_circle(pos + Vector2(0, -2), 14.0, c(INK))
			_circle(pos + Vector2(0, -3), 12.5, c(FLOWER))
			_circle(pos + Vector2(-5, -8), 3.4, c(CREAM))
			_circle(pos + Vector2(4, -4), 2.6, c(CREAM))
			_circle(pos + Vector2(7, -10), 2.0, c(CREAM))
			_circle(pos + Vector2(-3.5, 5), 1.6, c(INK))
			_circle(pos + Vector2(3.5, 5), 1.6, c(INK))
		"bee":
			var flap := sin(time_sec * 34.0 + seed) * 5.0
			_ellipse(pos + Vector2(-11, -6 - flap * 0.4), 9.0, 4.5, c(SKY3, 0.75))
			_ellipse(pos + Vector2(11, -6 + flap * 0.4), 9.0, 4.5, c(SKY3, 0.75))
			_circle(pos, 12.5, c(INK))
			_ellipse(pos, 11.5, 12.5, c(GOLD))
			draw_arc(pos, 8.5, PI * 0.15, PI * 0.85, 14, c(INK), 4.5, true)
			draw_arc(pos + Vector2(0, -3), 9.5, PI * 0.15, PI * 0.85, 14, c(INK), 4.0, true)
			_poly([pos + Vector2(-3, 11), pos + Vector2(3, 11), pos + Vector2(0, 17)], c(INK))
			_circle(pos + Vector2(-4, -6), 2.0, c(INK))
			_circle(pos + Vector2(4, -6), 2.0, c(INK))
		"fox":
			# 大きなしっぽ
			_ellipse(pos + Vector2(0, 13), 8.0, 12.0, mixc(EARTH, GOLD, 0.55))
			_ellipse(pos + Vector2(0, 20), 5.5, 6.0, c(CREAM))
			_circle(pos, 13.0, c(INK))
			_circle(pos, 11.5, mixc(EARTH, GOLD, 0.6))
			_poly([pos + Vector2(-11, -6), pos + Vector2(-8, -17), pos + Vector2(-2, -9)],
					mixc(EARTH, GOLD, 0.5))
			_poly([pos + Vector2(11, -6), pos + Vector2(8, -17), pos + Vector2(2, -9)],
					mixc(EARTH, GOLD, 0.5))
			_ellipse(pos + Vector2(0, 4), 7.0, 6.0, c(CREAM))
			_circle(pos + Vector2(0, 7), 2.2, c(INK))
			_circle(pos + Vector2(-4.5, -3), 1.8, c(INK))
			_circle(pos + Vector2(4.5, -3), 1.8, c(INK))
		"boar":
			_circle(pos, 15.0, c(INK))
			_ellipse(pos, 14.0, 13.0, mixc(TRUNK, EARTH, 0.45))
			for i in range(5):
				var bx := -8.0 + float(i) * 4.0
				_line(pos + Vector2(bx, -9), pos + Vector2(bx + 2, -16), c(INK), 2.6)
			_circle(pos + Vector2(0, 5), 8.5, mixc(EARTH, FLOWER, 0.3))
			_ellipse(pos + Vector2(0, 9), 5.5, 4.2, mixc(FLOWER, CREAM, 0.45))
			_circle(pos + Vector2(-2, 9), 1.4, c(INK))
			_circle(pos + Vector2(2, 9), 1.4, c(INK))
			_poly([pos + Vector2(-8, 8), pos + Vector2(-13, 3), pos + Vector2(-6, 12)], c(CREAM))
			_poly([pos + Vector2(8, 8), pos + Vector2(13, 3), pos + Vector2(6, 12)], c(CREAM))
			_circle(pos + Vector2(-5, -1), 1.9, c(INK))
			_circle(pos + Vector2(5, -1), 1.9, c(INK))
		"kodama":
			var glow := 0.5 + 0.5 * sin(time_sec * 3.4 + seed)
			_circle(pos, 17.0, c(SKY3, 0.16 + glow * 0.1))
			_circle(pos, 12.5, c(INK, 0.85))
			_circle(pos + Vector2(0, -2), 11.0, mixc(CREAM, SKY3, 0.55))
			_poly([pos + Vector2(-8, 6), pos + Vector2(0, 17 + bob), pos + Vector2(8, 6)],
					mixc(CREAM, SKY3, 0.55))
			_circle(pos + Vector2(-4, -3), 2.3, c(INK))
			_circle(pos + Vector2(4, -3), 2.3, c(INK))
			_ellipse(pos + Vector2(0, 2), 2.2, 3.0, c(INK))
			_poly([pos + Vector2(0, -12), pos + Vector2(8, -18), pos + Vector2(3, -10)], c(LEAF))
		"boss":
			# 根っこ
			for i in range(6):
				var a := TAU * float(i) / 6.0 + 0.4
				_line(pos + Vector2(0, 12), pos + Vector2(cos(a) * 30.0, 16.0 + sin(a) * 12.0),
						c(TRUNK), 6.0)
			# 巨大な樹冠
			_circle(pos + Vector2(0, -8), 33.0, c(INK))
			_circle(pos + Vector2(0, -10), 30.0, mixc(INK, FOREST, 0.55))
			_circle(pos + Vector2(-13, -18), 19.0, mixc(FOREST, TREE, 0.55))
			_circle(pos + Vector2(13, -15), 17.0, mixc(FOREST, LEAF, 0.45))
			_circle(pos + Vector2(-4, -26), 13.0, mixc(TREE, LEAF, 0.55))
			draw_arc(pos + Vector2(0, -8), 32.0, 0, TAU, 40, c(GOLD, 0.55), 2.5, true)
			for i in range(7):
				var fh := hash01(int(seed) + i * 37)
				_circle(pos + Vector2((fh - 0.5) * 46.0, -26.0 + hash01(int(seed) + i * 53) * 30.0),
						3.0, c(FLOWER if i % 2 == 0 else GOLD))
			# 幹の顔
			_ellipse(pos + Vector2(0, 8), 16.5, 18.5, c(INK))
			_ellipse(pos + Vector2(0, 8), 15.0, 17.0, mixc(EARTH, CREAM, 0.5))
			var eye_glow := 0.6 + 0.4 * sin(time_sec * 2.2)
			_circle(pos + Vector2(-6, 3), 4.6, c(GOLD, eye_glow))
			_circle(pos + Vector2(6, 3), 4.6, c(GOLD, eye_glow))
			_circle(pos + Vector2(-6, 3), 2.0, c(INK))
			_circle(pos + Vector2(6, 3), 2.0, c(INK))
			draw_arc(pos + Vector2(0, 13), 7.0, PI * 1.12, PI * 1.88, 14, c(INK), 4.2, true)
	if float(e["flash"]) > 0.0:
		_circle(pos, 15.0 * scale, Color(1, 1, 1, float(e["flash"]) * 0.6))
	# HPバー
	if int(e["hp"]) < int(e["maxhp"]):
		var w := 64.0 if kind == "boss" else 32.0
		var bar_pos := pos + Vector2(-w * 0.5, -26.0 * scale)
		draw_rect(Rect2(bar_pos - Vector2(1, 1), Vector2(w + 2, 8)), c(CREAM))
		draw_rect(Rect2(bar_pos, Vector2(w, 6)), c(INK))
		var ratio := clampf(float(e["hp"]) / float(e["maxhp"]), 0.0, 1.0)
		draw_rect(Rect2(bar_pos, Vector2(w * ratio, 6)),
				c(GOLD) if ratio > 0.35 else c(FLOWER))


# --- セルフテストとスクリーンショット -----------------------------------

func _find_walkable_neighbor(p: Vector2i) -> Vector2i:
	for dir in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
		var n: Vector2i = p + dir
		if is_walkable(n) and enemy_at(n).is_empty():
			return dir
	return Vector2i.ZERO


func _run_selftest() -> void:
	var failures: Array = []
	start_game(12345)
	await get_tree().process_frame
	# 生成: 泉まで到達可能、敵とアイテムがいる
	if stairs_pos.x < 0:
		failures.append("no stairs on floor 1")
	if not _bfs_distances(player_pos).has(stairs_pos):
		failures.append("stairs unreachable")
	if enemies.size() < 4:
		failures.append("too few enemies: %d" % enemies.size())
	if rooms.size() < 5:
		failures.append("too few rooms: %d" % rooms.size())
	# 移動
	enemies.clear()
	var dir := _find_walkable_neighbor(player_pos)
	if dir == Vector2i.ZERO:
		failures.append("no walkable neighbor at start")
	else:
		var before := player_pos
		try_move(dir)
		if player_pos != before + dir:
			failures.append("move failed: %s -> %s" % [str(before), str(player_pos)])
	# ぶつかり攻撃で倒して経験値
	var e := _make_enemy("kinoko", player_pos + Vector2i(1, 0))
	e["hp"] = 1
	enemies.append(e)
	var exp_before := exp_pt + level * 100
	try_move(Vector2i(1, 0))
	if enemies.has(e):
		failures.append("bump attack did not kill")
	if exp_pt + level * 100 <= exp_before:
		failures.append("no exp gained")
	# 敵ターン: 隣の敵が待機中に攻撃してくる
	enemies.clear()
	hp = max_hp
	var e2 := _make_enemy("boar", player_pos + Vector2i(0, 1))
	enemies.append(e2)
	wait_turn()
	if hp >= max_hp:
		failures.append("enemy did not attack on wait turn")
	# 回復
	berries = 1
	hp = max_hp - 5
	enemies.clear()
	use_heal()
	if hp <= max_hp - 5 or berries != 0:
		failures.append("heal failed hp=%d berries=%d" % [hp, berries])
	# 泉で次の階へ
	enemies.clear()
	var sdir := _find_walkable_neighbor(stairs_pos)
	player_pos = stairs_pos - sdir
	player_vpos = tile_center(player_pos)
	var floor_before := floor_num
	try_move(sdir)
	if floor_num != floor_before + 1:
		failures.append("stairs did not advance floor: %d -> %d" % [floor_before, floor_num])
	# パレットとディザ切替
	var before_pal := palette_idx
	cycle_palette()
	if palette_idx == before_pal:
		failures.append("palette did not change")
	cycle_palette()
	cycle_palette()
	if palette_idx != before_pal:
		failures.append("palette did not wrap around")
	var before_dither := dither_on
	toggle_dither()
	if dither_on == before_dither:
		failures.append("dither did not toggle")
	if bool(shader_mat.get_shader_parameter("dither_enabled")) != dither_on:
		failures.append("shader dither param mismatch")
	toggle_dither()
	# ボスを倒してクリア
	floor_num = MAX_FLOOR
	_generate_floor()
	var boss: Dictionary = {}
	for en in enemies:
		if en["kind"] == "boss":
			boss = en
	if boss.is_empty():
		failures.append("no boss on floor 10")
	else:
		boss["hp"] = 1
		enemies.clear()
		enemies.append(boss)
		player_pos = boss["pos"] + Vector2i(1, 0)
		if not is_walkable(player_pos):
			player_pos = boss["pos"] + Vector2i(-1, 0)
			boss["pos"] = player_pos + Vector2i(1, 0)
			boss["vpos"] = tile_center(boss["pos"])
		player_vpos = tile_center(player_pos)
		hp = max_hp
		try_move(Vector2i(-1, 0) if boss["pos"].x < player_pos.x else Vector2i(1, 0))
		if state != "clear":
			failures.append("boss kill did not clear, state=" + state)
	# 死亡とリスタート (パーマデス)
	start_game(999)
	enemies.clear()
	hp = 1
	var e3 := _make_enemy("boar", player_pos + Vector2i(0, 1))
	e3["atk"] = 50
	enemies.append(e3)
	wait_turn()
	if state != "dead":
		failures.append("death did not trigger, state=" + state)
	start_game(555)
	if state != "play" or floor_num != 1 or hp != max_hp:
		failures.append("restart failed state=%s floor=%d hp=%d" % [state, floor_num, hp])
	if failures.is_empty():
		print("SELFTEST PASS: generate/move/bump-kill/exp/enemy-turn/heal/stairs/palette/dither/boss-clear/death/restart")
		get_tree().quit(0)
	else:
		for f in failures:
			push_error("SELFTEST FAIL: " + f)
		print("SELFTEST FAIL: ", failures)
		get_tree().quit(1)


func _shot_setup_play() -> void:
	# 池や花の近くに立ち、敵を数体見える位置へ置いて賑やかにする
	start_game(20261224)
	var best := player_pos
	var best_score := -1
	for y in range(2, MAP_H - 2):
		for x in range(2, MAP_W - 2):
			var p := Vector2i(x, y)
			if not is_walkable(p):
				continue
			var score := 0
			for dy in range(-4, 5):
				for dx in range(-4, 5):
					var q := p + Vector2i(dx, dy)
					match tile_at(q):
						T_WATER:
							score += 3
						T_FLOWER:
							score += 2
						T_TREE:
							score += 1
			if decor.has(p + Vector2i(1, 0)):
				score += 2
			if score > best_score:
				best_score = score
				best = p
	player_pos = best
	player_vpos = tile_center(player_pos)
	cam = _clamp_cam(player_vpos)
	# 探索済みにして霧の濃淡を見せる
	for y in range(MAP_H):
		for x in range(MAP_W):
			explored[Vector2i(x, y)] = true
	# 敵を見える範囲へ再配置
	var kinds := ["kinoko", "bee", "fox", "kodama"]
	var offsets := [Vector2i(3, -2), Vector2i(-4, -1), Vector2i(4, 2), Vector2i(-3, 3)]
	enemies.clear()
	for i in range(kinds.size()):
		var p: Vector2i = player_pos + offsets[i]
		if is_walkable(p) and enemy_at(p).is_empty():
			enemies.append(_make_enemy(kinds[i], p))
	items.append({"pos": player_pos + Vector2i(1, 2), "kind": "berry"})
	items.append({"pos": player_pos + Vector2i(-2, -2), "kind": "wand2"})
	_compute_fov()
	_refresh_ui()


func _take_screenshot(args: PackedStringArray) -> void:
	var kind := _arg_value(args, "--shot=")
	var path := _arg_value(args, "--shot-path=")
	if path == "":
		path = "user://screenshot.png"
	match kind:
		"title":
			pass  # _ready のタイトル状態のまま
		"play":
			_shot_setup_play()
		"sunset":
			_shot_setup_play()
			palette_idx = 1
			_apply_palette()
		"dawn":
			_shot_setup_play()
			palette_idx = 2
			_apply_palette()
		"nodither":
			_shot_setup_play()
			dither_on = false
			_apply_palette()
		"deep":
			start_game(777)
			floor_num = 7
			level = 5
			max_hp = 36
			hp = 29
			weapon = "wand2"
			_generate_floor()
			log_lines.clear()
			add_log("7階。いのししの突進に気をつけて。")
			for y in range(MAP_H):
				for x in range(MAP_W):
					explored[Vector2i(x, y)] = true
			_compute_fov()
			_refresh_ui()
		"boss":
			start_game(4242)
			floor_num = MAX_FLOOR
			level = 8
			max_hp = 45
			hp = 38
			weapon = "wand3"
			berries = 3
			_generate_floor()
			log_lines.clear()
			add_log("最深部… 大樹の守り手が待っている！")
			for y in range(MAP_H):
				for x in range(MAP_W):
					explored[Vector2i(x, y)] = true
			var boss: Dictionary = {}
			for en in enemies:
				if en["kind"] == "boss":
					boss = en
			if not boss.is_empty():
				# ボスの4マス手前に立つ
				for d in [Vector2i(-4, 0), Vector2i(4, 0), Vector2i(0, 4), Vector2i(0, -4),
						Vector2i(-3, 1), Vector2i(3, 1)]:
					var p: Vector2i = boss["pos"] + d
					if is_walkable(p):
						player_pos = p
						break
				player_vpos = tile_center(player_pos)
				cam = _clamp_cam((player_vpos + (boss["vpos"] as Vector2)) * 0.5)
				boss["hp"] = int(boss["maxhp"]) * 2 / 3
			_compute_fov()
			_refresh_ui()
		"clear":
			_shot_setup_play()
			play_time = 754.0
			turn_count = 486
			kills = 57
			level = 8
			_on_clear()
			for i in range(40):
				await get_tree().process_frame
		"dead":
			_shot_setup_play()
			floor_num = 6
			level = 4
			kills = 31
			turn_count = 298
			hp = 0
			state = "dead"
			dead_stats_label.text = "%d階で倒れた　Lv%d　倒した敵 %d体　%dターン" % [
					floor_num, level, kills, turn_count]
			_refresh_ui()
	for i in range(16):
		await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	var err := img.save_png(path)
	print("SCREENSHOT ", kind, " -> ", path, " err=", err, " size=", img.get_size())
	get_tree().quit(0 if err == OK else 1)
