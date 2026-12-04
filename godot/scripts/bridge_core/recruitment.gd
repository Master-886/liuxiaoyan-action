extends RefCounted

# 移植自 godot/bridge/recruitment.mjs：干员招募、抽卡、回忆/辨认奖励、补给购买与出征部署。
# 纯函数模块，存档读写由 session 负责。
# 校验失败时返回 {"error": 中文提示}，成功时返回 profile 字典（award_* 返回 {profile, reward}）。

const Progression = preload("res://scripts/bridge_core/progression.gd")

const RECRUITS := {
	"mage": 0,
	"knight": 60,
	"ranger": 180,
	"bard": 240,
	"scholar": 300,
	"alchemist": 360,
}
const NAMES := {
	"mage": "红狼",
	"knight": "牧羊人",
	"ranger": "露娜",
	"bard": "蜂医",
	"scholar": "骇爪",
	"alchemist": "威龙",
	"wildfire": "野火",
}
const FEATURED := "wildfire"
const ORDINARY := ["mage", "knight", "ranger", "bard", "scholar", "alchemist"]
const DRAW_RULES := {"cost": 60, "limit": 40, "featuredRate": 0.02, "duplicateReward": 15}
const TOY_DRAW_RULES := {"cost": 30, "limit": 40, "jackpotRate": 0.05, "jackpot": 300, "coinRewards": [3, 6, 9]}
const LEARNING_REWARDS := {
	"new": {"xp": 12, "coins": 6},
	"review": {"xp": 8, "coins": 4},
}
const SUPPLIES := {
	"armor": {"cost": 36, "max": 3, "shield": 16, "energy": 0, "name": "防护补给"},
	"battery": {"cost": 48, "max": 3, "shield": 0, "energy": 20, "name": "战术电池"},
}
const _SAFE_INT := 9007199254740991

static var _space_re: RegEx = null


static func migrate_recruitment(profile: Dictionary, study: Variant) -> Dictionary:
	var growth_value = profile.get("growth", null)
	var existing = null
	if growth_value is Dictionary:
		existing = growth_value.get("recruitment", null)
	if existing != null:
		if not existing is Dictionary:
			return _error("干员解锁存档无法识别，请保留原存档。")
		var r: Dictionary = existing
		var unlocked_value = r.get("unlocked", null)
		if not (unlocked_value is Array):
			return _error("干员解锁存档无法识别，请保留原存档。")
		var unlocked: Array = unlocked_value
		if r.get("version", null) != 1 or not unlocked.has("mage") or _has_unknown_unlock(unlocked):
			return _error("干员解锁存档无法识别，请保留原存档。")
		if not r.get("words", null) is Dictionary:
			return _error("干员解锁存档无法识别，请保留原存档。")
		if r.has("gacha"):
			var gacha_value = r["gacha"]
			if not _valid_draws(gacha_value):
				return _error("招募进度无法识别，请保留原存档。")
			var last_draw = gacha_value.get("lastDraw", null)
			if last_draw is Dictionary:
				var last_id = last_draw.get("id", null)
				if _truthy(last_id) and not unlocked.has(last_id):
					return _error("招募进度无法识别，请保留原存档。")
		var supplies: Variant = _empty_supplies()
		if r.has("supplies"):
			supplies = r["supplies"]
		if not supplies is Dictionary or _invalid_supplies(supplies):
			return _error("补给存档无法识别，请保留原存档。")
		if not r.has("gacha") or not r.has("supplies"):
			var next: Dictionary = profile.duplicate(true)
			var next_recruitment: Dictionary = next["growth"]["recruitment"]
			next_recruitment["supplies"] = supplies
			if not r.has("gacha"):
				next_recruitment["gacha"] = _fresh_draws()
			return next
		return profile

	var growth: Dictionary
	if growth_value is Dictionary:
		growth = growth_value
	else:
		growth = {
			"coins": 0,
			"earned": 0,
			"spent": 0,
			"settled": _record_ids(profile.get("records", null)),
			"heroes": {},
			"spirits": {},
		}
	var unlocked: Array = ["mage"]
	var records_value = profile.get("records", null)
	_add_unlock(unlocked, profile.get("avatar", null))
	if records_value is Array:
		for record in records_value:
			if record is Dictionary:
				_add_unlock(unlocked, record.get("avatar", null))
	var heroes: Dictionary = _dict(growth.get("heroes", null))
	for hero_id in heroes.keys():
		var hero = heroes[hero_id]
		if hero is Dictionary:
			if _to_number(hero.get("xp", 0)) > 0.0 or _to_number(hero.get("rank", 1)) > 1.0:
				_add_unlock(unlocked, hero_id)

	var words: Dictionary = {}
	var study_data = null
	if study is Dictionary:
		study_data = study.get("data", null)
	if study_data is Dictionary:
		var evidence = study_data.get("evidence", null)
		var cards = study_data.get("cards", null)
		if evidence is Dictionary:
			for word_id in evidence.keys():
				var item = evidence[word_id]
				if not item is Dictionary:
					continue
				if not _gt_zero(item.get("independent", 0)):
					continue
				if not cards is Dictionary:
					continue
				var card = cards.get(word_id, null)
				if not card is Dictionary:
					continue
				var word_text = card.get("word", null)
				if word_text is String and word_text != "":
					words[_key_of(word_text)] = {"first": true, "lastDay": "", "xp": 0, "coins": 0}

	var recruitment := {
		"version": 1,
		"unlocked": unlocked,
		"words": words,
		"supplies": _empty_supplies(),
		"gacha": _fresh_draws(),
	}
	var out: Dictionary = profile.duplicate(true)
	var next_growth: Dictionary = growth.duplicate(true)
	next_growth["recruitment"] = recruitment
	out["growth"] = next_growth
	return out


