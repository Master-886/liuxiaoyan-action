# 刘晓艳行动 · 纯 GDScript 单机会话层
# 由 bridge/session.mjs 逐行移植：负责动作路由、存档、快照组装。
# 对外只暴露 command(action, payload)，返回完整快照字典（失败时 {"ok": false, "error": ...}）。
extends RefCounted

const LearningCore = preload("res://scripts/bridge_core/learning_core.gd")
const ExpeditionCore = preload("res://scripts/bridge_core/expedition_core.gd")
const GrowthCore = preload("res://scripts/bridge_core/growth_core.gd")
const DuelEngine = preload("res://scripts/bridge_core/duel_engine.gd")
const StudyPlanner = preload("res://scripts/bridge_core/study_planner.gd")
const StudyMission = preload("res://scripts/bridge_core/study_mission.gd")
const WordBooks = preload("res://scripts/bridge_core/wordbooks.gd")
const CustomBook = preload("res://scripts/bridge_core/custom_book.gd")
const Progression = preload("res://scripts/bridge_core/progression.gd")
const Recruitment = preload("res://scripts/bridge_core/recruitment.gd")
const ChoiceQuestions = preload("res://scripts/bridge_core/choice_questions.gd")
const DirectorBoss = preload("res://scripts/bridge_core/director_boss.gd")
const GameData = preload("res://scripts/bridge_core/game_data.gd")

const FAVORITES_PAGE_SIZE := 6

var save_path := ""
var draw_only := true
var profile: Dictionary = {}
var custom_book_path := ""
var custom_book: Dictionary = {}
var book_settings := {"selected": "cet4", "recall": false}
var study: Variant = null

var learning_rewards := {"xp": 0, "coins": 0, "newWords": 0, "reviewWords": 0}
var deployed_supplies: Array = []

var state: Variant = null
var stage: Variant = null
var pool: Array = []
var index := 0
var attempts: Array = []
var result: Variant = null
var peak := 0
var lesson: Variant = null
var last_answer: Variant = null
var memory_word := ""
var memory_page := 0
var favorites_page := 0
var mission: Variant = null
var choice_question: Variant = null

var hinted := false
var wrong := false
var chanting := false
var heard := false
var playing := false
var paused := false
var cooldown := 0.0
var cooldown_kind := ""
var run_id := ""
var phone_layout := false
var leaderboard_worship_enabled := false

var _error := ""
var _extra: Dictionary = {}
var _favorite_rows: Variant = null
var _favorite_for: Variant = null
var _book_words_cache: Variant = null

func _init(save_path_arg: String, draw_only_arg: bool = true) -> void:
	save_path = save_path_arg
	draw_only = draw_only_arg
	if save_path != "" and FileAccess.file_exists(save_path):
		profile = LearningCore.parse_backup(FileAccess.get_file_as_string(save_path))
	else:
		profile = LearningCore.empty_profile()

	custom_book_path = save_path + ".custom-book.json" if save_path != "" else ""
	if custom_book_path != "" and FileAccess.file_exists(custom_book_path):
		var saved: Variant = JSON.parse_string(FileAccess.get_file_as_string(custom_book_path))
		var words: Array = []
		if saved is Dictionary:
			for row in saved.get("rows", []):
				if not row is Array:
					continue
				words.append({
					"id": str(row[0]), "word": str(row[1]), "meaning": str(row[2]),
					"example": str(row[3]) if row.size() > 3 else "",
					"translation": str(row[4]) if row.size() > 4 else "",
					"pack": CustomBook.CUSTOM_BOOK_ID,
				})
			custom_book = {"name": str(saved.get("name", "")), "words": words}
		else:
			custom_book = CustomBook.get_custom_book(profile)
	else:
		custom_book = CustomBook.get_custom_book(profile)
	profile = CustomBook.attach_custom_book(profile, custom_book)

	book_settings = {"selected": "cet4", "recall": false}
	if save_path != "" and FileAccess.file_exists(save_path + ".books.json"):
		var stored: Variant = JSON.parse_string(FileAccess.get_file_as_string(save_path + ".books.json"))
		if stored is Dictionary and _available_book(str(stored.get("selected", ""))):
			book_settings = {"selected": str(stored.get("selected")), "recall": bool(stored.get("recall", false))}

	study = StudyPlanner.new(save_path + ".study.json" if save_path != "" else null)
	var selected_book := str(study.data.get("settings", {}).get("selectedBook", ""))
	if _available_book(selected_book):
		book_settings["selected"] = selected_book

	var migrated = Progression.migrate_progression(Recruitment.migrate_recruitment(profile, study))
	if migrated is Dictionary and not migrated.has("error") and migrated != profile:
		_save(migrated)

func _available_book(id: String) -> bool:
	if id == CustomBook.CUSTOM_BOOK_ID:
		return CustomBook.has_custom_book(profile)
	for book in WordBooks.books():
		if str(book.get("id", "")) == id:
			return true
	return false

func _fail(message: String) -> void:
	_error = message

# ---------------------------------------------------------------- 存档

func _save(next: Dictionary, label: String = "行动结算") -> void:
	if next.has("error"):
		_fail(str(next["error"]))
		return
	next = Progression.record_wallet(profile, next, label, int(study.now()))
	if next.has("error"):
		_fail(str(next["error"]))
		return
	if save_path != "":
		DirAccess.make_dir_recursive_absolute(save_path.get_base_dir())
		var file := FileAccess.open(save_path + ".tmp", FileAccess.WRITE)
		if file != null:
			file.store_string(JSON.stringify(next, "  ", false))
			file.close()
			DirAccess.rename_absolute(save_path + ".tmp", save_path)
	profile = CustomBook.attach_custom_book(next, custom_book)

func _write_json(path: String, value: Variant) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var file := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify(value, "", false))
		file.close()
		DirAccess.rename_absolute(path + ".tmp", path)

# ---------------------------------------------------------------- 派生状态

func _word() -> Variant:
	if mission != null:
		var item: Variant = mission.item(index)
		if item is Dictionary:
			return item.get("word")
		return null
	if pool.is_empty():
		return null
	return pool[index % pool.size()]

func _recalling() -> bool:
	if mission != null:
		var item: Variant = mission.item(index)
		if item is Dictionary:
			return str(item.get("mode", "learn")) != "learn"
		return false
	if stage == null:
		return false
	return bool(stage.get("recall", false))

