extends Node3D
## The gearworks machine. It wakes up as the rust comes off:
##  - each cleaned part switches its lamp on the status board to green, and a
##    freed gear gives a short jolt;
##  - once every part is clean the whole machine starts: the gears turn, the
##    boiler fires up and vents steam, and the room lamps come on.

@export_group("Parts")
## The cleanable parts, in the order of the lamps on the status board.
@export var part_paths: Array[NodePath] = []
@export var big_gear_path: NodePath
@export var drive_gear_path: NodePath
## Teeth of the big gear divided by teeth of the drive gear.
@export var gear_ratio: float = 2.5

@export_group("Running")
## Speed of the big gear once running, in turns per minute.
@export var run_rpm: float = 7.0
@export var spin_up_time: float = 6.0

@export_group("Lights")
@export var status_lamp_paths: Array[NodePath] = []
## Small lamps, one for every zone of the job: each finished zone turns the
## next one green, so the machine answers every ding. Optional.
@export var zone_lamp_paths: Array[NodePath] = []
@export var room_light_paths: Array[NodePath] = []
@export var room_bulb_paths: Array[NodePath] = []
## Seconds from one room lamp coming on to the next. 0 = all together, rising
## with the machine's speed.
@export var light_stagger: float = 0.0
@export var fire_light_path: NodePath
@export var room_light_energy: float = 2.4
@export var fire_light_energy: float = 3.0

@export_group("Effects")
## Where steam escapes once the boiler is under pressure (local positions).
@export var steam_points: PackedVector3Array = PackedVector3Array()
@export var sound_origin: Vector3 = Vector3.ZERO

const LAMP_IDLE := Color(0.9, 0.12, 0.08)
const LAMP_DONE := Color(0.2, 1.0, 0.35)
const BULB_COLOR := Color(1.0, 0.78, 0.5)
const JOLT_DEGREES_BIG: float = 0.9
const JOLT_DEGREES_DRIVE: float = 2.2
# How long a staggered room lamp takes to reach full brightness.
const STAGGER_FADE: float = 0.8

var _parts: Array[Node3D] = []
var _lamp_materials: Array[StandardMaterial3D] = []
var _zone_lamp_materials: Array[StandardMaterial3D] = []
var _zones_done: int = 0
var _bulb_materials: Array[StandardMaterial3D] = []
var _room_lights: Array[Light3D] = []
var _fire_light: Light3D
var _big_gear: Node3D
var _drive_gear: Node3D
var _big_rest: Basis
var _drive_rest: Basis
var _steam: Array[GPUParticles3D] = []

var _running: bool = false
var _run_time: float = 0.0
var _angle: float = 0.0
var _power: float = 0.0   # 0..1, how far the machine has spun up
var _jolting: bool = false

var _hum: AudioStreamPlayer3D
var _one_shot: AudioStreamPlayer3D


func _ready() -> void:
	for path: NodePath in part_paths:
		_parts.append(get_node_or_null(path) as Node3D)
	_big_gear = get_node_or_null(big_gear_path) as Node3D
	_drive_gear = get_node_or_null(drive_gear_path) as Node3D
	if _big_gear:
		_big_rest = _big_gear.transform.basis
	if _drive_gear:
		_drive_rest = _drive_gear.transform.basis

	for path: NodePath in status_lamp_paths:
		_lamp_materials.append(_glow_material(get_node_or_null(path) as MeshInstance3D, LAMP_IDLE, 1.6))
	for path: NodePath in zone_lamp_paths:
		_zone_lamp_materials.append(_glow_material(get_node_or_null(path) as MeshInstance3D, LAMP_IDLE, 1.6))
	if not _zone_lamp_materials.is_empty():
		for part: Node3D in _parts:
			if part and part.has_signal("zone_completed"):
				part.zone_completed.connect(_on_zone_completed)
	for path: NodePath in room_bulb_paths:
		_bulb_materials.append(_glow_material(get_node_or_null(path) as MeshInstance3D, BULB_COLOR, 0.0))
	for path: NodePath in room_light_paths:
		var light := get_node_or_null(path) as Light3D
		if light:
			light.light_energy = 0.0
			_room_lights.append(light)
	_fire_light = get_node_or_null(fire_light_path) as Light3D
	if _fire_light:
		_fire_light.light_energy = 0.0
	# A light at zero energy still costs as much as a lit one (shadow maps,
	# fog, per-pixel lighting), so the lamps stay hidden until the machine runs.
	_set_lights_visible(false)

	for point: Vector3 in steam_points:
		_steam.append(_make_steam(point))
	_setup_audio()

	GameManager.part_cleaned.connect(_on_part_cleaned)
	GameManager.all_parts_cleaned.connect(start)
	# Finishing the job from the pause menu skips the finale: run anyway.
	GameManager.job_completed.connect(_on_job_completed)


