extends RefCounted

# 学习计划（对应 bridge/study.mjs）：存档、每日统计、选词、FSRS 6 排期。
# FSRS 部分按 vendor/ts-fsrs 的 BasicScheduler 配置
# {enable_fuzz:false, enable_short_term:true, request_retention:0.9, maximum_interval:365} 移植。

const DAY := 86400000
const S_MIN := 0.001
const S_MAX := 36500.0
const MAXIMUM_INTERVAL := 365
const REQUEST_RETENTION := 0.9
const DEFAULT_W := [
	0.212, 1.2931, 2.3065, 8.2956, 6.4133, 0.8334, 3.0194, 0.001,
	1.8722, 0.1666, 0.796, 1.4835, 0.0614, 0.2629, 1.6483, 0.6014,
	1.8729, 0.5425, 0.0912, 0.0658, 0.1542,
]
const LEARNING_STEPS := ["1m", "10m"]
const RELEARNING_STEPS := ["10m"]

const STATE_NEW := 0
const STATE_LEARNING := 1
const STATE_REVIEW := 2
const STATE_RELEARNING := 3
const RATING_AGAIN := 1
const RATING_HARD := 2
const RATING_GOOD := 3
const RATING_EASY := 4

const SOURCES := {
	"new": "未学新词",
	"due": "到期复习",
	"wrong": "错词巩固",
	"saved": "我的收藏",
	"all": "全部词汇",
}
const WORD_DIFFICULTIES := {
	"all": "全部词汇",
	"basic": "只练基础",
	"skip_basic": "跳过基础",
}
const ANSWER_MODES := {
	"spelling": "拼写单词",
	"choose_meaning": "看单词选意思",
	"choose_word": "看意思选单词",
}
const VALID_POS := ["all", "noun", "verb", "adjective"]
const CUSTOM_BOOK_ID := "custom"
const CUSTOM_BOOK_NAME := "自定义词书"

var data: Dictionary = {}
var revision: int = 0

var path: String = ""
var has_path: bool = false

var _cache: Variant = null
var _memory_cache: Variant = null
var _daily_cache: Variant = null
var _selection_cache: Dictionary = {}
var _selection_epoch: int = -1
var _selection_profile: Variant = null

var _catalog: Variant = null
var _pools: Dictionary = {}
var _basic: Variant = null
var _pos_regex: Dictionary = {}
var _im_cache: float = -1.0

var _sort_source: String = "all"
var _sort_cards: Dictionary = {}
var _sort_words: Dictionary = {}


func _init(save_path: Variant) -> void:
	if save_path is String and not str(save_path).is_empty():
		path = str(save_path)
		has_path = true
	data = {
		"version": 1,
		"settings": {
			"source": "new",
			"pos": "all",
			"chapter": 0,
			"batch": 10,
			"goal": 20,
			"recall": false,
			"planMode": "daily",
			"answerMode": "spelling",
			"difficulty": "all",
		},
		"cards": {},
		"days": {},
		"evidence": {},
	}
	if has_path and FileAccess.file_exists(path):
		var text := FileAccess.get_file_as_string(path)
		var stored: Variant = JSON.parse_string(text)
		if not (stored is Dictionary):
			push_error("学习计划文件无法识别，请保留备份后检查。")
		elif int(_num(stored.get("version", 0))) != 1 or not (stored.get("cards") is Dictionary) or not (stored.get("days") is Dictionary):
			push_error("学习计划文件无法识别，请保留备份后检查。")
		else:
			var merged: Dictionary = data.duplicate(true)
			for key in stored:
				merged[key] = stored[key]
			var settings: Dictionary = data["settings"].duplicate(true)
			if stored.get("settings") is Dictionary:
				settings.merge(stored["settings"], true)
			merged["settings"] = settings
			data = merged


func now() -> int:
	return int(Time.get_unix_time_from_system() * 1000.0)


func save() -> void:
	revision += 1
	_selection_cache.clear()
	_cache = null
	_memory_cache = null
	_daily_cache = null
	if not has_path:
		return
	var folder := path.get_base_dir()
	if not folder.is_empty():
		DirAccess.make_dir_recursive_absolute(folder)
	var tmp := path + ".tmp"
	var file := FileAccess.open(tmp, FileAccess.WRITE)
	if file == null:
		push_error("无法写入学习计划文件。")
		return
	file.store_string(JSON.stringify(data, "", false))
	file.close()
	DirAccess.rename_absolute(tmp, path)


func configure(patch: Dictionary, profile: Dictionary = {}) -> void:
	var settings: Dictionary = data["settings"].duplicate(true)
	var error := ""
	if patch.has("answerMode"):
		if not ANSWER_MODES.has(str(patch["answerMode"])):
			error = "请选择拼写、选词义或选单词。"
		else:
			settings["answerMode"] = patch["answerMode"]
	if patch.has("mobileAnswerMode"):
		var mobile := str(patch["mobileAnswerMode"])
		if mobile != "choose_meaning" and mobile != "choose_word":
			error = "请选择看词选意或看意选词。"
		else:
			settings["mobileAnswerMode"] = patch["mobileAnswerMode"]
	if patch.has("planMode"):
		var plan_mode := str(patch["planMode"])
		if plan_mode != "daily" and plan_mode != "custom":
			error = "请选择今日计划或自主练习。"
		else:
			settings["planMode"] = patch["planMode"]
	if patch.has("selectedBook"):
		var book_id := str(patch["selectedBook"])
		if _resolve_book(book_id, profile).is_empty():
			error = "请选择可用的词书，或先保存自定义词书。"
		else:
			settings["selectedBook"] = patch["selectedBook"]
	if patch.has("difficulty"):
		if not WORD_DIFFICULTIES.has(str(patch["difficulty"])):
			error = "请选择有效的词汇难度。"
		else:
			settings["difficulty"] = patch["difficulty"]
			settings["chapter"] = 0
	if patch.has("source"):
		if not SOURCES.has(str(patch["source"])):
			error = "未知学习范围。"
		else:
			settings["source"] = patch["source"]
			settings["chapter"] = 0
	if patch.has("pos"):
		if not VALID_POS.has(str(patch["pos"])):
			error = "未知词性。"
		else:
			settings["pos"] = patch["pos"]
			settings["chapter"] = 0
	if patch.has("chapter"):
		settings["chapter"] = maxi(0, int(floor(_num(patch["chapter"]))))
	for key in ["batch", "goal"]:
		if patch.has(key):
			var allowed: Array = [5, 10, 15] if key == "batch" else [5, 10, 20, 30]
			if not allowed.has(int(_num(patch[key]))):
				error = "请选择支持的学习数量。"
			else:
				settings[key] = int(_num(patch[key]))
	if patch.has("recall"):
		settings["recall"] = bool(patch["recall"])
	if not error.is_empty():
		push_error(error)
		return
	data["settings"] = settings
	save()


