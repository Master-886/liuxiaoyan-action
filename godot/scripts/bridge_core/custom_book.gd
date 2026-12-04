extends RefCounted

# 自定义词书模块（移植自 godot/bridge/custom-book.mjs 与 wordbook-import.mjs 的解析部分）。
# JS 的 throw 改为返回 {"error": 中文提示}；调用方需先检查 error。

const CUSTOM_BOOK_ID := "custom"
const CUSTOM_BOOK_NAME := "自定义词书"
const MAX_BOOK_WORDS := 12000

const WORD_FIELDS := ["word", "term", "english", "headword", "单词", "英文", "英语", "词汇", "词条"]
const MEANING_FIELDS := ["meaning", "translation", "definition", "definitioncn", "chinese", "trans", "中文", "中文释义", "中文翻译", "释义", "翻译", "词义", "解释"]
const INDEX_FIELDS := ["index", "number", "no", "序号", "编号"]

# 本地挂载（对应 JS 的 WeakMap；一次会话只有一个 profile，因此用单槽静态变量）
static var _local_book: Variant = null
static var _regex_cache: Dictionary = {}


# ---------- 通用小工具 ----------

static func _regex(pattern: String) -> RegEx:
	if not _regex_cache.has(pattern):
		var re := RegEx.new()
		re.compile(pattern)
		_regex_cache[pattern] = re
	return _regex_cache[pattern]


static func _text(value: Variant) -> String:
	return value if value is String else ""


static func _as_array(value: Variant) -> Array:
	if value is Array:
		return value
	return []


static func _join(items: Array, sep: String) -> String:
	var parts := PackedStringArray()
	for item in items:
		parts.append(_text(item))
	return sep.join(parts)


static func _regex_split(text: String, pattern: String) -> Array:
	var re := _regex(pattern)
	var out: Array = []
	var last := 0
	for found in re.search_all(text):
		out.append(text.substr(last, found.get_start() - last))
		last = found.get_end()
	out.append(text.substr(last))
	return out


static func _term_regex() -> RegEx:
	return _regex("^[a-zA-Z]+(?:[-' ][a-zA-Z]+)*$")


# ---------- 字段归一化 ----------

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


static func _normalize_term(text: String) -> String:
	var value := _nfkc(text).strip_edges()
	value = _regex("[‘’]").sub(value, "'", true)
	value = _regex("[‐‑–]").sub(value, "-", true)
	value = _regex("\\s+").sub(value, " ", true)
	return value.to_lower()


static func _normalize_field(text: String) -> String:
	return _regex("[\\s_.-]").sub(_normalize_term(text), "", true)


static func _plain_meaning(value: Variant) -> String:
	if not (value is String):
		return ""
	return _regex("[\\s\\x00-\\x1f\\x7f]+").sub(value, " ", true).strip_edges()


static func _first_non_null(source: Dictionary, keys: Array) -> Variant:
	for key in keys:
		if source.has(key) and source.get(key) != null:
			return source.get(key)
	return null


static func _normalize_meaning(value: Variant) -> String:
	if value is Array:
		var parts: Array = []
		for item in value:
			var raw: Variant = item
			if item is Dictionary:
				raw = _first_non_null(item, ["tranCn", "meaning", "translation", "cn"])
				if raw == null:
					raw = item
			var part := _plain_meaning(raw)
			if not part.is_empty():
				parts.append(part)
		return _join(parts, "；")
	return _plain_meaning(value)


static func _find_field(row: Array, fields: Array) -> int:
	for index in row.size():
		if fields.has(_normalize_field(_text(row[index]))):
			return index
	return -1


# ---------- 分隔符解析 ----------

