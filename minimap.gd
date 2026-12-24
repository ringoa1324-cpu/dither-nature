extends Node2D
## ミニマップ。HUDレイヤー (シェーダーの上) で描くので網点にかからない。
## game は main.gd。探索済みタイルだけを表示する。

var game: Node2D

const CELL := 3.0


func _draw() -> void:
	if game == null or game.tiles.is_empty():
		return
	var w := float(game.MAP_W) * CELL
	var h := float(game.MAP_H) * CELL
	draw_rect(Rect2(-5, -5, w + 10, h + 10), Color(0.04, 0.12, 0.08, 0.62))
	for y in range(game.MAP_H):
		for x in range(game.MAP_W):
			var p := Vector2i(x, y)
			if not game.explored.has(p):
				continue
			var t: int = game.tile_at(p)
			var col: Color
			match t:
				game.T_TREE:
					col = game.c(game.FOREST)
				game.T_ROCK:
					col = game.c(game.MTN_N)
				game.T_WATER:
					col = game.c(game.WATER)
				game.T_PATH:
					col = game.c(game.EARTH)
				game.T_STAIRS:
					col = game.c(game.GOLD)
				_:
					col = game.mixc(game.LEAF, game.GRASS, 0.5)
			if not game.visible_tiles.has(p):
				col = col.lerp(Color(0.02, 0.06, 0.05), 0.45)
			draw_rect(Rect2(float(x) * CELL, float(y) * CELL, CELL, CELL), col)
	# 泉は点滅で目立たせる
	if game.stairs_pos.x >= 0 and game.explored.has(game.stairs_pos):
		var sp := Vector2(game.stairs_pos) * CELL + Vector2(CELL, CELL) * 0.5
		var pulse := 0.5 + 0.5 * sin(game.time_sec * 4.0)
		draw_circle(sp, 2.6 + pulse * 1.6, game.c(game.GOLD))
	# 見えている敵
	for e in game.enemies:
		if game.visible_tiles.has(e["pos"]):
			var ep := Vector2(e["pos"]) * CELL + Vector2(CELL, CELL) * 0.5
			draw_circle(ep, 2.6 if e["kind"] == "boss" else 1.9, game.c(game.FLOWER))
	# プレイヤー
	var pp := Vector2(game.player_pos) * CELL + Vector2(CELL, CELL) * 0.5
	draw_circle(pp, 3.0, Color.WHITE)
	draw_circle(pp, 1.8, game.c(game.FLOWER))