func record(word: Dictionary, success: bool, assisted: bool, meta: Dictionary) -> Dictionary:
	var now_ms := now()
	var key := _local_day(now_ms)
	var day := _day(now_ms)
	var word_id := str(word.get("id", ""))
	var recall_flag := bool(meta.get("recall", false))
	day["attempts"] = int(_num(day.get("attempts", 0))) + 1
	if success:
		day["correct"] = int(_num(day.get("correct", 0))) + 1
		var words: Array = _arr(day.get("words", []))
		if not words.has(word_id):
			words.append(word_id)
		day["words"] = words
	data["days"][key] = day

	var cards: Dictionary = data["cards"]
	var previous: Variant = cards.get(word_id)
	var evidence: Variant = data["evidence"].get(word_id)
	if not (evidence is Dictionary):
		evidence = {"independent": 0, "spaced": 0, "recallDays": [], "history": [], "unresolved": false}
	var attempt := str(meta.get("attempt", ""))
	var same_attempt := not attempt.is_empty() and str(evidence.get("attempt", "")) == attempt
	var elapsed: float = INF
	if previous is Dictionary:
		elapsed = float(now_ms - _time_ms(previous.get("last_review", 0)))
	var due := previous == null
	if previous is Dictionary:
		due = _time_ms(previous.get("due", 0)) <= now_ms
	var choice := _is_choice(str(meta.get("answerMode", "")))
	var recognized := choice and success and not assisted
	var independent := success and not assisted and not choice
	if independent:
		var practice: Array = _arr(day.get("practiceRecalled", []))
		if not practice.has(word_id):
			practice.append(word_id)
		day["practiceRecalled"] = practice

	var rating := RATING_GOOD
	if not success or (assisted and recall_flag):
		rating = RATING_AGAIN
	elif choice or assisted:
		rating = RATING_HARD

	# 抄写不能推迟成熟卡片；同一题内的快速改错只算一次复习。
	var accepted := false
	if not same_attempt:
		if previous == null:
			accepted = true
		elif rating == RATING_AGAIN and (int(_num(previous.get("lastRating", 0))) != RATING_AGAIN or elapsed >= 60000.0):
			accepted = true
		elif (independent or recognized) and due and elapsed >= 60000.0:
			accepted = true

	if accepted:
		var card: Dictionary
		if previous is Dictionary:
			card = _clean_card(previous)
		else:
			card = _create_empty_card(now_ms)
		var next := _review_card(card, now_ms, rating)
		var stored := next.duplicate(true)
		stored["lastRating"] = rating
		stored["word"] = word.get("word", "")
		cards[word_id] = stored
		var history: Array = _arr(evidence.get("history", []))
		history.append({
			"at": _iso(now_ms),
			"rating": rating,
			"independent": independent,
			"before": _retention(previous, now_ms),
			"due": int(next.get("due", 0)),
		})
		evidence["history"] = history.slice(maxi(0, history.size() - 64))
		if recognized:
			evidence["recognized"] = int(_num(evidence.get("recognized", 0))) + 1
			evidence["lastRecognition"] = _iso(now_ms)
		if independent:
			evidence["independent"] = int(_num(evidence.get("independent", 0))) + 1
			if previous is Dictionary:
				evidence["spaced"] = int(_num(evidence.get("spaced", 0))) + 1
				var reviewed: Array = _arr(day.get("reviewed", []))
				if not reviewed.has(word_id):
					reviewed.append(word_id)
				day["reviewed"] = reviewed
			var recall_days: Array = _arr(evidence.get("recallDays", []))
			if not recall_days.has(key):
				recall_days.append(key)
			evidence["recallDays"] = recall_days
			evidence["unresolved"] = false
			var recalled: Array = _arr(day.get("recalled", []))
			if not recalled.has(word_id):
				recalled.append(word_id)
			day["recalled"] = recalled
	if not success or (assisted and recall_flag):
		evidence["unresolved"] = true
	if not attempt.is_empty():
		evidence["attempt"] = attempt
	data["evidence"][word_id] = evidence
	save()

	var stored_card: Dictionary = cards.get(word_id, {})
	var kind := "copy"
	if not success:
		kind = "wrong"
	elif recognized:
		kind = "recognition"
	elif bool(meta.get("corrected", false)):
		kind = "corrected"
	elif independent:
		kind = "recall"
	elif recall_flag:
		kind = "hinted"
	var message := ""
	if choice:
		message = "辨认正确；还可用拼写检验记忆。" if success else "看清正确答案，稍后再练这个词。"
	elif not success:
		message = "校对拼写后再试；稍后还会安排回忆。"
	elif not independent:
		message = "拼写正确；还需遮住答案独立回忆。"
	elif accepted:
		message = "独立回忆成功，复习时间已更新。"
	else:
		message = "本次拼写正确；原复习时间保留。"
	return {
		"wordId": word_id,
		"word": word.get("word", ""),
		"meaning": word.get("meaning", ""),
		"phonetic": word.get("phonetic", ""),
		"correct": success,
		"independent": independent,
		"recognized": recognized,
		"accepted": accepted,
		"kind": kind,
		"due": int(stored_card.get("due", 0)),
		"reviewIn": _review_delay(int(stored_card.get("due", 0)), now_ms),
		"message": message,
	}


