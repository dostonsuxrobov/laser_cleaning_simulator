extends CanvasLayer
## One-time gameplay hints, in the game's one prompt box (PromptPanel).
##
##  - A short sequence at the start. A hint goes away when the player does the
##    thing - or after a while if they don't, so one ignored hint never holds
##    back the rest. Something the player already did on their own is skipped.
##  - Two hints that wait for their moment: Dirt Vision when the player is
##    stuck on a nearly clean zone, Crouch when they work on rust near the floor.
##
## Every hint is shown once per session, also across restarts and levels.

## Hint id -> true once it was shown or the player did the thing unprompted.
static var _known: Dictionary = {}

# Only one prompt at a time: while an in-world prompt (the ladder's) has the
# screen, the current hint hides and waits. It comes back once the screen has
# been free for a moment, so it does not flicker in between.
const RETURN_DELAY: float = 0.6
# A hint nobody acts on steps aside for the next one.
const GIVE_UP_AFTER: float = 20.0
const BETWEEN_HINTS: float = 1.2

# Dirt Vision: offered after this long on a zone that is nearly clean without
# any of it coming off - the player is hunting for the last specks.
const NEARLY_CLEAN: float = 0.8
const STUCK_TIME: float = 5.0
# Crouch: offered after working this long, standing, on dirt this close to
# the floor.
const LOW_DIRT_HEIGHT: float = 0.6
const LOW_DIRT_TIME: float = 1.5
const FEET_OFFSET: float = 0.9   # player origin above the feet (see player.gd)

const SEQUENCE: Array[Dictionary] = [
	{"id": "fire", "text": "Fire Laser", "icon": PromptPanel.LMB, "type": "mouse_button", "button": MOUSE_BUTTON_LEFT},
	{"id": "toggle", "text": "Toggle Laser", "icon": PromptPanel.RMB, "type": "mouse_button", "button": MOUSE_BUTTON_RIGHT},
	{"id": "brush", "text": "Brush Size", "icon": PromptPanel.WHEEL, "type": "mouse_scroll"},
	{"id": "pause", "text": "Pause", "icon": PromptPanel.KEY_ESC, "type": "action", "action": "ui_cancel"},
]
const VISION_HINT: Dictionary = {"id": "vision", "text": "Dirt Vision", "icon": PromptPanel.KEY_Q, "type": "action", "action": "dirt_vision"}
const CROUCH_HINT: Dictionary = {"id": "crouch", "text": "Crouch", "icon": PromptPanel.KEY_C, "type": "action", "action": "sit"}

var _panel: PromptPanel
var _all_hints: Array[Dictionary] = []
var _queue: Array[Dictionary] = []
var _current: Dictionary = {}    # the hint on screen (or waiting for the screen)
var _waiting: bool = true        # the next hint is already on its way
var _shown_for: float = 0.0
var _free_for: float = 0.0

var _sprayer: Node3D
var _player: Node3D
var _aimed_zone: String = ""
var _aimed_progress: float = -1.0   # progress of the zone under the beam, -1 = none / done
var _best_progress: float = 0.0
var _stuck_for: float = 0.0
var _low_for: float = 0.0


func _ready() -> void:
	for hint: Dictionary in SEQUENCE:
		_all_hints.append(hint)
		if not _known.has(hint["id"]):
			_queue.append(hint)
	_all_hints.append(VISION_HINT)
	_all_hints.append(CROUCH_HINT)
	_panel = PromptPanel.add_to(self)
	get_tree().create_timer(2.0).timeout.connect(_show_next)


func _process(delta: float) -> void:
	if PromptPanel.is_claimed():
		_free_for = 0.0
	else:
		_free_for += delta
	# The in-world prompt appears in this same spot, so a hint that is still
	# fading out (just dismissed) must not show through it.
	_panel.visible = _free_for > 0.0

	_watch_for_moments(delta)

	if _current.is_empty():
		return
	if _free_for <= 0.0 and _panel.is_showing():
		# Gone at once, so the two never share the screen even mid-fade.
		_panel.hide_prompt(0.0)
	elif _free_for >= RETURN_DELAY and not _panel.is_showing():
		_show_current()

	if _panel.is_showing():
		_shown_for += delta
		if _shown_for >= GIVE_UP_AFTER:
			_learned(_current["id"])


