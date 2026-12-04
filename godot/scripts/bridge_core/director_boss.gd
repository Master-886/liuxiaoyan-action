extends RefCounted

# 英语总监 Boss 模块（移植自 godot/bridge/director-boss.mjs）。

const Wordbooks = preload("res://scripts/bridge_core/wordbooks.gd")

const DIRECTOR_RULES := {
	"name": "英语总监",
	"words": 100,
	"hp": 5000,
	"armorPerWord": 50,
	"feedbackMs": 650,
	"staggerMs": 800,
	"chargeMs": 1500,
}

const PHASE_DAMAGE := [9, 12, 15]
const PHASE_INTERVAL := [4500, 3800, 3200]
const PHASE_NAME := ["点名射击", "火力追问", "终极抽查"]
const COUNTER_HINT := "正确提交完整单词可打断攻击；错拼不打断。"

# 排序上下文（静态函数没有 self，用静态变量传递 rank 表）。
static var _sort_ranks: Dictionary = {}


static func _as_dict(value: Variant) -> Dictionary:
	if value is Dictionary:
		return value
	return {}


static func _as_array(value: Variant) -> Array:
	if value is Array:
		return value
	return []


static func _num(value: Variant) -> float:
	if value is int or value is float:
		return float(value)
	if value is String and str(value).is_valid_float():
		return str(value).to_float()
	return 0.0


static func _time_ms(value: Variant) -> int:
	if value == null:
		return 0
	if value is int:
		return value
	if value is float:
		return int(value)
	if value is String:
		var text: String = value
		if text.length() >= 19:
			return int(Time.get_unix_time_from_datetime_string(text.substr(0, 19))) * 1000
		if text.is_valid_float():
			return int(text.to_float())
	return 0


# 对应 JS 的 new Date(due).getTime()：无法解析时返回 NaN。
static func _date_ms(value: Variant) -> float:
	if value == null:
		return 0.0
	if value is int or value is float:
		return float(value)
	if value is String:
		var text: String = value
		if text.length() >= 19:
			return float(Time.get_unix_time_from_datetime_string(text.substr(0, 19))) * 1000.0
		if text.is_valid_float():
			return text.to_float()
	return NAN


static func _study_data(study: Variant) -> Dictionary:
	if study == null:
		return {}
	var data: Variant = null
	if study is Object:
		data = study.get("data")
	elif study is Dictionary:
		data = study.get("data")
	if data is Dictionary:
		return data
	return {}


static func _study_now(study: Variant) -> int:
	if study is Object and study.has_method("now"):
		return int(study.call("now"))
	if study is Dictionary:
		var now: Variant = study.get("now")
		if now is Callable and now.is_valid():
			return int(now.call())
		if now is int or now is float:
			return int(now)
		if now is String:
			return _time_ms(now)
	return int(Time.get_unix_time_from_system() * 1000.0)


static func _random_float(rng: Variant) -> float:
	if rng is RandomNumberGenerator:
		return rng.randf()
	if rng is Callable and rng.is_valid():
		return float(rng.call())
	return randf()


static func _shuffle(rows: Array, rng: Variant) -> Array:
	for i in range(rows.size() - 1, 0, -1):
		var j := int(_random_float(rng) * float(i + 1))
		if j < 0:
			j = 0
		if j > i:
			j = i
		var tmp: Variant = rows[i]
		rows[i] = rows[j]
		rows[j] = tmp
	return rows


# 对应 JS 的 new Date(due).getTime()<=now；缺失 due 视为 Invalid Date（false）。
static func _due_reached(state: Variant, now: int) -> bool:
	if not (state is Dictionary):
		return false
	if not state.has("due"):
		return false
	var due_ms := _date_ms(state.get("due"))
	if is_nan(due_ms):
		return false
	return due_ms <= float(now)


static func _rank(word_id: String, evidence: Dictionary, cards: Dictionary, profile_words: Dictionary, now: int) -> int:
	var ev: Variant = evidence.get(word_id)
	if ev is Dictionary and bool(ev.get("unresolved", false)):
		return 0
	if cards.has(word_id) and _due_reached(cards[word_id], now):
		return 1
	if profile_words.has(word_id) and _due_reached(profile_words[word_id], now):
		return 1
	return 2


static func _freq_operand(word: Dictionary) -> float:
	var value: Variant = word.get("frequency")
	if value is int or value is float:
		return float(value)
	if value is String and str(value).is_valid_float():
		return str(value).to_float()
	return NAN


static func _compare_director(a: Dictionary, b: Dictionary) -> bool:
	var rank_a := int(_sort_ranks.get(str(a.get("id", "")), 2))
	var rank_b := int(_sort_ranks.get(str(b.get("id", "")), 2))
	if rank_a != rank_b:
		return rank_a < rank_b
	var freq_diff := _freq_operand(a) - _freq_operand(b)
	if not is_nan(freq_diff) and freq_diff != 0.0:
		return freq_diff < 0.0
	return str(a.get("word", "")) < str(b.get("word", ""))