func selection(book_id: String, profile: Dictionary, opts: Dictionary = {}) -> Dictionary:
	var now_ms := now()
	var settings: Dictionary = data["settings"].duplicate(true)
	for key in opts:
		settings[key] = opts[key]
	var epoch := int(floor(now_ms / 1000.0))
	if _selection_epoch != epoch or _selection_profile != profile:
		_selection_cache.clear()
		_selection_epoch = epoch
		_selection_profile = profile
	var cache_key := JSON.stringify([book_id, settings], "", false)
	if _selection_cache.has(cache_key):
		return _selection_cache[cache_key]

	var cards: Dictionary = data["cards"]
	var pwords: Variant = profile.get("words")
	if not (pwords is Dictionary):
		pwords = {}
	var saved: Dictionary = {}
	var notebook: Variant = profile.get("notebook")
	if notebook is Dictionary:
		for id in _arr(notebook.get("saved", [])):
			saved[str(id)] = true

	var source := str(settings.get("source", "new"))
	var base: Array = []
	for word in _words_at_difficulty(book_id, profile, str(settings.get("difficulty", "all"))):
		if _matches_pos(word, str(settings.get("pos", "all"))):
			base.append(word)

	var counts := {}
	for rule in ["new", "due", "wrong", "saved", "all"]:
		var total := 0
		for word in base:
			if _passes_rule(rule, word, cards, pwords, saved, now_ms):
				total += 1
		counts[rule] = total

	var rows: Array = []
	for word in base:
		if _passes_rule(source, word, cards, pwords, saved, now_ms):
			rows.append(word)
	_sort_source = source
	_sort_cards = cards
	_sort_words = pwords
	rows.sort_custom(_compare_rows)

	var chapters := maxi(1, int(ceil(rows.size() / 100.0)))
	var chapter := mini(maxi(0, int(_num(settings.get("chapter", 0)))), chapters - 1)
	var chunk: Array = rows.slice(chapter * 100, chapter * 100 + 100)
	var batch := int(_num(settings.get("batch", 10)))
	var pool: Array = chunk.slice(0, batch)
	var recall_required := source == "due" or source == "wrong"
	var preview: Array = []
	for word in pool:
		preview.append({
			"id": word.get("id", ""),
			"word": word.get("word", ""),
			"meaning": word.get("meaning", ""),
			"phonetic": word.get("phonetic", ""),
		})
	var merged_settings := settings.duplicate(true)
	merged_settings["chapter"] = chapter
	merged_settings["recall"] = recall_required or bool(settings.get("recall", false))
	var value := {
		"settings": merged_settings,
		"recallRequired": recall_required,
		"counts": counts,
		"chapters": chapters,
		"available": rows.size(),
		"rangeCount": chunk.size(),
		"pool": pool,
		"preview": preview,
		"sourceLabel": SOURCES.get(source, ""),
	}
	if _selection_cache.size() >= 24:
		_selection_cache.clear()
	_selection_cache[cache_key] = value
	return value


func daily_selection(book_id: String, profile: Dictionary) -> Dictionary:
	var now_ms := now()
	var cache_key := JSON.stringify([book_id, data["settings"], int(floor(now_ms / 1000.0))], "", false)
	if _daily_cache is Dictionary and str(_daily_cache.get("key", "")) == cache_key and _daily_cache.get("profile") == profile:
		return _daily_cache["value"]
	var today := day_status()
	var remaining := maxi(0, int(_num(today.get("goal", 0))) - int(_num(today.get("count", 0))))
	var due := selection(book_id, profile, {"source": "due", "pos": "all", "chapter": 0, "recall": true})
	var fresh := selection(book_id, profile, {"source": "new", "pos": "all", "chapter": 0, "recall": false})
	var action := "done"
	var pool: Array = []
	var recall := false
	var title := "今日计划已完成"
	var detail := "当前没有到期词。下次到期再来复习，也可以进入自主练习。"
	if bool(today.get("ready", false)) and not bool(today.get("checked", false)):
		action = "checkin"
		title = "完成今日打卡"
		detail = "今日总目标已达到。打卡后，仍可继续复习到期词。"
	elif int(_num(due.get("available", 0))) != 0:
		action = "review"
		pool = _arr(due.get("pool", []))
		recall = true
		title = "先复习到期词"
		detail = "按到期时间从早到晚安排；根据中文独立拼写，提示后会穿插复测。"
	elif remaining != 0 and int(_num(fresh.get("available", 0))) != 0:
		action = "learn"
		pool = _arr(fresh.get("pool", [])).slice(0, remaining)
		title = "学习一组新词"
		detail = "先看词义、听读音并拼写，再遮住英文回忆同一组单词。"
	elif remaining != 0:
		action = "empty"
		title = "当前范围暂无新词"
		detail = "当前范围没有新词或到期词。可以切换难度、换一本词书，或自主练习已学内容。"
	var mode := str(data["settings"].get("answerMode", "spelling"))
	if _is_choice(mode) and not pool.is_empty():
		detail = "四选一辨认词义，答后查看解析；错题会穿插重练，辨认不计入独立拼写掌握。"
	var preview: Array = []
	for word in pool:
		preview.append({
			"id": word.get("id", ""),
			"word": word.get("word", ""),
			"meaning": word.get("meaning", ""),
			"phonetic": word.get("phonetic", ""),
		})
	var value := {
		"action": action,
		"title": title,
		"detail": detail,
		"book": book_id,
		"remaining": remaining,
		"due": int(_num(due.get("available", 0))),
		"newAvailable": int(_num(fresh.get("available", 0))),
		"recall": recall,
		"pool": pool,
		"preview": preview,
		"count": pool.size(),
		"steps": pool.size() * (1 if (recall or _is_choice(mode)) else 2),
		"settings": {
			"source": "due" if recall else "new",
			"recall": recall,
			"answerMode": mode,
			"difficulty": str(data["settings"].get("difficulty", "all")),
		},
		"sourceLabel": "今日到期复习" if recall else "今日新词",
	}
	_daily_cache = {"key": cache_key, "profile": profile, "value": value}
	return value


