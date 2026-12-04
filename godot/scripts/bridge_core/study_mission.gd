extends RefCounted

# 本轮学习任务（对应 bridge/study-mission.mjs）。
# 只负责单轮会话内的回忆/辨认流程，长期复习排期仍由 StudyPlanner 负责。

var items: Array = []
var choice: bool = false
var answer_mode: String = "spelling"

var words: Array = []
var completed: int = 0
var independent_attempts: int = 0
var updated_words: Dictionary = {}
var progress: Dictionary = {}


func _init(pool: Array, recall: bool, answer_mode: String = "spelling") -> void:
	self.answer_mode = answer_mode
	self.choice = answer_mode != "spelling"
	words = pool.duplicate()
	items = []
	for word in words:
		items.append({"word": word, "mode": "choice" if choice else ("recall" if recall else "learn")})
	if not recall and not choice:
		for word in words:
			items.append({"word": word, "mode": "recall"})
	for word in words:
		progress[word.get("id", "")] = {
			"seen": false,
			"copied": false,
			"recalled": false,
			"recognized": false,
			"retries": 0,
		}


func item(index: int) -> Dictionary:
	if index >= 0 and index < items.size():
		return items[index]
	if items.is_empty():
		return {}
	return items[items.size() - 1]


func record(index: int, answer: Dictionary) -> void:
	var current := item(index)
	if current.is_empty():
		return
	var word: Dictionary = current["word"]
	var p: Dictionary = progress[word.get("id", "")]
	p["seen"] = true
	if choice:
		completed += 1
		p["recognized"] = bool(answer.get("recognized", false))
		if bool(answer.get("accepted", false)):
			updated_words[word.get("id", "")] = true
		if not bool(p["recognized"]) and int(p["retries"]) == 0 and str(current.get("mode", "")) != "choice_fill":
			p["retries"] = int(p["retries"]) + 1
			var following := _following_ids(index, str(word.get("id", "")))
			for other in words:
				if following.size() >= mini(2, words.size() - 1):
					break
				var other_id := str(other.get("id", ""))
				if other_id != str(word.get("id", "")) and not following.has(other_id):
					items.append({"word": other, "mode": "choice_fill"})
					following[other_id] = true
			items.append({"word": word, "mode": "choice_retry"})
		return
	if not bool(answer.get("correct", false)):
		p["recalled"] = false
		return
	completed += 1
	if str(current.get("mode", "")) == "learn":
		p["copied"] = true
	else:
		var independent := bool(answer.get("independent", false))
		p["recalled"] = independent
		if independent:
			independent_attempts += 1
		if independent and bool(answer.get("accepted", false)):
			updated_words[word.get("id", "")] = true
		if not independent and int(p["retries"]) == 0 and str(current.get("mode", "")) != "reinforce":
			p["retries"] = int(p["retries"]) + 1
			# 两次不同词插入；不给重试设置无限循环。
			var intervening := _following_ids(index, str(word.get("id", "")))
			for other in words:
				if intervening.size() >= mini(2, words.size() - 1):
					break
				var other_id := str(other.get("id", ""))
				if other_id != str(word.get("id", "")) and not intervening.has(other_id):
					items.append({"word": other, "mode": "reinforce"})
					intervening[other_id] = true
			items.append({"word": word, "mode": "retest"})


func summary(index: int) -> Dictionary:
	var current := item(index)
	var mode := str(current.get("mode", ""))
	var rows: Array = []
	for word in words:
		var row: Dictionary = word.duplicate()
		var state: Dictionary = progress.get(word.get("id", ""), {})
		row.merge(state, true)
		rows.append(row)
	var weak: Array = []
	for row in rows:
		var ok: bool = bool(row.get("recognized", false)) if choice else bool(row.get("recalled", false))
		if bool(row.get("seen", false)) and not ok:
			weak.append(row)
	var recognized_count := 0
	var copied_count := 0
	var recalled_count := 0
	var copy_only := 0
	var unseen := 0
	for row in rows:
		if bool(row.get("recognized", false)):
			recognized_count += 1
		if bool(row.get("copied", false)):
			copied_count += 1
		if bool(row.get("recalled", false)):
			recalled_count += 1
		if bool(row.get("copied", false)) and not bool(row.get("recalled", false)):
			copy_only += 1
		if not bool(row.get("seen", false)):
			unseen += 1
	var phase := ""
	var objective := ""
	if choice:
		phase = "错题再练" if mode == "choice_retry" else "四选一辨认"
		objective = "点选一个答案，答后听读音、看解析；辨认与独立拼写分开记录。"
	else:
		if mode == "learn":
			phase = "建立印象"
		elif mode == "retest":
			phase = "薄弱词复测"
		elif mode == "reinforce":
			phase = "穿插回忆"
		else:
			phase = "独立回忆"
		if mode == "learn":
			objective = "读音、词义一起记；本轮稍后会遮住英文。"
		elif mode == "retest" or mode == "reinforce":
			objective = "根据中文写英文；仍不熟悉的词留在后续复习中。"
		else:
			objective = "根据中文写英文；提示或改对后会再安排一次复测。"
	var weak_words: Array = []
	for row in weak:
		weak_words.append({"id": row.get("id", ""), "word": row.get("word", ""), "meaning": row.get("meaning", "")})
	var summary_rows: Array = []
	for row in rows:
		var status := "待学习"
		if bool(row.get("recognized", false)):
			status = "已辨认"
		elif bool(row.get("recalled", false)):
			status = "已回忆"
		elif bool(row.get("copied", false)):
			status = "待回忆"
		elif bool(row.get("seen", false)):
			status = "需巩固"
		summary_rows.append({
			"id": row.get("id", ""),
			"word": row.get("word", ""),
			"status": status,
		})
	return {
		"mode": mode,
		"answerMode": answer_mode,
		"recognized": recognized_count,
		"phase": phase,
		"objective": objective,
		"selectedTotal": rows.size(),
		"totalSteps": items.size(),
		"completedSteps": completed,
		"copied": copied_count,
		"recalled": recalled_count,
		"copyOnly": copy_only,
		"needsReview": weak.size(),
		"unseen": unseen,
		"independentAttempts": independent_attempts,
		"scheduleUpdated": updated_words.size(),
		"weakWords": weak_words,
		"rows": summary_rows,
	}


func _following_ids(index: int, word_id: String) -> Dictionary:
	var following := {}
	for i in range(index + 1, items.size()):
		var other_id := str(items[i].get("word", {}).get("id", ""))
		if other_id != word_id:
			following[other_id] = true
	return following
