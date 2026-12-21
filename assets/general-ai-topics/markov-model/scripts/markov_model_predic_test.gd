extends SceneTree

## Standalone test for MarkovModelPredic. Run from the project root:
##
##   godot --headless --path . --script res://assets/general-ai-topics/markov-model/scripts/markov_model_predic_test.gd
##
## To run it from the editor instead: change `extends SceneTree` to `extends Node`,
## rename `_init()` to `_ready()`, delete the `quit()` call, and attach it to a
## node in any scene.

## Deliberately tiny and repetitive so every number below can be counted by hand.
##
##   sentences (order 2, case folded), each learned on its own:
##     the cat sat on the mat | the cat sat on the rug | the cat ate the fish
##
##   9 states: the cat, cat sat, sat on, on the, the mat, the rug, cat ate,
##             ate the, the fish   (no "mat the": nothing crosses a sentence end)
##   9 columns: the 8 words + <END>
##   row "the cat" -> sat x2, ate x1     row "on the" -> mat x1, rug x1
##   "the mat", "the rug", "the fish" -> <END>
##   every other row has exactly one continuation
##   14 observations (5 + 5 + 4), 11 non-zero cells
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
	_test_sentence_ends(model)
	_test_backoff(model)
	_test_dense_matrix(model)
	_test_round_trip(model)
	_test_legacy_migration()
	_test_tokenizer_rules()
	_test_source_cleaning()
	_test_folder_training()
	_show_output(model)


	print("\n%d passed, %d failed" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)


# --- Tests -------------------------------------------------------------------


func _test_shape(model: MarkovModelPredic) -> void:
	print("\n--- shape ---")
	var stats: Dictionary = model.get_stats()
	_check("9 distinct states", stats["total_states"] == 9, str(stats["total_states"]))
	_check("9 vocabulary tokens (8 words + <END>)", stats["vocabulary"] == 9, str(stats["vocabulary"]))
	_check("14 observations", stats["observations"] == 14, str(stats["observations"]))
	_check("3 sentences", stats["sentences"] == 3, str(stats["sentences"]))
	_check("1 start state", stats["start_states"] == 1, str(stats["start_states"]))
	_check(
		"start state is \"the cat\"",
		model.describe_state(model.start_states[0]) == "the cat",
		model.describe_state(model.start_states[0]),
	)
	# 11 non-zero cells over a 9 x 9 grid.
	_close("density is 11/81", stats["matrix_density"], 11.0 / 81.0, 0.001)
	_close("avg branching is 11/9", stats["avg_transitions"], 11.0 / 9.0, 0.001)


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

	var a: MarkovModelPredic = MarkovModelPredic.new()
	a.order = 2
	a.fold_case = true
	a.set_seed(99)
	a.build_model(CORPUS)

	var b: MarkovModelPredic = MarkovModelPredic.new()
	b.order = 2
	b.fold_case = true
	b.set_seed(99)
	b.build_model(CORPUS)

	_check("same seed, same output", a.generate_text(40) == b.generate_text(40))


func _test_sentence_ends(model: MarkovModelPredic) -> void:
	print("\n--- sentence ends ---")
	var end: String = MarkovModelPredic.END_TOKEN
	_close("P(<END> | the mat) = 1", model.transition_probability(model.state_key_from_text("the mat"), end), 1.0, 0.0001)
	_close("P(<END> | the fish) = 1", model.transition_probability(model.state_key_from_text("the fish"), end), 1.0, 0.0001)
	_close("P(<END> | the cat) = 0", model.transition_probability(model.state_key_from_text("the cat"), end), 0.0, 0.0001)
	_check("no state crosses a sentence end", not model.has_state(model.state_key_from_text("mat the")))

	# Every sentence the model can produce from "the cat" is one of the three.
	var allowed: PackedStringArray = ["the cat sat on the mat", "the cat sat on the rug", "the cat ate the fish"]
	var all_whole: bool = true
	for i: int in 50:
		var sentence: String = model.generate_sentence("the cat")
		if not allowed.has(sentence):
			all_whole = false
			print("    unexpected sentence: ", sentence)
	_check("generate_sentence stops at the end of a sentence", all_whole)

	var text: String = model.generate_text(40)
	_check("generate_text ends sentences with \".\"", text.ends_with(".") or text.split(" ").size() >= 40, text)
	_check("generate_text never runs one sentence into the next", not text.contains("mat the") and not text.contains("rug the"), text)
	var limited: String = model.generate_text(4)
	_check("word limit is respected", limited.split(" ").size() <= 4, limited)

	# A sentence shorter than `order` has no state and is skipped.
	var short: MarkovModelPredic = MarkovModelPredic.new()
	short.order = 2
	short.build_model("Yes. The cat sat.")
	_check("one-word sentence skipped", short.get_stats()["sentences"] == 1, str(short.get_stats()["sentences"]))
	_check("no state starts with the skipped word", not short.vocabulary.has("Yes"))

	# A text without a final full stop still ends its last sentence.
	var open_end: MarkovModelPredic = MarkovModelPredic.new()
	open_end.order = 2
	open_end.build_model("the cat sat")
	_close("unterminated text still learns <END>", open_end.transition_probability(open_end.state_key_from_text("cat sat"), end), 1.0, 0.0001)

	_check("predictions name the end of a sentence",
		model.format_predictions(model.predict_from_text("the mat", 1)).contains("(end of sentence)"))