func summary(book_id: String, profile: Dictionary) -> Dictionary:
	var value := selection(book_id, profile).duplicate()
	value.erase("pool")
	var daily := daily_selection(book_id, profile).duplicate()
	daily.erase("pool")
	value["daily"] = daily
	value["today"] = day_status()
	value["scheduler"] = "FSRS 6 / ts-fsrs 5.2.3"
	return value


func word_status(word: Dictionary, profile: Dictionary) -> Dictionary:
	return _word_status(word, profile, now())


func memory_summary(book_id: String, profile: Dictionary, word_id: String, page: int) -> Dictionary:
	var now_ms := now()
	var cache_key := JSON.stringify([book_id, word_id, page, int(floor(now_ms / 1000.0))], "", false)
	if _memory_cache is Dictionary and str(_memory_cache.get("key", "")) == cache_key and _memory_cache.get("profile") == profile:
		return _memory_cache["value"]
	var cards: Dictionary = data["cards"]
	var pwords: Variant = profile.get("words")
	if not (pwords is Dictionary):
		pwords = {}
	var rows: Array = []
	for word in _words_at_difficulty(book_id, profile, str(data["settings"].get("difficulty", "all"))):
		var wid := str(word.get("id", ""))
		if cards.has(wid) or pwords.has(wid):
			rows.append(_word_status(word, profile, now_ms))
	rows.sort_custom(_compare_status)

	var selected: Variant = null
	for row in rows:
		if str(row.get("id", "")) == word_id:
			selected = row
			break
	if selected == null and not rows.is_empty():
		selected = rows[0]
	var pages := maxi(1, int(ceil(rows.size() / 6.0)))
	var page_index := clampi(page, 0, pages - 1)
	var forecast: Array = []
	var end_of_today := _local_midnight(now_ms) + DAY - 1
	for i in range(7):
		var date := _local_day(now_ms + i * DAY)
		var count := 0
		for row in rows:
			var due := int(_num(row.get("due", 0)))
			var hit := (due <= end_of_today) if i == 0 else (_local_day(due) == date)
			if hit:
				count += 1
		forecast.append({"date": date, "count": count})

	var detail: Variant = null
	if selected is Dictionary:
		var sel: Dictionary = selected
		var sid := str(sel.get("id", ""))
		var card: Variant = cards.get(sid)
		var ev: Variant = data["evidence"].get(sid)
		var independence := 0
		var spaced := 0
		var recall_days := 0
		if ev is Dictionary:
			independence = int(_num(ev.get("independent", 0)))
			spaced = int(_num(ev.get("spaced", 0)))
			recall_days = _arr(ev.get("recallDays", [])).size()
		var last_review: Variant = null
		var elapsed := 0.0
		var stability := 0.0
		var scheduled_days := 0.0
		if card is Dictionary:
			stability = _num(card.get("stability", 0))
			scheduled_days = _num(card.get("scheduled_days", 0))
			if card.get("last_review", null) != null:
				last_review = _time_ms(card["last_review"])
				elapsed = maxf(0.0, float(now_ms - int(last_review)) / DAY)
		var horizon := mini(3650, maxi(7, maxi(int(ceil(elapsed + 1.0)), int(ceil(scheduled_days * 1.3)))))
		var curve: Array = []
		if stability > 0 and independence > 0:
			for i in range(41):
				var day_point := float(horizon) * i / 40.0
				curve.append({"day": day_point, "r": _forgetting_curve(day_point, stability)})
		var history: Array = []
		if ev is Dictionary:
			var all_history := _arr(ev.get("history", []))
			history = all_history.slice(maxi(0, all_history.size() - 4))
		detail = sel.duplicate(true)
		detail["independent"] = independence
		detail["spaced"] = spaced
		detail["recallDays"] = recall_days
		detail["lastReview"] = last_review
		detail["retention"] = _retention(card, now_ms) if independence > 0 else null
		detail["elapsed"] = elapsed
		detail["horizon"] = horizon
		detail["curve"] = curve
		detail["history"] = history

	var needs_recall := 0
	var overdue := 0
	var stable := 0
	for row in rows:
		if bool(row.get("overdue", false)):
			overdue += 1
		if bool(row.get("stable", false)):
			stable += 1
		if str(row.get("status", "")) == "待独立回忆":
			needs_recall += 1
	var value := {
		"book": _book_name(book_id, profile),
		"seen": rows.size(),
		"due": overdue,
		"stable": stable,
		"needsRecall": needs_recall,
		"rows": rows.slice(page_index * 6, page_index * 6 + 6),
		"page": page_index,
		"pages": pages,
		"forecast": forecast,
		"detail": detail,
		"targetRetention": 0.9,
	}
	_memory_cache = {"key": cache_key, "profile": profile, "value": value}
	return value


func check_in() -> void:
	var status := day_status()
	if bool(status.get("checked", false)):
		return
	if not bool(status.get("ready", false)):
		push_error("今天还需完成 %d 个不同单词。" % (int(_num(status.get("goal", 0))) - int(_num(status.get("count", 0)))))
		return
	var now_ms := now()
	var key := _local_day(now_ms)
	var day := _day(now_ms)
	day["checked"] = true
	day["goal"] = int(_num(status.get("goal", 0)))
	data["days"][key] = day
	save()


