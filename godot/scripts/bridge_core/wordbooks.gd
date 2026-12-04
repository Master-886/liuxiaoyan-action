extends RefCounted

# 词书模块（移植自 godot/bridge/wordbooks.mjs）。
# 原实现用 node:fs 读取 ../data/books/*.json；这里改为读取导出的 JSON 资源
# （扩展名 .txt 只是为了绕过 Godot 导入器，内容仍是 JSON）。

const GameData = preload("res://scripts/bridge_core/game_data.gd")
const CustomBook = preload("res://scripts/bridge_core/custom_book.gd")

const CATALOG_PATH := "res://assets/wordbooks/catalog.json.txt"
const ARCHIVED_PATH := "res://assets/wordbooks/archived-words.json.txt"
const BOOKS_DIR := "res://assets/wordbooks/"
const CUSTOM_BOOK_ID := "custom"

const WORD_DIFFICULTIES := {
	"all": "全部词汇",
	"basic": "只练基础",
	"skip_basic": "跳过基础",
}

static var _books_cache: Variant = null
static var _pool_cache: Dictionary = {}
static var _archived_cache: Variant = null
static var _basic_cache: Variant = null
static var _meaning_cache: Variant = null
# 排序时的 profile.words 上下文（静态函数没有 self，用静态变量传递）
static var _sort_profile_words: Dictionary = {}


# ---------- 资源读取 ----------

static func _read_json(path: String) -> Variant:
	if not FileAccess.file_exists(path):
		push_error("词书资源缺失：%s" % path)
		return null
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		push_error("词书资源无法读取：%s" % path)
		return null
	var text := file.get_as_text()
	file.close()
	return JSON.parse_string(text)


static func _pool(book_id: String) -> Array:
	if not _pool_cache.has(book_id):
		var raw: Variant = _read_json(BOOKS_DIR + book_id + ".json.txt")
		_pool_cache[book_id] = raw if raw is Array else []
	return _pool_cache[book_id]


static func _num(value: Variant) -> float:
	if value is int or value is float:
		return float(value)
	if value is String and str(value).is_valid_float():
		return str(value).to_float()
	return 0.0


static func _arr(value: Variant) -> Array:
	if value is Array:
		return value
	return []


# ISO 时间或毫秒时间戳统一转为毫秒
static func _time_ms(value: Variant) -> int:
	if value is int:
		return int(value)
	if value is float:
		return int(value)
	if value is String:
		var text: String = value
		if text.length() >= 19:
			return int(Time.get_unix_time_from_datetime_string(text.substr(0, 19)) * 1000.0)
	return 0


# ---------- study 对象兼容（对象实例或字典） ----------

static func _study_data(study: Variant) -> Dictionary:
	if study == null:
		return {}
	var data: Variant = null
	if study is Object:
		data = study.get("data")
	elif study is Dictionary:
		data = study.get("data")
	return data if data is Dictionary else {}


static func _study_now(study: Variant) -> int:
	if study != null:
		if study is Object and study.has_method("now"):
			return int(study.call("now"))
		if study is Dictionary:
			var now: Variant = study.get("now")
			if now is Callable and now.is_valid():
				return int(now.call())
			if now != null:
				return _time_ms(now)
	return int(Time.get_unix_time_from_system() * 1000.0)


# ---------- 数据访问 ----------

static func books() -> Array:
	if _books_cache == null:
		var raw: Variant = _read_json(CATALOG_PATH)
		_books_cache = raw if raw is Array else []
	return _books_cache


static func archived_word_ids() -> Dictionary:
	if _archived_cache == null:
		var ids := {}
		var raw: Variant = _read_json(ARCHIVED_PATH)
		if raw is Array:
			for item in raw:
				ids[str(item)] = true
		_archived_cache = ids
	return _archived_cache