static func recruitment_summary(profile: Dictionary, draw_only: bool) -> Dictionary:
	var growth: Dictionary = _dict(profile.get("growth", null))
	var recruitment: Dictionary = _dict(growth.get("recruitment", null))
	var progress = recruitment.get("gacha", null)
	if not progress is Dictionary:
		progress = _fresh_draws()
	var pool: Array = []
	for id in NAMES.keys():
		pool.append({
			"id": id,
			"name": NAMES[id],
			"owned": is_unlocked(profile, id),
			"featured": (not draw_only) and id == FEATURED,
		})
	var rules: Dictionary = TOY_DRAW_RULES if draw_only else DRAW_RULES
	var gacha: Dictionary = {}
	for key in rules.keys():
		gacha[key] = rules[key]
	for key in progress.keys():
		gacha[key] = progress[key]
	gacha["pool"] = pool
	var remaining_operators := 0
	for operator in pool:
		if not bool(operator["owned"]):
			remaining_operators += 1
	gacha["remainingOperators"] = remaining_operators

	var operators: Array = []
	var coins := int(growth.get("coins", 0))
	if draw_only:
		for operator in pool:
			operators.append({
				"id": operator["id"],
				"name": operator["name"],
				"unlocked": operator["owned"],
				"featured": operator["featured"],
			})
	else:
		for id in RECRUITS.keys():
			var cost := int(RECRUITS[id])
			operators.append({
				"id": id,
				"cost": cost,
				"unlocked": is_unlocked(profile, id),
				"affordable": coins >= cost,
				"remaining": maxi(0, cost - coins),
			})
	var next_operator = null
	if not draw_only:
		var candidates: Array = []
		for operator in operators:
			if not bool(operator["unlocked"]):
				candidates.append(operator)
		candidates.sort_custom(func(a, b): return int(a["cost"]) < int(b["cost"]))
		if candidates.size() > 0:
			next_operator = candidates[0]
		if is_unlocked(profile, FEATURED):
			operators.append({"id": FEATURED, "unlocked": true})

	var supplies: Array = []
	var inventory: Dictionary = _dict(recruitment.get("supplies", null))
	for id in SUPPLIES.keys():
		var item: Dictionary = SUPPLIES[id]
		var row: Dictionary = {"id": id}
		for key in item.keys():
			row[key] = item[key]
		var owned := 0
		if inventory.has(id):
			owned = int(inventory[id])
		row["owned"] = owned
		row["affordable"] = coins >= int(item["cost"])
		supplies.append(row)

	var status := Progression.learning_level(profile.get("xp", 0))
	return {
		"coins": coins,
		"earned": int(growth.get("earned", 0)),
		"spent": int(growth.get("spent", 0)),
		"xp": profile.get("xp", 0),
		"level": status["level"],
		"levelProgress": status["progress"],
		"levelRequired": status["required"],
		"operators": operators,
		"next": next_operator,
		"rewards": LEARNING_REWARDS,
		"supplies": supplies,
		"gacha": gacha,
	}