func _physics_process(delta: float) -> void:
	if not _running:
		return
	_run_time += delta
	# Ease in: the machine strains, then picks up speed.
	var t: float = clampf(_run_time / maxf(spin_up_time, 0.01), 0.0, 1.0)
	_power = t * t * (3.0 - 2.0 * t)

	_angle += run_rpm * TAU / 60.0 * _power * delta
	if _big_gear:
		_big_gear.transform.basis = _big_rest * Basis(Vector3.RIGHT, _angle)
	if _drive_gear:
		_drive_gear.transform.basis = _drive_rest * Basis(Vector3.RIGHT, -_angle * gear_ratio)

	for i: int in range(_room_lights.size()):
		_room_lights[i].light_energy = room_light_energy * _lamp_power(i)
	for i: int in range(_bulb_materials.size()):
		if _bulb_materials[i]:
			_bulb_materials[i].emission_energy_multiplier = 5.0 * _lamp_power(i)
	if _fire_light:
		var flicker: float = 0.82 + 0.18 * sin(_run_time * 11.0) * sin(_run_time * 4.3 + 1.0)
		_fire_light.light_energy = fire_light_energy * _power * flicker
	if _hum:
		_hum.volume_db = lerpf(-30.0, -5.0, _power)
		_hum.pitch_scale = lerpf(0.6, 1.0, _power)


## Brightness (0..1) of room lamp `index`: with the machine's speed, or - when
## the lamps are staggered - one after the other.
func _lamp_power(index: int) -> float:
	if light_stagger <= 0.0:
		return _power
	var t: float = clampf((_run_time - index * light_stagger) / STAGGER_FADE, 0.0, 1.0)
	return t * t * (3.0 - 2.0 * t)


## True once the machine is turning.
func is_running() -> bool:
	return _running


## How many zone lamps are green.
func zone_lamps_lit() -> int:
	return mini(_zones_done, _zone_lamp_materials.size())


## Starts the whole machine.
func start() -> void:
	if _running:
		return
	_running = true
	_run_time = 0.0
	_set_lights_visible(true)
	for i: int in range(_lamp_materials.size()):
		_set_lamp(i, true)
	_zones_done = maxi(_zones_done, _zone_lamp_materials.size())
	for mat: StandardMaterial3D in _zone_lamp_materials:
		_glow(mat, true)
	for steam: GPUParticles3D in _steam:
		steam.emitting = true
	if _hum and _hum.stream:
		_hum.volume_db = -30.0
		_hum.play()
	_play_one_shot("res://audio/steam_hiss.wav", -4.0)


func _on_job_completed(_stats: Dictionary) -> void:
	# The result screen pauses the game. The machine is the reward for the
	# job, so it keeps turning and humming behind that screen.
	process_mode = Node.PROCESS_MODE_ALWAYS
	start()


func _on_part_cleaned(part: Node3D) -> void:
	var index: int = _parts.find(part)
	if index >= 0:
		_set_lamp(index, true)
	if GameManager.all_parts_clean():
		return  # the full start-up follows right away
	if part == _big_gear:
		_jolt(_big_gear, _big_rest, JOLT_DEGREES_BIG)
	elif part == _drive_gear:
		_jolt(_drive_gear, _drive_rest, JOLT_DEGREES_DRIVE)
	else:
		_play_one_shot("res://audio/lamp_clunk.wav", -3.0)


## A freed gear tries to turn: a short twitch within the play between the teeth.
func _jolt(gear: Node3D, rest: Basis, degrees: float) -> void:
	if _jolting or _running:
		return
	_jolting = true
	_play_one_shot("res://audio/gear_groan.wav", -2.0)
	var tween: Tween = create_tween()
	var swing := func(amount: float) -> void:
		if not _running:
			gear.transform.basis = rest * Basis(Vector3.RIGHT, deg_to_rad(amount))
	tween.tween_method(swing, 0.0, degrees, 0.18).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	tween.tween_method(swing, degrees, -degrees * 0.6, 0.3).set_trans(Tween.TRANS_SINE)
	tween.tween_method(swing, -degrees * 0.6, 0.0, 0.45).set_trans(Tween.TRANS_SINE)
	tween.tween_callback(func() -> void: _jolting = false)

# =============================================================================
# SETUP HELPERS
# =============================================================================

