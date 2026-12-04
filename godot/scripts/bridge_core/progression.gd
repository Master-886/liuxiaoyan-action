extends RefCounted

# 移植自 godot/bridge/progression.mjs：等级、哈弗币钱包、补给开关、等级加成、排行榜膜拜。
# 纯函数模块，存档读写由 session 负责。
# 校验失败时返回 {"error": 中文提示}，成功时返回 profile 字典；调用方需先检查 error。

const LEVEL_COINS := 12
const XP_MULTIPLIER := 1.5
const WORSHIP_REWARD := 10
const _SAFE_INT := 9007199254740991

static var _milestones_cache: Array = []
static var _iso_re: RegEx = null


static func learning_level(xp: Variant) -> Dictionary:
	var level := 1
	var threshold := 0
	var required := 100
	var floored = _floor_to_int(xp)
	var total := 0
	if floored != null:
		total = maxi(0, int(floored))
	while total - threshold >= required:
		threshold += required
		level += 1
		required = ceili(required * XP_MULTIPLIER)
	var progress := total - threshold
	return {
		"level": level,
		"threshold": threshold,
		"required": required,
		"progress": progress,
		"remaining": required - progress,
	}


static func level_threshold(level: int) -> int:
	var total := 0
	var required := 100
	for i in range(1, level):
		total += required
		required = ceili(required * XP_MULTIPLIER)
	return total


static func level_of(profile: Dictionary) -> int:
	return int(learning_level(profile.get("xp", 0))["level"])


static func _perks(level: int) -> Dictionary:
	return {"shield": mini(40, level - 1), "energy": mini(100, level - 1)}


static func milestones() -> Array:
	if _milestones_cache.is_empty():
		_milestones_cache = [
			{"level": 1, "title": "见习干员"},
			{"level": 3, "title": "前线学员"},
			{"level": 5, "title": "战术专员"},
			{"level": 10, "title": "精英干员"},
			{"level": 15, "title": "行动教官"},
		]
		for m in _milestones_cache:
			var perk := _perks(int(m["level"]))
			m["shield"] = perk["shield"]
			m["energy"] = perk["energy"]
	return _milestones_cache


static func migrate_progression(profile: Dictionary) -> Dictionary:
	var xp_floor = _floor_to_int(profile.get("xp", null))
	if not _is_safe_integer(xp_floor):
		return _error("累计经验值无法识别，请保留原存档。")
	var growth_value = profile.get("growth", null)
	if not growth_value is Dictionary:
		return _error("成长与收支存档无法识别，请保留原存档。")
	var growth: Dictionary = growth_value
	if growth.has("progression"):
		if not _valid_progression(growth.get("progression"), xp_floor):
			return _error("成长与收支存档无法识别，请保留原存档。")
		var version := int(growth["progression"].get("version", 0))
		if version == 2:
			return profile
		var upgraded: Dictionary = profile.duplicate(true)
		upgraded["growth"]["progression"]["version"] = 2
		return upgraded
	var fresh: Dictionary = profile.duplicate(true)
	fresh["growth"]["progression"] = {
		"version": 2,
		"claimedLevel": 1,
		"sequence": 0,
		"ledger": [],
		"autoSupply": {"armor": true, "battery": true},
	}
	return fresh


static func _valid_progression(value: Variant, xp_floor: Variant) -> bool:
	if not value is Dictionary:
		return false
	var v: Dictionary = value
	var version = v.get("version", null)
	if not (version is int or version is float):
		return false
	if version != 1 and version != 2:
		return false
	if not _is_safe_integer(v.get("claimedLevel", null)):
		return false
	var claimed := int(v["claimedLevel"])
	if claimed < 1 or claimed > int(int(xp_floor) / 100.0) + 1:
		return false
	if not _is_safe_integer(v.get("sequence", null)):
		return false
	var sequence := int(v["sequence"])
	var ledger_value = v.get("ledger", null)
	if not ledger_value is Array:
		return false
	var ledger: Array = ledger_value
	if ledger.size() > 60:
		return false
	var seen: Dictionary = {}
	for entry in ledger:
		if not entry is Dictionary:
			return false
		if not _is_safe_integer(entry.get("id", null)):
			return false
		var entry_id := int(entry["id"])
		if entry_id > sequence:
			return false
		if not entry.get("label") is String:
			return false
		if String(entry["label"]).length() > 100:
			return false
		if not _is_integer_number(entry.get("amount", null)):
			return false
		if not _is_safe_integer(entry.get("balance", null)):
			return false
		if not entry.get("date") is String or not _valid_iso_date(String(entry["date"])):
			return false
		if seen.has(entry_id):
			return false
		seen[entry_id] = true
	var auto_supply = v.get("autoSupply", null)
	if not auto_supply is Dictionary:
		return false
	if typeof(auto_supply.get("armor", null)) != TYPE_BOOL:
		return false
	if typeof(auto_supply.get("battery", null)) != TYPE_BOOL:
		return false
	return true