static func award_recall(profile: Dictionary, word: Dictionary, answer: Dictionary, now_ms: int, avatar: String = "") -> Dictionary:
	if avatar == "":
		var profile_avatar = profile.get("avatar", null)
		avatar = profile_avatar if profile_avatar is String else "mage"
	if not _truthy(answer.get("correct", false)):
		return _soft(profile, "答对并独立回忆后领取")
	if not _truthy(answer.get("independent", false)):
		return _soft(profile, "遮住答案独立回忆后领取")
	var growth: Dictionary = _dict(profile.get("growth", null))
	var recruitment: Dictionary = _dict(growth.get("recruitment", null))
	var key := _key_of(word.get("word", ""))
	var words: Dictionary = _dict(recruitment.get("words", null))
	var old = words.get(key, null)
	var day := _day_of(now_ms)
	if old is Dictionary:
		var old_day = old.get("lastDay", null)
		if old_day is String and old_day != "" and day <= String(old_day):
			return _soft(profile, "这个词今日已领过奖励")
	if old is Dictionary and _truthy(old.get("first", false)) and not _truthy(answer.get("accepted", false)):
		return _soft(profile, "按到期排期复习再领取")
	var kind := "review" if (old is Dictionary and _truthy(old.get("first", false))) else "new"
	var base: Dictionary = LEARNING_REWARDS[kind]
	var paid = _dict(recruitment.get("choiceWords", null)).get(key, null)
	var amount_xp := 0
	var amount_coins := 0
	if paid is Dictionary and paid.get("lastDay", null) == day:
		amount_xp = maxi(0, int(base["xp"]) - int(paid.get("xp", 0)))
		amount_coins = maxi(0, int(base["coins"]) - int(paid.get("coins", 0)))
	else:
		amount_xp = int(base["xp"])
		amount_coins = int(base["coins"])
	var heroes: Dictionary = _dict(growth.get("heroes", null))
	var bond: Dictionary = {"rank": 1, "xp": 0}
	if heroes.get(avatar, null) is Dictionary:
		bond = heroes[avatar]

	var next: Dictionary = profile.duplicate(true)
	var next_growth: Dictionary = _dict(next.get("growth", null))
	next["xp"] = int(profile.get("xp", 0)) + amount_xp
	next_growth["coins"] = int(growth.get("coins", 0)) + amount_coins
	next_growth["earned"] = int(growth.get("earned", 0)) + amount_coins
	var next_heroes: Dictionary = heroes.duplicate(true)
	var next_bond: Dictionary = bond.duplicate(true)
	next_bond["xp"] = int(bond.get("xp", 0)) + 1
	next_heroes[avatar] = next_bond
	next_growth["heroes"] = next_heroes
	var next_recruitment: Dictionary = _dict(next_growth.get("recruitment", null)).duplicate(true)
	var next_words: Dictionary = _dict(next_recruitment.get("words", null)).duplicate(true)
	next_words[key] = {"first": true, "lastDay": day, "xp": amount_xp, "coins": amount_coins}
	next_recruitment["words"] = next_words
	next_growth["recruitment"] = next_recruitment
	next["growth"] = next_growth
	return {
		"profile": next,
		"reward": {
			"xp": amount_xp,
			"coins": amount_coins,
			"kind": kind,
			"reason": "首次独立回忆" if kind == "new" else "到期复习",
			"credited": true,
		},
	}


