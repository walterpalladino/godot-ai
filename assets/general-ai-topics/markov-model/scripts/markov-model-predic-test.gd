extends SceneTree

## Standalone test for MarkovModel. Put both scripts in res:// and run:
##
##   godot --headless --script res://markov_model_test.gd
##
## To run it from the editor instead: change `extends SceneTree` to `extends Node`,
## rename `_init()` to `_ready()`, delete the `quit()` call, and attach it to a
## node in any scene.

## Deliberately tiny and repetitive so every number below can be counted by hand.
##
##   tokens (order 2, case folded, 17 total):
##     the cat sat on the mat | the cat sat on the rug | the cat ate the fish
##
##   row "the cat" -> sat x2, ate x1     row "on the" -> mat x1, rug x1
##   every other row has exactly one continuation
const CORPUS: String = "The cat sat on the mat. The cat sat on the rug. The cat ate the fish."

var _passed: int = 0
var _failed: int = 0


func _init() -> void:
	var model: MarkovModelPredic = MarkovModelPredic.new()
	model.order = 2
	model.fold_case = true
	model.set_seed(20260806)
	model.build_model(CORPUS)

	_test_shape(model)
	_test_rows(model)
	_test_sampling(model)
	_test_backoff(model)
	_test_dense_matrix(model)
	_test_round_trip(model)
	_test_legacy_migration()
	_show_output(model)

	model.free()

	print("\n%d passed, %d failed" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)


# --- Tests -------------------------------------------------------------------


func _test_shape(model: MarkovModelPredic) -> void:
	print("\n--- shape ---")
	var stats: Dictionary = model.get_stats()
	_check("10 distinct states", stats["total_states"] == 10, str(stats["total_states"]))
	_check("8 vocabulary tokens", stats["vocabulary"] == 8, str(stats["vocabulary"]))
	_check("15 observations", stats["observations"] == 15, str(stats["observations"]))
	_check("1 start state", stats["start_states"] == 1, str(stats["start_states"]))
	_check(
		"start state is \"the cat\"",
		model.describe_state(model.start_states[0]) == "the cat",
		model.describe_state(model.start_states[0]),
	)
	# 12 non-zero cells over a 10 x 8 grid.
	_close("density is 0.15", stats["matrix_density"], 0.15, 0.001)
	_close("avg branching is 1.2", stats["avg_transitions"], 1.2, 0.001)


func _test_rows(model: MarkovModelPredic) -> void:
	print("\n--- rows ---")
	var state: String = model.state_key_from_text("the cat")
	_check("state built from text is found", model.has_state(state))

	_close("P(sat | the cat) = 2/3", model.transition_probability(state, "sat"), 2.0 / 3.0, 0.0001)
	_close("P(ate | the cat) = 1/3", model.transition_probability(state, "ate"), 1.0 / 3.0, 0.0001)
	_close("P(dog | the cat) = 0", model.transition_probability(state, "dog"), 0.0, 0.0001)

	var row: Dictionary = model.predict(state)
	_check("row has 2 entries", row.size() == 2, str(row.size()))
	_close("row sums to 1", _sum(row), 1.0, 0.0001)

	var ranked: Array[Dictionary] = model.predict_top(state, 5)
	_check("top prediction is \"sat\"", ranked[0]["token"] == "sat", str(ranked[0]["token"]))
	_check("top count is 2", ranked[0]["count"] == 2, str(ranked[0]["count"]))
	_check("ranked descending", ranked[0]["probability"] >= ranked[1]["probability"])

	# Trailing context only: the last `order` tokens decide the row.
	_check(
		"long seed uses its tail",
		model.state_key_from_text("nonsense words the cat") == state,
	)
	_check("short seed returns empty key", model.state_key_from_text("cat") == "")
	_check("unknown state predicts nothing", model.predict_top("no\u001Fsuch", 5).is_empty())


func _test_sampling(model: MarkovModelPredic) -> void:
	print("\n--- sampling ---")
	var state: String = model.state_key_from_text("the cat")

	_check("temperature 0 is greedy", model.sample_next(state, 0.0) == "sat")

	var draws: int = 3000
	var hits: int = 0
	for i: int in draws:
		if model.sample_next(state, 1.0) == "sat":
			hits += 1
	var observed: float = float(hits) / float(draws)
	_close("temperature 1 tracks 2/3", observed, 2.0 / 3.0, 0.05)

	var a: MarkovModel = MarkovModel.new()
	a.order = 2
	a.fold_case = true
	a.set_seed(99)
	a.build_model(CORPUS)

	var b: MarkovModel = MarkovModel.new()
	b.order = 2
	b.fold_case = true
	b.set_seed(99)
	b.build_model(CORPUS)

	_check("same seed, same output", a.generate_text(40) == b.generate_text(40))
	a.free()
	b.free()


