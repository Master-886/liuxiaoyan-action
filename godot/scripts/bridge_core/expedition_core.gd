extends RefCounted

# 远征核心：航路解锁、星纹、委托与存档校验。
# 由 legacy/packages/client/src/academy/expedition-core.ts 逐行移植。

const GameData = preload("res://scripts/bridge_core/game_data.gd")
const GrowthCore = preload("res://scripts/bridge_core/growth_core.gd")

const RUNE_COSTS := [20, 45, 80]

static var _stages: Array = []
static var _rune_ids: Array = []
static var _iso_regex: RegEx = null

static func _expedition_stages() -> Array:
	if _stages.is_empty():
		_stages = GameData.expedition()
	return _stages


static func _rune_id_list() -> Array:
	if _rune_ids.is_empty():
		_rune_ids = GameData.runes().keys()
	return _rune_ids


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


static func _norm_num(x: float) -> Variant:
	if is_finite(x) and x == floor(x) and abs(x) <= 9007199254740991.0:
		return int(x)
	return x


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


static func _iso() -> RegEx:
	if _iso_regex == null:
		_iso_regex = RegEx.new()
		_iso_regex.compile("^(\\d{4})-(\\d{2})-(\\d{2})(?:[T ](\\d{2}):(\\d{2})(?::(\\d{2})(?:\\.(\\d{1,3}))?)?)?(Z|[+-]\\d{2}:?\\d{2})?$")
	return _iso_regex


# 将 ISO-8601 字符串解析为毫秒时间戳；无法解析时返回 -1。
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


static func _valid_date(v: Variant) -> bool:
	return _date_ms(v) >= 0


static func _stage_by_id(id: String) -> Variant:
	for stage in _expedition_stages():
		if stage is Dictionary and str(stage.get("id", "")) == id:
			return stage
	return null


static func empty() -> Dictionary:
	return {"clears": {}, "runes": {}, "claims": []}


# 兼容原文件 emptyExpedition 的导出名。
static func empty_expedition() -> Dictionary:
	return empty()


static func stage_unlocked(profile: Dictionary, id: String) -> bool:
	var stages := _expedition_stages()
	var index := -1
	for i in range(stages.size()):
		if stages[i] is Dictionary and str(stages[i].get("id", "")) == id:
			index = i
			break
	if index < 0:
		return false
	if index == 0:
		return true
	var expedition: Variant = profile.get("expedition", null)
	if not (expedition is Dictionary):
		return false
	var clears: Variant = expedition.get("clears", null)
	if not (clears is Dictionary):
		return false
	var previous := str(stages[index - 1].get("id", ""))
	return _is_truthy(clears.get(previous, null))


static func active_rune(profile: Dictionary) -> Variant:
	var expedition: Variant = profile.get("expedition", null)
	if not (expedition is Dictionary):
		return null
	var id: Variant = expedition.get("equipped", null)
	if not _is_truthy(id):
		return null
	var runes: Variant = expedition.get("runes", null)
	if not (runes is Dictionary):
		return null
	if not runes.has(id):
		return null
	var rank: Variant = runes[id]
	if not _is_truthy(rank):
		return null
	return {"id": str(id), "rank": int(_num(rank))}


static func expedition_reward(profile: Dictionary, record: Dictionary) -> Variant:
	var exp: Variant = record.get("expedition", null)
	if not (exp is Dictionary):
		return 0
	var stage: Variant = _stage_by_id(str(exp.get("stage", "")))
	if stage == null:
		return 0
	if str(record.get("outcome", "")) != "victory":
		return 0
	if _num(record.get("correct", 0)) <= 0.0:
		return 0
	if str(record.get("kind", "")) != str(stage.get("lesson", "")):
		return 0
	if not stage_unlocked(profile, str(stage.get("id", ""))):
		return 0
	var expedition: Variant = profile.get("expedition", null)
	if expedition is Dictionary:
		var clears: Variant = expedition.get("clears", null)
		if clears is Dictionary and _is_truthy(clears.get(str(stage.get("id", "")), null)):
			return 0
	return stage.get("reward", 0)