# 引号包裹的单元格可包含分隔符、转义引号或换行
static func _delimited_rows(text: String, delimiter: String) -> Dictionary:
	var rows: Array = []
	var row: Array = []
	var cell := ""
	var quoted := false
	var line := 1
	var first_line := 1
	var index := 0
	var length := text.length()
	while index < length:
		var ch := text[index]
		if quoted:
			if ch == "\"" and index + 1 < length and text[index + 1] == "\"":
				cell += "\""
				index += 1
			elif ch == "\"":
				quoted = false
			else:
				if ch == "\n":
					line += 1
				cell += ch
		elif ch == "\"" and cell.strip_edges().is_empty():
			cell = ""
			quoted = true
		elif ch == delimiter or ch == "\n":
			row.append(cell.strip_edges())
			cell = ""
			if ch == "\n":
				rows.append({"cells": row, "line": first_line})
				row = []
				line += 1
				first_line = line
		else:
			cell += ch
		index += 1
	if quoted:
		return {"error": "第 %d 行的引号未闭合，请检查词表。" % first_line}
	if not row.is_empty() or not cell.is_empty():
		var tail: Array = row.duplicate()
		tail.append(cell.strip_edges())
		rows.append({"cells": tail, "line": first_line})
	return {"rows": rows}


static func _is_auxiliary(line: String) -> bool:
	if line.is_empty():
		return true
	if _regex("^(?:#|//)").search(line) != null:
		return true
	return _regex("(?i)^(?:(?:unit|list|lesson|chapter|day)\\s*\\d+|第\\s*[\\d一二三四五六七八九十]+\\s*(?:单元|课|章|节|天))(?:\\s|[:：]|$)").search(line) != null


static func _split_text_line(line: String) -> Array:
	line = _regex("^\\d+(?:\\s*[.、)）]\\s*|\\s+)").sub(line, "", true)
	if _term_regex().search(_normalize_term(line)) != null:
		return [line, ""]
	var explicit := _regex("^(.*?)\\s*(?:\\t|[,，|:：]|\\s+[-—–=]+\\s+)\\s*(.*)$").search(line)
	if explicit != null and _term_regex().search(_normalize_term(explicit.get_string(1))) != null:
		return [explicit.get_string(1), explicit.get_string(2)]
	var chinese := _regex("^(.*?)\\s+([⺀-鿿].*)$").search(line)
	if chinese != null:
		var left := chinese.get_string(1)
		var word := left
		var pos := ""
		var pos_match := _regex("(?i)\\s+((?:n|v|vt|vi|adj|adv|prep|conj|pron|aux|det|num|int)\\.)$").search(left)
		if pos_match != null:
			word = left.substr(0, pos_match.get_start())
			pos = pos_match.get_string(1)
		if _term_regex().search(_normalize_term(word)) != null:
			var meaning := chinese.get_string(2)
			if not pos.is_empty():
				meaning = pos + " " + meaning
			return [word, meaning]
	var legacy := _regex("(?i)^([a-z]+(?:[-'][a-z]+)*)\\s+(.+)$").search(line)
	if legacy != null:
		return [legacy.get_string(1), legacy.get_string(2)]
	return [line, ""]


