extends CharacterBody3D

signal health_changed(health_value)
signal died(peer_id)

@onready var camera        = $Camera3D
@onready var anim_player   = $AnimationPlayer
@onready var muzzle_flash  = $Camera3D/Pistol/MuzzleFlash
@onready var raycast       = $Camera3D/RayCast3D

# ── Spatial audio players (add these as children of the player scene) ─────────
# GunShot     → AudioStreamPlayer3D  (bus: "SpatialSFX")
# Reload      → AudioStreamPlayer3D  (bus: "SpatialSFX")
# Footstep    → AudioStreamPlayer3D  (bus: "SpatialSFX")
# Heartbeat   → AudioStreamPlayer    (bus: "Heartbeat")  ← 2D, local only
@onready var gun_shot_player  : AudioStreamPlayer3D = $GunShotPlayer
@onready var reload_player    : AudioStreamPlayer3D = $ReloadPlayer
@onready var footstep_player  : AudioStreamPlayer3D = $FootstepPlayer
@onready var heartbeat_player : AudioStreamPlayer   = $HeartbeatPlayer

# Heartbeat raycast — checks for obstructions between us and the enemy
@onready var heartbeat_ray  : RayCast3D          = $Camera3D/HeartbeatRay
# Local-only feedback sounds (AudioStreamPlayer, bus: "UI")
# HitConfirmPlayer  → plays on the shooter when their shot connects
# HurtPlayer        → plays on the receiver when they take damage
@onready var hit_confirm_player : AudioStreamPlayer = $HitConfirmPlayer
@onready var hurt_player        : AudioStreamPlayer = $HurtPlayer

var health  = 2
const SPEED = 5.0          # Slower paced — was 10
var gravity = 20.0
var frozen  := false
var _is_dead := false      # Stops all gameplay audio once killed

# ── Heartbeat state ────────────────────────────────────────────────────────────
const HB_MIN_INTERVAL  := 0.3   # seconds between double-pulses when right on enemy
const HB_MAX_INTERVAL  := 2.5   # seconds between double-pulses when facing away
const HB_PULSE_GAP     := 0.1   # gap between the two beats of each double-pulse
const HB_MUFFLED_HZ    := 400.0 # low-pass cutoff when obstructed
const HB_CLEAR_HZ      := 20000.0 # low-pass cutoff when clear line of sight
var _hb_timer          := 0.0
var _hb_next_interval  := HB_MAX_INTERVAL

# ── Footstep state ─────────────────────────────────────────────────────────────
const FOOTSTEP_INTERVAL := 0.45  # seconds between steps at full speed
var _footstep_timer     := 0.0

func _enter_tree():
	set_multiplayer_authority(str(name).to_int())

func _ready():
	if is_multiplayer_authority():
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
		camera.current = true
		# Own footsteps are silent — only other player's are heard
		footstep_player.volume_db = -80.0

	# Non-authority players: heartbeat player should be silent
	# (heartbeat is purely local to the authority peer)
	if not is_multiplayer_authority():
		heartbeat_player.volume_db = -80.0

func _unhandled_input(_event):
	if not is_multiplayer_authority(): return
	if frozen or _is_dead: return

	if _event is InputEventMouseMotion:
		rotate_y(-_event.relative.x * .005)
		camera.rotate_x(-_event.relative.y * .005)
		camera.rotation.x = clamp(camera.rotation.x, -PI/2, PI/2)

	if Input.is_action_just_pressed("shoot") \
			and anim_player.current_animation != "shoot":
		play_shoot_effects.rpc()
		if raycast.is_colliding():
			var hit_player = raycast.get_collider()
			hit_player.receive_damage.rpc_id(hit_player.get_multiplayer_authority())

func _physics_process(delta):
	if not is_multiplayer_authority(): return
	if frozen or _is_dead:
		velocity = Vector3.ZERO
		move_and_slide()
		return

	if not is_on_floor():
		velocity.y -= gravity * delta
	# Jump removed for slower-paced audio game

	var input_dir = Input.get_vector("left", "right", "up", "down")
	var direction  = (transform.basis * Vector3(input_dir.x, 0, input_dir.y)).normalized()
	if direction:
		velocity.x = direction.x * SPEED
		velocity.z = direction.z * SPEED
	else:
		velocity.x = move_toward(velocity.x, 0, SPEED)
		velocity.z = move_toward(velocity.z, 0, SPEED)

	if anim_player.current_animation == "shoot":
		pass
	elif input_dir != Vector2.ZERO and is_on_floor():
		anim_player.play("move")
	else:
		anim_player.play("idle")

	move_and_slide()

	# Heartbeat — only runs on the local authority peer
	_tick_heartbeat(delta)

func _process(_delta):
	if not is_multiplayer_authority(): return
	if frozen or _is_dead: return
	# Footstep timer ticks in _process so it still runs when not physics-stepping
	_tick_footstep(_delta)

# ── Heartbeat system ───────────────────────────────────────────────────────────

