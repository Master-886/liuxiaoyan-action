class_name GameBridge
extends Node

# 纯单机桥接：原来由外部 Node 子进程与本地回环 HTTP 服务承担的全部玩法逻辑，
# 已迁移到 scripts/bridge_core 下的 GDScript 实现（Session）。
# iOS 沙盒禁止 fork/exec 与常驻本地服务，这里不再创建任何子进程或网络连接。
# 对外接口保持不变：signal updated / failed、request(action, payload)、
# snapshot / snapshot_sequence / busy / ready_to_play / action_pending / queued。

signal updated(data: Dictionary, action: String)
signal failed(message: String)

const Session = preload("res://scripts/bridge_core/session.gd")

var snapshot: Dictionary = {}
var snapshot_sequence = 0
var busy = false
var ready_to_play = false
var action_pending = ""
var queued: Array = []

var session: Variant = null

func _ready() -> void:
	var save_path = ProjectSettings.globalize_path("user://learning.json")
	var args = OS.get_cmdline_user_args()
	if args.has("--flow-qa"):
		save_path = ProjectSettings.globalize_path("user://qa-flow-learning.json")
		for suffix in ["", ".books.json", ".study.json"]:
			if FileAccess.file_exists(save_path + suffix):
				DirAccess.remove_absolute(save_path + suffix)
	elif args.has("--memory-qa"):
		save_path = ProjectSettings.globalize_path("user://qa-memory-learning.json")
	elif args.has("--qa"):
		save_path = ProjectSettings.globalize_path("user://qa-learning.json")
		if FileAccess.file_exists(save_path):
			DirAccess.remove_absolute(save_path)
	elif args.has("--study-qa"):
		save_path = ProjectSettings.globalize_path("user://qa-study-learning.json")
		for suffix in ["", ".books.json", ".study.json"]:
			if FileAccess.file_exists(save_path + suffix):
				DirAccess.remove_absolute(save_path + suffix)
	elif args.has("--voice-qa") or args.has("--smoke") or args.has("--audio-qa") or args.has("--page-voice-qa") or args.has("--startup-qa") or args.has("--meme-qa"):
		save_path = ProjectSettings.globalize_path("user://qa-preview-learning.json")

	session = Session.new(save_path, true)
	request("state")

func request(action: String, payload: Dictionary = {}) -> void:
	if busy:
		if action != "tick":
			queued.append([action, payload])
		return
	busy = true
	action_pending = action
	_dispatch.call_deferred(action, payload)

func _dispatch(action: String, payload: Dictionary) -> void:
	var response: Variant = null
	if action == "mobile_plan_start":
		response = _mobile_plan_start(payload)
	elif action == "mobile_boss_start":
		response = _mobile_boss_start(payload)
	else:
		response = session.command(action, payload)
	busy = false
	_handle(response, action)
	if not queued.is_empty():
		var next = queued.pop_front()
		request(next[0], next[1])

# plan-start.mjs 的等价实现：选计划 → 手机版布局 → 答题模式 → 开始学习。
func _mobile_plan_start(payload: Dictionary) -> Dictionary:
	if session.state != null and session.state.get("outcome") == null:
		return {"ok": false, "error": "请先继续当前行动。"}
	var answer_mode := str(payload.get("answerMode", ""))
	if answer_mode == "spelling":
		answer_mode = "choose_meaning"
	if not ["choose_meaning", "choose_word"].has(answer_mode):
		return {"ok": false, "error": "请选择看词选意或看意选词。"}
	var result: Dictionary = session.command("book_plan_save", {
		"id": payload.get("id"), "batch": payload.get("batch"),
		"goal": payload.get("goal"), "difficulty": payload.get("difficulty"),
	})
	if not bool(result.get("ok", false)):
		return result
	session.phone_layout = true
	result = session.command("study_settings", {"mobileAnswerMode": answer_mode})
	if not bool(result.get("ok", false)):
		return result
	var plan: Variant = session.study.daily_selection(str(session.book_settings.get("selected", "")), session.profile)
	var plan_action := str(plan.get("action", "")) if plan is Dictionary else ""
	if ["learn", "review"].has(plan_action):
		return session.command("daily_start")
	# 今日目标已完成时，仍允许按用户请求追加练习。
	if plan_action == "checkin":
		session.command("check_in")
	return session.command("study_start", {"includeStudied": true})

func _mobile_boss_start(payload: Dictionary) -> Dictionary:
	if session.state != null and session.state.get("outcome") == null:
		return {"ok": false, "error": "请先完成当前行动。"}
	session.phone_layout = true
	session.study.configure({"mobileAnswerMode": payload.get("answerMode")}, session.profile)
	return session.command("boss_start", {
		"id": payload.get("id"), "difficulty": payload.get("difficulty"),
	})

func _handle(response: Variant, action: String) -> void:
	if not response is Dictionary:
		failed.emit("玩法数据返回无效。")
		return
	if not bool(response.get("ok", false)):
		failed.emit(str(response.get("error", "操作失败，进度未保存。")))
		return
	ready_to_play = true
	snapshot_sequence += 1
	snapshot = response
	var ui_action := action
	if action == "mobile_plan_start":
		ui_action = "daily_start"
	elif action == "favorite_review":
		ui_action = "study_start"
	elif action == "mobile_boss_start":
		ui_action = "boss_start"
	# 延迟到空闲帧再通知 UI，避免 _on_update 内再次 request 造成递归，
	# 同时保证同一帧多个 action 的快照各自送达。
	_emit_updated.call_deferred(snapshot, ui_action)

func _emit_updated(data: Dictionary, action: String) -> void:
	updated.emit(data, action)