func _test_dense_matrix(model: MarkovModelPredic) -> void:
	print("\n--- dense matrix ---")
	var matrix: Dictionary = model.build_probability_matrix()
	_check("matrix built", not matrix.is_empty())

	var rows: Array[PackedFloat32Array] = matrix["rows"]
	var tokens: PackedStringArray = matrix["tokens"]
	_check("9 rows", rows.size() == 9, str(rows.size()))
	_check("9 columns", tokens.size() == 9, str(tokens.size()))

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

	# Fresh model with the opposite settings: the file must restore them.
	var loaded: MarkovModelPredic = MarkovModelPredic.new()
	loaded.fold_case = false
	loaded.keep_elisions = PackedStringArray()
	_check("loaded", loaded.load_model(path))
	_check("order survived", loaded.order == 2, str(loaded.order))
	_check("fold_case survived", loaded.fold_case == true)
	_check("keep_elisions survived", loaded.keep_elisions == model.keep_elisions, str(loaded.keep_elisions))
	_check("states survived", loaded.chains.size() == model.chains.size())
	_check("start states survived", loaded.start_states.size() == 1)

	var state: String = loaded.state_key_from_text("the cat")
	_close("probabilities survived", loaded.transition_probability(state, "sat"), 2.0 / 3.0, 0.0001)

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

	var model: MarkovModelPredic = MarkovModelPredic.new()
	model.fold_case = true
	_check("legacy file loads", model.load_model(path))

	var state: String = model.state_key_from_text("the cat")
	_check("migrated key is reachable", model.has_state(state))
	_close("counts preserved", model.transition_probability(state, "sat"), 2.0 / 3.0, 0.0001)

	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


## Each case: input text -> tokens joined by spaces, sentence breaks shown as "|".
func _test_tokenizer_rules() -> void:
	print("\n--- tokenizer rules ---")
	var cases: Array[Array] = [
		# Quotes: backtick opens, apostrophe closes.
		["`and what is the use of a book,' thought Alice", "and what is the use of a book thought Alice"],
		["`Oh dear!  I shall be late!'  (when", "Oh dear | I shall be late | when"],
		["labelled `ORANGE MARMALADE', but", "labelled ORANGE MARMALADE but"],
		["marked \"poison\" or not';", "marked poison or not"],
		# Apostrophes inside words and known elisions survive.
		["I don't think Alice's cat won't'", "I don't think Alice's cat won't"],
		["put 'em up, 'Tis love", "put 'em up 'Tis love"],
		["an 'odd' word", "an odd word"],
		# Dashes and hyphens.
		["I think--' (for, you see", "I think for you see"],
		["`--yes, that's about", "yes that's about"],
		["a daisy-chain and a well- made thing", "a daisy-chain and a well made thing"],
		["the WAISTCOAT-\n  POCKET, and", "the WAISTCOAT-POCKET and"],
		# Decimal points are not sentence ends; a number at the end of one is.
		["EDITION 3.0 begins.  In 1865. Done", "EDITION 3 0 begins | In 1865 | Done"],
		# Abbreviations and initials do not end a sentence; "I." still does.
		["Mr. Darcy and Mrs. Bennet came. Then", "Mr Darcy and Mrs Bennet came | Then"],
		["Squire Trelawney, Dr. Livesey, and St. Clair", "Squire Trelawney Dr Livesey and St Clair"],
		["by J. M. Barrie and L. Frank Baum.", "by J M Barrie and L Frank Baum |"],
		["said I. Then he left", "said I | Then he left"],
		["at No. 27 she said No. Then", "at No 27 she said No | Then"],
		["Mrs.\nDarling smiled", "Mrs Darling smiled"],
		# Typographic Unicode is mapped to the ASCII forms first.
		["\u201CHi,\u201D she said\u2014then \u2018went\u2019 o\u2019er\u2026", "Hi she said then went o'er |"],
	]
	var elisions: PackedStringArray = PackedStringArray(["em", "tis", "twas"])
	for case: Array in cases:
		var got: String = " ".join(MarkovTraining.tokenize(case[0], false, elisions)) \
			.replace(MarkovTraining.SENTENCE_BREAK, "|")
		_check("tokenize %s" % JSON.stringify(case[0]), got == case[1], JSON.stringify(got))

	var no_elisions: String = " ".join(MarkovTraining.tokenize("put 'em up", false, PackedStringArray()))
	_check("empty keep_elisions strips 'em too", no_elisions == "put em up", no_elisions)
	_check(
		"fold_case lowercases",
		" ".join(MarkovTraining.tokenize("The CAT", true)) == "the cat",
	)

	# A seed typed by a user is cleaned the same way as the training text,
	# using the model's own fold_case and keep_elisions.
	var model: MarkovModelPredic = MarkovModelPredic.new()
	model.keep_elisions = PackedStringArray(["em"])
	model.order = 2
	model.build_model("`The cat sat on the mat,' said Alice.")
	_check("quoted seed finds its state", model.has_state(model.state_key_from_text("`on the mat,'")))
	_check("no token is a bare quote", not model.vocabulary.has("'"))