func _expected() -> Variant:
	if chanting and state != null:
		var skill: Variant = GameData.character_skills().get(str(state.get("avatar", "")))
		if skill is Dictionary:
			return skill.get("chant")
		return null
	var word: Variant = _word()
	if word == null:
		return null
	if stage != null and str(stage.get("lesson", "")) == "sentence":
		return word.get("example")
	return word.get("word")

func _phone_mode() -> String:
	var settings: Dictionary = study.data.get("settings", {})
	var mobile: Variant = settings.get("mobileAnswerMode")
	if ChoiceQuestions.is_choice(mobile):
		return str(mobile)
	return "choose_word" if str(settings.get("answerMode", "")) == "choose_word" else "choose_meaning"

func _choice_mode() -> bool:
	if stage == null:
		return false
	if not bool(stage.get("bookMode", false)) and not bool(stage.get("touchChoices", false)):
		return false
	return ChoiceQuestions.is_choice(stage.get("answerMode"))

func _choice() -> Variant:
	if not _choice_mode() or chanting:
		return null
	var word: Variant = _word()
	if word == null:
		return null
	var token := str(run_id) + ":" + str(index)
	if choice_question is Dictionary and str(choice_question.get("token", "")) == token:
		return choice_question
	var active := str(stage.get("pack", "")) if bool(stage.get("bookMode", false)) else str(book_settings.get("selected", ""))
	var book := "cet4" if (not bool(stage.get("bookMode", false)) and active == CustomBook.CUSTOM_BOOK_ID) else active
	choice_question = ChoiceQuestions.create_choice(word, book, str(stage.get("answerMode", "")), token, null, {
		"profile": profile, "difficulty": stage.get("difficulty", "all"),
	})
	return choice_question

func _stopped() -> bool:
	if paused:
		return true
	if _choice_mode():
		return false
	return stage != null and str(stage.get("lesson", "")) == "listening" and (not heard or playing)

# ---------------------------------------------------------------- 开局

func _start(id: String) -> void:
	if id.begins_with("boss:director:"):
		_start_boss({"id": id.split(":")[2], "recall": bool(stage.get("recall", true)) if stage != null else true})
		return
	if id.begins_with("book:"):
		_start_book(id.substr(5), bool(book_settings.get("recall", false)))
		return
	var found: Variant = null
	for item in GameData.expedition():
		if str(item.get("id", "")) == id:
			found = item
			break
	if found == null or not ExpeditionCore.stage_unlocked(profile, id):
		_fail("请先完成前一段航路。")
		return
	var stage_data: Dictionary = found.duplicate(true)
	var listening := str(stage_data.get("lesson", "")) == "listening"
	var source: Array = []
	if str(stage_data.get("pack", "")) == "human":
		for word in GameData.words():
			for clip in GameData.human_clips():
				if str(clip.get("word", "")) == str(word.get("word", "")):
					source.append(word)
					break
	else:
		source = LearningCore.select_words(profile, str(stage_data.get("pack", "")), 60)
	var next_pool: Array = []
	var max_length := int(stage_data.get("maxLength", 0))
	for word in source:
		if word is Dictionary:
			if max_length > 0 and str(word.get("word", "")).length() > max_length:
				continue
			if listening:
				var has_other := false
				for other in GameData.words():
					if str(other.get("id", "")) == str(word.get("id", "")) and str(other.get("pack", "")) != "beginner":
						has_other = true
						break
				if not has_other:
					continue
			elif str(stage_data.get("lesson", "")) == "sentence" and not str(word.get("example", "")):
				continue
			next_pool.append(word)
	if next_pool.is_empty():
		_fail("这个主题暂没有可练习的内容。")
		return
	var avatar := str(profile.get("avatar", "mage"))
	var companion := "moon"
	var stats: Dictionary = LearningCore.profile_stats(profile)
	for spirit in GameData.spirits():
		if str(spirit.get("id", "")) == str(profile.get("companion", "")) and int(stats.get("battles", 0)) >= int(spirit.get("threshold", 0)):
			companion = str(spirit.get("id"))
			break
	stage = stage_data.duplicate(true)
	if phone_layout:
		stage["lesson"] = "vocabulary"
		stage["touchChoices"] = true
		stage["answerMode"] = _phone_mode()
	pool = next_pool
	index = 0
	attempts = []
	result = null
	peak = 0
	lesson = null
	last_answer = null
	mission = null
	hinted = false
	wrong = false
	chanting = false
	heard = false
	playing = false
	paused = false
	cooldown = 0.0
	cooldown_kind = ""
	run_id = "expedition:" + id + ":" + _uuid()
	choice_question = null
	learning_rewards = {"xp": 0, "coins": 0, "newWords": 0, "reviewWords": 0}
	state = DuelEngine.create_duel(str(stage_data.get("difficulty", "normal")), avatar, companion,
		int(GrowthCore.hero_bond(profile, avatar).get("rank", 0)),
		int(GrowthCore.spirit_bond(profile, companion).get("rank", 0)),
		bool(stage_data.get("seal", false)), {
			"monster": stage_data.get("monster"),
			"hp": stage_data.get("hp"),
			"elite": stage_data.get("boss", false),
			"rune": ExpeditionCore.active_rune(profile),
		})
	state = Progression.apply_level_perks(profile, state)
	var deployment: Dictionary = Recruitment.deploy_supplies(profile, state)
	if deployment.has("error"):
		_fail(str(deployment["error"]))
		return
	state = deployment.get("state", state)
	deployed_supplies = deployment.get("used", [])
	if deployment.get("profile", profile) != profile:
		_save(deployment.get("profile"))

func _select_book(id: String, recall: Variant = null) -> void:
	var keep := bool(book_settings.get("recall", false)) if recall == null else bool(recall)
	var book: Dictionary = WordBooks.require_book(id, profile)
	if book.has("error"):
		_fail(str(book["error"]))
		return
	if id != str(book_settings.get("selected", "")):
		study.configure({"selectedBook": id, "chapter": 0}, profile)
	book_settings = {"selected": id, "recall": keep}
	if save_path != "":
		_write_json(save_path + ".books.json", book_settings)

