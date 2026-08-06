extends Node

class_name MarkovModelPredic

## Order-N Markov chain backed by an explicit transition (prediction) matrix.
##
##   rows   = states (N consecutive tokens, joined by STATE_SEPARATOR)
##   cols   = candidate next tokens (the vocabulary)
##   cells  = observed counts -> normalised to probabilities on demand
##
## Manual run:
##   var markov: MarkovModel = MarkovModel.new()
##   markov.order = 2
##   markov.load_from_file("res://data/my_text.txt")
##   print(markov.predict_from_text("Alice was beginning", 5))
##   print(markov.generate_text(50))

## Unit separator. Words can legitimately contain "_", so the old "_" join
## produced ambiguous state keys ("new_york" vs "new" + "york").
const STATE_SEPARATOR: String = "\u001F"
## Internal marker injected where a sentence ends, so start states can be found.
const SENTENCE_BREAK: String = "\u0002"

@export_file_path("*.txt") var trainer_file_path: String = ""
@export_dir var model_path: String = ""

## How many previous tokens make up one state (one matrix row).
@export_range(1, 8) var order: int = 3

## 0.0 = greedy (always the highest-probability token),
## 1.0 = sample straight from the observed frequencies,
## >1.0 = flatten the distribution, more surprising output.
@export_range(0.0, 2.0, 0.05) var temperature: float = 1.0

## 0 = randomise on start. Any other value gives reproducible generation.
@export var random_seed: int = 0

## Merge "The" and "the" into one token. Denser matrix, fewer dead-end states,
## at the cost of proper-noun capitalisation in the output.
@export var fold_case: bool = false

# --- Model data --------------------------------------------------------------

## state_key -> { token: int count }. The sparse prediction matrix.
var chains: Dictionary[String, Dictionary] = {}
## state_key -> sum of that row's counts. Cached so normalising is O(1) per cell.
var row_totals: Dictionary[String, int] = {}
## States observed at the beginning of a sentence.
var start_states: Array[String] = []
## Column labels, in column order.
var vocabulary: PackedStringArray = PackedStringArray()

var _vocab_index: Dictionary[String, int] = {}
var _start_set: Dictionary[String, bool] = {}
## suffix (1..order-1 tokens) -> states ending with it. Used for back-off.
var _suffix_index: Dictionary[String, PackedStringArray] = {}
var _rng: RandomNumberGenerator = RandomNumberGenerator.new()


func _init() -> void:
	_rng.randomize()


## Call this when instantiating the model in code — `random_seed` is only read
## automatically in `_ready()`, which never fires for a node outside the tree.
func set_seed(value: int) -> void:
	random_seed = value
	if value == 0:
		_rng.randomize()
	else:
		_rng.seed = value


func _ready() -> void:
	if random_seed != 0:
		_rng.seed = random_seed

	if not trainer_file_path.is_empty():
		print("Creating model from file ...")
		var built: bool = load_from_file(trainer_file_path)
		if not built:
			push_error("Failed to load file: " + trainer_file_path)
			return

		print("Markov model built successfully!")
		_demo()

		if not model_path.is_empty():
			print("Saving model.")
			save_model(model_path.path_join("markov-model.json"))
		return

	if not model_path.is_empty():
		print("Loading model.")
		if load_model(model_path.path_join("markov-model.json")):
			print("Markov model loaded successfully!")
			_demo()


func _demo() -> void:
	print(get_stats())

	# Pick a seed that actually exists in the model. A hardcoded phrase will
	# usually miss, and a miss looks identical to a broken model.
	var seed_state: String = _busiest_state()
	print("\nSeed state: \"%s\"" % describe_state(seed_state))
	print(format_predictions(predict_top(seed_state, 5)))
	print("\nGenerated: ", generate_text(60, describe_state(seed_state)))

	var seed_text: String = "Alice said to"
	print(debug_report(seed_text))
	print("Top predictions after \"%s\": %s" % [seed_text, predict_from_text(seed_text, 5)])
	print(get_stats())


