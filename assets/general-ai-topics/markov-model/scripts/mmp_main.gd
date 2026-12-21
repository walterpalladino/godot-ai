extends Node

## Runs MarkovModelPredic from a scene: loads the saved model (or trains one
## from the training folder and saves it), then prints a short demo.
##
##   retrain off, model file present -> load it
##   retrain on, or model file missing -> train from `training_folder_path`,
##                                        then save to `model_path`
##
## The model class itself knows nothing about these paths.

## Every .txt file in this folder is used when training.
@export_dir var training_folder_path: String = "res://assets/general-ai-topics/markov-model/training"
## Folder holding the saved model file.
@export_dir var model_path: String = "res://assets/general-ai-topics/markov-model/data"
## Name of the saved model file inside `model_path`.
@export var model_file_name: String = "markov-model-predic.json"
## Train from the folder and overwrite the saved model, even if it exists.
@export var retrain: bool = false

@export_group("Training settings")
## How many previous words make up one state. Only used when training:
## a loaded model keeps the order it was saved with.
@export_range(1, 8) var order: int = 2
## Merge "The" and "the". Only used when training; saved with the model.
@export var fold_case: bool = false
## Words that keep a leading apostrophe ('em, 'tis). Only used when training;
## saved with the model.
@export var keep_elisions: PackedStringArray = PackedStringArray(["em", "tis", "twas"])

@export_group("Generation settings")
## 0.0 = greedy, 1.0 = observed frequencies, > 1.0 = more surprising.
@export_range(0.0, 2.0, 0.05) var temperature: float = 1.0
## 0 = different output on every run. Any other value repeats it.
@export var random_seed: int = 0
## Phrase used in the demo for the debug report and top predictions.
@export var demo_seed_text: String = "Alice said to"
## Words in the generated passage.
@export_range(10, 500) var demo_length: int = 60

var model: MarkovModelPredic


func _ready() -> void:
	model = MarkovModelPredic.new()
	var model_file: String = model_path.path_join(model_file_name)

	var ready_to_use: bool
	if retrain or not FileAccess.file_exists(model_file):
		ready_to_use = _train_and_save(model_file)
	else:
		ready_to_use = _load(model_file)
	if not ready_to_use:
		return

	model.temperature = temperature
	model.set_seed(random_seed)
	_demo()


func _train_and_save(model_file: String) -> bool:
	if training_folder_path.is_empty():
		push_error("No saved model at %s and no training_folder_path to train from." % model_file)
		return false

	print("Training from folder: ", training_folder_path)
	model.order = order
	model.fold_case = fold_case
	model.keep_elisions = keep_elisions
	if not model.load_from_folder(training_folder_path):
		push_error("Failed to train from folder: " + training_folder_path)
		return false
	print("Markov model built successfully!")

	if model_path.is_empty():
		push_warning("model_path is empty: the trained model was not saved.")
	elif model.save_model(model_file):
		print("Model saved to ", model_file)
	return true


func _load(model_file: String) -> bool:
	print("Loading model: ", model_file)
	if not model.load_model(model_file):
		push_error("Failed to load model: " + model_file)
		return false
	print("Markov model loaded successfully!")
	return true


func _demo() -> void:
	print(model.get_stats())

	# Pick a seed that actually exists in the model. A hardcoded phrase will
	# usually miss, and a miss looks identical to a broken model.
	var seed_state: String = model.busiest_state()
	print("\nSeed state: \"%s\"" % model.describe_state(seed_state))
	print(model.format_predictions(model.predict_top(seed_state, 5)))
	print("\nGenerated: ", model.generate_text(demo_length, model.describe_state(seed_state)))

	print("\nWhole sentences:")
	for i: int in 3:
		print("  * ", model.generate_sentence("", demo_length), ".")

	print(model.debug_report(demo_seed_text))
	print("Top predictions after \"%s\":" % demo_seed_text)
	print(model.format_predictions(model.predict_from_text(demo_seed_text, 5)))
