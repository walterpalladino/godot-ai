extends Control

# scripts/nlp_parser.gd

@onready var input_text: LineEdit = $VBoxContainer/InputContainer/InputText
@onready var parse_button: Button = $VBoxContainer/InputContainer/ParseButton
@onready var result_tree: Tree = $VBoxContainer/ResultTree
@onready var status_label: Label = $VBoxContainer/StatusLabel

var parser: SyntaxParser

func _ready() -> void:
	parser = SyntaxParser.new()
	var load_result = parser.load_lexicon("res://assets/general-ai-topics/nlp/data/lexicon.json")
	
	if load_result:
		status_label.text = "Lexicon loaded successfully"
		status_label.add_theme_color_override("font_color", Color.GREEN)
	else:
		status_label.text = "Error loading lexicon"
		status_label.add_theme_color_override("font_color", Color.RED)
	
	parse_button.pressed.connect(_on_parse_button_pressed)
	
	# Setup tree
	result_tree.set_column_title(0, "Syntax Tree")
	result_tree.set_column_titles_visible(true)
	result_tree.hide_root = true

func _on_parse_button_pressed() -> void:
	var sentence = input_text.text.strip_edges()
	
	if sentence.is_empty():
		status_label.text = "Please enter a sentence"
		status_label.add_theme_color_override("font_color", Color.ORANGE)
		return
	
	var parse_tree = parser.parse_sentence(sentence)
	display_parse_tree(parse_tree)
	
	if parse_tree.valid:
		status_label.text = "✓ Valid sentence structure"
		status_label.add_theme_color_override("font_color", Color.GREEN)
	else:
		status_label.text = "✗ Invalid or incomplete sentence structure"
		status_label.add_theme_color_override("font_color", Color.ORANGE_RED)

func display_parse_tree(parse_tree: Dictionary) -> void:
	result_tree.clear()
	var root = result_tree.create_item()
	
	if parse_tree.has("tree"):
		build_tree_recursive(root, parse_tree.tree)
	else:
		var error_item = result_tree.create_item(root)
		error_item.set_text(0, "Parse failed")

func build_tree_recursive(parent: TreeItem, node: Dictionary) -> void:
	var item = result_tree.create_item(parent)
	
	if node.has("type"):
		var display_text = "[" + node.type + "]"
		
		if node.has("word"):
			display_text += " \"" + node.word + "\""
			if node.has("pos"):
				display_text += " (" + node.pos + ")"
			if node.has("recognized") and not node.recognized:
				display_text += " [UNKNOWN]"
		
		item.set_text(0, display_text)
		
		# Color coding
		if node.has("recognized") and not node.recognized:
			item.set_custom_color(0, Color.RED)
		elif node.type == "S":
			item.set_custom_color(0, Color.DODGER_BLUE)
		elif node.type in ["NP", "VP", "PP"]:
			item.set_custom_color(0, Color.MEDIUM_PURPLE)
		else:
			item.set_custom_color(0, Color.WHITE)
	
	if node.has("children"):
		for child in node.children:
			build_tree_recursive(item, child)