func _test_dense_matrix(model: MarkovModelPredic) -> void:
	print("\n--- dense matrix ---")
	var matrix: Dictionary = model.build_probability_matrix()
	_check("matrix built", not matrix.is_empty())

	var rows: Array[PackedFloat32Array] = matrix["rows"]
	var tokens: PackedStringArray = matrix["tokens"]
	_check("10 rows", rows.size() == 10, str(rows.size()))
	_check("8 columns", tokens.size() == 8, str(tokens.size()))

	var all_normalised: bool = true
	for row: PackedFloat32Array in rows:
		var total: float = 0.0
		for value: float in row:
			total += value
		if absf(total - 1.0) > 0.001:
			all_normalised = false
	_check("every row sums to 1", all_normalised)

	_check("cell limit is respected", model.build_probability_matrix(4).is_empty())


func _test_round_trip(model: MarkovModelPredic) -> void:
	print("\n--- save / load ---")
	var path: String = "user://markov-test.json"
	_check("saved", model.save_model(path))

	var loaded: MarkovModel = MarkovModel.new()
	loaded.fold_case = true
	_check("loaded", loaded.load_model(path))
	_check("order survived", loaded.order == 2, str(loaded.order))
	_check("states survived", loaded.chains.size() == model.chains.size())
	_check("start states survived", loaded.start_states.size() == 1)

	var state: String = loaded.state_key_from_text("the cat")
	_close("probabilities survived", loaded.transition_probability(state, "sat"), 2.0 / 3.0, 0.0001)
	loaded.free()

	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


func _test_backoff(model: MarkovModelPredic) -> void:
	print("\n--- back-off ---")

	# Exact hit still reports as exact.
	var hit: Dictionary = model.predict_best_effort("the cat", 5)
	_check("exact hit flagged", hit["exact"] == true)
	_check("exact uses full order", hit["context_size"] == 2, str(hit["context_size"]))

	# Unseen bigram, but "cat" is a known tail.
	var miss: Dictionary = model.predict_best_effort("purple cat", 5)
	_check("unseen bigram is not exact", miss["exact"] == false)
	_check("backed off to 1 token", miss["context_size"] == 1, str(miss["context_size"]))
	var backed: Array = miss["predictions"]
	_check("back-off still predicts", not backed.is_empty())
	_check("back-off top is \"sat\"", backed[0]["token"] == "sat", str(backed[0]["token"]))

	# Seed shorter than `order` used to be an automatic empty array.
	var short: Dictionary = model.predict_best_effort("cat", 5)
	_check("short seed still answers", not (short["predictions"] as Array).is_empty())

	# Nothing recognisable at all.
	var nothing: Dictionary = model.predict_best_effort("zzz qqq", 5)
	_check("unknown tokens give up cleanly", nothing["context_size"] == 0)
	_check("unknown tokens predict nothing", (nothing["predictions"] as Array).is_empty())


func _test_legacy_migration() -> void:
	print("\n--- legacy model ---")
	var path: String = "user://markov-legacy.json"
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	# Exactly what the original script wrote: "_"-joined keys, array values.
	file.store_string(JSON.stringify({
		"order": 2,
		"chains": {"the_cat": ["sat", "sat", "ate"], "cat_sat": ["on"]},
		"start_states": ["the_cat"],
	}))
	file.close()

	var model: MarkovModel = MarkovModel.new()
	model.fold_case = true
	_check("legacy file loads", model.load_model(path))

	var state: String = model.state_key_from_text("the cat")
	_check("migrated key is reachable", model.has_state(state))
	_close("counts preserved", model.transition_probability(state, "sat"), 2.0 / 3.0, 0.0001)
	model.free()

	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


func _show_output(model: MarkovModelPredic) -> void:
	print("\n--- diagnostics ---")
	print(model.debug_report("a purple cat"))

	print("\n--- matrix ---")
	print(model.matrix_to_csv())

	print("\n--- predictions after \"the cat\" ---")
	print(model.format_predictions(model.predict_from_text("the cat", 5)))

	print("\n--- generation ---")
	for i: int in 3:
		print("  ", model.generate_text(14, "the cat"))


# --- Helpers -----------------------------------------------------------------


func _check(label: String, condition: bool, detail: String = "") -> void:
	if condition:
		_passed += 1
		print("  PASS  ", label)
	else:
		_failed += 1
		var suffix: String = "" if detail.is_empty() else "  (got %s)" % detail
		printerr("  FAIL  ", label, suffix)


func _close(label: String, actual: float, expected: float, tolerance: float) -> void:
	_check(label, absf(actual - expected) <= tolerance, "%.4f, wanted %.4f" % [actual, expected])


func _sum(row: Dictionary) -> float:
	var total: float = 0.0
	for key: String in row:
		total += float(row[key])
	return total