static func _merge_sorted(left: Array, right: Array) -> Array:
	var out: Array = []
	var i := 0
	var j := 0
	while i < left.size() and j < right.size():
		var take_left := _compare_director(left[i], right[j])
		if not take_left and not _compare_director(right[j], left[i]):
			take_left = true  # 相等时保持稳定：先取左边
		if take_left:
			out.append(left[i])
			i += 1
		else:
			out.append(right[j])
			j += 1
	while i < left.size():
		out.append(left[i])
		i += 1
	while j < right.size():
		out.append(right[j])
		j += 1
	return out


static func _sorted_rows(rows: Array) -> Array:
	if rows.size() <= 1:
		return rows.duplicate()
	var middle := rows.size() / 2
	var left := _sorted_rows(rows.slice(0, middle))
	var right := _sorted_rows(rows.slice(middle))
	return _merge_sorted(left, right)


static func _last_id(state: Dictionary) -> int:
	var last: Variant = state.get("last")
	if last is Dictionary and last.get("id") != null:
		return int(_num(last.get("id")))
	return 0


static func director_pool(id: String, study: Variant, profile: Dictionary, arg4: Variant = null, difficulty: String = "all") -> Variant:
	var info := Wordbooks.require_book(id, profile)
	if info.has("error"):
		return info
	var now := _study_now(study)
	var data := _study_data(study)
	var evidence := _as_dict(data.get("evidence"))
	var cards := _as_dict(data.get("cards"))
	var profile_words := _as_dict(profile.get("words"))
	var seen := {}
	var rows: Array = []
	for word in Wordbooks.words_at_difficulty(id, profile, difficulty):
		if not (word is Dictionary):
			continue
		var spelling := str(word.get("word", "")).strip_edges().to_lower()
		if spelling.is_empty() or seen.has(spelling):
			continue
		seen[spelling] = true
		rows.append(word)
	var ranks := {}
	for word in rows:
		var word_id := str(word.get("id", ""))
		if not ranks.has(word_id):
			ranks[word_id] = _rank(word_id, evidence, cards, profile_words, now)
	_sort_ranks = ranks
	var pool: Array = _sorted_rows(rows).slice(0, int(DIRECTOR_RULES["words"]))
	if pool.size() != int(DIRECTOR_RULES["words"]):
		return {"error": "当前范围不足 100 个不同单词，请调整难度或换词书。"}
	_shuffle(pool, arg4)
	return pool


static func director_intent(state: Dictionary) -> Dictionary:
	var hits := int(state.get("normalHits", 0))
	var phase := 3 if hits >= 80 else (2 if hits >= 50 else 1)
	return {
		"phase": phase,
		"damage": int(PHASE_DAMAGE[phase - 1]),
		"drain": 0,
		"interval": int(PHASE_INTERVAL[phase - 1]),
		"name": PHASE_NAME[phase - 1],
		"counter": COUNTER_HINT,
	}


static func create_director(state: Dictionary) -> Dictionary:
	var next := state.duplicate(true)
	var encounter := {}
	var raw_encounter: Variant = state.get("encounter")
	if raw_encounter is Dictionary:
		encounter = raw_encounter.duplicate(true)
	encounter["monster"] = "director"
	encounter["hp"] = int(DIRECTOR_RULES["hp"])
	encounter["elite"] = true
	next["botHp"] = int(DIRECTOR_RULES["hp"])
	next["enemyMaxHp"] = int(DIRECTOR_RULES["hp"])
	next["nextBotAt"] = 4500
	next["ultimateSeal"] = false
	next["encounter"] = encounter
	next["director"] = {
		"interrupts": 0,
		"lastInterruptAt": -10000,
		"lastAttackAt": -10000,
		"staggerUntil": 0,
		"suppression": 0,
	}
	return next


static func director_cast(before: Dictionary, after: Dictionary, chanting: bool = false) -> Dictionary:
	if int(after.get("hits", 0)) == int(before.get("hits", 0)):
		return after
	var interval := int(director_intent(after).get("interval", 0))
	var after_last: Variant = after.get("last")
	var last_damage := 0.0
	if after_last is Dictionary:
		last_damage = _num(after_last.get("damage"))
	var bonus := 0.0
	if chanting:
		bonus = minf(3000.0, 1500.0 + last_damage * 20.0)
	else:
		bonus = minf(900.0, maxf(0.0, last_damage - 12.0) * 25.0)
	var damage := 0
	if not chanting:
		damage = int(DIRECTOR_RULES["armorPerWord"])
	var hp := 0
	if chanting:
		hp = int(before.get("botHp", 0))
	else:
		hp = maxi(0, int(DIRECTOR_RULES["hp"]) - int(after.get("normalHits", 0)) * int(DIRECTOR_RULES["armorPerWord"]))
	var stagger := float(DIRECTOR_RULES["staggerMs"]) + bonus
	var before_elapsed := float(before.get("elapsed", 0.0))
	var next := after.duplicate(true)
	next["botHp"] = hp
	next["dealt"] = int(before.get("dealt", 0)) + damage
	next["outcome"] = "victory" if hp == 0 else null
	next["nextBotAt"] = maxf(float(after.get("nextBotAt", 0.0)), before_elapsed + stagger + float(interval))
	var director := _as_dict(before.get("director")).duplicate(true)
	director["interrupts"] = int(director.get("interrupts", 0)) + 1
	director["lastInterruptAt"] = before_elapsed
	director["staggerUntil"] = before_elapsed + stagger
	director["suppression"] = stagger
	next["director"] = director
	var last := {}
	if after_last is Dictionary:
		last = after_last.duplicate(true)
	last["damage"] = damage
	last["warded"] = false
	if chanting:
		last["skill"] = "大招压制"
	elif after_last is Dictionary and after_last.has("skill"):
		last["skill"] = after_last.get("skill")
	else:
		last.erase("skill")
	next["last"] = last
	return next