static func settle_expedition(profile: Dictionary, record: Dictionary) -> Dictionary:
	var exp: Variant = record.get("expedition", null)
	if not _is_truthy(exp):
		return profile
	if not (exp is Dictionary):
		return {"error": "请先完成前一段航路。"}
	var stage: Variant = _stage_by_id(str(exp.get("stage", "")))
	if stage == null or not stage_unlocked(profile, str(stage.get("id", ""))) or str(record.get("kind", "")) != str(stage.get("lesson", "")):
		return {"error": "请先完成前一段航路。"}
	var hp: Variant = exp.get("hp", null)
	if not (_is_integer_number(hp) and _num(hp) >= 0.0 and _num(hp) <= 140.0):
		return {"error": "远征生命记录无效。"}
	if str(record.get("outcome", "")) != "victory" or _num(record.get("correct", 0)) <= 0.0:
		return profile
	var ultimates: Variant = record.get("ultimates", null)
	if _num(hp) <= 0.0 or (_is_truthy(stage.get("seal", false)) and not (_is_truthy(ultimates) and _num(ultimates) > 0.0)):
		return {"error": "最后的封印还没有解除。"}

	var coins := _num(expedition_reward(profile, record))
	var e: Dictionary = empty()
	if profile.get("expedition", null) is Dictionary:
		e = profile["expedition"]
	var g: Dictionary = GrowthCore.fresh_growth(profile)
	if profile.get("growth", null) is Dictionary:
		g = profile["growth"]
	var total := _num(record.get("total", 0))
	var accuracy := _num(record.get("correct", 0)) / total if total != 0.0 else 0.0
	var stars := 1
	if accuracy >= 0.95 and _num(hp) >= 80.0:
		stars = 3
	elif accuracy >= 0.85:
		stars = 2

	var result: Dictionary = profile.duplicate(true)
	var next_growth: Dictionary = g.duplicate(true)
	next_growth["coins"] = _norm_num(_num(g.get("coins", 0)) + coins)
	next_growth["earned"] = _norm_num(_num(g.get("earned", 0)) + coins)
	result["growth"] = next_growth

	var next_expedition: Dictionary = e.duplicate(true)
	var clears: Dictionary = {}
	if e.get("clears", null) is Dictionary:
		clears = e["clears"].duplicate(true)
	var previous_stars := 0
	if clears.get(str(stage.get("id", "")), null) is Dictionary:
		previous_stars = int(_num(clears[str(stage.get("id", ""))].get("stars", 0)))
	clears[str(stage.get("id", ""))] = {
		"stars": maxi(stars, previous_stars),
		"date": str(record.get("date", "")),
	}
	next_expedition["clears"] = clears
	result["expedition"] = next_expedition
	return result


static func improve_rune(profile: Dictionary, id: String) -> Dictionary:
	if not _rune_id_list().has(id):
		return {"error": "这枚星纹不存在。"}
	var e: Dictionary = empty()
	if profile.get("expedition", null) is Dictionary:
		e = profile["expedition"]
	var runes: Variant = e.get("runes", null)
	var rank := 0
	if runes is Dictionary:
		rank = int(_num(runes.get(id, 0)))
	if rank >= 3:
		return {"error": "星纹已达到三级。"}
	var clears: Variant = e.get("clears", null)
	if not (clears is Dictionary) or clears.is_empty():
		return {"error": "完成第一场远征后，便能刻印星纹。"}
	var g: Dictionary = GrowthCore.fresh_growth(profile)
	if profile.get("growth", null) is Dictionary:
		g = profile["growth"]
	var cost := int(RUNE_COSTS[rank])
	if _num(g.get("coins", 0)) < float(cost):
		return {"error": "星砂不足，还需要 %d。" % int(cost - int(_num(g.get("coins", 0))))}

	var result: Dictionary = profile.duplicate(true)
	var next_growth: Dictionary = g.duplicate(true)
	next_growth["coins"] = _norm_num(_num(g.get("coins", 0)) - float(cost))
	next_growth["spent"] = _norm_num(_num(g.get("spent", 0)) + float(cost))
	result["growth"] = next_growth

	var next_expedition: Dictionary = e.duplicate(true)
	var next_runes: Dictionary = {}
	if runes is Dictionary:
		next_runes = runes.duplicate(true)
	next_runes[id] = rank + 1
	next_expedition["runes"] = next_runes
	next_expedition["equipped"] = id
	result["expedition"] = next_expedition
	return result


