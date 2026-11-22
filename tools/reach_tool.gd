extends Node
## Reach pass for a level. Run it after the level's models change:
##
##   godot --path . res://tools/reach_tool.tscn                      (Gearworks)
##   godot --path . res://tools/reach_tool.tscn -- --level=generator
##   godot --headless --import --path .
##
## Rule (see CLAUDE.md): rust only where the player can clean it. Some
## surface never can be: the underside of low parts, the shaft inside its
## bearing, teeth locked into the other gear. This tool finds that surface and
## takes it out of the zone maps, so it starts clean and never counts. Every
## out-of-reach cell goes - no rusty fringe is left around a patch.
##
## For every cell of a grid over a part's texture it checks two things:
##   - crevice: the surface sits right up against another part (gear teeth
##     in mesh, a shaft entering its bearing, the foot of a part on the floor).
##     No room to work there, so it is out.
##   - reach: there is an eye position a player can really take - standing,
##     crouching, or on the ladder - from which the laser lands on the surface
##     in range, not at a grazing angle, with nothing in the way and room for
##     the player's body.
##
## Reads   tools/build/<part>_zone_full.png   (written by the level's build script)
## Writes  cleanable/<level>/<part>_zone.png
##         tools/build/<part>_reach.png       (white = reachable, for a look)

## Per level: its scene, where the zone maps go, node name -> file name of
## every cleanable part, whether the player has the ladder, and the walkable
## area (half size, inside the walls and clear of the columns).
const LEVELS: Dictionary = {
	"gearworks": {
		"scene": "res://levels/gearworks/gearworks.tscn",
		"out": "res://cleanable/gearworks",
		"parts": {"BigGear": "big_gear", "DriveGear": "drive_gear", "Supports": "supports", "Boiler": "boiler"},
		"ladder": true,
		"room": Vector2(6.5, 4.5),
	},
	"generator": {
		"scene": "res://levels/generator/generator.tscn",
		"out": "res://cleanable/generator",
		"parts": {"Generator": "generator", "Flywheel": "flywheel"},
		"ladder": false,
		"room": Vector2(4.1, 3.1),
	},
}
const BUILD_DIR: String = "res://tools/build"

# Cells per side of the grid the surface is tested on. Finer = the border of
# an out-of-reach patch follows the real shape more closely.
const REACH_GRID: int = 512

# Eye heights the player can take: crouching, standing, then up the ladder.
const CROUCH_EYE: float = 1.0
const STAND_EYE: float = 1.5
const LADDER_STEP: float = 0.35
const LADDER_MAX_FEET: float = 3.45
# The laser needs this much of the surface turned toward it...
const MIN_FACING: float = 0.3
# ...and should not have to work from far away.
const MAX_DISTANCE: float = 2.6
const DISTANCES: Array[float] = [0.7, 1.2, 1.8, 2.4]
const DIRECTIONS: int = 12
# Surface with another part (or the floor) closer than this is a crevice.
const CREVICE_GAP: float = 0.07
var _level: Dictionary = {}
var _space: PhysicsDirectSpaceState3D
var _exclude: Array[RID] = []
var _heights: Array[float] = []
var _stand_shape: CapsuleShape3D
var _crouch_shape: CapsuleShape3D
var _crevice_shape: SphereShape3D
var _part_rid: RID
var _spot_cache: Dictionary = {}


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_boot.call_deferred()


func _boot() -> void:
	var tree := get_tree()
	var level_name: String = "gearworks"
	for arg: String in OS.get_cmdline_user_args():
		if arg.begins_with("--level="):
			level_name = arg.trim_prefix("--level=")
	if not LEVELS.has(level_name):
		push_error("Unknown level '%s'. Known: %s" % [level_name, str(LEVELS.keys())])
		tree.quit(1)
		return
	_level = LEVELS[level_name]
	GameSettings.track_best_times = false

	tree.current_scene = null
	var level: Node = load(_level["scene"]).instantiate()
	tree.root.add_child(level)
	tree.current_scene = level

	# Wait for every surface bake.
	var deadline: int = Time.get_ticks_msec() + 120000
	while Time.get_ticks_msec() < deadline:
		await tree.process_frame
		var parts: Array[Node3D] = GameManager.get_parts()
		if parts.size() > 0 and GameManager.is_surface_ready():
			break
	if not GameManager.is_surface_ready():
		push_error("Surface bake did not finish.")
		tree.quit(1)
		return

	var player := tree.get_first_node_in_group("player") as CollisionObject3D
	if player:
		_exclude.append(player.get_rid())
	# The ladder is on its own layer and never blocks the laser.

	_heights = [CROUCH_EYE, STAND_EYE]
	if _level["ladder"]:
		var feet: float = LADDER_STEP
		while feet <= LADDER_MAX_FEET + 0.001:
			_heights.append(STAND_EYE + feet)
			feet += LADDER_STEP

	_stand_shape = CapsuleShape3D.new()
	_stand_shape.radius = 0.3
	_stand_shape.height = 1.7
	_crouch_shape = CapsuleShape3D.new()
	_crouch_shape.radius = 0.3
	_crouch_shape.height = 0.8
	_crevice_shape = SphereShape3D.new()
	_crevice_shape.radius = CREVICE_GAP

	await tree.physics_frame
	_space = (level as Node3D).get_world_3d().direct_space_state

	for part: Node3D in GameManager.get_parts():
		var files: Dictionary = _level["parts"]
		if not files.has(String(part.name)):
			continue
		_process_part(part, files[String(part.name)])
		await tree.physics_frame
		_space = (level as Node3D).get_world_3d().direct_space_state

	print("Reach pass done. Now run:  godot --headless --import --path .")
	tree.quit(0)