## The state with the most distinct continuations — the most interesting row
## to look at, and guaranteed to be present.
func _busiest_state() -> String:
	var best: String = ""
	var best_width: int = -1
	for state_key: String in chains:
		var width: int = (chains[state_key] as Dictionary).size()
		if width > best_width:
			best_width = width
			best = state_key
	return best


## Turn an internal state key back into readable text.
func describe_state(state_key: String) -> String:
	return state_key.replace(STATE_SEPARATOR, " ")


## Pretty-print the output of `predict_top()`.
func format_predictions(ranked: Array[Dictionary]) -> String:
	if ranked.is_empty():
		return "  (no predictions — state not in model)"
	var lines: PackedStringArray = PackedStringArray()
	for entry: Dictionary in ranked:
		lines.append("  %-20s %6.2f%%  (seen %d)" % [
			entry["token"], float(entry["probability"]) * 100.0, int(entry["count"]),
		])
	return "\n".join(lines)


# --- Training ----------------------------------------------------------------


func load_from_file(file_path: String) -> bool:
	if not FileAccess.file_exists(file_path):
		push_error("File not found: " + file_path)
		return false

	var file: FileAccess = FileAccess.open(file_path, FileAccess.READ)
	if file == null:
		push_error("Could not open file: " + file_path)
		return false

	var text: String = file.get_as_text()
	file.close()

	build_model(text)
	return true


func build_model(text: String) -> void:
	clear()

	var raw: PackedStringArray = _tokenize(text)

	# Strip the sentence markers, remembering which token index opens a sentence.
	var tokens: PackedStringArray = PackedStringArray()
	var sentence_starts: Dictionary[int, bool] = {}
	var opens_sentence: bool = true
	for token: String in raw:
		if token == SENTENCE_BREAK:
			opens_sentence = true
			continue
		if opens_sentence:
			sentence_starts[tokens.size()] = true
			opens_sentence = false
		tokens.append(token)

	if tokens.size() <= order:
		push_warning("Text too short for order " + str(order))
		return

	for token: String in tokens:
		_register_token(token)

	for i: int in range(tokens.size() - order):
		var state_key: String = STATE_SEPARATOR.join(tokens.slice(i, i + order))
		if sentence_starts.has(i):
			_start_set[state_key] = true
		_add_transition(state_key, tokens[i + order], 1)

	start_states.assign(_start_set.keys())
	_rebuild_suffix_index()


func clear() -> void:
	chains.clear()
	row_totals.clear()
	start_states.clear()
	vocabulary = PackedStringArray()
	_vocab_index.clear()
	_start_set.clear()
	_suffix_index.clear()


## Maps every shorter tail of every state to the states carrying it, so a seed
## that misses at full order can still be answered from partial context.
func _rebuild_suffix_index() -> void:
	_suffix_index.clear()
	if order < 2:
		return
	for state_key: String in chains:
		var parts: PackedStringArray = state_key.split(STATE_SEPARATOR)
		for size: int in range(1, order):
			var suffix: String = STATE_SEPARATOR.join(parts.slice(parts.size() - size))
			# PackedStringArray is a value type — read, append, write back.
			var holders: PackedStringArray = _suffix_index.get(suffix, PackedStringArray())
			holders.append(state_key)
			_suffix_index[suffix] = holders


## Unicode-aware tokeniser. Keeps letters, digits, apostrophes and hyphens;
## sentence terminators become SENTENCE_BREAK markers instead of being dropped.
func _tokenize(text: String) -> PackedStringArray:
	var work: String = text.to_lower() if fold_case else text

	var terminators: RegEx = RegEx.create_from_string(r"[.!?]+[\"')\]]*")
	work = terminators.sub(work, " " + SENTENCE_BREAK + " ", true)

	var noise: RegEx = RegEx.create_from_string(r"[^\p{L}\p{N}'\-" + SENTENCE_BREAK + r"\s]")
	work = noise.sub(work, " ", true)

	var whitespace: RegEx = RegEx.create_from_string(r"\s+")
	work = whitespace.sub(work, " ", true)

	return work.split(" ", false)