static func advance_director(state: Dictionary, dt: float) -> Dictionary:
	if state.get("outcome") != null or not is_finite(dt) or dt <= 0.0:
		return state
	var next := state.duplicate(true)
	next["elapsed"] = float(state.get("elapsed", 0.0)) + dt
	while float(next.get("elapsed", 0.0)) >= float(next.get("nextBotAt", 0.0)) and next.get("outcome") == null:
		var intent := director_intent(next)
		var intent_damage := int(intent.get("damage", 0))
		var shield := int(next.get("shield", 0))
		var player_hp := int(next.get("playerHp", 0))
		var absorbed := mini(shield, intent_damage)
		var damage := mini(player_hp, intent_damage - absorbed)
		var burn_ticks := int(next.get("burnTicks", 0))
		var burn_delay := 500 if burn_ticks > 0 else 0
		var fired_at := float(next.get("nextBotAt", 0.0))
		next["playerHp"] = player_hp - damage
		next["shield"] = shield - absorbed
		next["botAttacks"] = int(next.get("botAttacks", 0)) + 1
		next["burnTicks"] = maxi(0, burn_ticks - 1)
		next["nextBotAt"] = fired_at + float(intent.get("interval", 0)) + float(burn_delay)
		var director := _as_dict(next.get("director")).duplicate(true)
		director["lastAttackAt"] = fired_at
		next["director"] = director
		next["last"] = {
			"actor": "bot",
			"damage": damage,
			"absorbed": absorbed,
			"burst": false,
			"skill": intent.get("name"),
			"id": _last_id(next) + 1,
		}
		if int(next.get("playerHp", 0)) == 0:
			next["outcome"] = "defeat"
	return next


static func director_snapshot(state: Variant, attempts: Variant = []) -> Variant:
	if not (state is Dictionary):
		return null
	var data: Dictionary = state
	var intent := director_intent(data)
	var elapsed := float(data.get("elapsed", 0.0))
	var remaining := maxf(0.0, float(data.get("nextBotAt", 0.0)) - elapsed)
	var director := _as_dict(data.get("director"))
	var interrupted := elapsed - float(director.get("lastInterruptAt", 0.0)) < 650.0
	var firing := elapsed - float(director.get("lastAttackAt", 0.0)) < 500.0
	var action := "idle"
	if data.get("outcome") == "victory":
		action = "defeat"
	elif data.get("outcome") == "defeat":
		action = "taunt"
	elif interrupted:
		action = "hurt"
	elif firing:
		action = "shoot"
	elif remaining <= float(DIRECTOR_RULES["chargeMs"]):
		action = "charge"
	var origin := 0.0
	if action == "hurt":
		origin = float(director.get("lastInterruptAt", 0.0))
	elif action == "shoot":
		origin = float(director.get("lastAttackAt", 0.0))
	elif action == "charge":
		origin = float(data.get("nextBotAt", 0.0)) - float(DIRECTOR_RULES["chargeMs"])
	var independent := {}
	var needs_review := {}
	for attempt in _as_array(attempts):
		if not (attempt is Dictionary):
			continue
		var attempt_id := str(attempt.get("id", ""))
		var correct := bool(attempt.get("correct", false))
		var hinted := bool(attempt.get("hinted", false))
		if correct and not hinted:
			independent[attempt_id] = true
		if not correct or hinted:
			needs_review[attempt_id] = true
	var snapshot := DIRECTOR_RULES.duplicate(true)
	for key in intent.keys():
		snapshot[key] = intent[key]
	snapshot["name"] = str(DIRECTOR_RULES["name"])
	snapshot["attackName"] = intent.get("name")
	snapshot["completed"] = int(data.get("normalHits", 0))
	snapshot["remaining"] = int(DIRECTOR_RULES["words"]) - int(data.get("normalHits", 0))
	snapshot["independent"] = independent.size()
	snapshot["needsReview"] = needs_review.size()
	snapshot["interrupts"] = int(director.get("interrupts", 0))
	snapshot["attackIn"] = remaining
	snapshot["action"] = action
	snapshot["actionTime"] = maxf(0.0, (elapsed - origin) / 1000.0)
	snapshot["staggered"] = elapsed < float(director.get("staggerUntil", 0.0))
	snapshot["suppression"] = director.get("suppression", 0)
	return snapshot