func _test_source_cleaning() -> void:
	print("\n--- source cleaning ---")
	var gutenberg: String = "Licence text\n*** START OF THE PROJECT GUTENBERG EBOOK X ***\nStory here.\n*** END OF THE PROJECT GUTENBERG EBOOK X ***\nMore licence"
	_check(
		"Gutenberg licence is stripped",
		MarkovTraining.strip_gutenberg_boilerplate(gutenberg).strip_edges() == "Story here.",
		JSON.stringify(MarkovTraining.strip_gutenberg_boilerplate(gutenberg)),
	)
	_check("text without markers is untouched", MarkovTraining.strip_gutenberg_boilerplate("plain") == "plain")
	_check("CRLF and BOM are normalised", MarkovTraining.normalize_encoding("\uFEFFa\r\nb") == "a\nb")
	_check("missing rules file leaves text unchanged", MarkovTraining.apply_source_rules("x", "user://none.txt") == "x")


## Two files plus a rules file for one of them, written to user:// so the test
## does not depend on the real training folder.
func _test_folder_training() -> void:
	print("\n--- folder training ---")
	var folder: String = "user://markov-test-training"
	DirAccess.make_dir_recursive_absolute(folder)
	_write(folder.path_join("a.txt"), "HEADER LINE\nThe cat sat on the mat.")
	_write(folder.path_join("a.rules.json"), JSON.stringify({"replace": [{"pattern": "(?m)^HEADER LINE$", "with": ""}]}))
	_write(folder.path_join("b.txt"), "Dogs run in the park.")
	_write(folder.path_join("ignored.md"), "Not a training file.")

	var model: MarkovModelPredic = MarkovModelPredic.new()
	model.order = 2
	_check("folder trains", model.load_from_folder(folder))
	_check("both files contribute", model.vocabulary.has("cat") and model.vocabulary.has("Dogs"))
	_check("rules file applied", not model.vocabulary.has("HEADER"))
	_check("non-.txt files ignored", not model.vocabulary.has("training"))
	_check("rules file is not trained on", not model.vocabulary.has("pattern"))
	_check(
		"no transition across files",
		not model.has_state(model.state_key_from_text("the mat Dogs"))
			and not model.has_state(model.state_key_from_text("mat Dogs")),
	)
	_check("each file has a start state", model.start_states.size() == 2, str(model.start_states.size()))
	_check("missing folder fails cleanly", not model.load_from_folder("user://no-such-folder"))

	for file_name: String in DirAccess.get_files_at(folder):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(folder.path_join(file_name)))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(folder))


func _write(path: String, text: String) -> void:
	var file: FileAccess = FileAccess.open(path, FileAccess.WRITE)
	file.store_string(text)
	file.close()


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