func _register_token(token: String) -> void:
	if _vocab_index.has(token):
		return
	_vocab_index[token] = vocabulary.size()
	vocabulary.append(token)


func _add_transition(state_key: String, token: String, count: int) -> void:
	if not chains.has(state_key):
		chains[state_key] = {}
		row_totals[state_key] = 0
	var row: Dictionary = chains[state_key]
	row[token] = int(row.get(token, 0)) + count
	row_totals[state_key] = row_totals[state_key] + count
	_register_token(token)


# --- Prediction --------------------------------------------------------------


## Tokens of `text` with sentence markers removed.
func _clean_tokens(text: String) -> PackedStringArray:
	var tokens: PackedStringArray = PackedStringArray()
	for token: String in _tokenize(text):
		if token != SENTENCE_BREAK:
			tokens.append(token)
	return tokens


## Build the state key for the *last* `order` tokens of some text.
## Returns "" when there aren't enough tokens.
func state_key_from_text(text: String) -> String:
	var tokens: PackedStringArray = _clean_tokens(text)
	if tokens.size() < order:
		return ""
	return STATE_SEPARATOR.join(tokens.slice(tokens.size() - order))


func has_state(state_key: String) -> bool:
	return chains.has(state_key)


## One full row of the matrix, normalised: { token: probability }.
## Empty when the state was never observed.
func predict(state_key: String) -> Dictionary[String, float]:
	var out: Dictionary[String, float] = {}
	if not chains.has(state_key):
		return out
	var row: Dictionary = chains[state_key]
	var total: float = float(row_totals[state_key])
	for token: String in row:
		out[token] = float(row[token]) / total
	return out


## Ranked predictions for a state:
## [{ "token": String, "count": int, "probability": float }, ...]
## Pass k <= 0 for the whole row.
func predict_top(state_key: String, k: int = 5) -> Array[Dictionary]:
	if not chains.has(state_key):
		return [] as Array[Dictionary]
	return _rank(chains[state_key], row_totals[state_key], k)


## Turn a { token: count } row into a ranked, normalised prediction list.
func _rank(row: Dictionary, total: int, k: int) -> Array[Dictionary]:
	var ranked: Array[Dictionary] = []
	if total <= 0:
		return ranked

	for token: String in row:
		var count: int = int(row[token])
		ranked.append({
			"token": token,
			"count": count,
			"probability": float(count) / float(total),
		})

	ranked.sort_custom(
		func(a: Dictionary, b: Dictionary) -> bool:
			if a["count"] == b["count"]:
				return str(a["token"]) < str(b["token"])
			return int(a["count"]) > int(b["count"])
	)

	if k > 0 and ranked.size() > k:
		return ranked.slice(0, k)
	return ranked


func predict_from_text(text: String, k: int = 5) -> Array[Dictionary]:
	return predict_top(state_key_from_text(text), k)


## Prediction that degrades instead of returning nothing. Tries the full-order
## state first, then progressively shorter tails, merging the rows of every
## state that ends with that tail.
##
## Returns {
##   "context": String,            # the context actually used ("" = nothing matched)
##   "context_size": int,          # how many tokens that was
##   "exact": bool,                # true when the full-order state was found
##   "predictions": Array[Dictionary],
## }
func predict_best_effort(text: String, k: int = 5) -> Dictionary:
	var tokens: PackedStringArray = _clean_tokens(text)

	if tokens.size() >= order:
		var state_key: String = STATE_SEPARATOR.join(tokens.slice(tokens.size() - order))
		if chains.has(state_key):
			return {
				"context": describe_state(state_key),
				"context_size": order,
				"exact": true,
				"predictions": predict_top(state_key, k),
			}

	var longest: int = mini(order - 1, tokens.size())
	for size: int in range(longest, 0, -1):
		var suffix: String = STATE_SEPARATOR.join(tokens.slice(tokens.size() - size))
		if not _suffix_index.has(suffix):
			continue

		var merged: Dictionary[String, int] = {}
		var total: int = 0
		for state_key: String in _suffix_index[suffix]:
			var row: Dictionary = chains[state_key]
			for token: String in row:
				var count: int = int(row[token])
				merged[token] = int(merged.get(token, 0)) + count
				total += count

		return {
			"context": suffix.replace(STATE_SEPARATOR, " "),
			"context_size": size,
			"exact": false,
			"predictions": _rank(merged, total, k),
		}

	return {"context": "", "context_size": 0, "exact": false, "predictions": [] as Array[Dictionary]}