static func award_recognition(profile: Dictionary, word: Dictionary, answer: Dictionary, now_ms: int, avatar: String = "") -> Dictionary:
	if avatar == "":
		var profile_avatar = profile.get("avatar", null)
		avatar = profile_avatar if profile_avatar is String else "mage"
	if not _truthy(answer.get("recognized", false)):
		return _soft(profile, "这次没有辨认正确，稍后再练")
	var growth: Dictionary = _dict(profile.get("growth", null))
	var recruitment: Dictionary = _dict(growth.get("recruitment", null))
	var key := _key_of(word.get("word", ""))
	var day := _day_of(now_ms)
	var choice_words: Dictionary = _dict(recruitment.get("choiceWords", null))
	var old = choice_words.get(key, null)
	var words: Dictionary = _dict(recruitment.get("words", null))
	var recall = words.get(key, null)
	if recall is Dictionary and _truthy(recall.get("first", false)):
		return _soft(profile, "已获独立回忆奖励，选择练习不重复发放")
	if old is Dictionary:
		var old_day = old.get("lastDay", null)
		if old_day is String and old_day != "" and day <= String(old_day):
			return _soft(profile, "这个词今日已领过辨认奖励")
	if old != null and not _truthy(answer.get("accepted", false)):
		return _soft(profile, "到期复习再领取辨认奖励")
	var amount: Dictionary = ({"xp": 4, "coins": 2} if old != null else {"xp": 6, "coins": 3})
	var heroes: Dictionary = _dict(growth.get("heroes", null))
	var bond: Dictionary = {"rank": 1, "xp": 0}
	if heroes.get(avatar, null) is Dictionary:
		bond = heroes[avatar]

	var next: Dictionary = profile.duplicate(true)
	var next_growth: Dictionary = _dict(next.get("growth", null))
	next["xp"] = int(profile.get("xp", 0)) + int(amount["xp"])
	next_growth["coins"] = int(growth.get("coins", 0)) + int(amount["coins"])
	next_growth["earned"] = int(growth.get("earned", 0)) + int(amount["coins"])
	var next_heroes: Dictionary = heroes.duplicate(true)
	var next_bond: Dictionary = bond.duplicate(true)
	next_bond["xp"] = int(bond.get("xp", 0)) + 1
	next_heroes[avatar] = next_bond
	next_growth["heroes"] = next_heroes
	var next_recruitment: Dictionary = _dict(next_growth.get("recruitment", null)).duplicate(true)
	var next_choice_words: Dictionary = choice_words.duplicate(true)
	next_choice_words[key] = {
		"first": true,
		"lastDay": day,
		"xp": int(amount["xp"]),
		"coins": int(amount["coins"]),
	}
	next_recruitment["choiceWords"] = next_choice_words
	next_growth["recruitment"] = next_recruitment
	next["growth"] = next_growth
	return {
		"profile": next,
		"reward": {
			"xp": int(amount["xp"]),
			"coins": int(amount["coins"]),
			"kind": "review" if old != null else "new",
			"reason": "到期辨认复习" if old != null else "首次辨认正确",
			"credited": true,
		},
	}


static func is_unlocked(profile: Dictionary, id: String) -> bool:
	var growth = profile.get("growth", null)
	if not growth is Dictionary:
		return false
	var recruitment = growth.get("recruitment", null)
	if not recruitment is Dictionary:
		return false
	var unlocked = recruitment.get("unlocked", null)
	return unlocked is Array and unlocked.has(id)


