extends Node

const LOGIN = preload("uid://cnrms1p860xym")
const CHAT_UI = preload("uid://beywjhirqdn3r")

@onready var multiplayer_test_room: Node3D = $MultiplayerTestRoom
@onready var login_layer: CanvasLayer = $LoginLayer
@onready var login: Control = $"LoginLayer/OpeningCutscene/3dSpace/TitleScreen/Login"

@onready var cutscene_space: Node3D = $"LoginLayer/OpeningCutscene/3dSpace"
@onready var cutscene_camera: Camera3D = $"LoginLayer/OpeningCutscene/3dSpace/Camera3D"
@onready var cutscene_room: Node3D = $"LoginLayer/OpeningCutscene/3dSpace/MultiplayerTestRoom"
@onready var game_camera: Camera3D = $"MultiplayerTestRoom/Camera3D"

@onready var title_screen: CanvasItem = $"LoginLayer/OpeningCutscene/3dSpace/TitleScreen"
@onready var cutscene: CanvasItem = $"LoginLayer/OpeningCutscene"

func _ready() -> void:
	login.server_started.connect(_on_login_server_started)
	login.server_stopped.connect(_on_login_server_stopped)
	
## The chat panel instanced for this session. Held so it can be freed on
## teardown - otherwise rejoining stacks a second one on top of the first.
var _chat_ui: Control = null


## Fired by Login.server_started, which in turn fires on either hosted_lobby
## or joined_lobby. By the time we get here the peer is connected on both
## host and client.
func _on_login_server_started() -> void:
	print("[main] loading world. is_server=", multiplayer.is_server(),
		" unique_id=", multiplayer.get_unique_id())
	multiplayer_test_room.show()
	multiplayer_test_room.process_mode = Node.PROCESS_MODE_INHERIT

	_chat_ui = CHAT_UI.instantiate()
	add_child(_chat_ui)
	multiplayer_test_room.initialize()
	
	# The title screen camera was first into the tree, so it owns the viewport.
	# Give it to the gameplay camera that PhantomCameraHost is driving.
	cutscene_room.hide()
	cutscene_room.process_mode = Node.PROCESS_MODE_DISABLED
	game_camera.make_current()

	login_layer.hide()
	
	title_screen.hide()
	cutscene.hide()
	
	await get_tree().create_timer(1.0).timeout
	print("[main] active camera: ", get_viewport().get_camera_3d().get_path())


## Fired by Login.server_stopped, which comes from ServerSetup.lost_connection.
func _on_login_server_stopped() -> void:
	printerr("[main] lost connection to host, unloading world")
	unload_world()


## Call this when returning to the menu (host left, disconnected, etc).
## The world node itself is NOT freed - it lives in main.tscn so that node
## paths stay identical on every peer from launch. Freeing it would break the
## next session's spawn replication and leave multiplayer_test_room null.
func unload_world() -> void:
	if _chat_ui != null:
		_chat_ui.queue_free()
		_chat_ui = null

	if multiplayer_test_room != null:
		multiplayer_test_room.hide()
		multiplayer_test_room.process_mode = Node.PROCESS_MODE_DISABLED
		if multiplayer_test_room.has_method("teardown"):
			multiplayer_test_room.teardown()

	multiplayer.multiplayer_peer = null

	login_layer.show()
	
	cutscene_room.show()
	cutscene_room.process_mode = Node.PROCESS_MODE_INHERIT
	cutscene_camera.make_current()
	
	title_screen.show()
	cutscene.show()

	# ServerSetup hid itself when we hosted/joined, and it still owns the EOS
	# lobby membership - let it clean up and resume polling.
	login.get_node("ServerSetup").return_to_menu()