## Why is this seed returning nothing? Print this.
func debug_report(seed_text: String = "") -> String:
	var lines: PackedStringArray = PackedStringArray()
	lines.append("--- MarkovModel ---")
	lines.append("order: %d   fold_case: %s   states: %d   vocabulary: %d"
		% [order, str(fold_case), chains.size(), vocabulary.size()])

	if chains.is_empty():
		lines.append("MODEL IS EMPTY — build_model()/load_from_file() never populated it.")
		return "\n".join(lines)

	if order > 1 and _legacy_keys_present():
		lines.append("WARNING: state keys are not separator-joined. This model file was")
		lines.append("         written by an older version — retrain from the source text.")

	var samples: Array = chains.keys().slice(0, 3)
	for sample: Variant in samples:
		lines.append("  sample state: \"%s\"" % describe_state(str(sample)))

	if seed_text.is_empty():
		return "\n".join(lines)

	var tokens: PackedStringArray = _clean_tokens(seed_text)
	lines.append("seed: \"%s\"" % seed_text)
	lines.append("  tokenised to %d token(s): %s" % [tokens.size(), ", ".join(tokens)])

	if tokens.size() < order:
		lines.append("  TOO SHORT — needs at least %d tokens for order %d." % [order, order])
		return "\n".join(lines)

	var state_key: String = STATE_SEPARATOR.join(tokens.slice(tokens.size() - order))
	lines.append("  lookup key: \"%s\"" % describe_state(state_key))
	if chains.has(state_key):
		lines.append("  FOUND — %d continuation(s)." % (chains[state_key] as Dictionary).size())
		return "\n".join(lines)

	lines.append("  NOT IN MODEL — this exact %d-gram never occurred in the corpus." % order)
	var fallback: Dictionary = predict_best_effort(seed_text, 3)
	if fallback["context_size"] > 0:
		lines.append("  back-off on \"%s\" gives: %s"
			% [fallback["context"], _tokens_of(fallback["predictions"])])
	else:
		lines.append("  no back-off match either — none of these tokens are in the corpus.")
	return "\n".join(lines)


func _legacy_keys_present() -> bool:
	if chains.is_empty():
		return false
	return not str(chains.keys()[0]).contains(STATE_SEPARATOR)


func _tokens_of(ranked: Array[Dictionary]) -> String:
	var out: PackedStringArray = PackedStringArray()
	for entry: Dictionary in ranked:
		out.append(str(entry["token"]))
	return ", ".join(out)


## Single cell lookup: P(token | state).
func transition_probability(state_key: String, token: String) -> float:
	if not chains.has(state_key):
		return 0.0
	var row: Dictionary = chains[state_key]
	if not row.has(token):
		return 0.0
	return float(row[token]) / float(row_totals[state_key])


## Sample one token from a row. `temp` < 0.0 uses the exported `temperature`.
func sample_next(state_key: String, temp: float = -1.0) -> String:
	if not chains.has(state_key):
		return ""

	var row: Dictionary = chains[state_key]
	var effective: float = temperature if temp < 0.0 else temp

	if effective <= 0.001:
		var best: String = ""
		var best_count: int = -1
		for token: String in row:
			var count: int = int(row[token])
			if count > best_count:
				best_count = count
				best = token
		return best

	var total: float = float(row_totals[state_key])
	var tokens: Array[String] = []
	var weights: Array[float] = []
	var sum: float = 0.0
	for token: String in row:
		var weight: float = pow(float(row[token]) / total, 1.0 / effective)
		tokens.append(token)
		weights.append(weight)
		sum += weight

	var roll: float = _rng.randf() * sum
	var accumulated: float = 0.0
	for i: int in tokens.size():
		accumulated += weights[i]
		if roll <= accumulated:
			return tokens[i]
	return tokens[tokens.size() - 1]