static func _basic_words() -> Dictionary:
	if _basic_cache is Dictionary:
		return _basic_cache
	var basic := {}
	for book in books():
		if not (book is Dictionary):
			continue
		for word in _pool(str(book.get("id", ""))):
			if not (word is Dictionary):
				continue
			var frequency := _num(word.get("frequency", 0))
			if frequency > 0.0 and frequency <= 2000.0:
				basic[str(word.get("word", "")).to_lower()] = true
	_basic_cache = basic
	return _basic_cache


# 单词读音/含义映射：与 JS 版本一致，先收录旧词库，再补入词书词。
static func _builtin_meanings() -> Dictionary:
	if _meaning_cache is Dictionary:
		return _meaning_cache
	var map := {}
	var known := {}
	var base: Variant = GameData.words()
	var base_words: Array = base if base is Array else []
	for word in base_words:
		if not (word is Dictionary):
			continue
		known[str(word.get("id", ""))] = true
		var meaning: Variant = word.get("meaning")
		if not (meaning is String) or str(meaning).is_empty():
			continue
		var key := str(word.get("word", "")).to_lower()
		if not map.has(key):
			map[key] = meaning
	for book in books():
		if not (book is Dictionary):
			continue
		for word in _pool(str(book.get("id", ""))):
			if not (word is Dictionary):
				continue
			if known.has(str(word.get("id", ""))):
				continue
			var meaning: Variant = word.get("meaning")
			if not (meaning is String) or str(meaning).is_empty():
				continue
			var key := str(word.get("word", "")).to_lower()
			if not map.has(key):
				map[key] = meaning
	_meaning_cache = map
	return _meaning_cache


static func lookup_builtin_meaning(word: String) -> String:
	var value: Variant = _builtin_meanings().get(word)
	return str(value) if value is String else ""


static func require_book(id: String, profile: Dictionary) -> Dictionary:
	if id == CUSTOM_BOOK_ID:
		var custom := CustomBook.get_custom_book(profile)
		if not custom.is_empty():
			return {
				"id": id,
				"name": str(custom.get("name", "")),
				"count": _arr(custom.get("words")).size(),
			}
	for book in books():
		if book is Dictionary and str(book.get("id", "")) == id:
			return book
	return {"error": "请选择可用的词书，或先保存自定义词书。"}


static func all_book_words(id: String, profile: Dictionary = {}) -> Array:
	var book := require_book(id, profile)
	if book.has("error"):
		return []
	if id == CUSTOM_BOOK_ID:
		return CustomBook.active_custom_words(profile)
	return _pool(id)


static func _matches_difficulty(word: Dictionary, difficulty: String) -> bool:
	if difficulty == "all":
		return true
	var basic := _basic_words().has(str(word.get("word", "")).to_lower())
	return basic if difficulty == "basic" else not basic


static func words_at_difficulty(id: String, profile: Dictionary, difficulty: String = "all") -> Array:
	var rows := all_book_words(id, profile)
	if difficulty == "all":
		return rows
	var out: Array = []
	for word in rows:
		if word is Dictionary and _matches_difficulty(word, difficulty):
			out.append(word)
	return out


# ---------- 排序（合并排序，保持稳定，避免依赖 Callable 与 class_name） ----------

# 对应 JS：profile.words[id].due 缺字段时按 0；ISO 字符串相减会得到 NaN。
static func _due_operand(profile_words: Dictionary, word: Dictionary) -> float:
	var key := str(word.get("id", ""))
	if not profile_words.has(key):
		return 0.0
	var state: Variant = profile_words[key]
	if not (state is Dictionary):
		return 0.0
	var due: Variant = state.get("due")
	if due == null:
		return 0.0
	if due is int or due is float:
		return float(due)
	return NAN


# 对应 JS 的 a.frequency-b.frequency：缺字段时参与运算会得到 NaN。
static func _freq_operand(word: Dictionary) -> float:
	var value: Variant = word.get("frequency")
	if value is int or value is float:
		return float(value)
	if value is String and str(value).is_valid_float():
		return str(value).to_float()
	return NAN


