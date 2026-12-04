extends RefCounted

# 由 legacy TS 战斗引擎逐行移植，保持状态字典字段名与结构不变。
const GameData = preload("res://scripts/bridge_core/game_data.gd")

const MAX_HP := 140
const MAX_ENERGY := 100
const MAX_SHIELD := 40

const DUEL_RULES := {
	"relaxed": {"label": "初遇", "botInterval": 14000, "botDamage": 9},
	"normal": {"label": "切磋", "botInterval": 9500, "botDamage": 12},
	"hard": {"label": "挑战", "botInterval": 6500, "botDamage": 14},
}

# ---- 数据访问 ----

static func _spell_cards() -> Dictionary:
	var cards: Dictionary = GameData.spell_cards()
	return cards

static func _char_skill(avatar: String) -> Dictionary:
	var table: Dictionary = GameData.character_skills()
	var skill: Dictionary = table[avatar]
	return skill

static func _spirit_skill(id: String) -> Dictionary:
	var table: Dictionary = GameData.spirit_skills()
	var skill: Dictionary = table[id]
	return skill

static func _tactic(avatar: String) -> Dictionary:
	var table: Dictionary = GameData.tactics()
	var tactic: Dictionary = table[avatar]
	return tactic

static func _encounter(state: Dictionary) -> Dictionary:
	var enc: Variant = state.get("encounter")
	if enc is Dictionary:
		var result: Dictionary = enc
		return result
	return {}

static func _rune(state: Dictionary) -> Variant:
	return _encounter(state).get("rune")

static func _monster(state: Dictionary) -> String:
	var enc := _encounter(state)
	var value: Variant = enc.get("monster")
	if value is String:
		return value
	return ""

static func _last_id(state: Dictionary) -> int:
	var last: Variant = state.get("last")
	if last is Dictionary:
		return int(last.get("id", 0))
	return 0

static func _miss(state: Dictionary) -> Dictionary:
	var next := state.duplicate()
	next["combo"] = 0
	next["mistakes"] = int(state.get("mistakes", 0)) + 1
	next["reactionReady"] = state.get("avatar") == "alchemist" or bool(state.get("reactionReady", false))
	return next

static func _validate_prepared_spell(state: Dictionary) -> Dictionary:
	var prepared: Variant = state.get("preparedSpell")
	if prepared != null and not can_prepare_spell(state, prepared):
		var next := state.duplicate()
		next["preparedSpell"] = null
		return next
	return state

# ---- 卡牌准备 ----

static func can_prepare_spell(state: Dictionary, spell: Variant) -> bool:
	if state.get("outcome") != null:
		return false
	if spell == null:
		return false
	var card: Variant = _spell_cards().get(str(spell))
	if not (card is Dictionary):
		return false
	if int(state.get("energy", 0)) < int(card.get("cost", 0)):
		return false
	if str(spell) == "ward" and int(state.get("shield", 0)) >= MAX_SHIELD:
		return false
	return true

# 准备卡牌不消耗能量，只有正确拼写命中时才结算。
static func prepare_spell(state: Dictionary, spell: Variant) -> Dictionary:
	if state.get("outcome") != null:
		return state
	if spell == null or str(spell).is_empty() or state.get("preparedSpell") == spell:
		var cleared := state.duplicate()
		cleared["preparedSpell"] = null
		return cleared
	if can_prepare_spell(state, spell):
		var next := state.duplicate()
		next["preparedSpell"] = spell
		return next
	return state

# ---- 创建对局 ----

static func create_duel(difficulty: String, avatar: String, companion: String, hero_rank: int, spirit_rank: int, seal: bool, opts: Dictionary) -> Dictionary:
	var encounter: Variant = opts.duplicate() if not opts.is_empty() else null
	var raw_hp: Variant = MAX_HP
	if not opts.is_empty():
		raw_hp = opts.get("hp")
		if raw_hp == null:
			raw_hp = MAX_HP
	var enemy_max_hp := clampi(floori(float(raw_hp)), 30, 500)
	var hero_level := floori(float(hero_rank))
	if hero_level == 0:
		hero_level = 1
	hero_level = clampi(hero_level, 1, 3)
	var spirit_level := floori(float(spirit_rank))
	if spirit_level == 0:
		spirit_level = 1
	spirit_level = clampi(spirit_level, 1, 3)
	var shield := 0
	if not opts.is_empty():
		var rune: Variant = opts.get("rune")
		if rune is Dictionary and str(rune.get("id", "")) == "ward":
			shield = mini(MAX_SHIELD, int(rune.get("rank", 0)) * 8)
	var rule: Dictionary = DUEL_RULES.get(difficulty, DUEL_RULES["normal"])
	return {
		"encounter": encounter,
		"enemyMaxHp": enemy_max_hp,
		"ultimateSeal": seal,
		"heroRank": hero_level,
		"spiritRank": spirit_level,
		"tacticUsed": false,
		"focusReady": false,
		"preparedSpell": null,
		"playerHp": MAX_HP,
		"botHp": enemy_max_hp,
		"combo": 0,
		"hits": 0,
		"mistakes": 0,
		"dealt": 0,
		"elapsed": 0,
		"nextBotAt": int(rule.get("botInterval", 0)),
		"botAttacks": 0,
		"outcome": null,
		"difficulty": difficulty,
		"avatar": avatar,
		"companion": companion,
		"energy": 0,
		"shield": shield,
		"normalHits": 0,
		"ultimateUses": 0,
		"burnTicks": 0,
		"reactionReady": false,
		"last": null,
	}

