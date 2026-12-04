extends RefCounted

# 学习核心：空存档、存档解析/迁移、结算、选词与统计。
# 由 legacy/packages/client/src/academy/learning-core.ts 逐行移植。

const GameData = preload("res://scripts/bridge_core/game_data.gd")
const ExpeditionCore = preload("res://scripts/bridge_core/expedition_core.gd")
const GrowthCore = preload("res://scripts/bridge_core/growth_core.gd")

const SPIRIT_IDS := ["moon", "leaf", "spark", "sun"]
const RECORD_KINDS := ["vocabulary", "reading", "typing", "sentence", "listening", "exam", "writing", "speaking"]
const TRIAL_IDS := ["listening", "reading", "writing", "speaking"]
const DRAFT_CHECKS := ["task", "cohesion", "lexis", "grammar", "fluency", "pronunciation"]

static var _operators: Array = []
static var _iso_regex: RegEx = null
static var _ws_regex: RegEx = null
static var _word_regex: RegEx = null
static var _custom_id_regex: RegEx = null
static var _custom_word_regex: RegEx = null
static var _book_local_regex: RegEx = null
static var _listening_questions: Array = []
static var _reading_questions: Array = []

static func _operator_ids() -> Array:
	if _operators.is_empty():
		_operators = GameData.all_operator_ids()
	return _operators


static func _is_num(v: Variant) -> bool:
	if typeof(v) == TYPE_INT:
		return true
	if typeof(v) == TYPE_FLOAT:
		return is_finite(float(v))
	return false


static func _num(v: Variant) -> float:
	if _is_num(v):
		return float(v)
	return 0.0


static func _is_integer_number(v: Variant) -> bool:
	if typeof(v) == TYPE_INT:
		return true
	if typeof(v) == TYPE_FLOAT:
		var f := float(v)
		return is_finite(f) and f == floor(f)
	return false


static func _finite_non_negative(v: Variant) -> bool:
	return _is_num(v) and float(v) >= 0.0


static func _is_truthy(v: Variant) -> bool:
	if v == null:
		return false
	match typeof(v):
		TYPE_BOOL:
			return bool(v)
		TYPE_INT:
			return int(v) != 0
		TYPE_FLOAT:
			return float(v) != 0.0 and not is_nan(float(v))
		TYPE_STRING:
			return str(v) != ""
		_:
			return true


static func _js_round(x: float) -> int:
	if x >= 0.0:
		return int(floor(x + 0.5))
	return int(-floor(-x + 0.5))


static func _norm_num(x: float) -> Variant:
	if is_finite(x) and x == floor(x) and abs(x) <= 9007199254740991.0:
		return int(x)
	return x


# ---------- 日期 ----------

static func _iso() -> RegEx:
	if _iso_regex == null:
		_iso_regex = RegEx.new()
		_iso_regex.compile("^(\\d{4})-(\\d{2})-(\\d{2})(?:[T ](\\d{2}):(\\d{2})(?::(\\d{2})(?:\\.(\\d{1,3}))?)?)?(Z|[+-]\\d{2}:?\\d{2})?$")
	return _iso_regex


# 将 ISO-8601 字符串解析为毫秒时间戳；无法解析时返回 -1（对应 JS 的 NaN）。
static func _date_ms(text: Variant) -> int:
	if not (text is String):
		return -1
	var m := _iso().search(text)
	if m == null:
		return -1
	var year := int(m.get_string(1))
	var month := int(m.get_string(2))
	var day := int(m.get_string(3))
	if month < 1 or month > 12 or day < 1 or day > 31:
		return -1
	var has_time := m.get_string(4) != ""
	var hour := int(m.get_string(4)) if has_time else 0
	var minute := int(m.get_string(5)) if has_time else 0
	var second := int(m.get_string(6)) if m.get_string(6) != "" else 0
	if hour > 23 or minute > 59 or second > 59:
		return -1
	var ms := 0
	var frac := m.get_string(7)
	if frac != "":
		ms = int(frac.to_int() * pow(10.0, 3 - frac.length()))
	var unix_sec := Time.get_unix_time_from_datetime_dict({
		"year": year, "month": month, "day": day,
		"hour": hour, "minute": minute, "second": second,
	})
	var zone := m.get_string(8)
	if zone == "":
		if has_time:
			var bias := int(Time.get_time_zone_from_system().get("bias", 0))
			unix_sec -= bias * 60
	elif zone != "Z":
		var sign := -1 if zone.begins_with("-") else 1
		var digits := zone.substr(1).replace(":", "")
		var offset := int(digits.substr(0, 2)) * 3600 + int(digits.substr(2, 2)) * 60
		unix_sec -= sign * offset
	return unix_sec * 1000 + ms