func _process_part(part: Node3D, file_name: String) -> void:
	var started: int = Time.get_ticks_msec()
	var pos_img: Image = part.get("_position_image")
	var nrm_img: Image = part.get("_normal_image")
	var size: int = pos_img.get_width()
	var grid: int = mini(REACH_GRID, size)
	@warning_ignore("integer_division")
	var ratio: int = size / grid
	var pos: PackedFloat32Array = pos_img.get_data().to_float32_array()
	var nrm: PackedFloat32Array = nrm_img.get_data().to_float32_array()
	var xform: Transform3D = part.global_transform
	var normal_basis: Basis = xform.basis.inverse().transposed()
	_part_rid = (part as CollisionObject3D).get_rid()

	# 0 = no surface, 1 = reachable, 2 = out of reach
	var state := PackedByteArray()
	state.resize(grid * grid)
	state.fill(0)
	var covered: int = 0
	var blocked: int = 0
	var crevices: int = 0

	for gy: int in range(grid):
		for gx: int in range(grid):
			var texel: int = _covered_texel(pos, size, gx, gy, ratio)
			if texel < 0:
				continue
			covered += 1
			var p: Vector3 = xform * Vector3(pos[texel * 4], pos[texel * 4 + 1], pos[texel * 4 + 2])
			var n: Vector3 = (normal_basis * Vector3(nrm[texel * 4], nrm[texel * 4 + 1], nrm[texel * 4 + 2])).normalized()
			if _in_crevice(p, n):
				state[gx + gy * grid] = 2
				blocked += 1
				crevices += 1
			elif _reachable(p, n):
				state[gx + gy * grid] = 1
			else:
				state[gx + gy * grid] = 2
				blocked += 1

	# Every out-of-reach cell is taken out: no rust is left where it cannot
	# be cleaned, not even a thin fringe.
	var dropped := PackedByteArray()
	dropped.resize(grid * grid)
	for cell: int in range(grid * grid):
		dropped[cell] = 1 if state[cell] == 2 else 0

	_report(part, state, dropped, grid, size)
	_write_maps(file_name, state, dropped, grid)
	print("%s: %d cells, %d taken out of the zone map (%.1f%%; %d of them crevices)  [%.1fs]" % [
		part.name, covered, blocked, 100.0 * blocked / maxf(covered, 1), crevices,
		(Time.get_ticks_msec() - started) / 1000.0])


## A texel of this grid cell that has surface behind it (centre first), or -1.
func _covered_texel(pos: PackedFloat32Array, size: int, gx: int, gy: int, ratio: int) -> int:
	@warning_ignore("integer_division")
	var half: int = ratio / 2
	var center: int = (gx * ratio + half) + (gy * ratio + half) * size
	if pos[center * 4 + 3] >= 0.5:
		return center
	for sy: int in range(ratio):
		for sx: int in range(ratio):
			var t: int = (gx * ratio + sx) + (gy * ratio + sy) * size
			if pos[t * 4 + 3] >= 0.5:
				return t
	return -1


## Is another part (or the floor) right up against this bit of surface?
func _in_crevice(p: Vector3, n: Vector3) -> bool:
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = _crevice_shape
	query.transform = Transform3D(Basis.IDENTITY, p + n * (CREVICE_GAP + 0.01))
	query.collision_mask = 1
	var exclude: Array[RID] = _exclude.duplicate()
	exclude.append(_part_rid)
	query.exclude = exclude
	return not _space.intersect_shape(query, 1).is_empty()


func _reachable(p: Vector3, n: Vector3) -> bool:
	for h: float in _heights:
		var dy: float = h - p.y
		if absf(dy) > MAX_DISTANCE:
			continue
		# Straight above / below
		if absf(dy) > 0.35 and _try_eye(Vector3(p.x, h, p.z), p, n):
			return true
		for dist: float in DISTANCES:
			if dist * dist + dy * dy > MAX_DISTANCE * MAX_DISTANCE:
				continue
			for i: int in range(DIRECTIONS):
				var a: float = TAU * i / DIRECTIONS
				if _try_eye(Vector3(p.x + cos(a) * dist, h, p.z + sin(a) * dist), p, n):
					return true
	return false