static func _text_entries(text: String) -> Dictionary:
	var lines := text.split("\n")
	var first_index := -1
	for index in lines.size():
		if not _is_auxiliary(str(lines[index]).strip_edges()):
			first_index = index
			break
	if first_index < 0:
		return {"rows": []}
	var first := str(lines[first_index])
	var delimiter := ""
	for candidate in ["\t", ",", ";", "，", "|"]:
		if first.contains(candidate):
			delimiter = candidate
			break
	var rows: Array = []
	if delimiter.is_empty():
		for index in lines.size():
			var line := str(lines[index]).strip_edges()
			var header := _regex_split(line, "\\s+")
			if index == first_index and not header.is_empty():
				var head_first := _normalize_field(_text(header[0]))
				var head_rest := _normalize_field(_join(header.slice(1), " "))
				if WORD_FIELDS.has(head_first) and MEANING_FIELDS.has(head_rest):
					continue
			if not _is_auxiliary(line):
				rows.append({"entry": _split_text_line(line), "at": "第 %d 行" % (index + 1)})
		return {"rows": rows}
	var parsed := _delimited_rows(text, delimiter)
	if parsed.has("error"):
		return parsed
	var has_word_column := false
	var word_column := -1
	var meaning_column := -1
	for item in parsed.get("rows", []):
		var cells: Array = item.get("cells", [])
		var line_no := int(item.get("line", 0))
		var first_cell := _text(cells[0]) if not cells.is_empty() else ""
		var all_empty := true
		for cell in cells:
			if not _text(cell).is_empty():
				all_empty = false
				break
		if _is_auxiliary(first_cell) and (not first_cell.is_empty() or all_empty):
			continue
		var entry: Array = []
		if not has_word_column:
			var header_word := _find_field(cells, WORD_FIELDS)
			var header_meaning := _find_field(cells, MEANING_FIELDS)
			if header_word >= 0 and (header_meaning >= 0 or cells.size() == 1 or INDEX_FIELDS.has(_normalize_field(first_cell))):
				word_column = header_word
				meaning_column = header_meaning
				has_word_column = true
				continue
			word_column = -1
			has_word_column = true
		if word_column >= 0:
			if all_empty:
				continue
			var cell_value: Variant = null
			if word_column < cells.size():
				cell_value = cells[word_column]
			var meaning_value: Variant = null
			if meaning_column >= 0 and meaning_column < cells.size():
				meaning_value = cells[meaning_column]
			entry = [cell_value, meaning_value]
		elif cells.size() == 1:
			entry = _split_text_line(first_cell)
		else:
			var term_index := 0
			if _regex("^\\d+$").search(first_cell) != null and cells.size() > 1:
				term_index = 1
			var term := _text(cells[term_index])
			if _term_regex().search(_normalize_term(term)) != null:
				var cell_sep := " " if delimiter == "\t" else delimiter
				entry = [cells[term_index], _join(cells.slice(term_index + 1), cell_sep)]
			else:
				entry = _split_text_line(_join(cells, delimiter))
		rows.append({"entry": entry, "at": "第 %d 行" % line_no})
	return {"rows": rows}


# ---------- JSON 词表解析 ----------

static func _word_properties(item: Variant) -> Array:
	if item is String:
		return _split_text_line(item)
	if item is Array:
		var items: Array = item
		var first := _text(items[0]) if not items.is_empty() else ""
		if first.begins_with("custom:"):
			return items.slice(1, 3)
		return items.slice(0, 2)
	if not (item is Dictionary):
		return []
	var fields: Array = []
	for key in item.keys():
		fields.append(key)
	var word: Variant = null
	var word_index := _find_field(fields, WORD_FIELDS)
	if word_index >= 0:
		word = item.get(fields[word_index])
	var meaning: Variant = null
	var meaning_index := _find_field(fields, MEANING_FIELDS)
	if meaning_index >= 0:
		meaning = item.get(fields[meaning_index])
	if meaning == null:
		var content: Variant = item.get("content")
		if content is Dictionary:
			var content_word: Variant = content.get("word")
			if content_word is Dictionary:
				var trans: Variant = content_word.get("content")
				if trans is Dictionary:
					meaning = trans.get("trans")
	return [word, meaning]


static func _json_entries(text: String) -> Dictionary:
	var parsed: Variant = JSON.parse_string(text)
	if parsed == null and text.strip_edges() != "null":
		return {"error": "JSON 格式有误，请检查引号、逗号或括号。"}
	if not (parsed is Array or parsed is Dictionary):
		return {"error": "JSON 词表应包含词条列表或单词与释义。"}
	var rows: Variant = null
	if parsed is Array:
		rows = parsed
	else:
		for key in ["words", "entries", "vocabulary", "rows", "data"]:
			if parsed.has(key) and parsed.get(key) is Array:
				rows = parsed.get(key)
				break
	var out: Array = []
	if rows is Array:
		for index in rows.size():
			out.append({"entry": _word_properties(rows[index]), "at": "第 %d 条" % (index + 1)})
		return {"rows": out}
	var single := _word_properties(parsed)
	if not single.is_empty() and single[0] is String and single.size() > 1 and single[1] != null:
		out.append({"entry": single, "at": "第 1 条"})
	else:
		var index := 0
		for key in parsed.keys():
			index += 1
			out.append({"entry": [key, parsed.get(key)], "at": "第 %d 条" % index})
	return {"rows": out}


# ---------- 主解析 ----------