# 对应 new Date(ms).toLocaleDateString('en-CA')，即本地时区的 YYYY-MM-DD。
static func _local_date_key(ms: int) -> String:
	var bias := int(Time.get_time_zone_from_system().get("bias", 0))
	var t := Time.get_datetime_dict_from_unix_time(int(floor(float(ms) / 1000.0)) + bias * 60)
	return "%04d-%02d-%02d" % [t["year"], t["month"], t["day"]]


# ---------- 基础数据 ----------

static func _ws() -> RegEx:
	if _ws_regex == null:
		_ws_regex = RegEx.new()
		_ws_regex.compile("\\s+")
	return _ws_regex


static func _word_counter() -> RegEx:
	if _word_regex == null:
		_word_regex = RegEx.new()
		_word_regex.compile("[a-zA-Z0-9]+(?:['’-][a-zA-Z0-9]+)*")
	return _word_regex


static func _custom_id() -> RegEx:
	if _custom_id_regex == null:
		_custom_id_regex = RegEx.new()
		_custom_id_regex.compile("^custom:[a-z0-9-]{8,60}$")
	return _custom_id_regex


static func _custom_word() -> RegEx:
	if _custom_word_regex == null:
		_custom_word_regex = RegEx.new()
		_custom_word_regex.compile("^[a-zA-Z]+(?:[-' ][a-zA-Z]+)*$")
	return _custom_word_regex


static func _book_local_id() -> RegEx:
	if _book_local_regex == null:
		_book_local_regex = RegEx.new()
		_book_local_regex.compile("^custom:term-[a-z]+(?:[-01][a-z]+)*$")
	return _book_local_regex


static func _all_study_words(profile: Dictionary) -> Array:
	var words: Array = []
	words.append_array(GameData.words())
	words.append_array(GameData.academic_words())
	var notebook: Variant = profile.get("notebook", null)
	if notebook is Dictionary:
		var custom: Variant = notebook.get("custom", null)
		if custom is Array:
			words.append_array(custom)
	return words


# GDScript 没有 NFKC，这里用去首尾空白、小写与空白折叠近似。
static func _normal(text: String) -> String:
	return _ws().sub(text.strip_edges().to_lower(), " ", true)


static func _word_count(text: String) -> int:
	return _word_counter().search_all(text).size()


# ---------- 空存档 ----------

static func empty_profile() -> Dictionary:
	return {"version": 1, "xp": 0, "records": [], "words": {}, "companion": "moon", "goal": 15}


# ---------- 结算 ----------

