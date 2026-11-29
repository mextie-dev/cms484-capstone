# Authored by:
# Max Royer

class_name Player
extends CharacterBody3D

const CHAT_BUBBLE_3D = preload("uid://b7mkopsiirqtl")









## third person control
##
## disclaimer: a lot of this is AI-reviewed (netcode is hard) and not implemented
## in C# because PhantomCamera is written in GDScript, so i didn't want
## to mix paradigms. 
## designed to be spawned by a MultiplayerSpawner where the node's
## name is the owning peer id see SETUP.md

@export_group("Movement")
@export var walk_speed: float = 3.2
@export var run_speed: float = 6.0
@export var acceleration: float = 12.0
@export var friction: float = 14.0
@export var air_control: float = 0.35
@export var turn_speed: float = 10.0 
@export var jump_velocity: float = 4.2
@export var gravity_multiplier: float = 1.0

@export_group("Network smoothing")
@export var position_smoothing: float = 18.0
@export var extrapolation_limit: float = 0.25
@export var teleport_distance: float = 3.0

@export_group("Nodes")
@export var visual_root_path: NodePath
@export var maincam_path: NodePath  
@export var interactcast_path: NodePath  


@onready var name_label: Label3D = $VisualRoot/Labels/NameLabel
@onready var level_label: Label3D = $VisualRoot/Labels/LevelLabel
@onready var tag_label: Label3D = $VisualRoot/Labels/TagLabel

@onready var visual_root: Node3D = get_node(visual_root_path)
@onready var maincam: PlayerCamera = get_node(maincam_path)
@onready var interact_cast: RayCast3D = get_node(interactcast_path)
@onready var sync: MultiplayerSynchronizer = $MultiplayerSynchronizer
@onready var interact_text: Label = $CanvasLayer/BoxContainer/InteractText

@onready var bubble_point: Marker3D = $VisualRoot/BubblePoint

@export var is_following: bool = false
@export var target: Node2D
@export var speed: float = 150.0

var display_name : String

## The peer that owns this character, resolved once in _enter_tree from the
## node name. Chat messages carry the sender's peer id, and this is what they
## get matched against.
var owner_peer_id: int = 1

## The bubble currently floating over this player, if any. Held so a second
## message replaces the first instead of stacking another SubViewport on the
## same marker.
var _active_bubble: ChatBubble3D = null


var _gravity: float = ProjectSettings.get_setting("physics/3d/default_gravity")

## smooth interpolation for rotation
var synced_yaw: float = 0.0

## interpolated between position vectors to smooth appearing movement
var synced_position: Vector3 = Vector3.ZERO

## seconds since the last sync packet, used to extrapolate forward.
var _packet_age: float = 0.0
## the position the last packet reported, held separately so extrapolation
## always builds off a known-good sample rather than compounding itself.
var _net_target: Vector3 = Vector3.ZERO



func _enter_tree() -> void:
	# long fucking story short, this detects if the currently controlled character
	# is actually a multiplayer agent, or if it is spawned by the multiplayer
	# spawner. we prob want this game to be peer2peer so this is relevant for
	# testing so we don't have to spin up a new instance every time we want to
	# test if the map is working
	var peer_id := str(name).to_int()
	if peer_id == 0:
		# Not spawned by a MultiplayerSpawner (e.g. dropped into a test
		# scene by hand) - fall back to the local/offline default so the
		# camera still activates instead of treating itself as remote.
		peer_id = 1

	owner_peer_id = peer_id
	set_multiplayer_authority(peer_id)


func _ready() -> void:
	# Remote players' CanvasLayers would otherwise draw on your screen too
	if not is_multiplayer_authority():
		$CanvasLayer.hide()
		
	if is_multiplayer_authority():
		maincam.activate()
		synced_position = global_position
		
		name_label.text = PlayerData.player_name
		name_label.modulate = Color(PlayerData.player_color.lightened(.3))
		print(name_label.modulate)
		
	else:
		maincam.deactivate()

		# Seed from the spawn-replicated value so a joining player doesn't
		# see everyone slide in from the world origin.
		_net_target = synced_position
		global_position = synced_position

		sync.synchronized.connect(_on_synchronized)
	
	# Every player node on this client hears every message; the handler drops
	# the ones that did not come from the peer this node represents.
	Chat.message_recieved.connect(_on_chat_message)
	


## fires on this peer every time a sync packet for this player is accepted
func _on_synchronized() -> void:
	_net_target = synced_position
	_packet_age = 0.0

func _get_interactable() -> Node:
	var hit := interact_cast.get_collider() as Node
	while hit != null and not hit.has_method("interact"):
		hit = hit.get_parent()
	return hit

## if this IS the peer, treat it like god and handle phyics throguh it
func _physics_process(delta):
	if is_multiplayer_authority():
		_simulate_local(delta)
		_update_interact_prompt()
	else:
		_smooth_remote(delta)


func _update_interact_prompt() -> void:
	interact_text.visible = _get_interactable() != null


