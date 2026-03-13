extends Node3D
## Tempo golf swing mechanic — first-person, looking down at the ball.
##
## Drag RIGHT to load backswing, release / swipe LEFT to fire.
## Tempo of the full gesture decides shot type.

# ── Node references (set after _ready) ─────────────────────────────────
@onready var camera: Camera3D = $Camera3D
@onready var arms_pivot: Node3D = $ArmsPivot          # rotates torso/arms
@onready var club_pivot: Node3D = $ArmsPivot/ClubPivot # club wrist-cock lag
@onready var ball: Node3D = $Ball
@onready var ball_mesh: MeshInstance3D = $Ball/BallMesh
@onready var tee_mesh: MeshInstance3D = $Tee/TeeMesh
@onready var shot_label: Label = $UI/ShotLabel
@onready var tempo_bar: ProgressBar = $UI/TempoBar
@onready var power_label: Label = $UI/PowerLabel

# ── Swing tuning ────────────────────────────────────────────────────────
const MAX_BACKSWING_ANGLE := 85.0    # degrees of shoulder turn
const CLUB_LAG_FACTOR := 0.6         # club trails shoulders by this ratio
const FOLLOW_THROUGH_ANGLE := -100.0 # target rotation on downswing
const IMPACT_THRESHOLD := 2.0        # degrees from 0 to count as impact

# Tempo thresholds (seconds for the full backswing→impact cycle)
const TEMPO_POWER := 0.25            # faster than this  → Power Drive
const TEMPO_CLEAN_MIN := 0.25
const TEMPO_CLEAN_MAX := 0.55        # sweet spot
const TEMPO_PUNCH_MAX := 0.80
# slower than PUNCH_MAX → Soft Lob

# Ball flight parameters  [distance_m, peak_height_m, accuracy_jitter_deg]
var SHOT_DATA := {
	"Power Drive": [260.0, 35.0, 4.5],
	"Clean Strike": [220.0, 40.0, 1.0],
	"Punch Shot":  [160.0, 18.0, 2.0],
	"Soft Lob":    [90.0,  55.0, 1.5],
}

# ── State ───────────────────────────────────────────────────────────────
enum Phase { ADDRESS, BACKSWING, DOWNSWING, FOLLOW_THROUGH, FLIGHT, RESET }
var phase: Phase = Phase.ADDRESS

var drag_start_pos := Vector2.ZERO
var drag_start_time := 0.0
var backswing_amount := 0.0          # 0‥1  normalised backswing load
var downswing_start_time := 0.0
var current_rotation := 0.0          # current shoulder angle (degrees)
var swing_tempo := 0.0               # seconds for the whole swing
var shot_type := ""

# Ball flight
var ball_start_pos := Vector3.ZERO
var ball_target_pos := Vector3.ZERO
var ball_peak_height := 0.0
var flight_time := 0.0
var flight_elapsed := 0.0
var ball_in_flight := false

# Camera pan
var camera_rest_position := Vector3.ZERO
var camera_rest_rotation := Vector3.ZERO
var camera_pan_target_pos := Vector3.ZERO
var camera_pan_target_rot := Vector3.ZERO
var camera_panning := false
var camera_pan_elapsed := 0.0
const CAMERA_PAN_DURATION := 1.8

# ── Lifecycle ───────────────────────────────────────────────────────────
func _ready() -> void:
	phase = Phase.ADDRESS
	camera_rest_position = camera.position
	camera_rest_rotation = camera.rotation
	ball_start_pos = ball.position
	_update_ui("Drag right to swing", 0.0, "")

func _input(event: InputEvent) -> void:
	match phase:
		Phase.ADDRESS:
			_handle_address_input(event)
		Phase.BACKSWING:
			_handle_backswing_input(event)

func _process(delta: float) -> void:
	match phase:
		Phase.BACKSWING:
			_process_backswing(delta)
		Phase.DOWNSWING:
			_process_downswing(delta)
		Phase.FOLLOW_THROUGH:
			_process_follow_through(delta)
		Phase.FLIGHT:
			_process_flight(delta)
		Phase.RESET:
			_process_reset(delta)

# ── Input handlers ──────────────────────────────────────────────────────
func _handle_address_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed:
		drag_start_pos = event.position
		drag_start_time = Time.get_ticks_msec() / 1000.0
		phase = Phase.BACKSWING
		_update_ui("Loading…", 0.0, "")

func _handle_backswing_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		# Horizontal drag distance → backswing amount
		var dx: float = event.position.x - drag_start_pos.x
		var viewport_w: float = get_viewport().get_visible_rect().size.x
		backswing_amount = clampf(dx / (viewport_w * 0.4), 0.0, 1.0)

	if event is InputEventMouseButton and not event.pressed:
		# Released — start downswing
		if backswing_amount > 0.08:
			downswing_start_time = Time.get_ticks_msec() / 1000.0
			phase = Phase.DOWNSWING
		else:
			# Too small, reset
			_reset_to_address()

# ── Backswing ───────────────────────────────────────────────────────────
func _process_backswing(_delta: float) -> void:
	var target_angle: float = backswing_amount * MAX_BACKSWING_ANGLE
	current_rotation = lerpf(current_rotation, target_angle, 0.18)
	_apply_rotation()
	_update_ui("Loading…", backswing_amount, "")

# ── Downswing ───────────────────────────────────────────────────────────
func _process_downswing(delta: float) -> void:
	# Aggressively unwind towards 0 (impact)
	var unwind_speed: float = MAX_BACKSWING_ANGLE * 6.0   # degrees/sec
	current_rotation = move_toward(current_rotation, 0.0, unwind_speed * delta)
	_apply_rotation()

	if absf(current_rotation) < IMPACT_THRESHOLD:
		_on_impact()