static func record_result(profile: Dictionary, record: Dictionary) -> Dictionary:
	var records: Array = []
	if profile.get("records", null) is Array:
		records = profile["records"]
	var rid := str(record.get("id", ""))
	for item in records:
		if item is Dictionary and str(item.get("id", "")) == rid:
			return profile
	var growth: Variant = profile.get("growth", null)
	if growth is Dictionary:
		var settled: Variant = growth.get("settled", null)
		if settled is Array and settled.has(rid):
			return profile

	var words: Dictionary = {}
	if profile.get("words", null) is Dictionary:
		words = profile["words"].duplicate(true)
	var study_ids := {}
	for word in _all_study_words(profile):
		if word is Dictionary:
			study_ids[str(word.get("id", ""))] = true

	var answers: Array = []
	if record.get("words", null) is Array:
		answers = record["words"]
	var date_text := str(record.get("date", ""))
	var base_ms := _date_ms(date_text)
	if base_ms < 0:
		base_ms = 0
	for answer in answers:
		if not (answer is Dictionary):
			continue
		var wid := str(answer.get("id", ""))
		if not study_ids.has(wid):
			continue
		var previous := {"attempts": 0, "correct": 0, "streak": 0, "lastSeen": "", "due": 0}
		if words.has(wid) and words[wid] is Dictionary:
			previous = words[wid]
		var remembered := _is_truthy(answer.get("correct", false)) and not _is_truthy(answer.get("hinted", false))
		var streak := int(_num(previous.get("streak", 0))) + 1 if remembered else 0
		var delay := 300000
		if remembered:
			var intervals := [1, 3, 7, 14]
			delay = int(intervals[mini(streak - 1, 3)]) * 86400000
		words[wid] = {
			"attempts": _norm_num(_num(previous.get("attempts", 0)) + 1.0),
			"correct": _norm_num(_num(previous.get("correct", 0)) + (1.0 if remembered else 0.0)),
			"streak": streak,
			"lastSeen": date_text,
			"due": base_ms + delay,
		}

	var next: Dictionary = profile.duplicate(true)
	next["growth"] = GrowthCore.award_practice(profile, record)
	next["xp"] = _norm_num(_num(profile.get("xp", 0)) + _num(record.get("xp", 0)))
	next["words"] = words
	var next_records: Array = [record]
	for item in records:
		next_records.append(item)
	next["records"] = next_records.slice(0, 1000)
	return ExpeditionCore.settle_expedition(next, record)


# ---------- 选词 ----------

static func select_words(profile: Dictionary, pack: String, count: int = 8) -> Array:
	var words_progress: Dictionary = {}
	if profile.get("words", null) is Dictionary:
		words_progress = profile["words"]
	var saved: Array = []
	var notebook: Variant = profile.get("notebook", null)
	if notebook is Dictionary and notebook.get("saved", null) is Array:
		saved = notebook["saved"]

	var entries: Array = []
	var index := 0
	for word in _all_study_words(profile):
		if not (word is Dictionary):
			continue
		var wid := str(word.get("id", ""))
		var keep := false
		if pack == "review":
			if words_progress.has(wid) and words_progress[wid] is Dictionary:
				if words_progress[wid].has("streak"):
					keep = _num(words_progress[wid]["streak"]) < 3.0
		elif pack == "notebook":
			keep = saved.has(wid)
		else:
			keep = str(word.get("pack", "")) == pack
		if keep:
			var due := 0.0
			if words_progress.has(wid) and words_progress[wid] is Dictionary:
				due = _num(words_progress[wid].get("due", 0))
			entries.append({"word": word, "due": due, "index": index})
			index += 1

	entries.sort_custom(_compare_due)
	var result: Array = []
	for i in range(mini(count, entries.size())):
		result.append(entries[i]["word"])
	return result


# 复现 JS 稳定排序：due 相同时保持原顺序。
static func _compare_due(a: Dictionary, b: Dictionary) -> bool:
	if a["due"] == b["due"]:
		return a["index"] < b["index"]
	return a["due"] < b["due"]


# ---------- 统计 ----------