## Whatever the player does - prompted or not - they know from then on.
func _input(event: InputEvent) -> void:
	# Hands on something else (the click that sets the ladder down is not
	# "fire laser"), and a hidden hint is not dismissed: the player never saw it.
	if PromptPanel.is_claimed():
		return
	for hint: Dictionary in _all_hints:
		if not _known.has(hint["id"]) and _is_done_by(hint, event):
			_learned(hint["id"])


func _is_done_by(hint: Dictionary, event: InputEvent) -> bool:
	match hint["type"]:
		"action":
			return event.is_action_pressed(hint["action"])
		"mouse_button":
			var click := event as InputEventMouseButton
			return click != null and click.pressed and click.button_index == hint["button"]
		"mouse_scroll":
			var scroll := event as InputEventMouseButton
			return scroll != null and scroll.pressed \
					and scroll.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]
	return false


## The hint is done with: never again this session.
func _learned(id: String) -> void:
	_known[id] = true
	if _current.get("id", "") == id:
		_current = {}
		_waiting = true
		_panel.hide_prompt(0.25)
		_panel.after_fade(_show_next, BETWEEN_HINTS)


func _show_next() -> void:
	_waiting = false
	_current = {}
	while not _queue.is_empty():
		var hint: Dictionary = _queue.pop_front()
		if _known.has(hint["id"]):
			continue
		_current = hint
		_shown_for = 0.0
		if _free_for >= RETURN_DELAY:
			_show_current()
		return
	_panel.hide_prompt(0.3)


func _show_current() -> void:
	_panel.show_prompt(_current["icon"], _current["text"], 0.3)


## A hint whose moment has come goes to the front, ahead of whatever the
## sequence is showing.
func _offer(hint: Dictionary) -> void:
	if _known.has(hint["id"]) or _current.get("id", "") == hint["id"] or _queue.has(hint):
		return
	if not _current.is_empty():
		_queue.push_front(_current)
	_queue.push_front(hint)
	if not _waiting:
		_show_next()

# =============================================================================
# MOMENTS - when a waiting hint becomes useful
# =============================================================================

func _watch_for_moments(delta: float) -> void:
	if not is_instance_valid(_sprayer):
		_sprayer = get_tree().get_first_node_in_group("sprayer") as Node3D
		if not _sprayer:
			return
		_sprayer.target_changed.connect(_on_target_changed)
		_sprayer.target_lost.connect(_on_target_lost)
	if not is_instance_valid(_player):
		_player = get_tree().get_first_node_in_group("player") as Node3D

	if not _known.has("vision"):
		if _aimed_progress >= NEARLY_CLEAN:
			_stuck_for += delta
			if _stuck_for >= STUCK_TIME:
				_offer(VISION_HINT)
		else:
			_stuck_for = 0.0

	if not _known.has("crouch") and _player and _sprayer.has_method("get_dirt_point"):
		var dirt: Variant = _sprayer.get_dirt_point()
		var standing: bool = _player.get("is_sitting") == false and _player.get("is_climbing") == false
		var feet_y: float = _player.global_position.y - FEET_OFFSET
		if dirt != null and standing and (dirt as Vector3).y - feet_y < LOW_DIRT_HEIGHT:
			_low_for += delta
			if _low_for >= LOW_DIRT_TIME:
				_offer(CROUCH_HINT)
		else:
			_low_for = maxf(_low_for - delta, 0.0)


func _on_target_changed(zone_name: String, progress: float, completed: bool) -> void:
	if completed:
		_aimed_progress = -1.0
		return
	# A new zone, or rust still coming off: not stuck.
	if zone_name != _aimed_zone or progress > _best_progress + 0.01:
		_aimed_zone = zone_name
		_best_progress = progress
		_stuck_for = 0.0
	_aimed_progress = progress


func _on_target_lost() -> void:
	_aimed_progress = -1.0