static func recruit(profile: Dictionary, id: String) -> Dictionary:
	if not RECRUITS.has(id):
		return _error("无效干员。")
	if is_unlocked(profile, id):
		return profile
	var growth: Dictionary = _dict(profile.get("growth", null))
	var cost := int(RECRUITS[id])
	var coins := int(growth.get("coins", 0))
	if coins < cost:
		return _error("哈弗币不足，还差 %d 哈弗币。独立回忆单词可以获得哈弗币。" % (cost - coins))
	var next: Dictionary = profile.duplicate(true)
	next["avatar"] = id
	var next_growth: Dictionary = _dict(next.get("growth", null))
	next_growth["coins"] = coins - cost
	next_growth["spent"] = int(growth.get("spent", 0)) + cost
	var next_recruitment: Dictionary = _dict(next_growth.get("recruitment", null)).duplicate(true)
	var unlocked: Array = []
	if next_recruitment.get("unlocked", null) is Array:
		unlocked = next_recruitment["unlocked"].duplicate()
	unlocked.append(id)
	next_recruitment["unlocked"] = unlocked
	next_growth["recruitment"] = next_recruitment
	next["growth"] = next_growth
	return next


static func draw_recruit(profile: Dictionary, expected_serial: Variant, draw_only: bool, rng: RandomNumberGenerator = null) -> Dictionary:
	var growth: Dictionary = _dict(profile.get("growth", null))
	var recruitment: Dictionary = _dict(growth.get("recruitment", null))
	var draws = recruitment.get("gacha", null)
	if not draws is Dictionary:
		draws = _fresh_draws()
	if not _is_safe_integer(expected_serial):
		return _error("招募序号无效，请重新进入招募页面。")
	var serial := int(draws.get("serial", 0))
	if serial > 0 and int(expected_serial) == serial - 1:
		return profile
	if int(expected_serial) != serial:
		return _error("招募进度已更新，请重新进入招募页面。")
	if draw_only:
		return _draw_toy_recruit(profile, draws, rng)
	var coins := int(growth.get("coins", 0))
	var cost := int(DRAW_RULES["cost"])
	if coins < cost:
		return _error("哈弗币不足，还差 %d 哈弗币。" % (cost - coins))
	var pity := int(draws.get("pity", 0))
	var guaranteed := pity + 1 == int(DRAW_RULES["limit"])
	var roll := 0.0
	if not guaranteed:
		roll = _rand(rng)
	var rate := float(DRAW_RULES["featuredRate"])
	var selected := ""
	if roll < rate:
		selected = FEATURED
	else:
		var index := int(floor((roll - rate) * ORDINARY.size() / (1.0 - rate)))
		selected = ORDINARY[index]
	var unlocked: Array = []
	if recruitment.get("unlocked", null) is Array:
		unlocked = recruitment["unlocked"]
	var is_new := not unlocked.has(selected)
	var duplicate_reward := 0 if is_new else int(DRAW_RULES["duplicateReward"])
	var next_pity := 0 if selected == FEATURED else pity + 1
	var next_serial := serial + 1
	var last_draw := {
		"id": selected,
		"name": NAMES[selected],
		"featured": selected == FEATURED,
		"isNew": is_new,
		"duplicateReward": duplicate_reward,
		"pity": next_pity,
		"guaranteed": guaranteed,
		"serial": next_serial,
	}
	var next: Dictionary = profile.duplicate(true)
	var next_growth: Dictionary = _dict(next.get("growth", null))
	next_growth["coins"] = coins - cost + duplicate_reward
	next_growth["spent"] = int(growth.get("spent", 0)) + cost
	next_growth["earned"] = int(growth.get("earned", 0)) + duplicate_reward
	var next_recruitment: Dictionary = recruitment.duplicate(true)
	if is_new:
		var next_unlocked: Array = unlocked.duplicate()
		next_unlocked.append(selected)
		next_recruitment["unlocked"] = next_unlocked
	next_recruitment["gacha"] = {"pity": next_pity, "serial": next_serial, "lastDraw": last_draw}
	next_growth["recruitment"] = next_recruitment
	next["growth"] = next_growth
	return next