static func profile_stats(profile: Dictionary) -> Dictionary:
	var records: Array = []
	if profile.get("records", null) is Array:
		records = profile["records"]
	var today := _local_date_key(int(Time.get_unix_time_from_system() * 1000.0))
	var records_today: Array = []
	for r in records:
		if r is Dictionary and _date_ms(r.get("date", null)) >= 0:
			if _local_date_key(_date_ms(r.get("date", null))) == today:
				records_today.append(r)

	var total := 0.0
	var correct := 0.0
	var duration := 0.0
	for r in records:
		if r is Dictionary:
			total += _num(r.get("total", 0))
			correct += _num(r.get("correct", 0))
			duration += _num(r.get("duration", 0))

	var words: Dictionary = {}
	if profile.get("words", null) is Dictionary:
		words = profile["words"]
	var seen := words.size()
	var mastered := 0
	var review := 0
	for id in words.keys():
		var w: Variant = words[id]
		if w is Dictionary:
			if int(_num(w.get("streak", 0))) >= 3:
				mastered += 1
			else:
				review += 1

	var battles := 0
	var readings := 0
	for r in records:
		if r is Dictionary:
			var kind := str(r.get("kind", ""))
			if kind == "vocabulary" or kind == "sentence" or kind == "listening":
				battles += 1
			if kind == "reading":
				readings += 1

	var today_words := {}
	for r in records_today:
		var rw: Variant = r.get("words", null)
		if rw is Array:
			for w in rw:
				if w is Dictionary:
					today_words[str(w.get("id", ""))] = true

	var xp := _num(profile.get("xp", 0))
	return {
		"level": int(floor(xp / 100.0)) + 1,
		"levelProgress": int(fmod(xp, 100.0)),
		"seen": seen,
		"mastered": mastered,
		"review": review,
		"battles": battles,
		"readings": readings,
		"todayWords": today_words.size(),
		"minutes": _js_round(duration / 60.0),
		"accuracy": _js_round(correct / total * 100.0) if total != 0.0 else 0,
	}


# ---------- 存档解析 ----------

