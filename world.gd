extends Node

@onready var main_menu     = $CanvasLayer/MainMenu
@onready var address_entry = $CanvasLayer/MainMenu/MarginContainer/VBoxContainer/AddressEntry
@onready var hud           = $CanvasLayer/HUD
@onready var health_bar    = $CanvasLayer/HUD/HealthBar

const Player = preload("res://player.tscn")
const PORT   = 6069
const MAX_PLAYERS := 2

# ── BLIND MODE ────────────────────────────────────────────────────────────────
# Set to false during development to see the 3D world.
# Set to true for the final audio-only experience.
const BLIND_MODE := true

# ── Spawn points ──────────────────────────────────────────────────────────────
# Add two Marker3D children to World named "SpawnPoint1" and "SpawnPoint2".
const SPAWN_NODE_NAMES := ["SpawnPoint1", "SpawnPoint2"]

# Overlay nodes (built at runtime)
var overlay       : ColorRect   # win/lose tint + blind mode black
var blind_cover   : ColorRect   # permanent black cover (BLIND_MODE)
var countdown_label : Label
var result_label    : Label

# Audio (attach AudioStreamPlayer nodes to World with these names)
@onready var start_sound   = $StartSound   if has_node("StartSound")   else null
@onready var win_sound     = $WinSound     if has_node("WinSound")     else null
@onready var lose_sound    = $LoseSound    if has_node("LoseSound")    else null
@onready var startup_sound = $StartupSound if has_node("StartupSound") else null

# Network
var connected_peers : Array[int] = []
var round_active    := false
var _startup_done   := false
var _is_headless    := false  # true when running as dedicated server

# ── Setup ─────────────────────────────────────────────────────────────────────
func _ready():
	# ── Headless dedicated server — auto-start immediately, skip all UI ────────
	if DisplayServer.get_name() == "headless":
		_start_dedicated_server()
		return

	# ── Normal client startup ──────────────────────────────────────────────────
	_build_overlay_nodes()
	address_entry.visible = false
	# HostButton is gone — server is always dedicated. Hide it in case it exists in scene.
	if has_node("CanvasLayer/MainMenu/MarginContainer/VBoxContainer/HostButton"):
		$CanvasLayer/MainMenu/MarginContainer/VBoxContainer/HostButton.visible = false
	main_menu.hide()
	hud.hide()
	_play_startup_sequence()

func _start_dedicated_server():
	_is_headless = true
	print("[SERVER] Headless mode detected — auto-starting server on port %d..." % PORT)
	var ws_peer := WebSocketMultiplayerPeer.new()
	var err = ws_peer.create_server(PORT)
	if err != OK:
		push_error("[SERVER] Failed to start: %s" % err)
		get_tree().quit()
		return
	multiplayer.multiplayer_peer = ws_peer
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	print("[SERVER] Listening on 0.0.0.0:%d" % PORT)

func _unhandled_input(_event):
	if Input.is_action_just_pressed("quit"):
		get_tree().quit()
	# Any key (1, 2, Enter, Space) triggers join — there is only one action now
	if _startup_done and main_menu.visible:
		if _event is InputEventKey and _event.pressed:
			_on_join_button_pressed()

func _build_overlay_nodes():
	var canvas = $CanvasLayer

	# ── Result / tint overlay (win=green, lose=red, default transparent) ──────
	overlay = ColorRect.new()
	overlay.name = "Overlay"
	overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	overlay.color = Color(0, 0, 0, 0)
	overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	canvas.add_child(overlay)

	# ── Countdown label ───────────────────────────────────────────────────────
	countdown_label = Label.new()
	countdown_label.name = "CountdownLabel"
	countdown_label.set_anchors_preset(Control.PRESET_FULL_RECT)
	countdown_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	countdown_label.vertical_alignment   = VERTICAL_ALIGNMENT_CENTER
	countdown_label.add_theme_font_size_override("font_size", 96)
	countdown_label.modulate = Color(1, 1, 1, 0)
	canvas.add_child(countdown_label)

	# ── Result label ──────────────────────────────────────────────────────────
	result_label = Label.new()
	result_label.name = "ResultLabel"
	result_label.set_anchors_preset(Control.PRESET_FULL_RECT)
	result_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	result_label.vertical_alignment   = VERTICAL_ALIGNMENT_CENTER
	result_label.add_theme_font_size_override("font_size", 120)
	result_label.modulate = Color(1, 1, 1, 0)
	canvas.add_child(result_label)

	# ── Permanent blind cover (on top of everything during gameplay) ──────────
	blind_cover = ColorRect.new()
	blind_cover.name = "BlindCover"
	blind_cover.set_anchors_preset(Control.PRESET_FULL_RECT)
	blind_cover.color = Color(0, 0, 0, 1)
	blind_cover.mouse_filter = Control.MOUSE_FILTER_IGNORE
	blind_cover.visible = false  # shown only during active gameplay in BLIND_MODE
	canvas.add_child(blind_cover)