# ---- 句子归一化 ----

# GDScript 无内置 Unicode NFKC，近似处理全角 ASCII 与全角空格。
static func _normalize_nfkc(text: String) -> String:
	var out := ""
	for i in text.length():
		var code := text.unicode_at(i)
		if code >= 0xFF01 and code <= 0xFF5E:
			out += String.chr(code - 0xFEE0)
		elif code == 0x3000:
			out += " "
		else:
			out += text[i]
	return out

static func normalize_sentence(text: String) -> String:
	var lowered := _normalize_nfkc(text).to_lower().replace("‘", "'").replace("’", "'")
	var re := RegEx.new()
	re.compile("[a-z]+(?:'[a-z]+)?|[0-9]+")
	var parts := PackedStringArray()
	for m in re.search_all(lowered):
		parts.append(m.get_string())
	return " ".join(parts)

# ---- 普通拼写 ----

static func cast_word(state: Dictionary, typed: String, expected: Variant, kind: String = "word") -> Dictionary:
	if state.get("outcome") != null or typed.strip_edges().is_empty():
		return state
	var expected_text := str(expected)
	var typed_norm := normalize_sentence(typed)
	var expected_norm := normalize_sentence(expected_text)
	var matched := false
	if kind == "sentence":
		matched = typed_norm == expected_norm and not expected_norm.is_empty()
	else:
		matched = typed.strip_edges().to_lower() == expected_text.to_lower()
	if not matched:
		return _miss(state)
	var avatar := str(state.get("avatar", "mage"))
	var combo := int(state.get("combo", 0)) + 1
	var normal_hits := int(state.get("normalHits", 0)) + 1
	var burst := combo % 4 == 0
	var base := 0
	if kind == "sentence":
		base = 6 + mini(24, expected_norm.split(" ").size() * 2)
	else:
		base = 6 + floori(expected_text.length() / 2.0)
	var prepared_spell: Variant = state.get("preparedSpell")
	var prepared: Variant = null
	if prepared_spell != null and can_prepare_spell(state, prepared_spell):
		prepared = prepared_spell
	var card: Variant = null
	if prepared != null:
		card = _spell_cards().get(str(prepared))
	var card_damage := 0
	var card_shield := 0
	var energy_spent := 0
	if card is Dictionary:
		energy_spent = int(card.get("cost", 0))
		card_damage = int(card.get("damage", 0))
		card_shield = int(card.get("shield", 0))
	var power := base + mini(combo, 5) + (12 if burst else 0) + card_damage
	var energy := int(state.get("energy", 0)) - energy_spent + 20
	var heal := 0
	var shield := int(state.get("shield", 0)) + card_shield
	var rune: Variant = _rune(state)
	if rune is Dictionary:
		var rune_id := str(rune.get("id", ""))
		var rune_rank := int(rune.get("rank", 0))
		if rune_id == "dawn":
			power += rune_rank * 2
		if rune_id == "ward":
			shield += rune_rank
		if rune_id == "insight":
			energy += rune_rank * 3
	var monster := _monster(state)
	if monster == "gargoyle" and not burst:
		power = maxi(1, power - 3)
	if monster == "crystal" and burst:
		power += 6
	var rank := int(state.get("heroRank", 1)) - 1
	if avatar == "mage":
		energy += 4 + rank * 4
	var cover := avatar == "wildfire" and normal_hits % 3 == 0
	if cover:
		shield += 4 + rank * 2
	if avatar == "knight":
		shield += 3 + rank * 2
	if avatar == "ranger" and combo >= 3:
		power += 3 + rank * 2
	if avatar == "scholar" and kind == "sentence":
		power += 4 + rank * 4
	if avatar == "bard" and normal_hits % 3 == 0:
		heal += 6 + rank * 4
	var reaction_ready := bool(state.get("reactionReady", false))
	if avatar == "alchemist" and reaction_ready:
		power += 6 + rank * 4
	if bool(state.get("focusReady", false)):
		if avatar == "scholar":
			if kind == "sentence":
				power += 16
			else:
				power += 4
		else:
			power += 6
	var companion := str(state.get("companion", "moon"))
	var spirit_rank := int(state.get("spiritRank", 1))
	var spirit := _spirit_skill(companion)
	var proc := normal_hits % spirit_every(companion, spirit_rank) == 0
	if proc:
		if companion == "moon":
			energy += 8 + (spirit_rank - 1) * 4
		if companion == "leaf":
			heal += 8 + (spirit_rank - 1) * 4
		if companion == "spark":
			power += 6 + (spirit_rank - 1) * 4
		if companion == "sun":
			shield += 10 + (spirit_rank - 1) * 5
	var ultimate_seal := bool(state.get("ultimateSeal", false))
	var ultimate_uses := int(state.get("ultimateUses", 0))
	var warded := ultimate_seal and ultimate_uses == 0 and power >= int(state.get("botHp", 0))
	var floor_hp := 1 if ultimate_seal and ultimate_uses == 0 else 0
	var damage := mini(maxi(0, int(state.get("botHp", 0)) - floor_hp), power)
	var bot_hp := int(state.get("botHp", 0)) - damage
	var player_hp := mini(MAX_HP, int(state.get("playerHp", 0)) + heal)
	shield = mini(MAX_SHIELD, shield)
	var final_energy := mini(MAX_ENERGY, energy)
	var passive_proc := cover or avatar == "mage" or avatar == "knight"
	if avatar == "ranger" and combo >= 3:
		passive_proc = true
	if avatar == "scholar" and kind == "sentence":
		passive_proc = true
	if avatar == "bard" and normal_hits % 3 == 0:
		passive_proc = true
	if avatar == "alchemist" and reaction_ready:
		passive_proc = true
	var passive: Variant = null
	if passive_proc:
		passive = _char_skill(avatar).get("passive")
	var card_name: Variant = null
	if card is Dictionary:
		card_name = card.get("name")
	var spirit_name: Variant = null
	if proc:
		spirit_name = spirit.get("name")
	var next := state.duplicate()
	next["preparedSpell"] = null
	next["botHp"] = bot_hp
	next["playerHp"] = player_hp
	next["shield"] = shield
	next["energy"] = final_energy
	next["combo"] = combo
	next["normalHits"] = normal_hits
	next["focusReady"] = false
	next["nextBotAt"] = int(state.get("nextBotAt", 0)) + (800 if proc and companion == "moon" and spirit_rank >= 3 else 0)
	next["hits"] = int(state.get("hits", 0)) + 1
	next["reactionReady"] = false
	next["dealt"] = int(state.get("dealt", 0)) + damage
	next["outcome"] = "victory" if bot_hp == 0 else null
	next["last"] = {
		"actor": "player",
		"damage": damage,
		"burst": burst,
		"warded": warded,
		"spell": prepared,
		"skill": card_name,
		"energySpent": energy_spent,
		"id": _last_id(state) + 1,
		"energyGain": final_energy - (int(state.get("energy", 0)) - energy_spent),
		"passive": passive,
		"heal": player_hp - int(state.get("playerHp", 0)),
		"shield": shield - int(state.get("shield", 0)),
		"spirit": spirit_name,
	}
	return next

