class_name PromptPanel
extends PanelContainer
## The game's one prompt style: a small dark rounded box, a key or mouse icon,
## a word or two of text. Used for the tutorial hints and for every in-world
## prompt (ladder, ...). See CLAUDE.md, rule 3.
##
##   var prompt := PromptPanel.add_to(canvas_layer)
##   prompt.show_prompt(PromptPanel.LMB, "Place")
##   prompt.hide_prompt()
##
## Always build one with add_to(): it puts the box in the one spot every prompt
## and hint shares, so the player only ever has to look in one place.

const LMB := "res://ui/left_click.png"
const RMB := "res://ui/right_click.png"
const WHEEL := "res://ui/mouse_scroll.png"
const KEY_E := "res://ui/E_key.png"
const KEY_C := "res://ui/C_key.png"
const KEY_Q := "res://ui/Q_key.png"
const KEY_ESC := "res://ui/esc_key.png"

const ICON_SIZE := Vector2(28, 28)

## The one spot for every prompt and hint: bottom centre, the middle of the box
## this far above the bottom edge. Clear of the crosshair and the work.
const SPOT_FROM_BOTTOM: float = 80.0


## Makes a prompt box in the shared spot, as a child of `layer`.
static func add_to(layer: CanvasLayer) -> PromptPanel:
	var strip := CenterContainer.new()
	strip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	strip.set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
	strip.offset_top = -SPOT_FROM_BOTTOM
	strip.offset_bottom = -SPOT_FROM_BOTTOM
	strip.grow_vertical = Control.GROW_DIRECTION_BOTH
	layer.add_child(strip)
	var panel := PromptPanel.new()
	panel._slot = strip
	strip.add_child(panel)
	return panel

## Only one prompt on screen at a time. An in-world prompt (the ladder's)
## claims the screen while it matters; the tutorial hints wait until no claim
## is left. Keyed by the claiming object's instance id.
static var _claims: Dictionary = {}


## `owner` needs the screen (true) or lets it go (false).
static func set_claim(owner: Object, on: bool) -> void:
	if on:
		_claims[owner.get_instance_id()] = true
	else:
		_claims.erase(owner.get_instance_id())


## True while some in-world prompt has the screen.
static func is_claimed() -> bool:
	for id: int in _claims.keys():
		if not is_instance_id_valid(id):
			_claims.erase(id)
	return not _claims.is_empty()


const FADE_IN: float = 0.15
const FADE_OUT: float = 0.12

var _icon: TextureRect
var _label: Label
var _tween: Tween
var _shown_icon: String = ""
var _shown_text: String = ""
var _showing: bool = false
# The strip add_to() put this box in. Hidden while the game is paused, so no
# prompt shows through the pause menu or the result screen.
var _slot: Control


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.0, 0.0, 0.0, 0.55)
	style.set_corner_radius_all(8)
	style.content_margin_left = 24
	style.content_margin_right = 24
	style.content_margin_top = 10
	style.content_margin_bottom = 10
	add_theme_stylebox_override("panel", style)

	var hbox := HBoxContainer.new()
	hbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hbox.add_theme_constant_override("separation", 12)
	hbox.alignment = BoxContainer.ALIGNMENT_CENTER
	add_child(hbox)

	_icon = TextureRect.new()
	_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_icon.custom_minimum_size = ICON_SIZE
	_icon.expand_mode = TextureRect.EXPAND_FIT_WIDTH_PROPORTIONAL
	_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_icon.visible = false
	hbox.add_child(_icon)

	_label = Label.new()
	_label.add_theme_font_size_override("font_size", 15)
	_label.add_theme_color_override("font_color", Color(1.0, 1.0, 1.0, 0.85))
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hbox.add_child(_label)

	modulate = Color(1, 1, 1, 0)


func _notification(what: int) -> void:
	if not _slot:
		return
	if what == NOTIFICATION_PAUSED:
		_slot.visible = false
	elif what == NOTIFICATION_UNPAUSED:
		_slot.visible = true


## Fades the prompt in with this icon (a res:// path, or "" for none) and text.
## Calling it again with the same content does nothing, so it is safe to call
## every frame.
func show_prompt(icon_path: String, text: String, fade: float = FADE_IN) -> void:
	if _showing and icon_path == _shown_icon and text == _shown_text:
		return
	_shown_icon = icon_path
	_shown_text = text
	_label.text = text
	var texture: Texture2D = load(icon_path) as Texture2D if icon_path != "" else null
	_icon.texture = texture
	_icon.visible = texture != null
	_showing = true
	_fade_to(1.0, fade)


## Fades the prompt out. Safe to call every frame.
func hide_prompt(fade: float = FADE_OUT) -> void:
	if not _showing:
		return
	_showing = false
	_fade_to(0.0, fade)


func is_showing() -> bool:
	return _showing


func get_text() -> String:
	return _shown_text if _showing else ""


func get_icon_path() -> String:
	return _shown_icon if _showing else ""


## Runs `callback` once the current fade has finished.
func after_fade(callback: Callable, delay: float = 0.0) -> void:
	if _tween and _tween.is_valid():
		_tween.tween_callback(callback).set_delay(delay)
	else:
		get_tree().create_timer(delay).timeout.connect(callback)


func _fade_to(alpha: float, time: float) -> void:
	if _tween and _tween.is_valid():
		_tween.kill()
	_tween = create_tween()
	_tween.tween_property(self, "modulate:a", alpha, time)
