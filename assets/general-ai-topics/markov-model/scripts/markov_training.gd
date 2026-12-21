class_name MarkovTraining
extends RefCounted

## Text preparation for MarkovModelPredic: reading training files, cleaning
## them and splitting them into tokens. Every function is static and depends
## only on its arguments, so there is nothing to instantiate:
##
##   var texts: PackedStringArray = MarkovTraining.read_training_folder("res://.../training")
##   var tokens: PackedStringArray = MarkovTraining.tokenize(texts[0], false, ["em", "tis"])
##
## Cleaning runs in two stages:
##
##   1. Per source file (read_training_file / read_training_folder):
##      normalize_encoding -> strip_gutenberg_boilerplate -> apply_source_rules
##      (the optional <name>.rules.json that sits next to <name>.txt).
##   2. General (tokenize, so training text *and* user seeds):
##      normalize_encoding -> normalize_punctuation -> sentence breaks -> split.
##
## The only thing kept between calls is a cache of compiled regular
## expressions, which never changes any result.

## Internal marker injected where a sentence ends, so start states can be found.
const SENTENCE_BREAK: String = "\u0002"
## Extension of the files picked up by read_training_folder().
const TRAINING_EXTENSION: String = "txt"
## Suffix of the optional per-source rules file: alice.txt -> alice.rules.json.
const RULES_SUFFIX: String = ".rules.json"
## Titles whose full stop does not end a sentence: "Mr. Darcy" -> "Mr Darcy".
## Matched as whole words, ignoring case. "No." is handled separately, and
## only before a number ("No. 27"), because "No." on its own is an answer.
const ABBREVIATIONS: PackedStringArray = [
	"Mr", "Mrs", "Ms", "Messrs", "Dr", "St", "Jr", "Sr",
	"Capt", "Col", "Lt", "Sgt", "Rev", "Prof", "Mme", "Mlle",
]

const _WORD_CHAR: String = r"[\p{L}\p{N}]"
const _PATTERN_SOURCES: Dictionary[String, String] = {
	# "abbreviation" is built from ABBREVIATIONS in _pattern().
	"number_sign": r"\b(Nos?)\.(?=\s*\d)",
	# A single capital followed by "." and another capital: "J. M. Barrie",
	# "L.F.B.". "I" is left out so "said I. Then" still ends a sentence.
	"initial": r"\b([A-HJ-Z])\.(?=\s*[A-Z])",
	"line_hyphen": r"(\p{L})-[ \t]*\n\s*(\p{L})",
	"dash": r"-{2,}",
	"quotes": "[`\"]",
	"apostrophe_end": r"'(?!" + _WORD_CHAR + ")",
	"stray_hyphen": r"(?<!" + _WORD_CHAR + r")-|-(?!" + _WORD_CHAR + ")",
	# A run of . ! ? ends a sentence unless it sits between digits ("3.0").
	"terminators": r"(?:(?<!\d)[.!?]+|[.!?]+(?!\d))[\"')\]]*",
	"noise": r"[^\p{L}\p{N}'\-" + SENTENCE_BREAK + r"\s]",
	"whitespace": r"\s+",
	"gutenberg_start": r"(?im)^\*{3}\s*START OF (?:THE|THIS) PROJECT GUTENBERG[^\n]*\n",
	"gutenberg_end": r"(?im)^\*{3}\s*END OF (?:THE|THIS) PROJECT GUTENBERG",
}

const _ENCODING_REPLACEMENTS: Dictionary[String, String] = {
	"\uFEFF": "",      # byte order mark
	"\u00AD": "",      # soft hyphen
	"\u200B": "",      # zero-width space
	"\r\n": "\n",
	"\r": "\n",
	"\u00A0": " ",     # no-break space
	"\u2018": "'", "\u2019": "'", "\u201A": "'", "\u201B": "'", "\u02BC": "'", "\u2032": "'",
	"\u201C": "\"", "\u201D": "\"", "\u201E": "\"", "\u201F": "\"", "\u00AB": "\"", "\u00BB": "\"",
	"\u2014": "--", "\u2013": "--", "\u2015": "--", "\u2012": "--",
	"\u2026": "...",
}