# ---- 长句咏唱 ----

# 咏唱内容由引擎决定，调用方无法用更短的句子替代。
static func cast_ultimate(state: Dictionary, typed: String) -> Dictionary:
	if state.get("outcome") != null or int(state.get("energy", 0)) < MAX_ENERGY or typed.strip_edges().is_empty():
		return state
	var avatar := str(state.get("avatar", "mage"))
	var skill := _char_skill(avatar)
	if normalize_sentence(typed) != normalize_sentence(str(skill.get("chant", ""))):
		return _miss(state)
	var damage := mini(int(state.get("botHp", 0)), int(skill.get("damage", 0)))
	var bot_hp := int(state.get("botHp", 0)) - damage
	var player_hp := int(state.get("playerHp", 0))
	if avatar == "bard":
		player_hp = mini(MAX_HP, player_hp + 24)
	var shield := int(state.get("shield", 0))
	if avatar == "knight":
		shield = mini(MAX_SHIELD, shield + 24)
	var next := state.duplicate()
	next["preparedSpell"] = null
	next["playerHp"] = player_hp
	next["botHp"] = bot_hp
	next["shield"] = shield
	next["energy"] = 20 if avatar == "scholar" else 0
	next["hits"] = int(state.get("hits", 0)) + 1
	next["combo"] = int(state.get("combo", 0)) + 1
	next["ultimateUses"] = int(state.get("ultimateUses", 0)) + 1
	next["dealt"] = int(state.get("dealt", 0)) + damage
	next["nextBotAt"] = int(state.get("nextBotAt", 0)) + (5000 if avatar == "ranger" else 0)
	if avatar == "alchemist":
		next["burnTicks"] = 2
	next["outcome"] = "victory" if bot_hp == 0 else null
	next["last"] = {
		"actor": "player",
		"damage": damage,
		"burst": false,
		"id": _last_id(state) + 1,
		"skill": skill.get("ultimate"),
		"ultimate": true,
		"heal": player_hp - int(state.get("playerHp", 0)),
		"shield": shield - int(state.get("shield", 0)),
	}
	return next