func try_interact() -> void:
	var hit := _get_interactable()
	if hit == null:
		return
		
	if Dialogic.current_state != Dialogic.States.IDLE:
		return
		
	if not "npc_id" in hit:
		hit.interact(multiplayer.get_unique_id())
	elif multiplayer.is_server():
		hit.interact(multiplayer.get_unique_id())
	else:
		request_npc_interaction.rpc_id(1, hit.npc_id)


@rpc("any_peer", "call_remote", "reliable")
func request_npc_interaction(npc_id: String) -> void:
	if not multiplayer.is_server():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	for npc in get_tree().get_nodes_in_group("npcs"):
		if npc.npc_id == npc_id:
			npc.interact(sender_id)
			return

## actual movement and input stuff
func _simulate_local(delta: float) -> void:
	# Input is polled straight from the Input singleton, which sees the raw
	# keyboard no matter what has GUI focus. While a text field is focused,
	# ignore movement keys but keep simulating, so gravity and friction still
	# bring the player to a natural stop and position keeps syncing.
	var typing := _is_typing() or Dialogic.current_state != Dialogic.States.IDLE

	if not is_on_floor():
		velocity.y -= _gravity * gravity_multiplier * delta
	elif velocity.y < 0.0:
		velocity.y = 0.0

	if not typing and Input.is_action_just_pressed("jump") and is_on_floor():
		velocity.y = jump_velocity

	var raw_input := Vector2.ZERO
	if not typing:
		raw_input = Input.get_vector("move_left", "move_right", "move_forward", "move_back")
	var move_dir := Vector3.ZERO
	if raw_input.length() > 0.0:
		var cam_basis := maincam.get_flat_basis()
		move_dir = (cam_basis * Vector3(raw_input.x, 0.0, raw_input.y)).normalized()

	var moving := move_dir.length() > 0.01
	var running := not typing and Input.is_action_pressed("run")
	var target_speed := run_speed if running else walk_speed
	var target_velocity := move_dir * target_speed
	var rate := acceleration if moving else friction
	if not is_on_floor():
		rate *= air_control

	velocity.x = move_toward(velocity.x, target_velocity.x, rate * delta)
	velocity.z = move_toward(velocity.z, target_velocity.z, rate * delta)

	if moving:
		var target_yaw := atan2(move_dir.x, move_dir.z)
		synced_yaw = lerp_angle(synced_yaw, target_yaw, turn_speed * delta)

	visual_root.rotation.y = synced_yaw

	move_and_slide()

	# Publish AFTER move_and_slide so we're sending where we actually ended up,
	# not where we intended to go before collision resolution.
	synced_position = global_position


## True while a text field (the chat box, or any future LineEdit/TextEdit) has
## keyboard focus. Checks text fields specifically because Buttons keep focus
## after being clicked, which would otherwise lock movement.
func _is_typing() -> bool:
	var focused := get_viewport().gui_get_focus_owner()
	return focused is LineEdit or focused is TextEdit


func _smooth_remote(delta: float) -> void:
	# Predict forward from the last packet. Capped so a peer that stops sending
	# leaves its proxy parked instead of drifting away forever.
	_packet_age = min(_packet_age + delta, extrapolation_limit)
	var predicted := _net_target + velocity * _packet_age

	if global_position.distance_to(predicted) > teleport_distance:
		# Too far to smooth plausibly - spawn, teleport, or a long dropout.
		global_position = predicted
	else:
		# Framerate-independent exponential smoothing. Using a raw
		# `smoothing * delta` factor would make the catch-up rate depend on
		# framerate, so a 144Hz client and a 60Hz client would disagree.
		var t := 1.0 - exp(-position_smoothing * delta)
		global_position = global_position.lerp(predicted, t)

	# Same idea for facing: steer toward the replicated yaw rather than
	# assigning it, so turns read as turns instead of jumps.
	visual_root.rotation.y = lerp_angle(visual_root.rotation.y, synced_yaw, turn_speed * delta)

## Fires on every peer for every message. Only the node representing the sender
## puts up a bubble.
func _on_chat_message(peer_id: int, _uname: String, _color: Color, message: String) -> void:
	if peer_id != owner_peer_id:
		return

	spawn_chat_bubble(message)


func spawn_chat_bubble(message: String) -> void:
	if is_instance_valid(_active_bubble):
		_active_bubble.queue_free()

	var bubble := CHAT_BUBBLE_3D.instantiate() as ChatBubble3D
	_active_bubble = bubble
	bubble_point.add_child(bubble)
	bubble.chat_bubble.show_bubble(message)


func _unhandled_input(event: InputEvent) -> void:
	if not is_multiplayer_authority():
		return
	if event.is_action_pressed("interact"):
		try_interact()

	if interact_cast.is_colliding():
		var target = interact_cast.get_collider()
		if target.has_method("interact"):
			request_npc_interaction.rpc_id(1, target.npc_id)
			
	if not multiplayer.is_server():
		return
		
	var sender_id = multiplayer.get_remote_sender_id()


func scan_raycast():
	# input events land between physics ticks, so refresh the ray before reading it
	#interact_cast.force_raycast_update()
	var current = interact_cast.get_collider()
	if current == null:
		return
	print(current.get_parent())
	if current is HitboxComponent:
		current.player_interacted_area(self)