func day_status() -> Dictionary:
	var now_ms := now()
	var today := _local_day(now_ms)
	var day := _day(now_ms)
	var goal := int(_num(data["settings"].get("goal", 20)))
	if bool(day.get("checked", false)):
		goal = int(_num(day.get("goal", 0)))
	var streak := 0
	var cursor := now_ms
	if not bool(day.get("checked", false)):
		cursor -= DAY
	for i in range(5000):
		var streak_entry: Variant = data["days"].get(_local_day(cursor))
		if not (streak_entry is Dictionary) or not bool(streak_entry.get("checked", false)):
			break
		streak += 1
		cursor -= DAY
	var week: Array = []
	for i in range(6, -1, -1):
		var timestamp := now_ms - i * DAY
		var week_key := _local_day(timestamp)
		var week_entry: Variant = data["days"].get(week_key)
		var week_count := 0
		var week_checked := false
		if week_entry is Dictionary:
			week_count = _arr(week_entry.get("words", [])).size()
			week_checked = bool(week_entry.get("checked", false))
		week.append({"date": week_key, "count": week_count, "checked": week_checked})
	var total_days := 0
	for day_key in data["days"]:
		var total_entry: Variant = data["days"][day_key]
		if total_entry is Dictionary and bool(total_entry.get("checked", false)):
			total_days += 1
	var attempts := int(_num(day.get("attempts", 0)))
	var correct := int(_num(day.get("correct", 0)))
	var accuracy := 0
	if attempts != 0:
		accuracy = _js_round(float(correct) / float(attempts) * 100.0)
	var word_count := _arr(day.get("words", [])).size()
	return {
		"date": today,
		"count": word_count,
		"practiceRecallCount": _arr(day.get("practiceRecalled", [])).size(),
		"recallCount": _arr(day.get("recalled", [])).size(),
		"reviewCount": _arr(day.get("reviewed", [])).size(),
		"goal": goal,
		"checked": bool(day.get("checked", false)),
		"ready": word_count >= goal,
		"streak": streak,
		"totalDays": total_days,
		"accuracy": accuracy,
		"week": week,
	}


# ---------- 选词辅助 ----------

func _word_status(word: Dictionary, profile: Dictionary, now_ms: int) -> Dictionary:
	var word_id := str(word.get("id", ""))
	var card: Variant = data["cards"].get(word_id)
	var ev: Variant = data["evidence"].get(word_id)
	var pwords: Variant = profile.get("words")
	if not (pwords is Dictionary):
		pwords = {}
	var due := _due_for(word, data["cards"], pwords)
	var unresolved := false
	var independence := 0
	var recall_days := 0
	var last_rating := 0
	var scheduled_days := 0.0
	if ev is Dictionary:
		unresolved = bool(ev.get("unresolved", false))
		independence = int(_num(ev.get("independent", 0)))
		recall_days = _arr(ev.get("recallDays", [])).size()
	if card is Dictionary:
		last_rating = int(_num(card.get("lastRating", 0)))
		scheduled_days = _num(card.get("scheduled_days", 0))
	var stable := recall_days >= 3 and scheduled_days >= 7 and last_rating == RATING_GOOD and not unresolved and due > now_ms
	var due_at := "待安排"
	if card is Dictionary:
		var parts := _local_parts(due)
		due_at = "%02d/%02d %02d:%02d" % [int(parts["month"]), int(parts["day"]), int(parts["hour"]), int(parts["minute"])]
	var status := "待独立回忆"
	if unresolved:
		status = "需重学"
	elif stable:
		status = "较稳定"
	elif independence > 0:
		status = "巩固中"
	return {
		"id": word_id,
		"word": word.get("word", ""),
		"meaning": word.get("meaning", ""),
		"phonetic": word.get("phonetic", ""),
		"due": due,
		"dueAt": due_at,
		"reviewIn": _review_delay(due, now_ms),
		"overdue": due <= now_ms,
		"stable": stable,
		"status": status,
	}


func _passes_rule(rule: String, word: Dictionary, cards: Dictionary, pwords: Dictionary, saved: Dictionary, now_ms: int) -> bool:
	var seen := cards.has(str(word.get("id", ""))) or pwords.has(str(word.get("id", "")))
	match rule:
		"new":
			return not seen
		"due":
			return seen and _due_for(word, cards, pwords) <= now_ms
		"wrong":
			var word_id := str(word.get("id", ""))
			var ev: Variant = data["evidence"].get(word_id)
			if ev is Dictionary and bool(ev.get("unresolved", false)):
				return true
			if cards.has(word_id):
				var card_entry: Variant = cards[word_id]
				return card_entry is Dictionary and int(_num(card_entry.get("lastRating", 0))) == RATING_AGAIN
			var state: Variant = pwords.get(word_id)
			if state is Dictionary:
				return int(_num(state.get("attempts", 0))) > int(_num(state.get("correct", 0))) and int(_num(state.get("streak", 0))) < 3
			return false
		"saved":
			return saved.has(str(word.get("id", "")))
		_:
			return true


func _due_for(word: Dictionary, cards: Dictionary, words: Dictionary) -> int:
	var word_id := str(word.get("id", ""))
	if cards.has(word_id):
		var card: Variant = cards[word_id]
		if card is Dictionary:
			return _time_ms(card.get("due", 0))
	var state: Variant = words.get(word_id)
	if state is Dictionary:
		return _time_ms(state.get("due", 0))
	return 0


func _compare_rows(a: Dictionary, b: Dictionary) -> bool:
	if _sort_source == "due":
		var due_a := _due_for(a, _sort_cards, _sort_words)
		var due_b := _due_for(b, _sort_cards, _sort_words)
		if due_a != due_b:
			return due_a < due_b
	var freq_a := _num(a.get("frequency", 0))
	var freq_b := _num(b.get("frequency", 0))
	if freq_a != freq_b:
		return freq_a < freq_b
	return str(a.get("word", "")) < str(b.get("word", ""))


func _compare_status(a: Dictionary, b: Dictionary) -> bool:
	var due_a := int(_num(a.get("due", 0)))
	var due_b := int(_num(b.get("due", 0)))
	if due_a != due_b:
		return due_a < due_b
	return str(a.get("word", "")) < str(b.get("word", ""))


func _is_choice(mode: String) -> bool:
	return mode == "choose_meaning" or mode == "choose_word"


# ---------- 词书数据 ----------