static func parse_backup(text: String) -> Dictionary:
	var parsed: Variant = JSON.parse_string(text)
	var value: Variant = parsed
	if not (value is Dictionary):
		return {"error": "文件不是有效的星语学院学习备份。"}
	var profile: Dictionary = value
	if not (
		(_is_num(profile.get("version", null)) and _num(profile.get("version", 0)) == 1.0)
		and _finite_non_negative(profile.get("xp", null))
		and (profile.get("records", null) is Array)
		and profile["records"].size() <= 1000
		and (profile.get("words", null) is Dictionary)
		and (profile.get("companion", null) is String)
		and _valid_daily_goal(profile.get("goal", null))
	):
		return {"error": "文件不是有效的星语学院学习备份。"}
	if profile.has("learningGoals") and not _valid_learning_goals(profile["learningGoals"]):
		return {"error": "备份中的学习目标无效。"}
	if not SPIRIT_IDS.has(profile.get("companion", "")):
		return {"error": "备份中的精灵信息无效。"}
	if profile.has("notebook") and not _validate_notebook(profile["notebook"]):
		return {"error": "备份中的单词本无效。"}

	var known_words := {}
	for word in _all_study_words(profile):
		if word is Dictionary:
			known_words[str(word.get("id", ""))] = true

	var seen := {}
	for r in profile["records"]:
		if not (r is Dictionary):
			return {"error": "备份中的练习记录无效。"}
		var rid: Variant = r.get("id", null)
		if not (rid is String) or str(rid) == "" or seen.has(rid) or not RECORD_KINDS.has(r.get("kind", null)):
			return {"error": "备份中的练习记录无效。"}
		if not (r.get("title", null) is String) or not (r.get("date", null) is String):
			return {"error": "备份中的练习记录无效。"}
		if _date_ms(r.get("date", null)) < 0:
			return {"error": "备份中的练习记录无效。"}
		if not (
			_finite_non_negative(r.get("correct", null))
			and _finite_non_negative(r.get("total", null))
			and _finite_non_negative(r.get("duration", null))
			and _finite_non_negative(r.get("xp", null))
		):
			return {"error": "备份中的练习记录无效。"}
		if _num(r.get("correct", 0)) > _num(r.get("total", 0)):
			return {"error": "备份中的练习记录无效。"}
		if r.has("outcome") and not (r["outcome"] is String and (r["outcome"] == "victory" or r["outcome"] == "defeat")):
			return {"error": "备份中的练习记录无效。"}
		if r.has("ultimates"):
			var ultimates: Variant = r["ultimates"]
			if not (_is_integer_number(ultimates) and _num(ultimates) >= 0.0 and _num(ultimates) <= _num(r.get("correct", 0))):
				return {"error": "备份中的大招记录无效。"}
		if r.has("avatar") and not _operator_ids().has(r["avatar"]):
			return {"error": "备份中的出战搭配无效。"}
		if r.has("companion") and not SPIRIT_IDS.has(r["companion"]):
			return {"error": "备份中的出战搭配无效。"}
		if r.has("expedition"):
			var exp: Variant = r["expedition"]
			if not (exp is Dictionary) or not _expedition_matches(str(exp.get("stage", "")), str(r.get("kind", ""))):
				return {"error": "备份中的远征成绩无效。"}
			var hp: Variant = exp.get("hp", null)
			if not (_is_integer_number(hp) and _num(hp) >= 0.0 and _num(hp) <= 140.0):
				return {"error": "备份中的远征成绩无效。"}
		seen[rid] = true
		var rw: Variant = r.get("words", null)
		if _is_truthy(rw):
			if not (rw is Array):
				return {"error": "备份中的单词记录无效。"}
			for w in rw:
				if not (w is Dictionary):
					return {"error": "备份中的单词记录无效。"}
				if not _known_word(w.get("id", null), profile, known_words):
					return {"error": "备份中的单词记录无效。"}
				if typeof(w.get("correct", null)) != TYPE_BOOL or typeof(w.get("hinted", null)) != TYPE_BOOL:
					return {"error": "备份中的单词记录无效。"}

	var words: Dictionary = profile["words"]
	for id in words.keys():
		var w: Variant = words[id]
		if not _known_word(str(id), profile, known_words) or not (w is Dictionary):
			return {"error": "备份中的单词进度无效。"}
		if not (
			_finite_non_negative(w.get("attempts", null))
			and _finite_non_negative(w.get("correct", null))
			and _finite_non_negative(w.get("streak", null))
			and _finite_non_negative(w.get("due", null))
		):
			return {"error": "备份中的单词进度无效。"}
		if _num(w.get("correct", 0)) > _num(w.get("attempts", 0)) or _num(w.get("streak", 0)) > _num(w.get("correct", 0)):
			return {"error": "备份中的单词进度无效。"}
		if _date_ms(w.get("lastSeen", null)) < 0:
			return {"error": "备份中的单词进度无效。"}

	if profile.has("avatar") and not _operator_ids().has(profile["avatar"]):
		return {"error": "备份中的角色形象无效。"}
	if profile.has("story") and not _validate_story(profile["story"]):
		return {"error": "备份中的剧情进度无效。"}
	if profile.has("trials") and not _validate_trials(profile["trials"]):
		return {"error": "备份中的雅思试炼记录无效。"}
	if profile.has("trialDrafts") and not _validate_drafts(profile["trialDrafts"]):
		return {"error": "备份中的练习草稿无效。"}
	if profile.has("growth") and not GrowthCore.valid_growth(profile["growth"]):
		return {"error": "备份中的星砂或养成进度无效。"}
	if profile.has("expedition") and not ExpeditionCore.valid_expedition(profile["expedition"]):
		return {"error": "备份中的航路或星纹无效。"}

	var result := {
		"version": 1,
		"xp": profile.get("xp", 0),
		"records": profile["records"],
		"words": profile["words"],
		"companion": profile["companion"],
		"goal": profile["goal"],
	}
	if _is_truthy(profile.get("expedition", null)):
		result["expedition"] = profile["expedition"]
	if _is_truthy(profile.get("learningGoals", null)):
		result["learningGoals"] = profile["learningGoals"]
	if _is_truthy(profile.get("growth", null)):
		result["growth"] = profile["growth"]
	if _is_truthy(profile.get("avatar", null)):
		result["avatar"] = profile["avatar"]
	if _is_truthy(profile.get("story", null)):
		result["story"] = profile["story"]
	if _is_truthy(profile.get("notebook", null)):
		result["notebook"] = profile["notebook"]
	if _is_truthy(profile.get("trials", null)):
		result["trials"] = profile["trials"]
	if _is_truthy(profile.get("trialDrafts", null)):
		result["trialDrafts"] = profile["trialDrafts"]
	return result