func _set_lights_visible(on: bool) -> void:
	for light: Light3D in _room_lights:
		light.visible = on
	if _fire_light:
		_fire_light.visible = on


## Every finished zone turns the next zone lamp green.
func _on_zone_completed(_zone_color: Color, _world_position: Vector3) -> void:
	if _zones_done < _zone_lamp_materials.size():
		_glow(_zone_lamp_materials[_zones_done], true)
	_zones_done += 1


func _set_lamp(index: int, done: bool) -> void:
	if index < 0 or index >= _lamp_materials.size():
		return
	_glow(_lamp_materials[index], done)


func _glow(mat: StandardMaterial3D, done: bool) -> void:
	if not mat:
		return
	var color: Color = LAMP_DONE if done else LAMP_IDLE
	mat.albedo_color = color
	mat.emission = color
	mat.emission_energy_multiplier = 3.5 if done else 1.6


func _glow_material(mesh: MeshInstance3D, color: Color, energy: float) -> StandardMaterial3D:
	if not mesh:
		return null
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.emission_enabled = true
	mat.emission = color
	mat.emission_energy_multiplier = energy
	mesh.material_override = mat
	return mat


func _make_steam(point: Vector3) -> GPUParticles3D:
	var gradient := Gradient.new()
	gradient.set_color(0, Color(1, 1, 1, 0.75))
	gradient.set_color(1, Color(1, 1, 1, 0.0))
	var puff := GradientTexture2D.new()
	puff.gradient = gradient
	puff.fill = GradientTexture2D.FILL_RADIAL
	puff.fill_from = Vector2(0.5, 0.5)
	puff.fill_to = Vector2(1.0, 0.5)
	puff.width = 64
	puff.height = 64

	var draw := StandardMaterial3D.new()
	draw.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	draw.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	draw.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	draw.vertex_color_use_as_albedo = true
	draw.albedo_texture = puff
	draw.albedo_color = Color(0.9, 0.92, 0.95, 0.5)

	var quad := QuadMesh.new()
	quad.size = Vector2(0.5, 0.5)
	quad.material = draw

	var fade := Gradient.new()
	fade.set_color(0, Color(1, 1, 1, 0.0))
	fade.add_point(0.15, Color(1, 1, 1, 0.8))
	fade.set_color(2, Color(1, 1, 1, 0.0))
	var fade_tex := GradientTexture1D.new()
	fade_tex.gradient = fade

	var grow := Curve.new()
	grow.add_point(Vector2(0.0, 0.3))
	grow.add_point(Vector2(1.0, 1.0))
	var grow_tex := CurveTexture.new()
	grow_tex.curve = grow

	var process := ParticleProcessMaterial.new()
	process.direction = Vector3(0, 1, 0)
	process.spread = 18.0
	process.initial_velocity_min = 1.2
	process.initial_velocity_max = 2.2
	process.gravity = Vector3(0, 0.5, 0)
	process.damping_min = 0.4
	process.damping_max = 0.8
	process.scale_min = 0.8
	process.scale_max = 2.2
	process.scale_curve = grow_tex
	process.color_ramp = fade_tex

	var particles := GPUParticles3D.new()
	particles.amount = 36
	particles.lifetime = 2.6
	particles.randomness = 0.5
	particles.process_material = process
	particles.draw_pass_1 = quad
	particles.emitting = false
	particles.position = point
	particles.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(particles)
	return particles


func _setup_audio() -> void:
	_hum = AudioStreamPlayer3D.new()
	_hum.position = sound_origin
	_hum.unit_size = 9.0
	_hum.max_distance = 40.0
	var loop := _load_stream("res://audio/machine_loop.wav") as AudioStreamWAV
	if loop:
		loop.loop_mode = AudioStreamWAV.LOOP_FORWARD
		loop.loop_begin = 0
		loop.loop_end = int(loop.get_length() * loop.mix_rate)
		_hum.stream = loop
	add_child(_hum)

	_one_shot = AudioStreamPlayer3D.new()
	_one_shot.position = sound_origin
	_one_shot.unit_size = 9.0
	_one_shot.max_distance = 40.0
	add_child(_one_shot)


func _load_stream(path: String) -> AudioStream:
	if not ResourceLoader.exists(path):
		return null
	return load(path) as AudioStream


func _play_one_shot(path: String, volume_db: float) -> void:
	var stream: AudioStream = _load_stream(path)
	if not stream or not _one_shot:
		return
	_one_shot.stream = stream
	_one_shot.volume_db = volume_db
	_one_shot.play()