func _save_book_plan(p: Dictionary) -> void:
	var id := str(p.get("id", ""))
	var batch := int(p.get("batch", 0))
	var goal := int(p.get("goal", 0))
	var book: Dictionary = WordBooks.require_book(id, profile)
	if book.has("error"):
		_fail(str(book["error"]))
		return
	if not [5, 10, 15].has(batch) or not [5, 10, 20, 30].has(goal):
		_fail("请选择支持的每轮词数与每日目标。")
		return
	study.configure({
		"selectedBook": id, "batch": batch, "goal": goal,
		"difficulty": p.get("difficulty", "all"), "chapter": 0, "planMode": "daily",
	}, profile)
	book_settings["selected"] = id
	if save_path != "":
		_write_json(save_path + ".books.json", book_settings)

func _start_book(id: String, recall: bool = false, keep_plan: bool = false, difficulty: Variant = null) -> void:
	var book: Dictionary = WordBooks.require_book(id, profile)
	if book.has("error"):
		_fail(str(book["error"]))
		return
	if not keep_plan:
		_select_book(id, recall)
		if _error != "":
			return
	_start("bridge-1")
	if _error != "":
		return
	var diff: Variant = difficulty
	if diff == null:
		diff = study.data.get("settings", {}).get("difficulty", "all")
	var next_stage: Dictionary = stage.duplicate(true)
	next_stage["id"] = "book:" + id
	next_stage["name"] = book.get("name", id)
	next_stage["region"] = "词书训练"
	next_stage["pack"] = id
	next_stage["bookMode"] = true
	next_stage["difficulty"] = diff
	next_stage["recall"] = recall
	next_stage["reward"] = 0
	next_stage["answerMode"] = _phone_mode() if phone_layout else str(study.data.get("settings", {}).get("answerMode", "spelling"))
	stage = next_stage
	pool = WordBooks.book_pool(id, profile, 60, str(diff))
	run_id = "wordbook:" + id + ":" + _uuid()

func _start_study(retry: bool = false, planned: Variant = null) -> void:
	var selected: Dictionary
	var pool_next: Array = []
	if planned != null:
		selected = planned
	elif retry:
		var weak: Array = []
		if mission != null:
			var summary: Dictionary = mission.summary(index)
			weak = summary.get("weakWords", [])
		var weak_ids := {}
		for w in weak:
			if w is Dictionary:
				weak_ids[str(w.get("id", ""))] = true
		for w in pool:
			if w is Dictionary and weak_ids.has(str(w.get("id", ""))):
				pool_next.append(w)
		selected = {"pool": pool_next, "settings": {"source": "session", "recall": true}, "sourceLabel": "本局薄弱词"}
	else:
		selected = study.selection(str(book_settings.get("selected", "")), profile)
	if selected.has("error"):
		_fail(str(selected["error"]))
		return
	if planned != null or not retry:
		pool_next = selected.get("pool", [])
	if pool_next.is_empty():
		_fail("当前范围没有可练单词，请调整词汇难度、学习范围或词性。")
		return
	var settings: Dictionary = selected.get("settings", {})
	var recall := bool(settings.get("recall", false))
	var id := str(stage.get("pack", "")) if retry and stage != null else str(book_settings.get("selected", ""))
	var difficulty: Variant = "all" if str(settings.get("source", "")) == "saved" else (stage.get("difficulty", "all") if retry and stage != null else settings.get("difficulty", "all"))
	var keep_plan := str(settings.get("source", "")) == "saved"
	_start_book(id, recall, keep_plan, difficulty)
	if _error != "":
		return
	pool = pool_next
	var next_stage: Dictionary = stage.duplicate(true)
	next_stage["studyMode"] = true
	if str(settings.get("source", "")) == "saved":
		next_stage["name"] = str(selected.get("sourceLabel", ""))
	else:
		next_stage["name"] = str(WordBooks.require_book(id, profile).get("name", id)) + " · " + str(selected.get("sourceLabel", ""))
	next_stage["region"] = "学习行动"
	stage = next_stage
	run_id = "study:" + id + ":" + _uuid()
	mission = StudyMission.new(pool, recall, str(stage.get("answerMode", "spelling")))
	var ids: Array = []
	for w in pool:
		if w is Dictionary:
			ids.append(w.get("id"))
	lesson = {"total": mission.items.size(), "completed": 0, "wave": 1, "source": settings.get("source", ""), "recall": recall, "words": ids}

func _favorites() -> Dictionary:
	var ids: Array = profile.get("notebook", {}).get("saved", [])
	var book_words := _favorite_book_words()
	if _favorite_for == null or _favorite_for != profile:
		var legacy_ids := {}
		for id in ids:
			if not book_words.has(str(id)):
				legacy_ids[str(id)] = true
		var legacy := {}
		if not legacy_ids.is_empty():
			for word in _all_study_words(profile):
				if legacy_ids.has(str(word.get("id", ""))):
					legacy[str(word.get("id", ""))] = word
		var rows: Array = []
		var reversed_ids: Array = ids.duplicate()
		reversed_ids.reverse()
		for id in reversed_ids:
			var key := str(id)
			if book_words.has(key):
				rows.append(book_words[key])
			elif legacy.has(key):
				rows.append(legacy[key])
		_favorite_rows = rows
		_favorite_for = profile
	var all: Array = _favorite_rows if _favorite_rows != null else []
	var count := all.size()
	var pages: int = maxi(1, int(ceil(float(count) / float(FAVORITES_PAGE_SIZE))))
	var page: int = mini(favorites_page, pages - 1)
	var start := page * FAVORITES_PAGE_SIZE
	return {
		"count": count, "page": page, "pages": pages,
		"rows": all.slice(start, mini(start + FAVORITES_PAGE_SIZE, count)),
	}

func _favorite_book_words() -> Dictionary:
	# 与 session.mjs 的模块级 favoriteBookWords 一致：内置词书只构建一次。
	if _book_words_cache != null:
		return _book_words_cache
	var map := {}
	for book in WordBooks.books():
		for word in WordBooks.all_book_words(str(book.get("id", "")), profile):
			if word is Dictionary:
				map[str(word.get("id", ""))] = word
	_book_words_cache = map
	return map