# ── Startup sequence (once only) ──────────────────────────────────────────────
func _play_startup_sequence():
	if _startup_done:
		main_menu.show()
		return

	var canvas = $CanvasLayer

	# ── Full-screen black backdrop ────────────────────────────────────────────
	var black = ColorRect.new()
	black.name = "StartupBlack"
	black.set_anchors_preset(Control.PRESET_FULL_RECT)
	black.color = Color(0, 0, 0, 1)
	black.mouse_filter = Control.MOUSE_FILTER_IGNORE
	canvas.add_child(black)

	# ── Eye-look ambient sound — plays right before the video starts ─────────
	if has_node("EyeLookSound"):
		$EyeLookSound.play()

	# ── Video player — place "intro.ogv" in res:// ────────────────────────────
	var video_player := VideoStreamPlayer.new()
	video_player.name = "IntroVideo"
	video_player.set_anchors_preset(Control.PRESET_CENTER)
	video_player.custom_minimum_size = Vector2(640, 360)
	video_player.offset_left   = -320
	video_player.offset_top    = -180
	video_player.offset_right  =  320
	video_player.offset_bottom =  180
	video_player.expand = true
	var stream := load("res://intro.ogv")
	if stream:
		video_player.stream = stream
		black.add_child(video_player)
		video_player.play()
		await get_tree().create_timer(6.0).timeout
		# Hide immediately so the last frame doesn't linger
		video_player.stop()
		video_player.visible = false

	# ── Logo image (shown after video, fades in) ──────────────────────────────
	# Place your logo PNG at res://logo.png (rename to match your file)
	var logo_tex := load("res://logo.png")
	var logo := TextureRect.new()
	logo.name = "LogoImage"
	logo.set_anchors_preset(Control.PRESET_CENTER)
	logo.expand_mode = TextureRect.EXPAND_FIT_WIDTH_PROPORTIONAL
	logo.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	logo.custom_minimum_size = Vector2(512, 256)  # adjust to your logo size
	logo.offset_left   = -256
	logo.offset_top    = -128
	logo.offset_right  =  256
	logo.offset_bottom =  128
	logo.modulate = Color(1, 1, 1, 0)
	if logo_tex:
		logo.texture = logo_tex
	black.add_child(logo)

	if startup_sound:
		startup_sound.play()

	# Fade logo in, hold for 6s, then fade entire black screen out
	var tween = create_tween()
	tween.tween_property(logo, "modulate:a", 1.0, 0.6).from(0.0)
	tween.tween_interval(6.0)
	tween.tween_property(black, "modulate:a", 0.0, 0.5)
	await tween.finished

	black.queue_free()
	_startup_done = true
	main_menu.show()

# ── Join (only client-side connection — server is dedicated/headless) ────────
func _on_join_button_pressed():
	main_menu.hide()
	hud.show()
	_show_blind_cover(true)

	_reset_network()
	var ws_peer := WebSocketMultiplayerPeer.new()
	# Always connect to the production server over secure WebSocket.
	# Nginx Proxy Manager routes wss://hass.mojo17.com/godot → 10.0.0.14:6069
	# The address entry field is ignored in production — remove this const and
	# restore the url logic below if you need to test on localhost again.
	var url: String = "wss://hass.mojo17.com/godot"

	var err = ws_peer.create_client(url)
	if err != OK:
		push_error("WebSocket client failed to connect: %s" % err)
		_return_to_menu()
		return

	multiplayer.multiplayer_peer = ws_peer