static func progression_summary(profile: Dictionary) -> Dictionary:
	var status := learning_level(profile.get("xp", 0))
	var level := int(status["level"])
	var list := milestones()
	var perk: Dictionary = list[0]
	var i := list.size() - 1
	while i >= 0:
		var m: Dictionary = list[i]
		if level >= int(m["level"]):
			perk = m
			break
		i -= 1
	var growth: Dictionary = _dict(profile.get("growth", null))
	var progression: Dictionary = _dict(growth.get("progression", null))
	var claimed := int(progression.get("claimedLevel", 1))
	var next_milestone = null
	for m in list:
		if int(m["level"]) > level:
			next_milestone = m
			break
	return {
		"level": status["level"],
		"threshold": status["threshold"],
		"required": status["required"],
		"progress": status["progress"],
		"remaining": status["remaining"],
		"multiplier": XP_MULTIPLIER,
		"title": perk["title"],
		"shield": perk["shield"],
		"energy": perk["energy"],
		"pending": maxi(0, level - claimed) * LEVEL_COINS,
		"claimedLevel": claimed,
		"nextRewardLevel": maxi(level, claimed) + 1,
		"perLevel": LEVEL_COINS,
		"next": next_milestone,
		"milestones": list,
		"ledger": progression.get("ledger", []),
		"autoSupply": progression.get("autoSupply", {"armor": true, "battery": true}),
	}


static func claim_levels(profile: Dictionary) -> Dictionary:
	var level := level_of(profile)
	var growth: Dictionary = _dict(profile.get("growth", null))
	var progression: Dictionary = _dict(growth.get("progression", null))
	var coins := (level - int(progression.get("claimedLevel", 1))) * LEVEL_COINS
	if coins <= 0:
		return profile
	var next: Dictionary = profile.duplicate(true)
	next["growth"]["coins"] = int(growth.get("coins", 0)) + coins
	next["growth"]["earned"] = int(growth.get("earned", 0)) + coins
	next["growth"]["progression"]["claimedLevel"] = level
	return next


static func set_supply_enabled(profile: Dictionary, id: String, enabled: bool) -> Dictionary:
	if not (id in ["armor", "battery"]):
		return _error("请选择有效的补给使用设置。")
	var next: Dictionary = profile.duplicate(true)
	var growth: Dictionary = _dict(next.get("growth", null))
	var progression: Dictionary = _dict(growth.get("progression", null)).duplicate(true)
	var auto_supply: Dictionary = _dict(progression.get("autoSupply", null)).duplicate(true)
	auto_supply[id] = enabled
	progression["autoSupply"] = auto_supply
	growth["progression"] = progression
	next["growth"] = growth
	return next


static func apply_level_perks(profile: Dictionary, state: Dictionary) -> Dictionary:
	var perk := progression_summary(profile)
	var next: Dictionary = state.duplicate(true)
	next["shield"] = mini(40, int(state.get("shield", 0)) + int(perk["shield"]))
	next["energy"] = mini(100, int(state.get("energy", 0)) + int(perk["energy"]))
	return next


static func record_wallet(profile: Dictionary, next: Dictionary, label: String, now_ms: int) -> Dictionary:
	var before_value = profile.get("growth", null)
	var next_value = next.get("growth", null)
	if not before_value is Dictionary or not next_value is Dictionary:
		return next
	var before_growth: Dictionary = before_value
	var next_growth: Dictionary = next_value
	if not next_growth.get("progression", null) is Dictionary:
		return next
	var amount := int(next_growth.get("coins", 0)) - int(before_growth.get("coins", 0))
	if amount == 0:
		return next
	if not _is_integer_number(amount) or not _is_safe_integer(next_growth.get("coins", null)):
		return _error("哈弗币收支校验失败。")
	if int(next_growth["coins"]) != int(next_growth.get("earned", 0)) - int(next_growth.get("spent", 0)):
		return _error("哈弗币收支校验失败。")
	var progression: Dictionary = _dict(next_growth.get("progression", null))
	var entry_id := int(progression.get("sequence", 0)) + 1
	var entry := {
		"id": entry_id,
		"date": _iso_from_ms(now_ms),
		"label": label.substr(0, 100),
		"amount": amount,
		"balance": int(next_growth["coins"]),
	}
	var old_ledger_value = progression.get("ledger", [])
	var old_ledger: Array = []
	if old_ledger_value is Array:
		old_ledger = old_ledger_value
	var ledger: Array = [entry]
	var kept := mini(old_ledger.size(), 59)
	for i in kept:
		ledger.append(old_ledger[i])
	var out: Dictionary = next.duplicate(true)
	out["growth"]["progression"]["sequence"] = entry_id
	out["growth"]["progression"]["ledger"] = ledger
	return out