func _all_study_words(_p: Dictionary) -> Array:
	var out: Array = []
	out.append_array(GameData.words())
	out.append_array(GameData.academic_words())
	out.append_array(profile.get("notebook", {}).get("custom", []))
	return out

func _start_boss(p: Dictionary) -> void:
	var id := str(p.get("id", book_settings.get("selected", "")))
	var recall := bool(p.get("recall", true))
	var difficulty := str(p.get("difficulty", study.data.get("settings", {}).get("difficulty", "all")))
	if not WordBooks.word_difficulties().has(difficulty):
		_fail("请选择有效的词汇难度。")
		return
	var boss_pool: Variant = DirectorBoss.director_pool(id, study, profile, null, difficulty)
	if boss_pool == null or (boss_pool is Dictionary and boss_pool.has("error")):
		_fail(str(boss_pool.get("error", "无法开始总监试炼。")))
		return
	_start_book(id, recall, false, difficulty)
	if _error != "":
		return
	pool = boss_pool
	var next_stage: Dictionary = stage.duplicate(true)
	next_stage["id"] = "boss:director:" + id
	next_stage["name"] = str(DirectorBoss.DIRECTOR_RULES.get("name", "")) + " · 百词挑战"
	next_stage["region"] = "总监试炼"
	next_stage["monster"] = "director"
	next_stage["boss"] = true
	next_stage["bossMode"] = true
	next_stage["recall"] = recall
	next_stage["hp"] = DirectorBoss.DIRECTOR_RULES.get("hp")
	stage = next_stage
	state = DirectorBoss.create_director(state)
	run_id = "director:" + id + ":" + _uuid()
	var ids: Array = []
	for w in pool:
		if w is Dictionary:
			ids.append(w.get("id"))
	lesson = {"total": 100, "completed": 0, "wave": 1, "source": "director", "recall": recall, "words": ids}

# ---------------------------------------------------------------- 结算

func _settle() -> void:
	if state == null or state.get("outcome") == null or result != null:
		return
	var sentence := str(stage.get("lesson", "")) == "sentence"
	var record := {
		"id": run_id,
		"avatar": state.get("avatar"),
		"companion": state.get("companion"),
		"kind": stage.get("lesson"),
		"outcome": state.get("outcome"),
		"title": "%s · %s · %s" % [stage.get("region", ""), stage.get("name", ""), "决斗胜利" if state.get("outcome") == "victory" else "决斗落败"],
		"date": _iso_now(),
		"correct": int(state.get("hits", 0)),
		"total": int(state.get("hits", 0)) + int(state.get("mistakes", 0)),
		"duration": maxi(1, int(round(float(state.get("elapsed", 0)) / 1000.0))),
		"ultimates": int(state.get("ultimateUses", 0)),
		"xp": 0,
		"words": attempts.duplicate(true),
	}
	if not bool(stage.get("bookMode", false)):
		record["expedition"] = {"stage": stage.get("id"), "hp": state.get("playerHp")}
	record["xp"] = (int(state.get("hits", 0)) - int(state.get("ultimateUses", 0))) * (8 if sentence else 5) + int(state.get("ultimateUses", 0)) * 8 + (20 if state.get("outcome") == "victory" else (5 if int(state.get("hits", 0)) > 0 else 0))
	if bool(stage.get("bookMode", false)):
		record["xp"] = learning_rewards.get("xp", 0)
		var rewards: Dictionary = learning_rewards.duplicate(true)
		rewards["credited"] = true
		record["rewards"] = rewards
		var before := profile
		var next: Dictionary = LearningCore.record_result(before, record)
		if next.has("error"):
			_fail(str(next["error"]))
			return
		var settled: Dictionary = next.duplicate(true)
		settled["xp"] = before.get("xp", 0)
		var growth: Dictionary = before.get("growth", {}).duplicate(true)
		growth["settled"] = next.get("growth", {}).get("settled")
		settled["growth"] = growth
		_save(settled)
	else:
		var next := LearningCore.record_result(profile, record)
		if next.has("error"):
			_fail(str(next["error"]))
			return
		_save(next)
	var source_words := {}
	for word in pool:
		if word is Dictionary:
			source_words[str(word.get("id", ""))] = word
	var review := {}
	var order: Array = []
	for row in attempts:
		if not row is Dictionary:
			continue
		var id := str(row.get("id", ""))
		if not review.has(id):
			var src: Dictionary = source_words.get(id, {})
			review[id] = {
				"word": src.get("word"), "meaning": src.get("meaning"),
				"expected": src.get("example") if sentence else "",
				"mistakes": 0, "lastCorrect": false,
			}
			order.append(id)
		if not bool(row.get("correct", false)):
			review[id]["mistakes"] = int(review[id]["mistakes"]) + 1
		review[id]["lastCorrect"] = bool(row.get("correct", false))
	var rows: Array = []
	for id in order:
		rows.append(review[id])
	var final := record.duplicate(true)
	final["review"] = rows
	result = final

# ---------------------------------------------------------------- 主命令

func command(action: String, payload: Dictionary = {}) -> Dictionary:
	_error = ""
	_extra = {}
	_run(action, payload)
	if _error != "":
		return {"ok": false, "error": _error}
	var snap := _snapshot()
	snap["ok"] = true
	if not _extra.is_empty():
		snap.merge(_extra, true)
	return snap

