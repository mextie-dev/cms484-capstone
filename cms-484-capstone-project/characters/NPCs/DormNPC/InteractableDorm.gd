extends CharacterBody3D

@export var npc_id: String = "DormNPCQuest"
@export_file("*.dtl") var timeline: String = "res://components/timelines/side_conversation.dtl"


func _ready() -> void:
	add_to_group("npcs")


func interact(player_peer_id: int) -> void:
	if not multiplayer.is_server():
		return
	open_dialogue_client.rpc_id(player_peer_id, timeline)


@rpc("authority", "call_local", "reliable")
func open_dialogue_client(timeline_path: String) -> void:
	# Don't restart if a conversation is already running
	if Dialogic.current_state != Dialogic.States.IDLE:
		return
	Dialogic.start(timeline_path)