static func _draw_toy_recruit(profile: Dictionary, draws: Dictionary, rng: RandomNumberGenerator) -> Dictionary:
	var growth: Dictionary = _dict(profile.get("growth", null))
	var recruitment: Dictionary = _dict(growth.get("recruitment", null))
	var cost := int(TOY_DRAW_RULES["cost"])
	var limit := int(TOY_DRAW_RULES["limit"])
	var coins := int(growth.get("coins", 0))
	if coins < cost:
		return _error("哈弗币不足，还差 %d 哈弗币。" % (cost - coins))
	var roll := _rand(rng)
	var jackpot_rate := float(TOY_DRAW_RULES["jackpotRate"])
	var coin_rewards: Array = TOY_DRAW_RULES["coinRewards"]
	var ordinary_index := mini(
		coin_rewards.size() - 1,
		int(floor((roll - jackpot_rate) * coin_rewards.size() / (1.0 - jackpot_rate)))
	)
	var coin_reward := 0
	if roll < jackpot_rate:
		coin_reward = int(TOY_DRAW_RULES["jackpot"])
	else:
		coin_reward = int(coin_rewards[ordinary_index])
	var unlocked: Array = []
	if recruitment.get("unlocked", null) is Array:
		unlocked = recruitment["unlocked"]
	var available: Array = []
	for id in NAMES.keys():
		if not unlocked.has(id):
			available.append(id)
	var count := 0
	if available.size() > 0:
		count = int(draws.get("pity", 0)) + 1
	var guaranteed := count == limit
	var id = null
	if guaranteed:
		id = available[int(floor(_rand(rng) * available.size()))]
	var next_pity := 0 if guaranteed else count
	var next_serial := int(draws.get("serial", 0)) + 1
	var last_draw := {
		"version": 2,
		"id": id,
		"name": NAMES[id] if id != null else "",
		"coinReward": coin_reward,
		"pity": next_pity,
		"guaranteed": guaranteed,
		"isNew": guaranteed,
		"serial": next_serial,
	}
	var next: Dictionary = profile.duplicate(true)
	var next_growth: Dictionary = _dict(next.get("growth", null))
	next_growth["coins"] = coins - cost + coin_reward
	next_growth["spent"] = int(growth.get("spent", 0)) + cost
	next_growth["earned"] = int(growth.get("earned", 0)) + coin_reward
	var next_recruitment: Dictionary = recruitment.duplicate(true)
	if id != null:
		var next_unlocked: Array = unlocked.duplicate()
		next_unlocked.append(id)
		next_recruitment["unlocked"] = next_unlocked
	next_recruitment["gacha"] = {"pity": next_pity, "serial": next_serial, "lastDraw": last_draw}
	next_growth["recruitment"] = next_recruitment
	next["growth"] = next_growth
	return next


static func buy_supply(profile: Dictionary, id: String) -> Dictionary:
	if not SUPPLIES.has(id):
		return _error("未知补给。")
	var item: Dictionary = SUPPLIES[id]
	var growth: Dictionary = _dict(profile.get("growth", null))
	var recruitment: Dictionary = _dict(growth.get("recruitment", null))
	var inventory: Dictionary = _dict(recruitment.get("supplies", null))
	var owned := 0
	if inventory.has(id):
		owned = int(inventory[id])
	if owned >= int(item["max"]):
		return _error("这类补给最多储备 3 份。")
	var cost := int(item["cost"])
	var coins := int(growth.get("coins", 0))
	if coins < cost:
		return _error("哈弗币不足，还差 %d 哈弗币。" % (cost - coins))
	var next: Dictionary = profile.duplicate(true)
	var next_growth: Dictionary = _dict(next.get("growth", null))
	next_growth["coins"] = coins - cost
	next_growth["spent"] = int(growth.get("spent", 0)) + cost
	var next_recruitment: Dictionary = recruitment.duplicate(true)
	var next_inventory: Dictionary = inventory.duplicate(true)
	next_inventory[id] = owned + 1
	next_recruitment["supplies"] = next_inventory
	next_growth["recruitment"] = next_recruitment
	next["growth"] = next_growth
	return next