func _run(action: String, p: Dictionary) -> void:
	if phone_layout and stage != null and not bool(stage.get("touchChoices", false)) and (state == null or state.get("outcome") == null):
		stage["touchChoices"] = true
		stage["answerMode"] = _phone_mode()
		stage["lesson"] = "vocabulary"
		chanting = false
		if choice_question is Dictionary and not bool(choice_question.get("answered", false)):
			choice_question = null
		if mission != null and not bool(mission.choice):
			mission.choice = true
			mission.answer_mode = _phone_mode()

	var choice_answer: Variant = null
	if action == "choose":
		var q: Variant = _choice()
		if q == null or str(q.get("token", "")) != str(p.get("token", "")):
			_fail("题目已更新，请选择当前选项。")
			return
		var selected: Variant = null
		for option in q.get("options", []):
			if str(option.get("id", "")) == str(p.get("option", "")):
				selected = option
				break
		if selected == null:
			_fail("请选择当前题目的一个选项。")
			return
		if bool(q.get("answered", false)) or _stopped() or (state != null and state.get("outcome") != null) or cooldown > 0:
			return
		q["answered"] = true
		q["selected"] = selected.get("id")
		q["correct"] = selected.get("correct")
		choice_answer = selected
		action = "submit"
		p = {"text": _expected() if bool(selected.get("correct", false)) else "__incorrect_choice__"}
	elif action == "submit" and _choice_mode() and not chanting:
		_fail("当前为选择题，请点选答案。")
		return

	if action == "start":
		_start(str(p.get("id", "")))
	if action == "book_select":
		_select_book(str(p.get("id", "")), p.get("recall", book_settings.get("recall")))
	if action == "book_plan_save":
		_save_book_plan(p)
	if action == "custom_book_preview":
		var preview: Dictionary = CustomBook.preview_custom_book(custom_book, p.get("text", ""), Callable(WordBooks, "lookup_builtin_meaning"))
		preview["requestId"] = p.get("requestId")
		_extra = {"customBookPreview": preview}
		return
	if action == "custom_book_save":
		if state != null and state.get("outcome") == null:
			_fail("请先完成当前行动，再编辑自定义词书。")
			return
		var book: Dictionary = CustomBook.edit_custom_book(custom_book, p, Callable(WordBooks, "lookup_builtin_meaning"))
		if book.has("error"):
			_fail(str(book["error"]))
			return
		if custom_book_path != "":
			var rows: Array = []
			for w in book.get("words", []):
				if str(w.get("example", "")) or str(w.get("translation", "")):
					rows.append([w.get("id"), w.get("word"), w.get("meaning"), w.get("example"), w.get("translation")])
				else:
					rows.append([w.get("id"), w.get("word"), w.get("meaning")])
			_write_json(custom_book_path, {"name": book.get("name", ""), "rows": rows})
		custom_book = book
		var notebook: Dictionary = profile.get("notebook", _empty_notebook()).duplicate(true)
		notebook["customBookLocal"] = true
		var merged := profile.duplicate(true)
		merged["notebook"] = notebook
		_save(merged)
	if action == "start_book":
		var id := str(p.get("id", book_settings.get("selected", "")))
		if WordBooks.words_at_difficulty(id, profile, str(study.data.get("settings", {}).get("difficulty", "all"))).is_empty():
			_fail("当前难度没有词条，请调整筛选。")
			return
		_start_book(id, bool(p.get("recall", false)))
	if action == "study_settings":
		study.configure(p, profile)
	if action == "study_start":
		if bool(p.get("includeStudied", false)):
			_start_study(false, study.selection(str(book_settings.get("selected", "")), profile, {"source": "all", "pos": "all", "chapter": 0}))
		else:
			_start_study(false, null)
	if action == "daily_start":
		if state != null and state.get("outcome") == null:
			_fail("请先继续并完成当前行动，再开始新的计划。")
			return
		var plan: Variant = study.daily_selection(str(book_settings.get("selected", "")), profile)
		if plan is Dictionary and plan.has("error"):
			_fail(str(plan["error"]))
			return
		if not ["learn", "review"].has(str(plan.get("action", ""))):
			_fail(str(plan.get("detail", "")))
			return
		_start_study(false, plan)
	if action == "boss_start":
		_start_boss(p)
	if action == "retry_study":
		if mission == null or state == null or state.get("outcome") == null:
			_fail("请先完成本轮学习，再复测薄弱词。")
			return
		_start_study(true, null)
	if action == "review_start":
		study.configure({"source": "due", "pos": "all", "chapter": 0, "recall": true})
		_start_study(false, null)
	if action == "memory_select":
		memory_word = str(p.get("id", ""))
	if action == "memory_page":
		memory_page = maxi(0, int(p.get("page", 0)))
	if action == "favorites_page":
		favorites_page = maxi(0, int(p.get("page", 0)))
	if action == "favorite_review":
		if state != null and state.get("outcome") == null:
			_fail("请先完成当前行动，再开始收藏复习。")
			return
		var fav: Dictionary = _favorites()
		if fav.get("rows", []).is_empty():
			_fail("还没有可复习的收藏单词。")
			return
		_start_study(false, {"pool": fav.get("rows", []), "settings": {"source": "saved", "recall": true}, "sourceLabel": "收藏单词复习"})
	if action == "check_in":
		if state != null and state.get("outcome") == null:
			_fail("请先完成当前行动，再完成今日打卡。")
			return
		study.check_in()
	if action == "tick" and state != null and state.get("outcome") != null and _choice_mode() and choice_question is Dictionary and bool(choice_question.get("answered", false)) and not paused:
		cooldown = maxf(0.0, cooldown - maxf(0.0, minf(_num(p.get("delta")), 500.0)))
	elif action == "tick" and state != null and state.get("outcome") == null:
		var dt := maxf(0.0, minf(_num(p.get("delta")), 500.0))
		var q: Variant = _choice()
		var choice_recap := _choice_mode() and q is Dictionary and bool(q.get("answered", false)) and not chanting
		var recap := (bool(stage.get("studyMode", false)) or choice_recap) and cooldown_kind == "word" and cooldown > 0
		if not _stopped():
			if bool(stage.get("bossMode", false)):
				state = DirectorBoss.advance_director(state, dt)
			else:
				state = DuelEngine.advance_duel(state, maxf(0.0, dt - cooldown) if recap else dt)
		var pause_feedback := paused if choice_recap else ((bool(stage.get("studyMode", false)) or bool(stage.get("bossMode", false))) and _stopped())
		if cooldown > 0 and not pause_feedback:
			cooldown = maxf(0.0, cooldown - dt)
			if cooldown <= 0 and state.get("outcome") == null:
				if cooldown_kind == "ultimate":
					chanting = false
				else:
					index += 1
					heard = false
					hinted = false
					wrong = false
	var word: Variant = _word()
	if action == "submit" and state != null and state.get("outcome") == null and not _stopped() and cooldown <= 0 and str(p.get("text", "")).strip_edges() != "":
		var previous: Dictionary = state
		var assisted := (hinted if choice_answer != null else (chanting or hinted or (str(stage.get("lesson", "")) != "listening" and not _recalling())))
		state = DuelEngine.cast_ultimate(previous, str(p.get("text", ""))) if chanting else DuelEngine.cast_word(previous, str(p.get("text", "")), _expected(), "sentence" if str(stage.get("lesson", "")) == "sentence" else "word")
		if bool(stage.get("bossMode", false)):
			state = DirectorBoss.director_cast(previous, state, chanting)
		var success := int(state.get("hits", 0)) > int(previous.get("hits", 0))
		if not chanting and word != null:
			attempts.append({"id": word.get("id"), "correct": success, "hinted": choice_answer != null or assisted or wrong})
			last_answer = study.record(word, success, assisted or wrong, {
				"attempt": run_id + ":" + str(index),
				"recall": choice_answer == null and (_recalling() or str(stage.get("lesson", "")) == "listening"),
				"corrected": wrong,
				"answerMode": stage.get("answerMode") if choice_answer != null else "spelling",
			})
			if bool(stage.get("bookMode", false)):
				var credited: Dictionary
				if choice_answer != null:
					credited = Recruitment.award_recognition(profile, word, last_answer, int(study.now()), str(state.get("avatar", "")))
				else:
					credited = Recruitment.award_recall(profile, word, last_answer, int(study.now()), str(state.get("avatar", "")))
				if credited.has("error"):
					_fail(str(credited["error"]))
					return
				last_answer["reward"] = credited.get("reward")
				if credited.get("profile", profile) != profile:
					var reward: Dictionary = credited.get("reward", {})
					_save(credited.get("profile"), str(reward.get("reason", "")) + " · " + str(word.get("word", "")))
					if _error != "":
						return
					learning_rewards["xp"] = int(learning_rewards.get("xp", 0)) + int(reward.get("xp", 0))
					learning_rewards["coins"] = int(learning_rewards.get("coins", 0)) + int(reward.get("coins", 0))
					var key := "newWords" if str(reward.get("kind", "")) == "new" else "reviewWords"
					learning_rewards[key] = int(learning_rewards.get(key, 0)) + 1
			if mission != null:
				mission.record(index, last_answer)
				lesson["total"] = mission.items.size()
				if success and choice_answer == null:
					if bool(last_answer.get("independent", false)):
						last_answer["message"] = "独立回忆成功 · 复习排期已更新" if bool(last_answer.get("accepted", false)) else "本局回忆成功 · 长期复习排期保留"
					elif _recalling():
						var repeat := false
						for i in range(index + 1, mission.items.size()):
							if str(mission.items[i].get("word", {}).get("id", "")) == str(word.get("id", "")):
								repeat = true
								break
						last_answer["message"] = "已校正拼写 · 稍后再遮住答案复测" if repeat else "本词仍需巩固 · 保留后续复习任务"
					else:
						last_answer["message"] = "建立印象完成 · 稍后进入独立回忆"
			memory_word = str(word.get("id", ""))
			if (success or (choice_answer != null and mission != null)) and lesson != null:
				lesson["completed"] = int(lesson.get("completed", 0)) + 1
			if choice_answer != null and not success and bool(stage.get("bossMode", false)):
				pool.append(word)
		if success:
			peak = maxi(peak, int(state.get("combo", 0)))
			cooldown = 850.0 if chanting else (float(DirectorBoss.DIRECTOR_RULES.get("feedbackMs", 0)) if bool(stage.get("bossMode", false)) else (1600.0 if bool(stage.get("studyMode", false)) else 420.0))
			cooldown_kind = "ultimate" if chanting else "word"
		elif not chanting:
			wrong = true
		if choice_answer != null:
			cooldown = 350.0 if success else 700.0
			cooldown_kind = "word"
	if action == "pause":
		paused = bool(p.get("value", false))
	if action == "heard":
		heard = true
		playing = false
	if action == "audio":
		playing = true
	if action == "audio_stop":
		playing = false
	if action == "hint" and not _stopped():
		hinted = true
	if action == "hint" and stage != null and str(stage.get("lesson", "")) == "listening" and not paused:
		hinted = true
	var active := state != null and state.get("outcome") == null and not _stopped() and cooldown <= 0
	if action == "prepare" and active and not chanting:
		var spell: Variant = p.get("spell")
		if not [null, "surge", "ward"].has(spell):
			_fail("无效战技。")
			return
		state = DuelEngine.prepare_spell(state, spell)
	if action == "tactic" and active and not chanting:
		state = DuelEngine.cast_tactic(state)
	if action == "chant" and active and int(state.get("energy", 0)) >= 100:
		if bool(stage.get("touchChoices", false)):
			var before: Dictionary = state
			state = DuelEngine.cast_ultimate(before, str(GameData.character_skills().get(str(before.get("avatar", "")), {}).get("chant", "")))
			if bool(stage.get("bossMode", false)):
				state = DirectorBoss.director_cast(before, state, true)
			peak = maxi(peak, int(state.get("combo", 0)))
		else:
			chanting = not chanting
			state = DuelEngine.prepare_spell(state, null)
	if action == "companion":
		var spirit: Variant = null
		for item in GameData.spirits():
			if str(item.get("id", "")) == str(p.get("id", "")):
				spirit = item
				break
		var stats: Dictionary = LearningCore.profile_stats(profile)
		if spirit == null or int(stats.get("battles", 0)) < int(spirit.get("threshold", 0)):
			_fail("完成更多战斗后解锁。")
			return
		var next := profile.duplicate(true)
		next["companion"] = p.get("id")
		_save(next)
	if action == "avatar":
		if not GameData.all_operator_ids().has(p.get("id")):
			_fail("无效角色。")
			return
		if not Recruitment.is_unlocked(profile, str(p.get("id", ""))):
			_fail("这位干员尚未解锁。")
			return
		var next := profile.duplicate(true)
		next["avatar"] = p.get("id")
		_save(next)
	if action == "claim_levels":
		var next := Progression.claim_levels(profile)
		if next.has("error"):
			_fail(str(next["error"]))
			return
		_save(next, "学习升级奖励")
	if action == "supply_enabled":
		var next := Progression.set_supply_enabled(profile, str(p.get("id", "")), bool(p.get("enabled", false)))
		if next.has("error"):
			_fail(str(next["error"]))
			return
		_save(next)
	if action == "recruit_draw":
		var next := Recruitment.draw_recruit(profile, p.get("expectedSerial"), draw_only)
		if next.has("error"):
			_fail(str(next["error"]))
			return
		if next != profile:
			var draw: Dictionary = next.get("growth", {}).get("recruitment", {}).get("gacha", {}).get("lastDraw", {})
			var label := "招募新干员" if bool(draw.get("isNew", false)) else ("招募返币" if int(draw.get("version", 0)) == 2 else "招募重复干员 · 已返还哈弗币")
			_save(next, label)
	if action == "unlock_avatar":
		if draw_only:
			_fail("请前往干员招募进行抽卡。")
			return
		var next := Recruitment.recruit(profile, str(p.get("id", "")))
		if next.has("error"):
			_fail(str(next["error"]))
			return
		_save(next, "永久招募干员")
	if action == "buy_supply":
		var next := Recruitment.buy_supply(profile, str(p.get("id", "")))
		if next.has("error"):
			_fail(str(next["error"]))
			return
		_save(next, "购买" + ("防护补给" if str(p.get("id", "")) == "armor" else "战术电池"))
	if action == "upgrade":
		if str(p.get("kind", "")) == "hero" and not Recruitment.is_unlocked(profile, str(p.get("id", ""))):
			_fail("请先解锁这位干员。")
			return
		var next := GrowthCore.upgrade_bond(profile, str(p.get("kind", "")), str(p.get("id", "")))
		if next.has("error"):
			_fail(str(next["error"]).replace("星砂", "哈弗币"))
			return
		_save(next, "干员进阶" if str(p.get("kind", "")) == "hero" else "支援进阶")
	if action == "rune":
		var next := ExpeditionCore.improve_rune(profile, str(p.get("id", "")))
		if next.has("error"):
			_fail(str(next["error"]))
			return
		_save(next, "装备进阶")
	if action == "equip_rune":
		var next := ExpeditionCore.equip_rune(profile, p.get("id"))
		if next.has("error"):
			_fail(str(next["error"]))
			return
		_save(next)
	if action == "claim":
		var next := ExpeditionCore.claim_commission(profile, str(p.get("id", "")))
		if next.has("error"):
			_fail(str(next["error"]))
			return
		_save(next, "行动委托奖励")
	if action == "bookmark":
		var notebook: Dictionary = profile.get("notebook", _empty_notebook()).duplicate(true)
		if not notebook.has("saved"):
			notebook["saved"] = []
		if not notebook.has("custom"):
			notebook["custom"] = []
		if not notebook.has("notes"):
			notebook["notes"] = {}
		var id := str(p.get("id", word.get("id") if word != null else ""))
		var exists: bool = notebook["saved"].has(id)
		if id != "" and (word != null and id == str(word.get("id", "")) or (exists and p.get("saved") == false)):
			var keep := (not exists) if p.get("saved") == null else bool(p.get("saved"))
			if keep and not exists and notebook["saved"].size() >= 1000:
				_fail("已收藏 1000 个单词，请先移除部分收藏。")
				return
			if keep != exists:
				var definition: Variant = null
				var has_def := false
				for w in notebook["custom"]:
					if str(w.get("id", "")) == id:
						has_def = true
						break
				if keep and word != null and str(word.get("pack", "")) == CustomBook.CUSTOM_BOOK_ID and not has_def:
					definition = word
				var remove_definition: bool = not keep and bool(notebook.get("customBookLocal", false)) and id.begins_with("custom:term-") and not notebook["notes"].has(id)
				var custom: Array = notebook["custom"].duplicate()
				if definition != null:
					custom.append(definition)
				elif remove_definition:
					var filtered: Array = []
					for w in custom:
						if str(w.get("id", "")) != id:
							filtered.append(w)
					custom = filtered
				var saved: Array = notebook["saved"].duplicate()
				if keep:
					saved.append(id)
				else:
					var kept: Array = []
					for word_id in saved:
						if str(word_id) != id:
							kept.append(word_id)
					saved = kept
				notebook["custom"] = custom
				notebook["saved"] = saved
				var next := profile.duplicate(true)
				next["notebook"] = notebook
				_save(next)
	if lesson != null and not bool(stage.get("bossMode", false)) and state != null and state.get("outcome") != "defeat":
		if int(lesson.get("completed", 0)) >= int(lesson.get("total", 0)):
			state["outcome"] = "victory"
		elif state.get("outcome") == "victory":
			lesson["wave"] = int(lesson.get("wave", 1)) + 1
			state["outcome"] = null
			state["botHp"] = state.get("enemyMaxHp")
	_settle()