func _on_impact() -> void:
	var now: float = Time.get_ticks_msec() / 1000.0
	swing_tempo = now - drag_start_time

	# Classify shot
	if swing_tempo < TEMPO_POWER:
		shot_type = "Power Drive"
	elif swing_tempo < TEMPO_CLEAN_MAX:
		shot_type = "Clean Strike"
	elif swing_tempo < TEMPO_PUNCH_MAX:
		shot_type = "Punch Shot"
	else:
		shot_type = "Soft Lob"

	_update_ui(shot_type, backswing_amount, _format_tempo(swing_tempo))
	phase = Phase.FOLLOW_THROUGH

	# Prepare ball flight
	var data: Array = SHOT_DATA[shot_type]
	var distance: float = data[0] * backswing_amount
	var height: float = data[1]
	var jitter: float = data[2]
	var angle_offset: float = randf_range(-jitter, jitter)

	var direction := Vector3.FORWARD.rotated(Vector3.UP, deg_to_rad(angle_offset))
	ball_target_pos = ball_start_pos + direction * distance
	ball_peak_height = height
	flight_time = clampf(distance / 80.0, 1.0, 4.0)
	flight_elapsed = 0.0
	ball_in_flight = true

	# Set up camera pan
	camera_panning = true
	camera_pan_elapsed = 0.0
	# Pan camera to look forward along the fairway
	camera_pan_target_pos = camera_rest_position + Vector3(0.0, 1.5, -2.0)
	camera_pan_target_rot = Vector3(deg_to_rad(-15.0), camera_rest_rotation.y, 0.0)

# ── Follow-through ─────────────────────────────────────────────────────
func _process_follow_through(delta: float) -> void:
	var ft_speed: float = MAX_BACKSWING_ANGLE * 4.5
	current_rotation = move_toward(current_rotation, FOLLOW_THROUGH_ANGLE, ft_speed * delta)
	_apply_rotation()

	_process_ball_flight(delta)
	_process_camera_pan(delta)

	if current_rotation <= FOLLOW_THROUGH_ANGLE + 1.0:
		phase = Phase.FLIGHT

# ── Flight tracking ────────────────────────────────────────────────────
func _process_flight(delta: float) -> void:
	_process_ball_flight(delta)
	_process_camera_pan(delta)

	if not ball_in_flight:
		phase = Phase.RESET

func _process_ball_flight(delta: float) -> void:
	if not ball_in_flight:
		return

	flight_elapsed += delta
	var t: float = clampf(flight_elapsed / flight_time, 0.0, 1.0)

	# Parabolic arc
	var pos := ball_start_pos.lerp(ball_target_pos, t)
	pos.y = ball_start_pos.y + ball_peak_height * 4.0 * t * (1.0 - t)
	ball.position = pos

	if t >= 1.0:
		ball_in_flight = false
		ball.position = ball_target_pos
		ball.position.y = ball_start_pos.y

# ── Camera pan ──────────────────────────────────────────────────────────
func _process_camera_pan(delta: float) -> void:
	if not camera_panning:
		return

	camera_pan_elapsed += delta
	var t: float = clampf(camera_pan_elapsed / CAMERA_PAN_DURATION, 0.0, 1.0)
	# Smooth ease-out
	var eased: float = 1.0 - pow(1.0 - t, 3.0)

	camera.position = camera_rest_position.lerp(camera_pan_target_pos, eased)
	camera.rotation = camera_rest_rotation.lerp(camera_pan_target_rot, eased)

	if t >= 1.0:
		camera_panning = false

# ── Reset ───────────────────────────────────────────────────────────────
func _process_reset(delta: float) -> void:
	# Smoothly return everything to address position
	current_rotation = lerpf(current_rotation, 0.0, 3.0 * delta)
	_apply_rotation()

	camera.position = camera.position.lerp(camera_rest_position, 2.0 * delta)
	camera.rotation = camera.rotation.lerp(camera_rest_rotation, 2.0 * delta)
	ball.position = ball.position.lerp(ball_start_pos, 3.0 * delta)

	if absf(current_rotation) < 0.5 and camera.position.distance_to(camera_rest_position) < 0.05:
		_reset_to_address()

func _reset_to_address() -> void:
	current_rotation = 0.0
	backswing_amount = 0.0
	_apply_rotation()
	camera.position = camera_rest_position
	camera.rotation = camera_rest_rotation
	ball.position = ball_start_pos
	camera_panning = false
	phase = Phase.ADDRESS
	_update_ui("Drag right to swing", 0.0, "")

# ── Rotation helpers ────────────────────────────────────────────────────
func _apply_rotation() -> void:
	# Shoulders / arms pivot around the spine (Y axis)
	arms_pivot.rotation.y = deg_to_rad(current_rotation)
	# Club lags behind due to wrist cock
	var lag: float = current_rotation * CLUB_LAG_FACTOR
	club_pivot.rotation.y = deg_to_rad(lag - current_rotation) * 0.5

# ── UI helpers ──────────────────────────────────────────────────────────
func _update_ui(label_text: String, power: float, tempo_text: String) -> void:
	if shot_label:
		shot_label.text = label_text
	if tempo_bar:
		tempo_bar.value = power * 100.0
	if power_label:
		if tempo_text.is_empty():
			power_label.text = ""
		else:
			power_label.text = "Tempo: " + tempo_text

func _format_tempo(t: float) -> String:
	return "%0.2fs" % t