func _find_enemy() -> Node3D:
	# The enemy is any CharacterBody3D sibling that isn't our own node
	for node in get_parent().get_children():
		if node == self:
			continue
		if node is CharacterBody3D:
			return node as Node3D
	return null

func _tick_heartbeat(delta: float):
	_hb_timer += delta
	if _hb_timer < _hb_next_interval:
		return
	_hb_timer = 0.0

	# Find the enemy player node (the one that isn't us)
	var enemy := _find_enemy()
	if enemy == null:
		_hb_next_interval = HB_MAX_INTERVAL
		return

	# Dot product: 1.0 = looking right at enemy, -1.0 = facing away
	var to_enemy  : Vector3 = (enemy.global_position - camera.global_position).normalized()
	var look_dir  : Vector3 = -camera.global_transform.basis.z  # camera forward
	var dot       : float   = look_dir.dot(to_enemy)            # -1 to 1
	var t         : float   = (dot + 1.0) / 2.0                 # remap to 0..1

	# Interval: close to enemy direction = short, facing away = long
	_hb_next_interval = lerp(HB_MAX_INTERVAL, HB_MIN_INTERVAL, t)

	# Check line-of-sight for muffling
	var muffled := _heartbeat_is_muffled(enemy)
	_set_heartbeat_muffle(muffled)

	# Play double-pulse: beat 1 now, beat 2 after HB_PULSE_GAP
	heartbeat_player.play()
	await get_tree().create_timer(HB_PULSE_GAP).timeout
	if not _is_dead:
		heartbeat_player.play()

func _heartbeat_is_muffled(enemy: Node3D) -> bool:
	# Point HeartbeatRay from camera toward enemy and check for collisions
	var to_enemy: Vector3 = enemy.global_position - camera.global_position
	heartbeat_ray.target_position = heartbeat_ray.to_local(camera.global_position + to_enemy)
	heartbeat_ray.force_raycast_update()
	if heartbeat_ray.is_colliding():
		var hit = heartbeat_ray.get_collider()
		# If we hit the enemy themselves it's clear; anything else = muffled
		return hit != enemy
	return false

func _set_heartbeat_muffle(muffled: bool):
	# Adjust the low-pass filter on the Heartbeat audio bus
	var bus_idx := AudioServer.get_bus_index("Heartbeat")
	if bus_idx == -1:
		return
	for i in AudioServer.get_bus_effect_count(bus_idx):
		var fx = AudioServer.get_bus_effect(bus_idx, i)
		if fx is AudioEffectLowPassFilter:
			fx.cutoff_hz = HB_MUFFLED_HZ if muffled else HB_CLEAR_HZ
			return

# ── Footstep system ────────────────────────────────────────────────────────────

func _tick_footstep(delta: float):
	var moving := velocity.length() > 0.5 and is_on_floor()
	if not moving:
		_footstep_timer = 0.0
		return
	_footstep_timer += delta
	if _footstep_timer >= FOOTSTEP_INTERVAL:
		_footstep_timer = 0.0
		play_footstep.rpc()

# Runs on ALL peers — each peer plays the footstep from their local copy of this node.
# The authority peer (owner) has volume_db = -80 so they can't hear their own steps.
# Everyone else hears it spatially through AudioStreamPlayer3D.
@rpc("call_local")
func play_footstep():
	if _is_dead: return
	footstep_player.play()

# ── Shoot effects ──────────────────────────────────────────────────────────────

@rpc("call_local")
func play_shoot_effects():
	if _is_dead: return
	anim_player.stop()
	anim_player.play("shoot")
	muzzle_flash.restart()
	muzzle_flash.emitting = true
	gun_shot_player.play()
	# Reload sound plays after the shot animation — timed to ~0.4s
	await get_tree().create_timer(0.4).timeout
	if not _is_dead:
		reload_player.play()

# ── Damage & death ─────────────────────────────────────────────────────────────

@rpc("any_peer")
func receive_damage():
	health -= 1
	health_changed.emit(health)
	# Hurt sound plays locally on the peer who got hit
	if not _is_dead:
		hurt_player.play()
	if health <= 0:
		_die()

func _die():
	_is_dead = true
	_stop_all_gameplay_audio()
	died.emit(str(name).to_int())

func _stop_all_gameplay_audio():
	heartbeat_player.stop()
	footstep_player.stop()
	gun_shot_player.stop()
	reload_player.stop()
	hit_confirm_player.stop()
	hurt_player.stop()

# ── Called by world.gd ────────────────────────────────────────────────────────

func apply_frozen(value: bool):
	frozen = value

func apply_reset(spawn_pos: Vector3, spawn_rot_y: float):
	_is_dead  = false
	health    = 2
	position  = spawn_pos
	rotation.y = spawn_rot_y
	camera.rotation.x = 0.0
	velocity  = Vector3.ZERO
	_hb_timer = 0.0
	_footstep_timer = 0.0
	health_changed.emit(health)

func _on_animation_player_animation_finished(anim_name):
	if anim_name == "shoot":
		anim_player.play("idle")