static func _expedition_matches(stage_id: String, kind: String) -> bool:
	for stage in GameData.expedition():
		if stage is Dictionary and str(stage.get("id", "")) == stage_id and str(stage.get("lesson", "")) == kind:
			return true
	return false


static func _known_word(id: Variant, profile: Dictionary, known_words: Dictionary) -> bool:
	if not (id is String):
		return false
	if known_words.has(id):
		return true
	var notebook: Variant = profile.get("notebook", null)
	if notebook is Dictionary and _is_truthy(notebook.get("customBookLocal", false)):
		return _book_local_id().search(id) != null and str(id).length() <= 52
	return false


# ---------- 校验 ----------

static func _valid_daily_goal(goal: Variant) -> bool:
	return _is_integer_number(goal) and _num(goal) >= 1.0 and _num(goal) <= 1000.0


static func _valid_learning_goals(value: Variant) -> bool:
	if not (value is Dictionary):
		return false
	var goals: Dictionary = value
	var band: Variant = goals.get("band", null)
	var note: Variant = goals.get("note", null)
	return (
		_is_num(band) and _num(band) >= 1.0 and _num(band) <= 9.0
		and _is_integer_number(_num(band) * 2.0)
		and note is String and str(note).length() <= 160
	)


static func _validate_notebook(value: Variant) -> bool:
	if not (value is Dictionary):
		return false
	var book: Dictionary = value
	var saved: Variant = book.get("saved", null)
	var custom: Variant = book.get("custom", null)
	var notes: Variant = book.get("notes", null)
	if not (saved is Array) or saved.size() > 1000:
		return false
	var saved_set := {}
	for id in saved:
		if saved_set.has(id):
			return false
		saved_set[id] = true
	if not (custom is Array) or custom.size() > 1300:
		return false
	if not (notes is Dictionary):
		return false
	if book.has("customBookLocal") and typeof(book["customBookLocal"]) != TYPE_BOOL:
		return false

	var known := {}
	for word in GameData.words():
		if word is Dictionary:
			known[str(word.get("id", ""))] = true
	for word in GameData.academic_words():
		if word is Dictionary:
			known[str(word.get("id", ""))] = true

	var custom_ids := {}
	for w in custom:
		if not (w is Dictionary):
			return false
		var wid: Variant = w.get("id", null)
		if not (wid is String) or _custom_id().search(wid) == null or known.has(wid):
			return false
		if str(w.get("pack", "")) != "custom":
			return false
		var word: Variant = w.get("word", null)
		if not (word is String) or _custom_word().search(word) == null or str(word).length() > 40:
			return false
		var meaning: Variant = w.get("meaning", null)
		if not (meaning is String) or str(meaning).strip_edges() == "" or str(meaning).length() > 200:
			return false
		if not (w.get("example", null) is String) or str(w.get("example", "")).length() > 800:
			return false
		if not (w.get("translation", null) is String) or str(w.get("translation", "")).length() > 800:
			return false
		known[wid] = true
		custom_ids[wid] = true

	if book.has("customBook"):
		var meta: Variant = book["customBook"]
		if not (meta is Dictionary):
			return false
		var name: Variant = meta.get("name", null)
		if not (name is String) or str(name).strip_edges() == "" or str(name).length() > 16:
			return false
		var ids: Variant = meta.get("ids", null)
		if not (ids is Array) or ids.is_empty() or ids.size() > 200:
			return false
		var meta_set := {}
		for id in ids:
			if meta_set.has(id) or not custom_ids.has(id):
				return false
			meta_set[id] = true

	for id in saved:
		if not known.has(id):
			return false
	for id in notes.keys():
		if not known.has(id):
			return false
		var note: Variant = notes[id]
		if not (note is String) or str(note).length() > 2000:
			return false
	return true