static func deploy_supplies(profile: Dictionary, state: Dictionary) -> Dictionary:
	var growth: Dictionary = _dict(profile.get("growth", null))
	var recruitment: Dictionary = _dict(growth.get("recruitment", null))
	var inventory: Dictionary = _dict(recruitment.get("supplies", null))
	var progression: Dictionary = _dict(growth.get("progression", null))
	var auto_supply: Dictionary = _dict(progression.get("autoSupply", null))
	var used: Array = []
	for id in SUPPLIES.keys():
		if int(inventory.get(id, 0)) <= 0:
			continue
		var enabled := true
		if auto_supply.has(id) and typeof(auto_supply[id]) == TYPE_BOOL and auto_supply[id] == false:
			enabled = false
		if enabled:
			used.append(id)
	if used.is_empty():
		return {"profile": profile, "state": state, "used": used}
	var next_inventory: Dictionary = inventory.duplicate(true)
	var shield := int(state.get("shield", 0))
	var energy := int(state.get("energy", 0))
	for id in used:
		next_inventory[id] = int(next_inventory.get(id, 0)) - 1
		var item: Dictionary = SUPPLIES[id]
		shield += int(item["shield"])
		energy += int(item["energy"])
	var next: Dictionary = profile.duplicate(true)
	var next_growth: Dictionary = _dict(next.get("growth", null))
	var next_recruitment: Dictionary = _dict(next_growth.get("recruitment", null)).duplicate(true)
	next_recruitment["supplies"] = next_inventory
	next_growth["recruitment"] = next_recruitment
	next["growth"] = next_growth
	var next_state: Dictionary = state.duplicate(true)
	next_state["shield"] = mini(40, shield)
	next_state["energy"] = mini(100, energy)
	return {"profile": next, "state": next_state, "used": used}


static func _valid_draws(draws: Variant) -> bool:
	if not draws is Dictionary:
		return false
	if not _is_safe_integer(draws.get("serial", null)) or not _is_safe_integer(draws.get("pity", null)):
		return false
	var serial := int(draws["serial"])
	var pity := int(draws["pity"])
	if pity >= int(DRAW_RULES["limit"]) or pity > serial:
		return false
	if serial == 0:
		return draws.has("lastDraw") and draws["lastDraw"] == null
	var d = draws.get("lastDraw", null)
	if not d is Dictionary:
		return false
	if d.get("version", null) == 2:
		if not d.has("id"):
			return false
		var id = d.get("id", null)
		var has_operator := id != null
		var coin_reward = d.get("coinReward", null)
		var coin_ok: bool = coin_reward == int(TOY_DRAW_RULES["jackpot"])
		if not coin_ok:
			for reward in TOY_DRAW_RULES["coinRewards"]:
				if coin_reward == reward:
					coin_ok = true
					break
		if not coin_ok:
			return false
		if d.get("serial", null) != serial or d.get("pity", null) != pity:
			return false
		if typeof(d.get("isNew", null)) != TYPE_BOOL or d["isNew"] != has_operator:
			return false
		if typeof(d.get("guaranteed", null)) != TYPE_BOOL or d["guaranteed"] != has_operator:
			return false
		if has_operator:
			if not _has_name(id) or pity != 0:
				return false
		return true
	if not _has_name(d.get("id", null)):
		return false
	if d.get("serial", null) != serial or d.get("pity", null) != pity:
		return false
	if typeof(d.get("featured", null)) != TYPE_BOOL:
		return false
	var featured: bool = d["featured"]
	if featured != (String(d["id"]) == FEATURED):
		return false
	if typeof(d.get("isNew", null)) != TYPE_BOOL or typeof(d.get("guaranteed", null)) != TYPE_BOOL:
		return false
	if bool(d["guaranteed"]) and not featured:
		return false
	var duplicate_expected := 0 if bool(d["isNew"]) else int(DRAW_RULES["duplicateReward"])
	if d.get("duplicateReward", null) != duplicate_expected:
		return false
	if featured:
		return pity == 0
	return pity > 0