static func parse_wordbook(text: Variant, previous_words: Array, lookup: Callable) -> Dictionary:
	if not (text is String):
		return {"error": "请填写单词或导入词书文件。"}
	var body_text: String = text
	if body_text.length() > 2000000 or body_text.to_utf8_buffer().size() > 2000000:
		return {"error": "词书文件超过 2 MB，请缩短释义后重试。"}
	var body := body_text
	if body.begins_with("\ufeff"):
		body = body.substr(1)
	body = _regex("\\r\\n?").sub(body, "\n", true)
	var parsed: Dictionary
	if _regex("^\\s*[\\[{]").search(body) != null:
		parsed = _json_entries(body)
	else:
		parsed = _text_entries(body)
	if parsed.has("error"):
		return parsed
	var old_by_word := {}
	for entry in previous_words:
		if entry is Dictionary:
			old_by_word[_normalize_term(_text(entry.get("word")))] = entry
	var active := {}
	var missing := {}
	var merged := 0
	var supplemented := 0
	for info in parsed.get("rows", []):
		var entry: Array = info.get("entry", [])
		var at := str(info.get("at", ""))
		var word := ""
		if not entry.is_empty() and entry[0] is String:
			word = _normalize_term(entry[0])
		if word.length() > 40 or _term_regex().search(word) == null:
			return {"error": "%s的英文词条无法识别。请填写英文单词或短语，最多 40 个字符。" % at}
		var old: Variant = old_by_word.get(word)
		var supplied := _normalize_meaning(entry[1] if entry.size() > 1 else null)
		if supplied.length() > 200:
			return {"error": "%s「%s」的释义超过 200 字。" % [at, word]}
		if active.has(word):
			merged += 1
			if supplied.is_empty():
				continue
			var active_row: Dictionary = active[word]
			if not bool(active_row.get("supplied", false)):
				active_row["meaning"] = supplied
				active_row["supplied"] = true
				supplemented -= 1
			else:
				var distinct_items: Array = []
				for part in str(active_row.get("meaning", "")).split("；"):
					if not distinct_items.has(part):
						distinct_items.append(part)
				for part in supplied.split("；"):
					if not distinct_items.has(part):
						distinct_items.append(part)
				var distinct := _join(distinct_items, "；")
				if distinct.length() <= 200:
					active_row["meaning"] = distinct
			continue
		var meaning := supplied
		if meaning.is_empty() and old is Dictionary:
			meaning = _normalize_meaning(old.get("meaning"))
		if meaning.is_empty() and lookup.is_valid():
			meaning = _normalize_meaning(lookup.call(word))
		if meaning.is_empty():
			missing[word] = at
			continue
		if supplied.is_empty():
			supplemented += 1
		if missing.has(word):
			missing.erase(word)
			merged += 1
		active[word] = {
			"word": word,
			"meaning": meaning.substr(0, 200),
			"old": old,
			"supplied": not supplied.is_empty(),
		}
		if active.size() > MAX_BOOK_WORDS:
			return {"error": "每本词书最多导入 %d 词。" % MAX_BOOK_WORDS}
	if not missing.is_empty():
		var examples: Array = []
		for key in missing.keys():
			examples.append("%s %s" % [missing.get(key), key])
			if examples.size() >= 3:
				break
		return {"error": "有 %d 词缺少释义（%s），请补充后重新导入。" % [missing.size(), _join(examples, "、")]}
	if active.is_empty():
		return {"error": "词表为空，请至少添加一个单词。"}
	var result_rows: Array = []
	for key in active.keys():
		result_rows.append(active.get(key))
	return {"rows": result_rows, "merged": merged, "supplemented": supplemented}


static func editor_line(row: Dictionary) -> String:
	var meaning := _text(row.get("meaning"))
	var cell := meaning
	if _regex("[\\\"\\t]").search(meaning) != null:
		cell = "\"" + meaning.replace("\"", "\"\"") + "\""
	return _text(row.get("word")) + "\t" + cell


# ---------- 对外接口 ----------

static func attach_custom_book(profile: Dictionary, book: Variant) -> Dictionary:
	if book is Dictionary:
		_local_book = book
	return profile