static func _story_chapters() -> Array:
	return [
		{"id": "arrival", "lines": 6, "choices": ["memory", "courage"]},
		{"id": "forest", "lines": 5, "choices": ["memory", "courage"]},
		{"id": "archive", "lines": 5, "choices": ["memory", "courage"]},
		{"id": "tide", "lines": 5, "choices": ["memory", "courage"]},
		{"id": "constellation", "lines": 5, "choices": ["memory", "courage"]},
		{"id": "four-seals", "lines": 5, "choices": ["memory", "courage"]},
		{"id": "echo-seal", "lines": 5, "choices": ["memory", "courage"]},
		{"id": "evidence-seal", "lines": 5, "choices": ["memory", "courage"]},
		{"id": "structure-seal", "lines": 5, "choices": ["memory", "courage"]},
		{"id": "voice-seal", "lines": 5, "choices": ["memory", "courage"]},
	]


static func _story_chapter(id: String) -> Variant:
	for chapter in _story_chapters():
		if str(chapter.get("id", "")) == id:
			return chapter
	return null


static func _validate_story(value: Variant) -> bool:
	if not (value is Dictionary):
		return false
	var story: Dictionary = value
	var completed: Variant = story.get("completed", null)
	if not (completed is Array):
		return false
	var completed_set := {}
	for id in completed:
		if not (id is String) or completed_set.has(id) or _story_chapter(str(id)) == null:
			return false
		completed_set[id] = true

	var positions: Variant = story.get("positions", null)
	if not (positions is Dictionary):
		return false
	for id in positions.keys():
		var chapter: Variant = _story_chapter(str(id))
		if chapter == null:
			return false
		var position: Variant = positions[id]
		if not (_is_integer_number(position) and _num(position) >= 0.0 and _num(position) < float(chapter.get("lines", 0))):
			return false

	var choices: Variant = story.get("choices", null)
	if not (choices is Dictionary):
		return false
	for id in choices.keys():
		var chapter: Variant = _story_chapter(str(id))
		if chapter == null:
			return false
		var choice: Variant = choices[id]
		if not (choice is String) or not chapter.get("choices", []).has(choice):
			return false
	return true


static func _listening_data() -> Array:
	if _listening_questions.is_empty():
		_listening_questions = [
			{"answers": ["North Building"], "limit": 0},
			{"answers": ["14"], "limit": 1},
			{"answers": ["10:30", "ten thirty", "10.30"], "limit": 2},
			{"answers": ["Water"], "limit": 0},
			{"answers": ["sensors"], "limit": 1},
			{"answers": ["Other features may contribute to the differences."], "limit": 0},
			{"answers": ["winter"], "limit": 1},
			{"answers": ["Select trees with regard to local and seasonal conditions."], "limit": 0},
		]
	return _listening_questions


static func _reading_data() -> Array:
	if _reading_questions.is_empty():
		_reading_questions = [
			{"answers": ["TRUE"], "limit": 0},
			{"answers": ["FALSE"], "limit": 0},
			{"answers": ["NOT GIVEN"], "limit": 0},
			{"answers": ["The importance of continued care"], "limit": 0},
			{"answers": ["Combining measures and sources of knowledge"], "limit": 0},
			{"answers": ["Other street characteristics were not identical."], "limit": 0},
			{"answers": ["moisture"], "limit": 1},
			{"answers": ["survival"], "limit": 1},
		]
	return _reading_questions


static func _objective_questions(trial: String) -> Array:
	if trial == "listening":
		return _listening_data()
	if trial == "reading":
		return _reading_data()
	return []


static func _is_trial_correct(answer: String, question: Dictionary) -> bool:
	var limit := int(_num(question.get("limit", 0)))
	if limit > 0 and _normal(answer).split(" ").size() > limit:
		return false
	for expected in question.get("answers", []):
		if _normal(answer) == _normal(str(expected)):
			return true
	return false