static func equip_rune(profile: Dictionary, id: Variant = null) -> Dictionary:
	var e: Dictionary = empty()
	if profile.get("expedition", null) is Dictionary:
		e = profile["expedition"]
	var runes: Variant = e.get("runes", null)
	if _is_truthy(id):
		if not (id is String) or not _rune_id_list().has(id) or not (runes is Dictionary) or not _is_truthy(runes.get(id, null)):
			return {"error": "先刻印这枚星纹，再装备它。"}
	var result: Dictionary = profile.duplicate(true)
	var next_expedition: Dictionary = e.duplicate(true)
	if _is_truthy(id):
		next_expedition["equipped"] = id
	else:
		next_expedition.erase("equipped")
	result["expedition"] = next_expedition
	return result


static func _all_commissions() -> Array:
	return [
		{
			"id": "route-3",
			"name": "桥已亮起",
			"detail": "完成月光桥三场远征",
			"reward": 20,
			"target": 3,
		},
		{
			"id": "route-6",
			"name": "森林来信",
			"detail": "完成前六场远征",
			"reward": 30,
			"target": 6,
		},
		{
			"id": "remember-5",
			"name": "真正记住的名字",
			"detail": "五个词连续三次无提示答对",
			"reward": 25,
			"target": 5,
		},
		{
			"id": "listen-3",
			"name": "声音的旅伴",
			"detail": "赢得三场听力战斗",
			"reward": 25,
			"target": 3,
		},
		{
			"id": "seals-4",
			"name": "学术的四种声音",
			"detail": "完成学术类听读写说四域印记",
			"reward": 60,
			"target": 4,
		},
		{
			"id": "route-12",
			"name": "把名字还给黎明",
			"detail": "完成全部十二场远征",
			"reward": 80,
			"target": 12,
		},
	]


static func commission_progress(profile: Dictionary, id: String) -> int:
	var stages := _expedition_stages()
	var e: Variant = profile.get("expedition", null)
	if not (e is Dictionary):
		e = empty()
	var clears: Variant = e.get("clears", {})
	if not (clears is Dictionary):
		clears = {}
	if id == "route-3" or id == "route-6" or id == "route-12":
		var size := 12
		if id == "route-3":
			size = 3
		elif id == "route-6":
			size = 6
		var count := 0
		for i in range(mini(size, stages.size())):
			if _is_truthy(clears.get(str(stages[i].get("id", "")), null)):
				count += 1
		return count
	if id == "remember-5":
		var words: Variant = profile.get("words", null)
		if not (words is Dictionary):
			return 0
		var count := 0
		for word_id in words.keys():
			var entry: Variant = words[word_id]
			if entry is Dictionary and int(_num(entry.get("streak", 0))) >= 3:
				count += 1
		return count
	if id == "listen-3":
		var records: Variant = profile.get("records", null)
		if not (records is Array):
			return 0
		var count := 0
		for r in records:
			if r is Dictionary and str(r.get("kind", "")) == "listening" and str(r.get("outcome", "")) == "victory":
				count += 1
		return count
	if id == "seals-4":
		return _earned_seals(profile.get("trials", null)).size()
	return 0