static func get_custom_book(profile: Dictionary) -> Dictionary:
	if _local_book is Dictionary:
		return _local_book
	var notebook: Variant = profile.get("notebook")
	if not (notebook is Dictionary):
		return {}
	if bool(notebook.get("customBookLocal", false)):
		return {}
	var custom_words := _as_array(notebook.get("custom"))
	if custom_words.is_empty():
		return {}
	var meta: Variant = notebook.get("customBook")
	var book_name := CUSTOM_BOOK_NAME
	var has_ids := false
	var ids := {}
	if meta is Dictionary:
		if meta.get("name") != null:
			book_name = str(meta.get("name"))
		has_ids = true
		var raw_ids: Variant = meta.get("ids")
		if raw_ids is Array:
			for id in raw_ids:
				ids[str(id)] = true
	var words: Array = []
	for word in custom_words:
		if not (word is Dictionary):
			continue
		if has_ids and not ids.has(str(word.get("id", ""))):
			continue
		words.append(word)
	return {"name": book_name, "words": words}


static func has_custom_book(profile: Dictionary) -> bool:
	if _local_book is Dictionary:
		return true
	return not get_custom_book(profile).is_empty()


static func active_custom_words(profile: Dictionary) -> Array:
	var book := get_custom_book(profile)
	if book.is_empty():
		return []
	return _as_array(book.get("words"))


static func custom_book_editor(profile: Dictionary) -> Variant:
	var book := get_custom_book(profile)
	if book.is_empty():
		return null
	var words := _as_array(book.get("words"))
	var text: Variant = null
	if words.size() <= 200:
		var lines: Array = []
		for word in words:
			if word is Dictionary:
				lines.append(editor_line(word))
		text = _join(lines, "\n")
	return {"name": book.get("name"), "count": words.size(), "text": text}


static func preview_custom_book(book: Dictionary, text: Variant, lookup: Callable) -> Dictionary:
	var previous := _as_array(book.get("words"))
	var parsed := parse_wordbook(text, previous, lookup)
	if parsed.has("error"):
		return parsed
	var rows := _as_array(parsed.get("rows"))
	var limit := 13 if rows.size() > 200 else rows.size()
	var lines: Array = []
	for index in limit:
		if rows[index] is Dictionary:
			lines.append(editor_line(rows[index]))
	return {
		"count": rows.size(),
		"merged": int(parsed.get("merged", 0)),
		"supplemented": int(parsed.get("supplemented", 0)),
		"previewOnly": rows.size() > 200,
		"text": _join(lines, "\n"),
	}


static func _word_id(word: String) -> String:
	return "custom:term-" + word.replace("'", "0").replace(" ", "1")


static func edit_custom_book(book: Dictionary, p: Dictionary, lookup: Callable) -> Dictionary:
	var name_value: Variant = p.get("name")
	if not (name_value is String):
		return {"error": "请填写词书名称。"}
	var book_name := str(name_value).strip_edges()
	if book_name.is_empty() or book_name.length() > 16 or _regex("[\\r\\n]").search(book_name) != null:
		return {"error": "词书名称需要 1 至 16 个字符。"}
	# text 显式为 null 表示只改名，保留原有词条
	if p.has("text") and p.get("text") == null:
		if not book.is_empty():
			var renamed: Dictionary = book.duplicate(true)
			renamed["name"] = book_name
			return renamed
		return {"error": "请填写单词或导入词书文件。"}
	var text_value: Variant = p.get("text")
	if not (text_value is String):
		return {"error": "请填写单词或导入词书文件。"}
	var parsed := parse_wordbook(str(text_value), _as_array(book.get("words")), lookup)
	if parsed.has("error"):
		return parsed
	var words: Array = []
	for row in parsed.get("rows", []):
		if not (row is Dictionary):
			continue
		var old: Variant = row.get("old")
		var old_dict: Dictionary = old if old is Dictionary else {}
		var word_text := _text(row.get("word"))
		var item: Dictionary = old_dict.duplicate(true)
		item["id"] = old_dict.get("id") if old_dict.get("id") != null else _word_id(word_text)
		item["word"] = row.get("word")
		item["meaning"] = row.get("meaning")
		item["pack"] = CUSTOM_BOOK_ID
		item["example"] = old_dict.get("example") if old_dict.get("example") != null else ""
		item["translation"] = old_dict.get("translation") if old_dict.get("translation") != null else ""
		words.append(item)
	return {"name": book_name, "words": words}
