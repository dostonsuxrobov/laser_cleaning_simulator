extends Node
## Global dirt vision state - toggle with Q.

signal dirt_vision_changed(enabled: bool)

## Render layers that keep dirt vision out of the timelapse. While dirt vision
## is on, a cleanable shows its see-through look on GAME_ONLY_LAYER and its
## normal look on REPLAY_ONLY_LAYER; the game camera skips the second, the
## replay camera (replay_recorder.gd) the first.
const GAME_ONLY_LAYER: int = 1 << 18
const REPLAY_ONLY_LAYER: int = 1 << 19

var enabled: bool = false


func _input(event: InputEvent) -> void:
	if event.is_action_pressed("dirt_vision"):
		# Nothing left to look for once the job is over.
		if GameManager.current_state == GameManager.State.COMPLETED:
			return
		set_enabled(not enabled)


## The one place the state changes, so every listener stays in sync.
func set_enabled(value: bool) -> void:
	if enabled == value:
		return
	enabled = value
	if enabled:
		var camera: Camera3D = get_viewport().get_camera_3d()
		if camera:
			camera.cull_mask &= ~REPLAY_ONLY_LAYER
	dirt_vision_changed.emit(enabled)