# ---------------------------------------------------------------- 快照

func _snapshot() -> Dictionary:
	var derived := _profile_snapshot()
	var s: Variant = state
	var word: Variant = _word()
	var final_feedback: bool = s != null and s.get("outcome") != null and _choice_mode() and choice_question is Dictionary and bool(choice_question.get("answered", false)) and cooldown_kind == "word" and cooldown > 0
	var out := derived.duplicate(true)
	out["profile"] = profile
	if final_feedback:
		var shown: Dictionary = s.duplicate(true)
		shown["outcome"] = null
		out["state"] = shown
	else:
		out["state"] = s
	if stage != null:
		var st: Dictionary = stage.duplicate(true)
		st["recall"] = _recalling()
		out["stage"] = st
	else:
		out["stage"] = null
	out["word"] = word
	out["learningRewards"] = learning_rewards
	out["bookSettings"] = book_settings
	out["deployedSupplies"] = deployed_supplies
	out["leaderboardWorship"] = null
	out["study"] = study.summary(str(book_settings.get("selected", "")), profile)
	out["lesson"] = lesson
	out["learningMission"] = mission.summary(index) if mission != null else null
	out["memory"] = study.memory_summary(str(book_settings.get("selected", "")), profile, memory_word, memory_page)
	out["lastAnswer"] = last_answer
	if draw_only:
		out["favorites"] = _favorites()
		out["wordSaved"] = profile.get("notebook", {}).get("saved", []).has(word.get("id") if word != null else null)
	out["boss"] = DirectorBoss.director_snapshot(s, attempts) if stage != null and bool(stage.get("bossMode", false)) else null
	out["answerFeedback"] = bool(((bool(stage.get("studyMode", false)) or bool(stage.get("bossMode", false)) if stage != null else false) and cooldown_kind == "word" and cooldown > 0 and last_answer is Dictionary and bool(last_answer.get("correct", false)) and not chanting))
	out["choice"] = ChoiceQuestions.public_choice(_choice())
	if chanting or hinted or (stage != null and str(stage.get("lesson", "")) != "listening" and not _recalling()):
		out["prompt"] = _expected() if _expected() != null else ""
	elif stage != null and str(stage.get("lesson", "")) == "sentence":
		out["prompt"] = word.get("translation") if word != null else null
	elif stage != null and str(stage.get("lesson", "")) == "listening":
		out["prompt"] = "听音后拼写"
	else:
		out["prompt"] = word.get("meaning") if word != null else null
	out["index"] = index
	out["chanting"] = chanting
	out["hinted"] = hinted
	out["heard"] = heard
	out["playing"] = playing
	out["paused"] = paused
	out["stopped"] = _stopped()
	out["cooldown"] = cooldown
	out["attempts"] = attempts
	out["peak"] = peak
	out["result"] = null if final_feedback else result
	if s != null:
		out["intent"] = DirectorBoss.director_intent(s) if bool(stage.get("bossMode", false)) else DuelEngine.enemy_intent(s)
	else:
		out["intent"] = null
	if word != null:
		if stage != null and str(stage.get("pack", "")) == "human":
			out["audio"] = _human_clip(str(word.get("word", "")))
		else:
			var kind := "sentence" if stage != null and str(stage.get("lesson", "")) == "sentence" else "word"
			out["audio"] = "/audio/%s-%s.wav" % [kind, word.get("id")]
	else:
		out["audio"] = null
	out["collection"] = _collection_snapshot()
	return out