## Compiled on first use. Keyed by name, and the apostrophe pattern by its
## elision list, since that one depends on an argument.
static var _patterns: Dictionary[String, RegEx] = {}
static var _apostrophe_start_patterns: Dictionary[String, RegEx] = {}


# --- Reading -----------------------------------------------------------------


## Paths of every .txt file in `folder_path` (not recursive), in alphabetical
## order so training does not depend on the file system. Empty on error.
static func list_training_files(folder_path: String) -> PackedStringArray:
	var paths: PackedStringArray = PackedStringArray()
	var dir: DirAccess = DirAccess.open(folder_path)
	if dir == null:
		push_error("Could not open training folder: %s (%s)"
			% [folder_path, error_string(DirAccess.get_open_error())])
		return paths

	var names: PackedStringArray = PackedStringArray()
	for file_name: String in dir.get_files():
		if file_name.get_extension().to_lower() == TRAINING_EXTENSION:
			names.append(file_name)
	names.sort()

	if names.is_empty():
		push_error("No .%s files in training folder: %s" % [TRAINING_EXTENSION, folder_path])
	for file_name: String in names:
		paths.append(folder_path.path_join(file_name))
	return paths


## The cleaned text of every training file in `folder_path`, one entry per
## file. Empty or unreadable files are skipped with a warning.
static func read_training_folder(folder_path: String) -> PackedStringArray:
	var texts: PackedStringArray = PackedStringArray()
	for path: String in list_training_files(folder_path):
		var text: String = read_training_file(path)
		if text.is_empty():
			push_warning("Skipping empty or unreadable file: " + path.get_file())
			continue
		print("  training file: %s (%d characters after cleaning)" % [path.get_file(), text.length()])
		texts.append(text)
	return texts


## Read a source file and run the cleaning that depends on where the text came
## from. Returns "" when the file is missing or unreadable.
static func read_training_file(file_path: String) -> String:
	if not FileAccess.file_exists(file_path):
		push_error("File not found: " + file_path)
		return ""

	var file: FileAccess = FileAccess.open(file_path, FileAccess.READ)
	if file == null:
		push_error("Could not open file: %s (%s)"
			% [file_path, error_string(FileAccess.get_open_error())])
		return ""
	var text: String = file.get_as_text()
	file.close()

	text = normalize_encoding(text)
	text = strip_gutenberg_boilerplate(text)
	text = apply_source_rules(text, file_path)
	return text


# --- Source cleaning (per file) ----------------------------------------------


## Map typographic Unicode punctuation onto the ASCII forms the general rules
## understand, and drop invisible characters. Safe to run more than once.
static func normalize_encoding(text: String) -> String:
	for from: String in _ENCODING_REPLACEMENTS:
		text = text.replace(from, _ENCODING_REPLACEMENTS[from])
	return text


## Project Gutenberg files wrap the book in licence text marked by
## "*** START OF THE PROJECT GUTENBERG EBOOK ... ***" and "*** END OF ...".
## Keeps only what lies between the markers. No markers, no change.
static func strip_gutenberg_boilerplate(text: String) -> String:
	var start: RegExMatch = _pattern("gutenberg_start").search(text)
	if start != null:
		text = text.substr(start.get_end())
	var end: RegExMatch = _pattern("gutenberg_end").search(text)
	if end != null:
		text = text.substr(0, end.get_start())
	return text


## Apply `<name>.rules.json` from next to the source file, if there is one:
##
##   { "replace": [ { "pattern": "<PCRE regex>", "with": "<replacement>" }, ... ] }
##
## Rules run in order. `with` may use $1 / ${name} groups and defaults to "".
## Put whatever only this source needs here (headings, separators, notes).
## No rules file, or a broken one, returns the text unchanged.
static func apply_source_rules(text: String, file_path: String) -> String:
	var rules_path: String = file_path.get_basename() + RULES_SUFFIX
	if not FileAccess.file_exists(rules_path):
		return text

	var json: JSON = JSON.new()
	if json.parse(FileAccess.get_file_as_string(rules_path)) != OK:
		push_error("Invalid JSON in %s, line %d: %s"
			% [rules_path, json.get_error_line(), json.get_error_message()])
		return text
	if typeof(json.data) != TYPE_DICTIONARY or typeof(json.data.get("replace")) != TYPE_ARRAY:
		push_error("%s must be an object with a \"replace\" array" % rules_path)
		return text

	var applied: int = 0
	for rule: Variant in json.data["replace"]:
		if typeof(rule) != TYPE_DICTIONARY or not rule.has("pattern"):
			push_error("%s: every rule needs a \"pattern\"" % rules_path)
			continue
		var regex: RegEx = RegEx.create_from_string(str(rule["pattern"]))
		if not regex.is_valid():
			push_error("%s: invalid pattern %s" % [rules_path, rule["pattern"]])
			continue
		text = regex.sub(text, str(rule.get("with", "")), true)
		applied += 1

	print("  applied %d rule(s) from %s" % [applied, rules_path.get_file()])
	return text


