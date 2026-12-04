extends RefCounted

# 养成核心：星砂、羁绊、练习奖励与存档校验。
# 由 legacy/packages/client/src/academy/growth-core.ts 逐行移植。

const GameData = preload("res://scripts/bridge_core/game_data.gd")

const SPIRIT_IDS := ["moon", "leaf", "spark", "sun"]
const RANK_NAMES := ["初契", "共鸣", "觉醒"]

static var _operators: Array = []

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


static func _safe_nonneg_integer(v: Variant) -> bool:
	return _is_integer_number(v) and float(v) >= 0.0 and abs(float(v)) <= 9007199254740991.0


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


static func hero_bond(profile: Dictionary, id: String) -> Dictionary:
	var growth: Variant = profile.get("growth", null)
	if growth is Dictionary:
		var heroes: Variant = growth.get("heroes", null)
		if heroes is Dictionary and heroes.has(id) and heroes[id] is Dictionary:
			return heroes[id]
	return {"rank": 1, "xp": 0}


static func spirit_bond(profile: Dictionary, id: String) -> Dictionary:
	var growth: Variant = profile.get("growth", null)
	if growth is Dictionary:
		var spirits: Variant = growth.get("spirits", null)
		if spirits is Dictionary and spirits.has(id) and spirits[id] is Dictionary:
			return spirits[id]
	return {"rank": 1, "xp": 0}


static func fresh_growth(profile: Dictionary) -> Dictionary:
	var settled: Array = []
	var records: Variant = profile.get("records", null)
	if records is Array:
		for r in records:
			if r is Dictionary:
				settled.append(r.get("id", ""))
	return {"coins": 0, "earned": 0, "spent": 0, "settled": settled, "heroes": {}, "spirits": {}}


static func practice_reward(record: Dictionary) -> Dictionary:
	var independent := {}
	var words: Variant = record.get("words", null)
	if words is Array:
		for w in words:
			if w is Dictionary and _is_truthy(w.get("correct", false)) and not _is_truthy(w.get("hinted", false)):
				independent[str(w.get("id", ""))] = true
	var kind := str(record.get("kind", ""))
	var self_practice := (kind == "writing" or kind == "speaking") and _num(record.get("xp", 0)) > 0.0
	var correct := _num(record.get("correct", 0))
	var coins := minf(20.0, floor(correct) * 2.0)
	if correct > 0.0 and str(record.get("outcome", "")) == "victory":
		coins += 10.0
	coins += minf(10.0, float(independent.size()))
	if self_practice:
		coins += 12.0
	var bond := 0
	if coins > 0.0:
		bond = int(maxf(1.0, minf(12.0, floor(correct) + (6.0 if self_practice else 0.0))))
	return {"coins": int(coins), "bond": bond}


static func award_practice(profile: Dictionary, record: Dictionary) -> Dictionary:
	var g: Variant = profile.get("growth", null)
	if not (g is Dictionary):
		g = fresh_growth(profile)
	var rid := str(record.get("id", ""))
	var settled_old: Variant = g.get("settled", [])
	if settled_old is Array and settled_old.has(rid):
		return g

	var reward := practice_reward(record)
	var avatar: Variant = record.get("avatar", null)
	if avatar == null:
		avatar = profile.get("avatar", null)
	if avatar == null:
		avatar = "mage"
	var companion: Variant = record.get("companion", null)
	if companion == null:
		companion = profile.get("companion", null)
		if not (companion is String and SPIRIT_IDS.has(companion)):
			companion = "moon"

	var hero := hero_bond(profile, str(avatar))
	var spirit := spirit_bond(profile, str(companion))

	var next: Dictionary = g.duplicate(true)
	next["coins"] = _norm_num(_num(g.get("coins", 0)) + float(reward["coins"]))
	next["earned"] = _norm_num(_num(g.get("earned", 0)) + float(reward["coins"]))
	var settled: Array = []
	if g.get("settled", []) is Array:
		settled = g["settled"].duplicate()
	settled.append(rid)
	next["settled"] = settled

	var heroes: Dictionary = {}
	if g.get("heroes", null) is Dictionary:
		heroes = g["heroes"].duplicate(true)
	var hero_next: Dictionary = hero.duplicate(true)
	hero_next["xp"] = _norm_num(_num(hero.get("xp", 0)) + float(reward["bond"]))
	heroes[str(avatar)] = hero_next
	next["heroes"] = heroes

	var spirits: Dictionary = {}
	if g.get("spirits", null) is Dictionary:
		spirits = g["spirits"].duplicate(true)
	var spirit_next: Dictionary = spirit.duplicate(true)
	spirit_next["xp"] = _norm_num(_num(spirit.get("xp", 0)) + float(reward["bond"]))
	spirits[str(companion)] = spirit_next
	next["spirits"] = spirits
	return next