func _human_clip(value: String) -> Variant:
	for clip in GameData.human_clips():
		if str(clip.get("word", "")) == value:
			return clip.get("file")
	return null

func _profile_snapshot() -> Dictionary:
	var stats: Dictionary = LearningCore.profile_stats(profile)
	var level: Dictionary = Progression.learning_level(profile.get("xp", 0))
	stats["level"] = level.get("level", 1)
	stats["levelProgress"] = level.get("progress", 0)
	stats["levelRequired"] = level.get("required", 0)

	var stages: Array = []
	for item in GameData.expedition():
		var row: Dictionary = item.duplicate(true)
		row["unlocked"] = ExpeditionCore.stage_unlocked(profile, str(item.get("id", "")))
		var clears: Dictionary = profile.get("expedition", {}).get("clears", {})
		row["stars"] = int(clears.get(str(item.get("id", "")), {}).get("stars", 0))
		stages.append(row)

	var spirits: Array = []
	for spirit in GameData.spirits():
		var row: Dictionary = spirit.duplicate(true)
		row["unlocked"] = int(stats.get("battles", 0)) >= int(spirit.get("threshold", 0))
		row["bond"] = GrowthCore.spirit_bond(profile, str(spirit.get("id", "")))
		row["skill"] = GameData.spirit_skills().get(str(spirit.get("id", "")))
		spirits.append(row)

	var avatars: Array = []
	for id in GameData.all_operator_ids():
		if draw_only or str(id) != "wildfire" or Recruitment.is_unlocked(profile, str(id)):
			var row: Dictionary = {"id": id}
			row.merge(GameData.characters().get(str(id), {}), true)
			row.merge(GameData.character_skills().get(str(id), {}), true)
			row["bond"] = GrowthCore.hero_bond(profile, str(id))
			avatars.append(row)

	var runes: Array = []
	for id in GameData.runes():
		var row: Dictionary = {"id": id}
		row.merge(GameData.runes()[id], true)
		row["rank"] = int(profile.get("expedition", {}).get("runes", {}).get(str(id), 0))
		runes.append(row)

	var commissions: Array = []
	var claims: Array = profile.get("expedition", {}).get("claims", [])
	for c in ExpeditionCore.commissions():
		commissions.append({
			"id": c.get("id"), "name": c.get("name"), "detail": c.get("detail"),
			"reward": c.get("reward"), "progress": ExpeditionCore.commission_progress(profile, str(c.get("id", ""))),
			"target": c.get("target"), "claimed": claims.has(c.get("id")),
		})

	return {
		"stats": stats,
		"progression": Progression.progression_summary(profile),
		"recruitment": Recruitment.recruitment_summary(profile, draw_only),
		"books": WordBooks.book_catalog(profile, study),
		"customBook": CustomBook.custom_book_editor(profile),
		"stages": stages,
		"spirits": spirits,
		"avatars": avatars,
		"runes": runes,
		"commissions": commissions,
	}