static func _compare_words(a: Dictionary, b: Dictionary) -> bool:
	var due_diff := _due_operand(_sort_profile_words, a) - _due_operand(_sort_profile_words, b)
	if not is_nan(due_diff) and due_diff != 0.0:
		return due_diff < 0.0
	var freq_diff := _freq_operand(a) - _freq_operand(b)
	if not is_nan(freq_diff) and freq_diff != 0.0:
		return freq_diff < 0.0
	return str(a.get("word", "")) < str(b.get("word", ""))


static func _merge_sorted(left: Array, right: Array) -> Array:
	var out: Array = []
	var i := 0
	var j := 0
	while i < left.size() and j < right.size():
		var take_left := _compare_words(left[i], right[j])
		if not take_left and not _compare_words(right[j], left[i]):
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


static func _sorted_rows(rows: Array, profile_words: Dictionary) -> Array:
	if rows.size() <= 1:
		return rows
	_sort_profile_words = profile_words
	var mid := rows.size() / 2
	var left: Array = rows.slice(0, mid)
	var right: Array = rows.slice(mid)
	return _merge_sorted(_sorted_rows(left, profile_words), _sorted_rows(right, profile_words))


static func book_pool(id: String, profile: Dictionary, count: int = 60, difficulty: String = "all") -> Array:
	var rows := words_at_difficulty(id, profile, difficulty).duplicate()
	var raw_words: Variant = profile.get("words")
	var profile_words: Dictionary = raw_words if raw_words is Dictionary else {}
	var sorted := _sorted_rows(rows, profile_words)
	return sorted.slice(0, count)


static func book_catalog(profile: Dictionary, study: Variant) -> Array:
	var list: Array = books()
	if CustomBook.has_custom_book(profile):
		var custom := require_book(CUSTOM_BOOK_ID, profile)
		if not custom.has("error"):
			list = books().duplicate()
			list.append(custom)
	var cards := {}
	var raw_cards: Variant = _study_data(study).get("cards")
	if raw_cards is Dictionary:
		cards = raw_cards
	var profile_words := {}
	var raw_words: Variant = profile.get("words")
	if raw_words is Dictionary:
		profile_words = raw_words
	var now := _study_now(study)
	var out: Array = []
	for book in list:
		if not (book is Dictionary):
			continue
		var id := str(book.get("id", ""))
		var rows := all_book_words(id, profile)
		var basic_count := 0
		var seen_count := 0
		var mastered := 0
		var due := 0
		for word in rows:
			if not (word is Dictionary):
				continue
			var word_id := str(word.get("id", ""))
			if _matches_difficulty(word, "basic"):
				basic_count += 1
			var card: Variant = cards.get(word_id)
			var state: Variant = profile_words.get(word_id)
			var is_seen := card != null or state != null
			if is_seen:
				seen_count += 1
			var stability := 0.0
			if card is Dictionary:
				stability = _num(card.get("stability", 0))
			var streak := 0
			if state is Dictionary:
				streak = int(_num(state.get("streak", 0)))
			if stability >= 21.0 or streak >= 3:
				mastered += 1
			if is_seen:
				var due_value: Variant = null
				if card is Dictionary:
					due_value = card.get("due")
				if due_value == null and state is Dictionary:
					due_value = state.get("due")
				if _time_ms(due_value) <= now:
					due += 1
		var preview: Array = []
		for word in book_pool(id, profile, 6):
			if word is Dictionary:
				preview.append({
					"word": word.get("word", ""),
					"meaning": word.get("meaning", ""),
					"phonetic": word.get("phonetic", ""),
				})
		var entry: Dictionary = book.duplicate()
		entry["basicCount"] = basic_count
		entry["seen"] = seen_count
		entry["mastered"] = mastered
		entry["due"] = due
		entry["preview"] = preview
		out.append(entry)
	return out


static func word_difficulties() -> Dictionary:
	return WORD_DIFFICULTIES.duplicate()