static func next_upgrade(kind: String, rank: int) -> Variant:
	if rank >= 3:
		return null
	if kind == "hero":
		return {"cost": 30 if rank == 1 else 70, "xp": 20 if rank == 1 else 60}
	return {"cost": 25 if rank == 1 else 60, "xp": 12 if rank == 1 else 36}


static func upgrade_bond(profile: Dictionary, kind: String, id: String) -> Dictionary:
	var known := false
	if kind == "hero":
		known = _operator_ids().has(id)
	else:
		known = SPIRIT_IDS.has(id)
	if not known:
		return {"error": "找不到这位同行者。"}

	var g: Variant = profile.get("growth", null)
	if not (g is Dictionary):
		g = fresh_growth(profile)
	var key := "heroes" if kind == "hero" else "spirits"
	var group: Dictionary = {}
	if g.get(key, null) is Dictionary:
		group = g[key]
	var bond: Variant = group.get(id, null)
	if not (bond is Dictionary):
		bond = {"rank": 1, "xp": 0}
	var rank := int(_num(bond.get("rank", 1)))
	var next: Variant = next_upgrade(kind, rank)
	if next == null:
		return {"error": "已达到觉醒阶。"}
	if _num(bond.get("xp", 0)) < float(next["xp"]):
		return {"error": "熟练度达到 %d 后才能进阶。" % int(next["xp"])}
	if _num(g.get("coins", 0)) < float(next["cost"]):
		return {"error": "星砂不足，需要 %d 星砂。完成练习后再来。" % int(next["cost"])}

	var result: Dictionary = profile.duplicate(true)
	var next_growth: Dictionary = g.duplicate(true)
	next_growth["coins"] = _norm_num(_num(g.get("coins", 0)) - float(next["cost"]))
	next_growth["spent"] = _norm_num(_num(g.get("spent", 0)) + float(next["cost"]))
	var next_group: Dictionary = {}
	if g.get(key, null) is Dictionary:
		next_group = g[key].duplicate(true)
	var next_bond: Dictionary = bond.duplicate(true)
	next_bond["rank"] = rank + 1
	next_group[id] = next_bond
	next_growth[key] = next_group
	result["growth"] = next_growth
	return result


static func valid_growth(value: Variant) -> bool:
	if not (value is Dictionary):
		return false
	var g: Dictionary = value
	if not (_safe_nonneg_integer(g.get("coins", null)) and _safe_nonneg_integer(g.get("earned", null)) and _safe_nonneg_integer(g.get("spent", null))):
		return false
	if _num(g.get("coins", 0)) != _num(g.get("earned", 0)) - _num(g.get("spent", 0)):
		return false

	var settled: Variant = g.get("settled", null)
	if not (settled is Array) or settled.size() > 50000:
		return false
	var seen := {}
	for item in settled:
		if not (item is String):
			return false
		var sid := str(item)
		if sid.length() == 0 or sid.length() > 300 or seen.has(sid):
			return false
		seen[sid] = true

	if not _valid_bonds(g.get("heroes", null), _operator_ids()):
		return false
	if not _valid_bonds(g.get("spirits", null), SPIRIT_IDS):
		return false
	return true


static func _valid_bonds(value: Variant, ids: Array) -> bool:
	if not (value is Dictionary):
		return false
	for id in value.keys():
		if not ids.has(id):
			return false
		var b: Variant = value[id]
		if not (b is Dictionary):
			return false
		if not (_safe_nonneg_integer(b.get("xp", null)) and _safe_nonneg_integer(b.get("rank", null))):
			return false
		var rank := int(_num(b.get("rank", 0)))
		if rank < 1 or rank > 3:
			return false
	return true