# 词书随包发布在 res://assets/wordbooks（.json.txt 后缀用于绕过资源导入器），
# 不要再读 res://data/books —— 该目录带 .gdignore，导出包里并不存在。
func _books() -> Array:
	if _catalog == null:
		var raw: Variant = _read_json("res://assets/wordbooks/catalog.json.txt")
		_catalog = raw if raw is Array else []
	return _catalog


func _pool(book_id: String) -> Array:
	if not _pools.has(book_id):
		var raw: Variant = _read_json("res://assets/wordbooks/%s.json.txt" % book_id)
		_pools[book_id] = raw if raw is Array else []
	return _pools[book_id]


func _resolve_book(book_id: String, profile: Dictionary) -> Dictionary:
	if book_id == CUSTOM_BOOK_ID:
		var custom: Variant = _get_custom_book(profile)
		if custom is Dictionary:
			return {"id": book_id, "name": custom.get("name", CUSTOM_BOOK_NAME), "count": _arr(custom.get("words", [])).size()}
		return {}
	for book in _books():
		if book is Dictionary and str(book.get("id", "")) == book_id:
			return book
	return {}


func _get_custom_book(profile: Dictionary) -> Variant:
	var notebook: Variant = profile.get("notebook")
	if not (notebook is Dictionary):
		return null
	if bool(notebook.get("customBookLocal", false)):
		return null
	var custom: Variant = notebook.get("custom")
	if not (custom is Array) or custom.is_empty():
		return null
	var meta: Variant = notebook.get("customBook")
	var words: Array = []
	if meta is Dictionary:
		# customBook 存在但缺少 ids 时按空集合过滤，与 JS 的 new Set(undefined) 一致。
		var ids := {}
		for id in _arr(meta.get("ids", [])):
			ids[str(id)] = true
		for word in custom:
			if word is Dictionary and ids.has(str(word.get("id", ""))):
				words.append(word)
	else:
		words = custom.duplicate()
	var book_name := CUSTOM_BOOK_NAME
	if meta is Dictionary:
		book_name = str(meta.get("name", CUSTOM_BOOK_NAME))
	return {"name": book_name, "words": words}


func _book_words(book_id: String, profile: Dictionary) -> Array:
	if book_id == CUSTOM_BOOK_ID:
		var custom: Variant = _get_custom_book(profile)
		if custom is Dictionary:
			return _arr(custom.get("words", []))
		return []
	return _pool(book_id)


func _words_at_difficulty(book_id: String, profile: Dictionary, difficulty: String) -> Array:
	var rows := _book_words(book_id, profile)
	if difficulty == "all":
		return rows
	var out: Array = []
	for word in rows:
		if _matches_difficulty(word, difficulty):
			out.append(word)
	return out


func _matches_difficulty(word: Dictionary, difficulty: String) -> bool:
	var basic := _basic_words()
	var key := str(word.get("word", "")).to_lower()
	if difficulty == "basic":
		return basic.has(key)
	return not basic.has(key)


func _basic_words() -> Dictionary:
	if _basic is Dictionary:
		return _basic
	_basic = {}
	for book in _books():
		for word in _pool(str(book.get("id", ""))):
			if not (word is Dictionary):
				continue
			var frequency := _num(word.get("frequency", 0))
			if frequency > 0 and frequency <= 2000:
				_basic[str(word.get("word", "")).to_lower()] = true
	return _basic


func _matches_pos(word: Dictionary, pos: String) -> bool:
	if pos == "all":
		return true
	var pattern := ""
	match pos:
		"noun":
			pattern = "(?i)(^|[\\s;；])n\\."
		"verb":
			pattern = "(?i)(^|[\\s;；])v[ti]?\\."
		"adjective":
			pattern = "(?i)(^|[\\s;；])(?:a|adj)\\."
		_:
			return false
	var regex: RegEx = _pos_regex.get(pos)
	if regex == null:
		regex = RegEx.new()
		regex.compile(pattern)
		_pos_regex[pos] = regex
	return regex.search(str(word.get("meaning", ""))) != null


func _book_name(book_id: String, profile: Dictionary) -> String:
	return str(_resolve_book(book_id, profile).get("name", ""))


func _read_json(file_path: String) -> Variant:
	if not FileAccess.file_exists(file_path):
		return null
	return JSON.parse_string(FileAccess.get_file_as_string(file_path))


# ---------- 通用辅助 ----------

func _day(timestamp: int) -> Dictionary:
	var key := _local_day(timestamp)
	if data["days"].has(key):
		var stored: Variant = data["days"][key]
		if stored is Dictionary:
			return stored
	return {
		"words": [],
		"attempts": 0,
		"correct": 0,
		"checked": false,
		"goal": int(_num(data["settings"].get("goal", 20))),
	}


func _arr(value: Variant) -> Array:
	if value is Array:
		return value
	return []


func _num(value: Variant) -> float:
	if value is int or value is float:
		return float(value)
	if value is String and value.is_valid_float():
		return float(value)
	return 0.0


func _time_ms(value: Variant) -> int:
	if value is int:
		return int(value)
	if value is float:
		return int(value)
	if value is String:
		var text: String = value
		if text.length() >= 19:
			return Time.get_unix_time_from_datetime_string(text.substr(0, 19)) * 1000
	return 0


func _iso(timestamp: int) -> String:
	var seconds := int(floor(timestamp / 1000.0))
	var millis := timestamp - seconds * 1000
	return Time.get_datetime_string_from_unix_time(seconds) + "." + ("%03d" % millis) + "Z"


func _local_parts(timestamp: int) -> Dictionary:
	var bias: int = int(Time.get_time_zone_from_system().get("bias", 0))
	return Time.get_datetime_dict_from_unix_time(int(floor(timestamp / 1000.0)) + bias * 60)


func _local_day(timestamp: int) -> String:
	var parts := _local_parts(timestamp)
	return "%04d-%02d-%02d" % [int(parts["year"]), int(parts["month"]), int(parts["day"])]


