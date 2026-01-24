extends RefCounted

# scripts/syntax_parser.gd

class_name SyntaxParser

var lexicon: Dictionary = {
	"nouns": [],
	"verbs": [],
	"adjectives": [],
	"adverbs": [],
	"determiners": [],
	"prepositions": [],
	"pronouns": []
}

var tokens: Array = []
var current_pos: int = 0

func load_lexicon(file_path: String) -> bool:
	if not FileAccess.file_exists(file_path):
		push_error("Lexicon file not found: " + file_path)
		return false
	
	var file = FileAccess.open(file_path, FileAccess.READ)
	if file == null:
		push_error("Failed to open lexicon file")
		return false
	
	var json_string = file.get_as_text()
	file.close()
	
	var json = JSON.new()
	var parse_result = json.parse(json_string)
	
	if parse_result != OK:
		push_error("Failed to parse JSON lexicon")
		return false
	
	lexicon = json.data
	return true

func tokenize(sentence: String) -> Array:
	var words = sentence.split(" ", false)
	var result = []
	
	for w in words:
		# Remove punctuation from end
		var clean_word = w.strip_edges().to_lower()
		clean_word = clean_word.trim_suffix(".").trim_suffix(",").trim_suffix("!").trim_suffix("?")
		
		if not clean_word.is_empty():
			result.append(clean_word)
	
	return result

func get_pos_tag(word: String) -> String:
	if word in lexicon.determiners:
		return "DT"
	elif word in lexicon.pronouns:
		return "PRP"
	elif word in lexicon.nouns:
		return "NN"
	elif word in lexicon.verbs:
		return "VB"
	elif word in lexicon.adjectives:
		return "JJ"
	elif word in lexicon.adverbs:
		return "RB"
	elif word in lexicon.prepositions:
		return "IN"
	else:
		return "UNKNOWN"

func parse_sentence(sentence: String) -> Dictionary:
	tokens = tokenize(sentence)
	current_pos = 0
	
	if tokens.is_empty():
		return {"valid": false, "tree": {}}
	
	var parse_tree = parse_s()
	
	if not parse_tree.is_empty() and current_pos >= tokens.size():
		return {"valid": true, "tree": parse_tree}
	else:
		# Try to build partial tree anyway
		current_pos = 0
		var partial_tree = build_partial_tree()
		return {"valid": false, "tree": partial_tree}

func parse_s() -> Dictionary:
	# S → NP VP
	var saved_pos = current_pos
	var noun_phrase = parse_np()
	
	if not noun_phrase.is_empty():
		var verb_phrase = parse_vp()
		
		if not verb_phrase.is_empty():
			return {
				"type": "S",
				"children": [noun_phrase, verb_phrase]
			}
	
	current_pos = saved_pos
	return {}

func parse_np() -> Dictionary:
	# NP → (Det) (Adj)* N
	# NP → PRP (pronoun)
	var children = []
	var saved_pos = current_pos
	
	# Check for pronoun
	if current_pos < tokens.size():
		var word = tokens[current_pos]
		var pos = get_pos_tag(word)
		
		if pos == "PRP":
			current_pos += 1
			return {
				"type": "NP",
				"children": [{
					"type": "PRP",
					"word": word,
					"pos": pos,
					"recognized": true
				}]
			}
	
	# Optional determiner
	if current_pos < tokens.size():
		var word = tokens[current_pos]
		var pos = get_pos_tag(word)
		
		if pos == "DT":
			children.append({
				"type": "DT",
				"word": word,
				"pos": pos,
				"recognized": true
			})
			current_pos += 1
	
	# Optional adjectives
	while current_pos < tokens.size():
		var word = tokens[current_pos]
		var pos = get_pos_tag(word)
		
		if pos == "JJ":
			children.append({
				"type": "JJ",
				"word": word,
				"pos": pos,
				"recognized": true
			})
			current_pos += 1
		else:
			break
	
	# Required noun
	if current_pos < tokens.size():
		var word = tokens[current_pos]
		var pos = get_pos_tag(word)
		
		if pos == "NN" or pos == "UNKNOWN":
			children.append({
				"type": "NN",
				"word": word,
				"pos": pos,
				"recognized": pos != "UNKNOWN"
			})
			current_pos += 1
			
			return {
				"type": "NP",
				"children": children
			}
	
	current_pos = saved_pos
	return {}

func parse_vp() -> Dictionary:
	# VP → V (NP) (PP)
	var children = []
	var saved_pos = current_pos
	
	# Required verb
	if current_pos < tokens.size():
		var word = tokens[current_pos]
		var pos = get_pos_tag(word)
		
		if pos == "VB" or pos == "UNKNOWN":
			children.append({
				"type": "VB",
				"word": word,
				"pos": pos,
				"recognized": pos != "UNKNOWN"
			})
			current_pos += 1
			
			# Optional NP
			var noun_phrase = parse_np()
			if not noun_phrase.is_empty():
				children.append(noun_phrase)
			
			# Optional PP
			var prep_phrase = parse_pp()
			if not prep_phrase.is_empty():
				children.append(prep_phrase)
			
			return {
				"type": "VP",
				"children": children
			}
	
	current_pos = saved_pos
	return {}

func parse_pp() -> Dictionary:
	# PP → Prep NP
	var saved_pos = current_pos
	
	if current_pos < tokens.size():
		var word = tokens[current_pos]
		var pos = get_pos_tag(word)
		
		if pos == "IN":
			current_pos += 1
			var noun_phrase = parse_np()
			
			if not noun_phrase.is_empty():
				return {
					"type": "PP",
					"children": [
						{
							"type": "IN",
							"word": word,
							"pos": pos,
							"recognized": true
						},
						noun_phrase
					]
				}
	
	current_pos = saved_pos
	return {}

func build_partial_tree() -> Dictionary:
	# Build a tree from whatever we can parse
	var children = []
	
	while current_pos < tokens.size():
		var word = tokens[current_pos]
		var pos = get_pos_tag(word)
		
		children.append({
			"type": pos,
			"word": word,
			"pos": pos,
			"recognized": pos != "UNKNOWN"
		})
		current_pos += 1
	
	return {
		"type": "PARTIAL",
		"children": children
	}