# --- Generation --------------------------------------------------------------


func generate_text(max_words: int = 50, seed_text: String = "", temp: float = -1.0) -> String:
	if chains.is_empty():
		push_warning("Model not trained yet")
		return ""

	var current_state: String = ""
	if not seed_text.is_empty():
		current_state = state_key_from_text(seed_text)
		if not chains.has(current_state):
			current_state = ""

	if current_state.is_empty():
		current_state = _random_start_state()

	var result: PackedStringArray = current_state.split(STATE_SEPARATOR)

	for i: int in range(max_words - order):
		if not chains.has(current_state):
			break
		var next_token: String = sample_next(current_state, temp)
		if next_token.is_empty():
			break
		result.append(next_token)

		var state_words: PackedStringArray = current_state.split(STATE_SEPARATOR)
		state_words.remove_at(0)
		state_words.append(next_token)
		current_state = STATE_SEPARATOR.join(state_words)

	return " ".join(result)


func _random_start_state() -> String:
	if not start_states.is_empty():
		return start_states[_rng.randi() % start_states.size()]
	var keys: Array = chains.keys()
	return str(keys[_rng.randi() % keys.size()])


# --- Dense matrix export -----------------------------------------------------


## Materialise the full |states| x |vocabulary| probability matrix.
## Returns { "states": Array[String], "tokens": PackedStringArray,
##           "rows": Array[PackedFloat32Array] }, or {} if it would be too big.
## Only worth doing for small corpora or for inspection/debugging — the sparse
## `chains` dictionary is what generation actually uses.
func build_probability_matrix(max_cells: int = 1_000_000) -> Dictionary:
	var states: Array[String] = []
	states.assign(chains.keys())
	states.sort()

	var cells: int = states.size() * vocabulary.size()
	if cells > max_cells:
		push_warning("Dense matrix would need %d cells (limit %d)." % [cells, max_cells])
		return {}

	var rows: Array[PackedFloat32Array] = []
	for state_key: String in states:
		var dense: PackedFloat32Array = PackedFloat32Array()
		dense.resize(vocabulary.size())
		var row: Dictionary = chains[state_key]
		var total: float = float(row_totals[state_key])
		for token: String in row:
			dense[_vocab_index[token]] = float(row[token]) / total
		rows.append(dense)

	return {"states": states, "tokens": vocabulary, "rows": rows}


## CSV dump of the dense matrix, handy for eyeballing a small model.
func matrix_to_csv(max_cells: int = 100_000) -> String:
	var matrix: Dictionary = build_probability_matrix(max_cells)
	if matrix.is_empty():
		return ""

	var states: Array[String] = matrix["states"]
	var tokens: PackedStringArray = matrix["tokens"]
	var rows: Array[PackedFloat32Array] = matrix["rows"]

	var lines: PackedStringArray = PackedStringArray()
	lines.append("state," + ",".join(tokens))
	for i: int in states.size():
		var cells: PackedStringArray = PackedStringArray()
		cells.append(states[i].replace(STATE_SEPARATOR, " "))
		for value: float in rows[i]:
			cells.append("%.4f" % value)
		lines.append(",".join(cells))

	return "\n".join(lines)


# --- Stats -------------------------------------------------------------------


func get_stats() -> Dictionary:
	return {
		"order": order,
		"total_states": chains.size(),
		"start_states": start_states.size(),
		"vocabulary": vocabulary.size(),
		"observations": _total_observations(),
		"avg_transitions": _average_branching(),
		"matrix_density": _matrix_density(),
		"avg_entropy_bits": _average_entropy(),
	}