func _local_midnight(timestamp: int) -> int:
	var parts := _local_parts(timestamp)
	var wall := {
		"year": int(parts["year"]),
		"month": int(parts["month"]),
		"day": int(parts["day"]),
		"hour": 0,
		"minute": 0,
		"second": 0,
	}
	var bias: int = int(Time.get_time_zone_from_system().get("bias", 0))
	return (Time.get_unix_time_from_datetime_dict(wall) - bias * 60) * 1000


func _review_delay(due: int, now_ms: int) -> String:
	var minutes := int(ceil(float(due - now_ms) / 60000.0))
	if minutes <= 0:
		return "现在复习"
	if minutes < 60:
		return "%d 分钟后" % minutes
	if minutes < 1440:
		return "%d 小时后" % int(ceil(minutes / 60.0))
	return "%d 天后" % int(ceil(minutes / 1440.0))


func _retention(card: Variant, now_ms: int) -> Variant:
	if not (card is Dictionary):
		return null
	var stability := _num(card.get("stability", 0))
	if stability <= 0.0 or card.get("last_review", null) == null:
		return null
	var elapsed := maxf(0.0, float(now_ms - _time_ms(card["last_review"])) / DAY)
	return _forgetting_curve(elapsed, stability)


func _js_round(value: float) -> int:
	return int(floor(value + 0.5))


func _r8(value: float) -> float:
	return round(value * 100000000.0) / 100000000.0


# ---------- FSRS 6（ts-fsrs BasicScheduler） ----------

func _create_empty_card(timestamp: int) -> Dictionary:
	return {
		"due": timestamp,
		"stability": 0.0,
		"difficulty": 0.0,
		"elapsed_days": 0.0,
		"scheduled_days": 0.0,
		"reps": 0,
		"lapses": 0,
		"learning_steps": 0,
		"state": STATE_NEW,
	}


func _clean_card(card: Dictionary) -> Dictionary:
	var out := card.duplicate(true)
	out["state"] = int(_num(card.get("state", 0)))
	out["due"] = _time_ms(card.get("due", 0))
	if card.get("last_review", null) != null:
		out["last_review"] = _time_ms(card["last_review"])
	else:
		out.erase("last_review")
	return out


func _review_card(card: Dictionary, review_time: int, grade: int) -> Dictionary:
	var last := _clean_card(card)
	var current := _clean_card(card)
	var state := int(_num(current.get("state", 0)))
	var interval := 0.0
	if state != STATE_NEW and current.get("last_review", null) != null:
		interval = float(_utc_day_index(review_time) - _utc_day_index(_time_ms(current["last_review"])))
	current["last_review"] = review_time
	current["elapsed_days"] = interval
	current["reps"] = int(_num(current.get("reps", 0))) + 1
	match state:
		STATE_NEW:
			var next := current.duplicate(true)
			next["difficulty"] = clampf(_init_difficulty(grade), 1.0, 10.0)
			next["stability"] = _init_stability(grade)
			_apply_learning_steps(next, grade, STATE_LEARNING, review_time, interval, state, int(_num(current.get("learning_steps", 0))))
			return next
		STATE_LEARNING, STATE_RELEARNING:
			var next := current.duplicate(true)
			next["difficulty"] = _next_difficulty(_num(current.get("difficulty", 0)), grade)
			next["stability"] = _next_short_term_stability(_num(current.get("stability", 0)), grade)
			_apply_learning_steps(next, grade, state, review_time, interval, state, int(_num(current.get("learning_steps", 0))))
			return next
		_:
			var difficulty := _num(last.get("difficulty", 0))
			var stability := _num(last.get("stability", 0))
			var retrievability := _forgetting_curve(interval, stability)
			if grade == RATING_AGAIN:
				var next := current.duplicate(true)
				next["difficulty"] = _next_difficulty(difficulty, grade)
				var s_min_next := _r8(stability / exp(float(DEFAULT_W[17]) * float(DEFAULT_W[18])))
				var s_after_fail := _next_forget_stability(difficulty, stability, retrievability)
				next["stability"] = clampf(s_min_next, S_MIN, s_after_fail)
				next["lapses"] = int(_num(next.get("lapses", 0))) + 1
				_apply_learning_steps(next, grade, STATE_RELEARNING, review_time, interval, state, int(_num(current.get("learning_steps", 0))))
				return next
			var s_hard := _next_recall_stability(difficulty, stability, retrievability, RATING_HARD)
			var s_good := _next_recall_stability(difficulty, stability, retrievability, RATING_GOOD)
			var s_easy := _next_recall_stability(difficulty, stability, retrievability, RATING_EASY)
			var hard_interval := _next_interval(s_hard, interval)
			var good_interval := _next_interval(s_good, interval)
			var easy_interval := _next_interval(s_easy, interval)
			hard_interval = mini(hard_interval, good_interval)
			good_interval = maxi(good_interval, hard_interval + 1)
			easy_interval = maxi(easy_interval, good_interval + 1)
			var next := current.duplicate(true)
			next["difficulty"] = _next_difficulty(difficulty, grade)
			next["state"] = STATE_REVIEW
			next["learning_steps"] = 0
			match grade:
				RATING_HARD:
					next["stability"] = s_hard
					next["scheduled_days"] = hard_interval
					next["due"] = review_time + hard_interval * DAY
				RATING_EASY:
					next["stability"] = s_easy
					next["scheduled_days"] = easy_interval
					next["due"] = review_time + easy_interval * DAY
				_:
					next["stability"] = s_good
					next["scheduled_days"] = good_interval
					next["due"] = review_time + good_interval * DAY
			return next
	return current