static func leaderboard_worship_status(profile: Dictionary, now_ms: int) -> Dictionary:
	var day := _utc_day(now_ms + 8 * 60 * 60 * 1000)
	var growth: Dictionary = _dict(profile.get("growth", null))
	var previous = growth.get("leaderboardWorship", null)
	var claimed := false
	if previous is Dictionary:
		var previous_day = previous.get("day", null)
		if previous_day is String and _is_day_string(previous_day):
			claimed = String(previous_day) >= day
	var rank = null
	if claimed:
		rank = previous.get("rank", null)
	return {"available": not claimed, "day": day, "rank": rank, "reward": WORSHIP_REWARD}


static func claim_leaderboard_worship(profile: Dictionary, rank: Variant, now_ms: int) -> Dictionary:
	if not _is_integer_number(rank) or int(rank) < 1 or int(rank) > 10:
		return _error("请选择前十名中的一位玩家。")
	var status := leaderboard_worship_status(profile, now_ms)
	if not bool(status["available"]):
		return _error("今日已领取膜拜奖励，明天再来。")
	var growth: Dictionary = _dict(profile.get("growth", null))
	var next: Dictionary = profile.duplicate(true)
	next["growth"]["coins"] = int(growth.get("coins", 0)) + WORSHIP_REWARD
	next["growth"]["earned"] = int(growth.get("earned", 0)) + WORSHIP_REWARD
	next["growth"]["leaderboardWorship"] = {"day": status["day"], "rank": int(rank)}
	return next


static func _dict(value: Variant) -> Dictionary:
	if value is Dictionary:
		return value
	return {}


static func _error(message: String) -> Dictionary:
	return {"error": message}


static func _is_safe_integer(value: Variant) -> bool:
	if value is int:
		return value >= 0 and value <= _SAFE_INT
	if value is float:
		return is_finite(value) and value == floor(value) and value >= 0.0 and value <= float(_SAFE_INT)
	return false


static func _is_integer_number(value: Variant) -> bool:
	if value is int:
		return value >= -_SAFE_INT and value <= _SAFE_INT
	if value is float:
		return is_finite(value) and value == floor(value) and absf(value) <= float(_SAFE_INT)
	return false


static func _floor_to_int(value: Variant) -> Variant:
	if value is int:
		return value
	if not value is float:
		return null
	if not is_finite(value):
		return null
	if value < -float(_SAFE_INT) or value > float(_SAFE_INT):
		return null
	return int(floor(value))


static func _is_day_string(text: String) -> bool:
	if text.length() != 10:
		return false
	if text[4] != "-" or text[7] != "-":
		return false
	for i in [0, 1, 2, 3, 5, 6, 8, 9]:
		var code := text.unicode_at(i)
		if code < 48 or code > 57:
			return false
	return true


static func _valid_iso_date(text: String) -> bool:
	if _iso_re == null:
		_iso_re = RegEx.new()
		_iso_re.compile("^(\\d{4})-(\\d{2})-(\\d{2})(?:T(\\d{2}):(\\d{2}):(\\d{2})(?:\\.\\d+)?(?:Z|[+-]\\d{2}:\\d{2})?)?$")
	var found := _iso_re.search(text)
	if found == null:
		return false
	var month := int(found.get_string(2))
	var day := int(found.get_string(3))
	if month < 1 or month > 12:
		return false
	if day < 1 or day > 31:
		return false
	var hour_text := found.get_string(4)
	if hour_text != "":
		if int(hour_text) > 23 or int(found.get_string(5)) > 59 or int(found.get_string(6)) > 59:
			return false
	return true


static func _utc_day(ms: int) -> String:
	var seconds := int(floor(ms / 1000.0))
	var dt := Time.get_datetime_dict_from_unix_time(seconds)
	return "%04d-%02d-%02d" % [dt["year"], dt["month"], dt["day"]]


static func _iso_from_ms(ms: int) -> String:
	var seconds := int(floor(ms / 1000.0))
	var millis := ms - seconds * 1000
	var dt := Time.get_datetime_dict_from_unix_time(seconds)
	return "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ" % [
		dt["year"], dt["month"], dt["day"], dt["hour"], dt["minute"], dt["second"], millis
	]