func _total_observations() -> int:
	var total: int = 0
	for state_key: String in row_totals:
		total += row_totals[state_key]
	return total


## Average number of distinct next tokens per state (branching factor).
func _average_branching() -> float:
	if chains.is_empty():
		return 0.0
	var total: int = 0
	for state_key: String in chains:
		total += (chains[state_key] as Dictionary).size()
	return float(total) / float(chains.size())


## Fraction of non-zero cells in the dense matrix. Real corpora sit well under 1%.
func _matrix_density() -> float:
	if chains.is_empty() or vocabulary.is_empty():
		return 0.0
	var non_zero: int = 0
	for state_key: String in chains:
		non_zero += (chains[state_key] as Dictionary).size()
	return float(non_zero) / (float(chains.size()) * float(vocabulary.size()))


## Mean Shannon entropy per row, in bits. 0.0 = every state is deterministic.
func _average_entropy() -> float:
	if chains.is_empty():
		return 0.0
	var sum: float = 0.0
	for state_key: String in chains:
		var row: Dictionary = chains[state_key]
		var total: float = float(row_totals[state_key])
		var entropy: float = 0.0
		for token: String in row:
			var p: float = float(row[token]) / total
			entropy -= p * (log(p) / log(2.0))
		sum += entropy
	return sum / float(chains.size())


# --- Persistence -------------------------------------------------------------


func save_model(file_path: String) -> bool:
	var file: FileAccess = FileAccess.open(file_path, FileAccess.WRITE)
	if file == null:
		push_error("Could not save model to: " + file_path)
		return false

	var data: Dictionary = {
		"version": 2,
		"order": order,
		"chains": chains,
		"start_states": start_states,
	}

	file.store_string(JSON.stringify(data, "\t"))
	file.close()
	return true


func load_model(file_path: String) -> bool:
	if not FileAccess.file_exists(file_path):
		push_error("Model file not found: " + file_path)
		return false

	var file: FileAccess = FileAccess.open(file_path, FileAccess.READ)
	if file == null:
		push_error("Could not load model from: " + file_path)
		return false

	var json_text: String = file.get_as_text()
	file.close()

	var json: JSON = JSON.new()
	if json.parse(json_text) != OK:
		push_error("Failed to parse model JSON: " + json.get_error_message())
		return false

	if typeof(json.data) != TYPE_DICTIONARY:
		push_error("Model JSON is not an object")
		return false

	var data: Dictionary = json.data
	clear()
	order = int(data.get("order", order))

	var raw_chains: Dictionary = data.get("chains", {})

	# Models written before the separator change joined state tokens with "_".
	# Those keys can never match a freshly tokenised lookup, so migrate them.
	var legacy: bool = false
	if order > 1 and not raw_chains.is_empty():
		legacy = not str(raw_chains.keys()[0]).contains(STATE_SEPARATOR)
	if legacy:
		push_warning("Migrating legacy underscore-joined state keys. "
			+ "Retrain from the source text if any word contains an underscore.")

	for state_key: String in raw_chains:
		var key: String = state_key.replace("_", STATE_SEPARATOR) if legacy else state_key

		# State tokens belong in the vocabulary even if they never appear as a target.
		for token: String in key.split(STATE_SEPARATOR):
			_register_token(token)

		var value: Variant = raw_chains[state_key]
		if value is Dictionary:
			var row: Dictionary = value
			for token: String in row:
				_add_transition(key, token, int(row[token]))
		elif value is Array:
			# v1 format: a flat list of next words, one entry per observation.
			for token: Variant in (value as Array):
				_add_transition(key, str(token), 1)

	for state_key: Variant in data.get("start_states", []):
		var key: String = str(state_key)
		_start_set[key.replace("_", STATE_SEPARATOR) if legacy else key] = true
	start_states.assign(_start_set.keys())
	_rebuild_suffix_index()

	return true