# ── Blind cover helper ────────────────────────────────────────────────────────
func _show_blind_cover(visible: bool):
	if _is_headless: return
	if BLIND_MODE:
		blind_cover.visible = visible
		# When blind cover is on, result overlay must still show through —
		# keep overlay and result_label above blind_cover in the canvas stack.
		# They were added after blind_cover so they are already on top — nothing to do.

# ── Peer management ───────────────────────────────────────────────────────────
func _on_peer_connected(peer_id: int):
	if not multiplayer.is_server(): return
	connected_peers.append(peer_id)
	_add_player(peer_id)
	# On headless the server itself is not a player, so lobby count = connected_peers only
	var lobby_count := connected_peers.size() if _is_headless else connected_peers.size() + 1
	print("[SERVER] Client connected — peer_id: %d | players in lobby: %d/%d" % [peer_id, lobby_count, MAX_PLAYERS])
	if lobby_count >= MAX_PLAYERS:
		print("[SERVER] Lobby full — starting round.")
		(multiplayer.multiplayer_peer as WebSocketMultiplayerPeer).refuse_new_connections = true
		_start_round.call_deferred()

func _on_peer_disconnected(peer_id: int):
	_remove_player(peer_id)
	if multiplayer.is_server():
		connected_peers.erase(peer_id)
		round_active = false
		print("[SERVER] Client disconnected — peer_id: %d | players remaining: %d" % [peer_id, connected_peers.size() + 1])

func _add_player(peer_id: int):
	var player = Player.instantiate()
	player.name = str(peer_id)
	add_child(player)
	if player.is_multiplayer_authority():
		player.health_changed.connect(update_health_bar)
		player.died.connect(_on_local_player_died)

func _remove_player(peer_id: int):
	var player = get_node_or_null(str(peer_id))
	if player:
		player.queue_free()

# ── Death signal chain ────────────────────────────────────────────────────────
func _on_local_player_died(peer_id: int):
	if multiplayer.is_server():
		server_handle_death(peer_id)
	else:
		rpc_id(1, "server_handle_death", peer_id)

@rpc("any_peer", "reliable")
func server_handle_death(dead_peer_id: int):
	if not multiplayer.is_server(): return
	if not round_active: return
	round_active = false
	print("[SERVER] Round over — peer_id %d was eliminated." % dead_peer_id)

	var all_peers := _all_peers()
	var host_id   := multiplayer.get_unique_id()

	for peer_id in all_peers:
		if not _is_headless and peer_id == host_id:
			_local_set_frozen(true)
		else:
			rpc_set_frozen.rpc_id(peer_id, true)

	var winner_id := -1
	for pid in all_peers:
		if pid != dead_peer_id:
			winner_id = pid
			break

	for pid in [dead_peer_id, winner_id]:
		if pid == -1: continue
		var is_win: bool = (pid == winner_id)
		if not _is_headless and pid == host_id:
			_local_show_result(is_win)
			_end_round_after_delay.call_deferred()
		else:
			rpc_show_result.rpc_id(pid, is_win)

	# On headless the server triggers its own cleanup timer separately
	if _is_headless:
		_end_round_after_delay.call_deferred()

# ── Round flow ────────────────────────────────────────────────────────────────
func _start_round():
	if not multiplayer.is_server(): return
	round_active = true
	print("[SERVER] Round started.")

	var all_peers := _all_peers()
	var host_id   := multiplayer.get_unique_id()

	for i in all_peers.size():
		var peer_id = all_peers[i]
		var spawn  := _get_spawn(i)
		# On headless the server is never in all_peers, so always use rpc_id
		if not _is_headless and peer_id == host_id:
			_local_reset_player(spawn[0], spawn[1])
			_local_set_frozen(true)
		else:
			rpc_reset_player.rpc_id(peer_id, spawn[0], spawn[1])
			rpc_set_frozen.rpc_id(peer_id, true)

	rpc_run_countdown.rpc()

func _get_spawn(i: int) -> Array:
	var marker = get_node_or_null(SPAWN_NODE_NAMES[i % SPAWN_NODE_NAMES.size()])
	if marker:
		return [marker.global_position, marker.global_rotation.y]
	return [[Vector3(-5, 1, 0), Vector3(5, 1, 0)][i % 2], [0.0, PI][i % 2]]