func _apply_learning_steps(next_card: Dictionary, grade: int, to_state: int, review_time: int, elapsed_days: float, card_state: int, cur_step: int) -> void:
	var step := cur_step
	if card_state == STATE_LEARNING and grade != RATING_AGAIN and grade != RATING_HARD:
		step = cur_step + 1
	var info := _learning_steps_info(card_state, step)
	var scheduled_minutes := 0.0
	var next_steps := 0
	if info.has(grade):
		scheduled_minutes = maxf(0.0, _num(info[grade].get("scheduled_minutes", 0)))
		next_steps = maxi(0, int(_num(info[grade].get("next_step", 0))))
	if scheduled_minutes > 0.0 and scheduled_minutes < 1440.0:
		next_card["learning_steps"] = next_steps
		next_card["scheduled_days"] = 0
		next_card["state"] = to_state
		next_card["due"] = review_time + _js_round(scheduled_minutes) * 60000
	else:
		next_card["state"] = STATE_REVIEW
		if scheduled_minutes >= 1440.0:
			next_card["learning_steps"] = next_steps
			next_card["due"] = review_time + _js_round(scheduled_minutes) * 60000
			next_card["scheduled_days"] = int(floor(scheduled_minutes / 1440.0))
		else:
			next_card["learning_steps"] = 0
			var interval := _next_interval(_num(next_card.get("stability", 0)), elapsed_days)
			next_card["scheduled_days"] = interval
			next_card["due"] = review_time + interval * DAY


func _learning_steps_info(card_state: int, cur_step: int) -> Dictionary:
	var steps: Array = LEARNING_STEPS
	if card_state == STATE_RELEARNING or card_state == STATE_REVIEW:
		steps = RELEARNING_STEPS
	var length := steps.size()
	var info := {}
	if length == 0 or cur_step >= length:
		return info
	var first := _step_minutes(str(steps[0]))
	info[RATING_AGAIN] = {"scheduled_minutes": first, "next_step": 0}
	if card_state == STATE_REVIEW:
		return info
	var hard_minutes := _js_round(first * 1.5)
	if length > 1:
		hard_minutes = _js_round((first + _step_minutes(str(steps[1]))) / 2.0)
	info[RATING_HARD] = {"scheduled_minutes": float(hard_minutes), "next_step": cur_step}
	if cur_step + 1 < length:
		var next_minutes := _step_minutes(str(steps[cur_step + 1]))
		if next_minutes != 0.0:
			info[RATING_GOOD] = {"scheduled_minutes": float(_js_round(next_minutes)), "next_step": cur_step + 1}
	return info


func _step_minutes(step: String) -> float:
	if step.length() < 2:
		return 0.0
	var value := int(_num(step.substr(0, step.length() - 1)))
	var unit := step.substr(step.length() - 1, 1)
	match unit:
		"m":
			return float(value)
		"h":
			return float(value * 60)
		"d":
			return float(value * 1440)
	return 0.0


func _utc_day_index(timestamp: int) -> int:
	return int(floor(timestamp / 86400000.0))


func _decay_factor() -> float:
	var decay := -float(DEFAULT_W[20])
	return _r8(exp(pow(decay, -1.0) * log(0.9)) - 1.0)


func _forgetting_curve(elapsed_days: float, stability: float) -> float:
	if stability <= 0.0:
		return 0.0
	var decay := -float(DEFAULT_W[20])
	return _r8(pow(1.0 + _decay_factor() * elapsed_days / stability, decay))


func _interval_modifier() -> float:
	if _im_cache < 0.0:
		var decay := -float(DEFAULT_W[20])
		var factor := _decay_factor()
		_im_cache = _r8((pow(REQUEST_RETENTION, 1.0 / decay) - 1.0) / factor)
	return _im_cache


func _next_interval(stability: float, _elapsed_days: float) -> int:
	var interval := _js_round(stability * _interval_modifier())
	return clampi(interval, 1, MAXIMUM_INTERVAL)


func _init_stability(grade: int) -> float:
	return maxf(float(DEFAULT_W[grade - 1]), 0.1)


func _init_difficulty(grade: int) -> float:
	return _r8(float(DEFAULT_W[4]) - exp(float(grade - 1) * float(DEFAULT_W[5])) + 1.0)


func _linear_damping(delta: float, old_difficulty: float) -> float:
	return _r8(delta * (10.0 - old_difficulty) / 9.0)


func _mean_reversion(init: float, current: float) -> float:
	return _r8(float(DEFAULT_W[7]) * init + (1.0 - float(DEFAULT_W[7])) * current)


func _next_difficulty(difficulty: float, grade: int) -> float:
	var delta := -float(DEFAULT_W[6]) * float(grade - 3)
	var next_difficulty := difficulty + _linear_damping(delta, difficulty)
	return clampf(_mean_reversion(_init_difficulty(RATING_EASY), next_difficulty), 1.0, 10.0)


func _next_recall_stability(difficulty: float, stability: float, retrievability: float, grade: int) -> float:
	var hard_penalty := float(DEFAULT_W[15]) if grade == RATING_HARD else 1.0
	var easy_bound := float(DEFAULT_W[16]) if grade == RATING_EASY else 1.0
	var value := stability * (1.0 + exp(float(DEFAULT_W[8])) * (11.0 - difficulty) * pow(stability, -float(DEFAULT_W[9])) * (exp((1.0 - retrievability) * float(DEFAULT_W[10])) - 1.0) * hard_penalty * easy_bound)
	return _r8(clampf(value, S_MIN, S_MAX))


func _next_forget_stability(difficulty: float, stability: float, retrievability: float) -> float:
	var value := float(DEFAULT_W[11]) * pow(difficulty, -float(DEFAULT_W[12])) * (pow(stability + 1.0, float(DEFAULT_W[13])) - 1.0) * exp((1.0 - retrievability) * float(DEFAULT_W[14]))
	return _r8(clampf(value, S_MIN, S_MAX))


func _next_short_term_stability(stability: float, grade: int) -> float:
	var sinc := pow(stability, -float(DEFAULT_W[19])) * exp(float(DEFAULT_W[17]) * (float(grade - 3) + float(DEFAULT_W[18])))
	var masked := maxf(sinc, 1.0) if grade >= 3 else sinc
	return _r8(clampf(stability * masked, S_MIN, S_MAX))