# --- General rules and tokenizing --------------------------------------------


## Unicode-aware tokeniser. Keeps letters, digits, and apostrophes / hyphens
## *inside* words; sentence terminators become SENTENCE_BREAK markers.
## Used for training text and for seed phrases alike, so both are split the
## same way.
static func tokenize(
	text: String,
	fold_case: bool = false,
	keep_elisions: PackedStringArray = PackedStringArray(),
) -> PackedStringArray:
	var work: String = normalize_punctuation(normalize_encoding(text), keep_elisions)
	if fold_case:
		work = work.to_lower()

	work = _pattern("terminators").sub(work, " " + SENTENCE_BREAK + " ", true)
	work = _pattern("noise").sub(work, " ", true)
	work = _pattern("whitespace").sub(work, " ", true)

	return work.split(" ", false)


## General rules, valid for any English prose. Order matters.
## `keep_elisions` lists words that keep a leading apostrophe ('em, 'tis),
## written without the apostrophe; case is ignored.
static func normalize_punctuation(
	text: String,
	keep_elisions: PackedStringArray = PackedStringArray(),
) -> String:
	# Full stops that do not end a sentence lose the full stop, so the
	# sentence-break rule in tokenize() never sees them.
	text = _pattern("abbreviation").sub(text, "$1", true)   # "Mr. Darcy" -> "Mr Darcy"
	text = _pattern("number_sign").sub(text, "$1", true)    # "No. 27" -> "No 27"
	text = _pattern("initial").sub(text, "$1 ", true)       # "J. M. Barrie" -> "J M Barrie"
	# Word hyphenated across a line break: "WAISTCOAT-\nPOCKET" -> "WAISTCOAT-POCKET".
	text = _pattern("line_hyphen").sub(text, "$1-$2", true)
	# Dashes ("--", and em/en dashes after normalize_encoding) separate words.
	text = _pattern("dash").sub(text, " ", true)
	# Opening quotes and double quotes are never part of a word.
	text = _pattern("quotes").sub(text, " ", true)
	# An apostrophe that ends a word closes a quotation: "ME'" -> "ME".
	text = _pattern("apostrophe_end").sub(text, " ", true)
	# One that starts a word opens a quotation, unless the word is an elision.
	text = _apostrophe_start_pattern(keep_elisions).sub(text, " ", true)
	# A hyphen not between two word characters: "good- ", " -x".
	text = _pattern("stray_hyphen").sub(text, " ", true)
	return text


# --- Pattern cache -----------------------------------------------------------


static func _pattern(key: String) -> RegEx:
	if not _patterns.has(key):
		var source: String
		if key == "abbreviation":
			source = r"(?i)\b(" + "|".join(ABBREVIATIONS) + r")\."
		else:
			source = _PATTERN_SOURCES[key]
		_patterns[key] = _compile(key, source)
	return _patterns[key]


static func _apostrophe_start_pattern(keep_elisions: PackedStringArray) -> RegEx:
	var elisions: String = "|".join(keep_elisions)
	if not _apostrophe_start_patterns.has(elisions):
		var source: String = r"(?<!" + _WORD_CHAR + r")'"
		if not elisions.is_empty():
			source += r"(?!(?i:" + elisions + r")\b)"
		_apostrophe_start_patterns[elisions] = _compile("apostrophe_start", source)
	return _apostrophe_start_patterns[elisions]


static func _compile(key: String, source: String) -> RegEx:
	var regex: RegEx = RegEx.create_from_string(source)
	if not regex.is_valid():
		push_error("Tokenizer pattern \"%s\" failed to compile: %s" % [key, source])
	return regex