func _collection_snapshot() -> Array:
	var saved: Array = profile.get("notebook", {}).get("saved", [])
	var seen := {}
	for word in _all_study_words(profile):
		if word is Dictionary:
			seen[str(word.get("id", ""))] = word
	for word in CustomBook.active_custom_words(profile):
		if word is Dictionary:
			seen[str(word.get("id", ""))] = word
	var out: Array = []
	var words_db: Dictionary = profile.get("words", {})
	var cards: Dictionary = study.data.get("cards", {})
	for id in seen:
		var word: Dictionary = seen[id]
		if not (words_db.has(id) or cards.has(id) or saved.has(id)):
			continue
		var memory: Dictionary = study.word_status(word, profile)
		var row: Dictionary = word.duplicate(true)
		row["attempts"] = 0
		row["correct"] = 0
		row["streak"] = 0
		row.merge(words_db.get(id, {}), true)
		row["memoryStatus"] = memory.get("status")
		row["reviewIn"] = memory.get("reviewIn")
		row["needsReview"] = not bool(memory.get("stable", false))
		out.append(row)
	return out

# ---------------------------------------------------------------- 工具

func _empty_notebook() -> Dictionary:
	return {"saved": [], "notes": {}, "custom": []}

func _num(value: Variant) -> float:
	if value == null:
		return 0.0
	return float(value)

func _uuid() -> String:
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	return "%08x-%04x-%04x-%04x-%012x" % [rng.randi(), rng.randi_range(0, 0xffff), rng.randi_range(0, 0xffff), rng.randi_range(0, 0xffff), rng.randi()]

func _iso_now() -> String:
	var now := Time.get_datetime_dict_from_system(true)
	return "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ" % [now.year, now.month, now.day, now.hour, now.minute, now.second, int(Time.get_ticks_msec() % 1000)]
