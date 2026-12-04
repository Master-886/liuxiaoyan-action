extends RefCounted

# 选择题模块（移植自 godot/bridge/choice-questions.mjs）。
# 失败时返回 {"error": 中文提示}，成功时返回题目字典。

const Wordbooks = preload("res://scripts/bridge_core/wordbooks.gd")

const ANSWER_MODES := {
	"spelling": "拼写单词",
	"choose_meaning": "看单词选意思",
	"choose_word": "看意思选单词",
}

static var _regex_cache: Dictionary = {}


static func _regex(pattern: String) -> RegEx:
	if not _regex_cache.has(pattern):
		var re := RegEx.new()
		re.compile(pattern)
		_regex_cache[pattern] = re
	return _regex_cache[pattern]


static func _split(pattern: String, text: String) -> Array:
	var re := _regex(pattern)
	var out: Array = []
	var last := 0
	for found in re.search_all(text):
		out.append(text.substr(last, found.get_start() - last))
		last = found.get_end()
	out.append(text.substr(last))
	return out


static func _as_array(value: Variant) -> Array:
	if value is Array:
		return value
	return []


static func is_choice(mode: Variant) -> bool:
	return mode is String and (mode == "choose_meaning" or mode == "choose_word")


# Godot 无内置 NFKC，这里近似处理全角 ASCII 与全角空格（与 duel_engine 保持一致）。
static func _nfkc(text: String) -> String:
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


static func _normal(value: Variant) -> String:
	var text := _nfkc(str(value)) if value != null else ""
	text = text.to_lower()
	text = _regex("\\s+").sub(text, " ", true)
	return text.strip_edges()


static func _meanings(w: Variant) -> Dictionary:
	var word: Dictionary = w if w is Dictionary else {}
	var text := _normal(word.get("meaning"))
	text = _regex("(?i)\\b(?:n|v|vt|vi|adj|adv|a|prep|pron|conj|int)\\.").sub(text, "", true)
	var result := {}
	for part in _split("[;；,，、/\\n]", text):
		var piece := str(part).strip_edges()
		if piece.length() >= 2:
			result[piece] = true
	return result


static func _overlaps(a: Variant, b: Variant) -> bool:
	var x := _meanings(a)
	var y := _meanings(b)
	for key in x.keys():
		if y.has(key):
			return true
	return false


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


static func _short_meaning(w: Variant) -> String:
	var word: Dictionary = w if w is Dictionary else {}
	var text := str(word.get("meaning"))
	var first := str(_split("[;；]", text)[0])
	var parts := _split("[,，、]", first)
	var limited: Array = parts.slice(0, 3)
	var collected := PackedStringArray()
	for part in limited:
		collected.append(str(part))
	return "，".join(collected).strip_edges()


static func _label(w: Variant, mode: String) -> String:
	if mode == "choose_meaning":
		return _normal(_short_meaning(w))
	var word: Dictionary = w if w is Dictionary else {}
	return _normal(word.get("word"))


static func _add_distractors(rows: Array, word: Dictionary, mode: String, rng: Variant, used: Dictionary, spellings: Dictionary, wrong: Array) -> void:
	for candidate in _shuffle(rows.duplicate(), rng):
		if not (candidate is Dictionary):
			continue
		if candidate.get("id") == word.get("id"):
			continue
		var spelling := _normal(candidate.get("word"))
		if spellings.has(spelling):
			continue
		var candidate_label := _label(candidate, mode)
		if used.has(candidate_label) or candidate_label.is_empty():
			continue
		if _overlaps(word, candidate):
			continue
		var conflict := false
		for picked in wrong:
			if _overlaps(picked, candidate):
				conflict = true
				break
		if conflict:
			continue
		used[candidate_label] = true
		spellings[spelling] = true
		wrong.append(candidate)
		if wrong.size() == 3:
			return


static func create_choice(word: Dictionary, book: String, mode: String, token: String, arg5: Variant = null, opts: Dictionary = {}) -> Dictionary:
	if not is_choice(mode):
		return {"error": "请选择有效的选择题型。"}
	var profile: Dictionary = {}
	if opts.get("profile") is Dictionary:
		profile = opts.get("profile")
	var difficulty := "all"
	if opts.get("difficulty") is String:
		difficulty = opts.get("difficulty")
	var book_info := Wordbooks.require_book(book, profile)
	if book_info.has("error"):
		return book_info
	var used := {}
	used[_label(word, mode)] = true
	var spellings := {}
	spellings[_normal(word.get("word"))] = true
	var wrong: Array = []
	_add_distractors(Wordbooks.words_at_difficulty(book, profile, difficulty), word, mode, arg5, used, spellings, wrong)
	if wrong.size() < 3 and (book == "custom" or difficulty != "all"):
		var fallback := "zk" if difficulty == "basic" else "cet4"
		_add_distractors(Wordbooks.words_at_difficulty(fallback, profile, difficulty), word, mode, arg5, used, spellings, wrong)
	if wrong.size() != 3:
		return {"error": "当前词书没有足够的不同选项，请换一本词书。"}
	var pool: Array = [word]
	pool.append_array(wrong)
	var options: Array = []
	var correct_id := ""
	var index := 0
	for candidate in _shuffle(pool, arg5):
		var item: Dictionary = candidate if candidate is Dictionary else {}
		var correct: bool = item.get("id") == word.get("id")
		var option := {
			"id": token + ":" + str(index),
			"label": _short_meaning(item) if mode == "choose_meaning" else item.get("word"),
			"correct": correct,
		}
		if correct:
			correct_id = str(option.get("id"))
		options.append(option)
		index += 1
	var prompt := str(word.get("word")) if mode == "choose_meaning" else _short_meaning(word)
	var phonetic := ""
	if mode == "choose_meaning" and word.get("phonetic") != null:
		phonetic = str(word.get("phonetic"))
	return {
		"token": token,
		"mode": mode,
		"prompt": prompt,
		"phonetic": phonetic,
		"options": options,
		"answered": false,
		"selected": null,
		"correctId": correct_id,
	}


static func public_choice(choice: Variant) -> Variant:
	if choice == null:
		return null
	if not (choice is Dictionary):
		return choice
	var question: Dictionary = choice.duplicate(true)
	question.erase("correctId")
	var options: Array = []
	for option in _as_array(question.get("options")):
		if option is Dictionary:
			var copy: Dictionary = option.duplicate(true)
			copy.erase("correct")
			options.append(copy)
		else:
			options.append(option)
	question["options"] = options
	if bool(choice.get("answered", false)):
		question["correctId"] = choice.get("correctId")
	return question