static func _trial_evaluation(trial: String, answers: Array, checks: Array, reflection: String) -> Dictionary:
	var questions := _objective_questions(trial)
	var correct := 0
	for i in range(questions.size()):
		var answer := str(answers[i]) if i < answers.size() else ""
		if _is_trial_correct(answer, questions[i]):
			correct += 1
	var required := ["task", "cohesion", "lexis", "grammar"] if trial == "writing" else ["fluency", "lexis", "grammar", "pronunciation"]
	var checked := true
	for id in required:
		if not checks.has(id):
			checked = false
	var completed := false
	if questions.size() > 0:
		completed = correct >= 6
	elif trial == "writing":
		var first := str(answers[0]) if answers.size() > 0 else ""
		var second := str(answers[1]) if answers.size() > 1 else ""
		completed = _word_count(first) >= 150 and _word_count(second) >= 250 and checked and reflection.strip_edges().length() >= 10
	else:
		var all_long := answers.size() == 7
		if all_long:
			for answer in answers:
				if not (answer is String) or _word_count(answer) < 5:
					all_long = false
		completed = all_long and checked and reflection.strip_edges().length() >= 10
	return {"correct": correct, "total": questions.size(), "completed": completed}


static func _valid_draft(value: Variant) -> bool:
	if not (value is Dictionary):
		return false
	var draft: Dictionary = value
	var answers: Variant = draft.get("answers", null)
	if not (answers is Array) or answers.size() > 8:
		return false
	for answer in answers:
		if not (answer is String) or str(answer).length() > 20000:
			return false
	var checks: Variant = draft.get("checks", null)
	if not (checks is Array):
		return false
	var check_set := {}
	for check in checks:
		if check_set.has(check) or not DRAFT_CHECKS.has(check):
			return false
		check_set[check] = true
	if not (draft.get("reflection", null) is String) or str(draft.get("reflection", "")).length() > 4000:
		return false
	return true


static func _validate_trials(value: Variant) -> bool:
	if not (value is Array) or value.size() > 500:
		return false
	var ids := {}
	for a in value:
		if not (a is Dictionary):
			return false
		var id: Variant = a.get("id", null)
		if not (id is String) or str(id) == "" or str(id).length() > 100 or ids.has(id):
			return false
		var trial: Variant = a.get("trial", null)
		var mode: Variant = a.get("mode", null)
		if not (trial is String and TRIAL_IDS.has(trial)) or not (mode is String and (mode == "learn" or mode == "challenge")):
			return false
		if not (a.get("date", null) is String) or _date_ms(a.get("date", null)) < 0:
			return false
		var duration: Variant = a.get("duration", null)
		if not (_is_num(duration) and _num(duration) >= 0.0 and _num(duration) <= 86400.0):
			return false
		var replays: Variant = a.get("replays", null)
		if not (_is_integer_number(replays) and _num(replays) >= 0.0 and _num(replays) <= 100.0):
			return false
		if not _valid_draft(a):
			return false
		var answers: Array = a.get("answers", [])
		var expected := _objective_questions(str(trial)).size()
		if expected == 0:
			expected = 2 if str(trial) == "writing" else 7
		if answers.size() != expected:
			return false
		if a.has("audioSeconds"):
			var audio: Variant = a["audioSeconds"]
			if not (_is_num(audio) and _num(audio) >= 0.0 and _num(audio) <= 1800.0):
				return false
		ids[id] = true
		var result := _trial_evaluation(str(trial), answers, a.get("checks", []), str(a.get("reflection", "")))
		var correct_value: Variant = a.get("correct", null)
		var total_value: Variant = a.get("total", null)
		var completed_value: Variant = a.get("completed", null)
		if not _is_num(correct_value) or not _is_num(total_value) or typeof(completed_value) != TYPE_BOOL:
			return false
		if _num(correct_value) != float(result["correct"]) or _num(total_value) != float(result["total"]):
			return false
		if bool(completed_value) != bool(result["completed"]):
			return false
	return true


static func _validate_drafts(value: Variant) -> bool:
	if not (value is Dictionary):
		return false
	var drafts: Dictionary = value
	for id in drafts.keys():
		if not TRIAL_IDS.has(id) or not _valid_draft(drafts[id]):
			return false
	return true
