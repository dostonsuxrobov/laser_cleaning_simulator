extends Node
## Game Manager - handles game flow and state.
## A job is one or more cleanable parts. It ends when every part is clean.

signal job_started
signal job_completed(stats: Dictionary)
## One part of the job is fully clean.
signal part_cleaned(part: Node3D)
## Every part is clean. The finale (if the level has one) plays now; the
## result screen follows `finale_time` seconds later.
signal all_parts_cleaned

enum State { INTRO, PLAYING, COMPLETED }

var current_state: State = State.INTRO
## Seconds actually spent on the job: not the pause menu, not the wait for
## the surface scan at the start, not the finale.
var play_time: float = 0.0
var job_name: String = "The Cube"
## Seconds between the last part coming clean and the result screen.
var finale_time: float = 0.0

var _parts: Array[Node3D] = []
var _finished: Dictionary = {}   # part -> true once its own victory show is over
var _job_serial: int = 0
var _all_clean_announced: bool = false


func set_job(parts: Array[Node3D], job_title: String, finale_seconds: float = 0.0) -> void:
	_parts = parts
	_finished.clear()
	_all_clean_announced = false
	_job_serial += 1
	job_name = job_title
	finale_time = finale_seconds


## The job clock. This node stands still while the game is paused, so the
## pause menu costs no time.
func _process(delta: float) -> void:
	if current_state == State.PLAYING and not _all_clean_announced and is_surface_ready():
		play_time += delta


func start_job() -> void:
	current_state = State.PLAYING
	play_time = 0.0
	ReplayRecorder.start_recording()
	emit_signal("job_started")


func complete_job() -> void:
	if current_state == State.COMPLETED:
		return

	current_state = State.COMPLETED
	DirtVision.set_enabled(false)
	ReplayRecorder.stop_recording()

	# Only a job cleaned to the end counts as a record, not one cut short
	# with "Finish job".
	var level: String = _level_path()
	var best_before: float = GameSettings.get_best_time(level)
	var new_best: bool = _all_clean_announced and GameSettings.record_time(level, play_time)

	var stats := {
		"time": play_time,
		"job_name": job_name,
		"best_time": GameSettings.get_best_time(level),
		"previous_best": best_before,
		"new_best": new_best,
	}

	emit_signal("job_completed", stats)


func restart_job() -> void:
	_reset()
	get_tree().reload_current_scene()


## Drops the job and opens another scene (the level select, another level).
func leave_job(scene_path: String) -> void:
	_reset()
	get_tree().change_scene_to_file(scene_path)


func _reset() -> void:
	current_state = State.INTRO
	play_time = 0.0
	_job_serial += 1
	_parts = []
	_finished.clear()
	_all_clean_announced = false
	ReplayRecorder.clear()
	AudioManager.stop_contact()
	DirtVision.set_enabled(false)
	get_tree().paused = false


func _level_path() -> String:
	var scene: Node = get_tree().current_scene
	return scene.scene_file_path if scene else ""

# =============================================================================
# PARTS
# =============================================================================

## The cleanable parts of the running job.
func get_parts() -> Array[Node3D]:
	var alive: Array[Node3D] = []
	for part: Node3D in _parts:
		if is_instance_valid(part):
			alive.append(part)
	return alive


## Progress of the whole job, 0.0-1.0. Bigger parts weigh more.
func get_total_progress() -> float:
	var weight_sum: float = 0.0
	var done: float = 0.0
	for part: Node3D in get_parts():
		if not part.has_method("get_total_progress"):
			continue
		var weight: float = part.get_surface_area() if part.has_method("get_surface_area") else 1.0
		weight = maxf(weight, 0.0001)
		weight_sum += weight
		done += weight * part.get_total_progress()
	if weight_sum <= 0.0:
		return 0.0
	return clampf(done / weight_sum, 0.0, 1.0)


## True once the laser works on every part.
func is_surface_ready() -> bool:
	for part: Node3D in get_parts():
		if part.has_method("is_surface_ready") and not part.is_surface_ready():
			return false
	return true


func all_parts_clean() -> bool:
	var parts: Array[Node3D] = get_parts()
	if parts.is_empty():
		return false
	for part: Node3D in parts:
		if not part.has_method("is_clean") or not part.is_clean():
			return false
	return true


## Called by a part the moment its last zone is done.
func part_clean(part: Node3D) -> void:
	if current_state != State.PLAYING:
		return
	part_cleaned.emit(part)
	if all_parts_clean() and not _all_clean_announced:
		_all_clean_announced = true
		# In dirt vision a fully clean machine is invisible - show it for the finale.
		DirtVision.set_enabled(false)
		all_parts_cleaned.emit()


## Called by a part once its own victory show is over (right away if it has none).
func part_finished(part: Node3D) -> void:
	if current_state != State.PLAYING:
		return
	_finished[part] = true
	for other: Node3D in get_parts():
		if not _finished.has(other):
			return
	_finish_job()


func _finish_job() -> void:
	var serial: int = _job_serial
	if finale_time > 0.0:
		await get_tree().create_timer(finale_time, false).timeout
	# The job may have been restarted (or finished by hand) while the finale played.
	if serial == _job_serial and current_state == State.PLAYING:
		complete_job()