# ---- 时间推进 ----

# 只接收有效战斗时间；周期效果按顺序结算，角色死亡即停止。
static func advance_duel(state: Dictionary, dt: float) -> Dictionary:
	if state.get("outcome") != null or not is_finite(dt) or dt <= 0.0:
		return state
	var elapsed := float(state.get("elapsed", 0.0)) + dt
	var next := state.duplicate()
	next["elapsed"] = elapsed
	while float(next.get("elapsed", 0.0)) >= float(next.get("nextBotAt", 0.0)) and next.get("outcome") == null:
		var burn := 0
		if int(next.get("burnTicks", 0)) > 0:
			var floor_hp := 1 if (bool(next.get("ultimateSeal", false)) and int(next.get("ultimateUses", 0)) == 0) else 0
			var burn_cap := 10 + (int(next.get("heroRank", 1)) - 1) * 3
			var burn_damage := mini(maxi(0, int(next.get("botHp", 0)) - floor_hp), burn_cap)
			burn = burn_damage
			next["botHp"] = int(next.get("botHp", 0)) - burn_damage
			next["dealt"] = int(next.get("dealt", 0)) + burn_damage
			next["burnTicks"] = int(next.get("burnTicks", 0)) - 1
			next["last"] = {"actor": "player", "damage": burn_damage, "burst": false, "skill": "炎星灼烧", "id": _last_id(next) + 1}
			if int(next.get("botHp", 0)) == 0:
				next["outcome"] = "victory"
				break
		var intent: Dictionary = enemy_intent(next)
		var intent_damage := int(intent.get("damage", 0))
		var absorbed := mini(int(next.get("shield", 0)), intent_damage)
		var damage := mini(int(next.get("playerHp", 0)), intent_damage - absorbed)
		next["playerHp"] = int(next.get("playerHp", 0)) - damage
		next["shield"] = int(next.get("shield", 0)) - absorbed
		next["botAttacks"] = int(next.get("botAttacks", 0)) + 1
		next["energy"] = maxi(0, int(next.get("energy", 0)) - int(intent.get("drain", 0)))
		next["nextBotAt"] = int(next.get("nextBotAt", 0)) + int(intent.get("interval", 0))
		var skill_name: Variant = null
		if not _monster(next).is_empty():
			skill_name = intent.get("name")
		next["last"] = {
			"actor": "bot",
			"damage": damage,
			"burst": false,
			"absorbed": absorbed,
			"burn": burn,
			"skill": skill_name,
			"id": _last_id(next) + 1,
		}
		if int(next.get("playerHp", 0)) == 0:
			next["outcome"] = "defeat"
	return _validate_prepared_spell(next)

# ---- 战技 ----