# ── RPCs ──────────────────────────────────────────────────────────────────────
@rpc("authority", "call_remote", "reliable")
func rpc_set_frozen(value: bool):
	_local_set_frozen(value)

@rpc("authority", "call_remote", "reliable")
func rpc_reset_player(spawn_pos: Vector3, spawn_rot_y: float):
	_local_reset_player(spawn_pos, spawn_rot_y)

@rpc("authority", "call_remote", "reliable")
func rpc_show_result(is_winner: bool):
	_local_show_result(is_winner)
	_end_round_after_delay.call_deferred()

@rpc("authority", "call_local", "reliable")
func rpc_run_countdown():
	_run_countdown_local.call_deferred()

func _run_countdown_local():
	if _is_headless:
		# Server has no UI — just wait the same total duration then unfreeze
		await get_tree().create_timer(4.0).timeout
		_unfreeze_all()
		return
	if start_sound:
		start_sound.play()
	var show_text := not BLIND_MODE
	var steps     := ["3", "2", "1", "GO!"]
	if show_text:
		countdown_label.modulate = Color(1, 1, 1, 1)
	for step in steps:
		countdown_label.text = step
		await get_tree().create_timer(1.0).timeout
	if show_text:
		countdown_label.modulate = Color(1, 1, 1, 0)
	countdown_label.text = ""
	if multiplayer.is_server():
		_unfreeze_all()

func _end_round_after_delay():
	await get_tree().create_timer(4.0).timeout
	_return_to_menu.call_deferred()

# ── Return to menu / cleanup ──────────────────────────────────────────────────
func _return_to_menu():
	if multiplayer.is_server():
		print("[SERVER] Returning to lobby — ready for next match.")
	if not _is_headless:
		_show_blind_cover(false)
		overlay.color         = Color(0, 0, 0, 0)
		result_label.modulate = Color(1, 1, 1, 0)
		result_label.text     = ""
		countdown_label.modulate = Color(1, 1, 1, 0)
		health_bar.value      = 2
		hud.hide()
		Input.mouse_mode      = Input.MOUSE_MODE_VISIBLE
		main_menu.show()

	for pid in _all_peers():
		_remove_player(pid)
	connected_peers.clear()
	round_active = false

	if _is_headless:
		# Server just resets network state and keeps listening for new players
		_reset_network()
		_start_dedicated_server()
	else:
		_reset_network()

func _reset_network():
	if multiplayer.multiplayer_peer != null:
		multiplayer.multiplayer_peer.close()
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()

# ── Local helpers ─────────────────────────────────────────────────────────────
func _local_set_frozen(value: bool):
	var player = get_node_or_null(str(multiplayer.get_unique_id()))
	if player:
		player.apply_frozen(value)

func _local_reset_player(spawn_pos: Vector3, spawn_rot_y: float):
	var player = get_node_or_null(str(multiplayer.get_unique_id()))
	if player:
		player.apply_reset(spawn_pos, spawn_rot_y)

func _local_show_result(is_winner: bool):
	if _is_headless: return  # server has no screen to show results on
	_show_blind_cover(false)
	if is_winner:
		overlay.color      = Color(0, 0.6, 0, 0.45)
		result_label.text  = "YOU WIN"
		if win_sound: win_sound.play()
	else:
		overlay.color      = Color(0.8, 0, 0, 0.45)
		result_label.text  = "YOU LOSE"
		if lose_sound: lose_sound.play()
	result_label.modulate = Color(1, 1, 1, 1)

func _unfreeze_all():
	var host_id := multiplayer.get_unique_id()
	for peer_id in _all_peers():
		if not _is_headless and peer_id == host_id:
			_local_set_frozen(false)
		else:
			rpc_set_frozen.rpc_id(peer_id, false)

func _all_peers() -> Array[int]:
	if _is_headless:
		# Server is not a player — only the connected clients are peers
		return connected_peers.duplicate()
	var peers: Array[int] = [multiplayer.get_unique_id()]
	peers.append_array(connected_peers)
	return peers

func update_health_bar(health_value):
	if _is_headless: return
	health_bar.value = health_value

func _on_multiplayer_spawner_spawned(node):
	if node.is_multiplayer_authority():
		node.health_changed.connect(update_health_bar)
		node.died.connect(_on_local_player_died)