func _try_eye(eye: Vector3, p: Vector3, n: Vector3) -> bool:
	# Snap to a 10 cm grid so the "can a player be here" answers can be cached.
	eye.x = snappedf(eye.x, 0.1)
	eye.z = snappedf(eye.z, 0.1)
	var to_eye: Vector3 = eye - p
	var d: float = to_eye.length()
	if d < 0.3 or d > MAX_DISTANCE or n.dot(to_eye / d) < MIN_FACING:
		return false
	var room: Vector2 = _level["room"]
	if absf(eye.x) > room.x or absf(eye.z) > room.y:
		return false
	if not _spot_free(eye):
		return false

	var query := PhysicsRayQueryParameters3D.create(eye, p + n * 0.004, 1)
	query.exclude = _exclude
	var hit: Dictionary = _space.intersect_ray(query)
	return hit.is_empty() or (hit.position as Vector3).distance_to(p) < 0.03


## Is there room for the player's body with the eyes at `eye`?
func _spot_free(eye: Vector3) -> bool:
	var key := Vector3i(roundi(eye.x * 10.0), roundi(eye.y * 100.0), roundi(eye.z * 10.0))
	if _spot_cache.has(key):
		return _spot_cache[key]

	var free: bool
	if eye.y < STAND_EYE - 0.1:
		free = _capsule_free(_crouch_shape, Vector3(eye.x, 0.5, eye.z))
	else:
		free = _capsule_free(_stand_shape, Vector3(eye.x, eye.y - 0.6, eye.z))
		# Up the ladder: the ladder needs floor to stand on below.
		if free and eye.y > STAND_EYE + 0.1:
			free = _capsule_free(_stand_shape, Vector3(eye.x, 0.95, eye.z))
	_spot_cache[key] = free
	return free


func _capsule_free(shape: Shape3D, center: Vector3) -> bool:
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = shape
	query.transform = Transform3D(Basis.IDENTITY, center)
	query.collision_mask = 1
	query.exclude = _exclude
	return _space.intersect_shape(query, 1).is_empty()


func _report(part: Node3D, state: PackedByteArray, dropped: PackedByteArray, grid: int, _size: int) -> void:
	var cell_zone: Dictionary = part.get("_pixel_to_zone")
	var progress_grid: int = part.get("texture_size")
	var totals: Dictionary = {}
	var out_of_reach: Dictionary = {}
	var taken: Dictionary = {}
	for cell: int in range(grid * grid):
		if state[cell] == 0:
			continue
		# Zone of the progress-grid cell this reach cell lies in
		@warning_ignore("integer_division")
		var px: int = (cell % grid) * progress_grid / grid
		@warning_ignore("integer_division")
		var py: int = (cell / grid) * progress_grid / grid
		var progress_cell: int = px + py * progress_grid
		if not cell_zone.has(progress_cell):
			continue
		var key: String = cell_zone[progress_cell]
		totals[key] = int(totals.get(key, 0)) + 1
		if state[cell] == 2:
			out_of_reach[key] = int(out_of_reach.get(key, 0)) + 1
		if dropped[cell] == 1:
			taken[key] = int(taken.get(key, 0)) + 1
	for key: String in totals:
		var total: int = totals[key]
		var miss: int = int(out_of_reach.get(key, 0))
		var drop: int = int(taken.get(key, 0))
		print("    %-24s %6d cells   taken out %5.1f%%   still counted out of reach %5.1f%%" % [
			part.call("_get_zone_display_name", key), total, 100.0 * drop / total, 100.0 * (miss - drop) / maxf(total - drop, 1)])


func _write_maps(file_name: String, state: PackedByteArray, dropped: PackedByteArray, grid: int) -> void:
	var source_path: String = ProjectSettings.globalize_path(BUILD_DIR.path_join(file_name + "_zone_full.png"))
	var zone: Image = Image.load_from_file(source_path)
	if not zone:
		push_error("Missing " + source_path)
		return
	zone.convert(Image.FORMAT_RGB8)
	var width: int = zone.get_width()
	var height: int = zone.get_height()
	var data: PackedByteArray = zone.get_data()
	for y: int in range(height):
		@warning_ignore("integer_division")
		var gy: int = y * grid / height
		for x: int in range(width):
			@warning_ignore("integer_division")
			var gx: int = x * grid / width
			if dropped[gx + gy * grid] == 1:
				var o: int = (x + y * width) * 3
				data[o] = 0
				data[o + 1] = 0
				data[o + 2] = 0
	Image.create_from_data(width, height, false, Image.FORMAT_RGB8, data).save_png(
		ProjectSettings.globalize_path(String(_level["out"]).path_join(file_name + "_zone.png")))

	var view := Image.create(grid, grid, false, Image.FORMAT_RGB8)
	for cell: int in range(grid * grid):
		var color := Color.BLACK
		if state[cell] == 1:
			color = Color.WHITE
		elif dropped[cell] == 1:
			color = Color(0.85, 0.1, 0.1)
		elif state[cell] == 2:
			color = Color(1.0, 0.65, 0.1)
		@warning_ignore("integer_division")
		view.set_pixel(cell % grid, cell / grid, color)
	view.save_png(ProjectSettings.globalize_path(BUILD_DIR.path_join(file_name + "_reach.png")))