# 战技由拼写表现赚取，每局一次，不能造成无输入处决。
static func cast_tactic(state: Dictionary) -> Dictionary:
	if state.get("outcome") != null or bool(state.get("tacticUsed", false)):
		return state
	if int(state.get("normalHits", 0)) < 3:
		return state
	var avatar := str(state.get("avatar", "mage"))
	if avatar == "mage" and int(state.get("energy", 0)) >= MAX_ENERGY:
		return state
	var skill := _tactic(avatar)
	var player_hp := int(state.get("playerHp", 0))
	if avatar == "bard":
		player_hp = mini(MAX_HP, player_hp + 26)
	var shield_bonus := 0
	if avatar == "knight":
		shield_bonus = 22
	elif avatar == "wildfire":
		shield_bonus = 14
	var shield := mini(MAX_SHIELD, int(state.get("shield", 0)) + shield_bonus)
	var energy := int(state.get("energy", 0))
	if avatar == "mage":
		energy = mini(MAX_ENERGY, energy + 40)
	var next := state.duplicate()
	next["playerHp"] = player_hp
	next["shield"] = shield
	next["energy"] = energy
	next["tacticUsed"] = true
	next["focusReady"] = avatar == "ranger" or avatar == "scholar"
	next["reactionReady"] = avatar == "alchemist" or bool(state.get("reactionReady", false))
	if avatar == "alchemist":
		next["burnTicks"] = maxi(2, int(state.get("burnTicks", 0)))
	var delay := 0
	if avatar == "ranger":
		delay = 4000
	elif avatar == "knight":
		delay = 1200
	elif avatar == "wildfire":
		delay = 2000
	next["nextBotAt"] = int(state.get("nextBotAt", 0)) + delay
	next["last"] = {
		"id": _last_id(state) + 1,
		"actor": "player",
		"damage": 0,
		"burst": false,
		"tactic": true,
		"skill": skill.get("name"),
		"heal": player_hp - int(state.get("playerHp", 0)),
		"shield": shield - int(state.get("shield", 0)),
		"energyGain": energy - int(state.get("energy", 0)),
	}
	return _validate_prepared_spell(next)

# ---- 敌方意图 ----

# 预告动作与结算共用同一份状态推导。
static func enemy_intent(state: Dictionary) -> Variant:
	var rule: Dictionary = DUEL_RULES.get(str(state.get("difficulty", "normal")), DUEL_RULES["normal"])
	var monster := _monster(state)
	var attack_index := int(state.get("botAttacks", 0)) + 1
	var third := attack_index % 3 == 0
	var second := attack_index % 2 == 0
	var raw_max: Variant = state.get("enemyMaxHp")
	var enemy_max_hp := int(raw_max) if raw_max != null else MAX_HP
	var enraged := monster == "gargoyle" and int(state.get("botHp", 0)) <= enemy_max_hp / 2.0
	var bonus := 0
	if monster == "crystal" and third:
		bonus = 5
	elif monster == "thorn" and third:
		bonus = 8
	elif enraged:
		bonus = 4
	var elite_bonus := 3 if bool(_encounter(state).get("elite", false)) else 0
	var damage := int(rule.get("botDamage", 0)) + elite_bonus + bonus
	var interval := roundi(float(rule.get("botInterval", 10000)) * (0.85 if enraged else 1.0))
	var intent_name := "雾蚀冲击"
	if monster == "crystal" and third:
		intent_name = "晶核重击"
	elif monster == "thorn" and third:
		intent_name = "古根重砸"
	elif monster == "tide" and second:
		intent_name = "潮汐抽能"
	elif enraged:
		intent_name = "狂暴石翼"
	var counter := "护盾优先抵挡"
	if monster == "crystal":
		counter = "每第三击为重击；四连击额外击碎晶核"
	elif monster == "thorn":
		counter = "每第三击重砸；护盾或延缓战技可应对"
	elif monster == "tide":
		counter = "每第二击抽走12能量；及时咏唱"
	elif monster == "gargoyle":
		counter = "石甲减伤3，四连击穿甲；半血后狂暴"
	return {
		"damage": damage,
		"drain": 12 if monster == "tide" and second else 0,
		"interval": interval,
		"name": intent_name,
		"counter": counter,
	}

# ---- 伙伴 ----

static func spirit_every(id: String, rank: int) -> int:
	var every := int(_spirit_skill(id).get("every", 1))
	if rank >= 3 and id != "moon":
		return every - 1
	return every

static func spirit_effect(id: String, rank: int) -> String:
	var every := spirit_every(id, rank)
	var extra := maxi(0, rank - 1)
	if id == "moon":
		var tail := "，并延缓反击0.8秒" if rank >= 3 else ""
		return "每%d次普通命中补充%d能量%s" % [every, 8 + extra * 4, tail]
	if id == "leaf":
		return "每%d次普通命中恢复%d生命" % [every, 8 + extra * 4]
	if id == "spark":
		return "每%d次普通命中追加%d伤害" % [every, 6 + extra * 4]
	return "每%d次普通命中获得%d护盾" % [every, 10 + extra * 5]