# profile 传入时附带 progress，便于界面直接渲染；不传时返回委托定义本身。
static func commissions(profile: Variant = null) -> Array:
	var result: Array = []
	for c in _all_commissions():
		var item: Dictionary = c.duplicate(true)
		if profile is Dictionary:
			item["progress"] = commission_progress(profile, str(c.get("id", "")))
		result.append(item)
	return result


static func claim_commission(profile: Dictionary, id: String) -> Dictionary:
	var commission: Variant = null
	for c in _all_commissions():
		if str(c.get("id", "")) == id:
			commission = c
			break
	var e: Dictionary = empty()
	if profile.get("expedition", null) is Dictionary:
		e = profile["expedition"]
	if commission == null or commission_progress(profile, id) < int(commission.get("target", 0)):
		return {"error": "这份委托还没有完成。"}
	var claims: Variant = e.get("claims", [])
	if claims is Array and claims.has(id):
		return profile

	var reward := int(_num(commission.get("reward", 0)))
	var g: Dictionary = GrowthCore.fresh_growth(profile)
	if profile.get("growth", null) is Dictionary:
		g = profile["growth"]

	var result: Dictionary = profile.duplicate(true)
	var next_growth: Dictionary = g.duplicate(true)
	next_growth["coins"] = _norm_num(_num(g.get("coins", 0)) + float(reward))
	next_growth["earned"] = _norm_num(_num(g.get("earned", 0)) + float(reward))
	result["growth"] = next_growth

	var next_expedition: Dictionary = e.duplicate(true)
	var next_claims: Array = []
	if claims is Array:
		next_claims = claims.duplicate()
	next_claims.append(id)
	next_expedition["claims"] = next_claims
	result["expedition"] = next_expedition
	return result


static func _earned_seals(trials: Variant) -> Dictionary:
	var seals := {}
	if not (trials is Array):
		return seals
	for a in trials:
		if a is Dictionary and _is_truthy(a.get("completed", false)):
			seals[str(a.get("trial", ""))] = true
	return seals


static func valid_expedition(value: Variant) -> bool:
	if not (value is Dictionary):
		return false
	var e: Dictionary = value
	var clears: Variant = e.get("clears", null)
	if not (clears is Dictionary):
		return false
	for id in clears.keys():
		var c: Variant = clears[id]
		if _stage_by_id(str(id)) == null:
			return false
		if not (c is Dictionary):
			return false
		if not (_is_integer_number(c.get("stars", null)) and _num(c.get("stars", 0)) >= 1.0 and _num(c.get("stars", 0)) <= 3.0):
			return false
		if not _valid_date(c.get("date", null)):
			return false

	var stages := _expedition_stages()
	for i in range(stages.size()):
		var stage: Dictionary = stages[i]
		if not _is_truthy(clears.get(str(stage.get("id", "")), null)):
			continue
		if i == 0:
			continue
		if not _is_truthy(clears.get(str(stages[i - 1].get("id", "")), null)):
			return false

	var runes: Variant = e.get("runes", null)
	if not (runes is Dictionary):
		return false
	for id in runes.keys():
		if not _rune_id_list().has(id):
			return false
		var rank: Variant = runes[id]
		if not (_is_integer_number(rank) and _num(rank) >= 1.0 and _num(rank) <= 3.0):
			return false

	# 原实现中未装备用缺省值表示；这里把 null 也视作未装备，便于 GDScript 存档。
	if e.has("equipped") and e["equipped"] != null:
		var equipped: Variant = e["equipped"]
		if not _rune_id_list().has(equipped):
			return false
		if not _is_truthy(runes.get(equipped, null)):
			return false

	var claims: Variant = e.get("claims", null)
	if not (claims is Array):
		return false
	var seen := {}
	var valid_ids := {}
	for c in _all_commissions():
		valid_ids[str(c.get("id", ""))] = true
	for item in claims:
		if not (item is String) or seen.has(item) or not valid_ids.has(str(item)):
			return false
		seen[item] = true
	return true