static func _has_unknown_unlock(unlocked: Array) -> bool:
	for id in unlocked:
		if not (id is String and NAMES.has(id)):
			return true
	return false


static func _invalid_supplies(supplies: Dictionary) -> bool:
	for id in supplies.keys():
		if not (id is String and SUPPLIES.has(id)):
			return true
		var count = supplies[id]
		if not _is_safe_integer(count):
			return true
		if int(count) > int(SUPPLIES[id]["max"]):
			return true
	return false


static func _fresh_draws() -> Dictionary:
	return {"serial": 0, "pity": 0, "lastDraw": null}


static func _empty_supplies() -> Dictionary:
	return {"armor": 0, "battery": 0}


static func _soft(profile: Dictionary, reason: String) -> Dictionary:
	return {
		"profile": profile,
		"reward": {"xp": 0, "coins": 0, "kind": "none", "reason": reason},
	}


static func _add_unlock(unlocked: Array, id: Variant) -> void:
	if _has_name(id) and not unlocked.has(id):
		unlocked.append(id)


static func _has_name(id: Variant) -> bool:
	return id is String and NAMES.has(id)


static func _record_ids(records: Variant) -> Array:
	var ids: Array = []
	if records is Array:
		for record in records:
			if record is Dictionary:
				ids.append(record.get("id", null))
	return ids


static func _rand(rng: RandomNumberGenerator) -> float:
	if rng == null:
		return randf()
	return rng.randf()


static func _key_of(word: Variant) -> String:
	var text := _normalize_nfkc(str(word))
	text = text.strip_edges()
	text = text.to_lower()
	if _space_re == null:
		_space_re = RegEx.new()
		_space_re.compile("\\s+")
	return _space_re.sub(text, " ", true)


# Godot 无内置 NFKC，这里只做全角 ASCII 与表意空格的常见归一化。
static func _normalize_nfkc(text: String) -> String:
	var out := ""
	for i in text.length():
		var code := text.unicode_at(i)
		if code >= 0xFF01 and code <= 0xFF5E:
			out += String.chr(code - 0xFEE0)
		elif code == 0x3000:
			out += " "
		else:
			out += String.chr(code)
	return out


static func _day_of(now_ms: int) -> String:
	var seconds := int(floor(now_ms / 1000.0))
	var zone := Time.get_time_zone_from_system()
	var bias := int(zone.get("bias", 0)) * 60
	var dt := Time.get_datetime_dict_from_unix_time(seconds + bias)
	return "%04d-%02d-%02d" % [dt["year"], dt["month"], dt["day"]]


static func _is_safe_integer(value: Variant) -> bool:
	if value is int:
		return value >= 0 and value <= _SAFE_INT
	if value is float:
		return is_finite(value) and value == floor(value) and value >= 0.0 and value <= float(_SAFE_INT)
	return false


static func _truthy(value: Variant) -> bool:
	if value == null:
		return false
	if value is bool:
		return value
	if value is int:
		return value != 0
	if value is float:
		return value != 0.0
	if value is String:
		return value != ""
	return true


static func _to_number(value: Variant) -> float:
	if value is int:
		return float(value)
	if value is float:
		return value
	return 0.0


static func _gt_zero(value: Variant) -> bool:
	return _to_number(value) > 0.0


static func _dict(value: Variant) -> Dictionary:
	if value is Dictionary:
		return value
	return {}


static func _error(message: String) -> Dictionary:
	return {"error": message}
