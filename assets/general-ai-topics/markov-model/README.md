# Markov Model (Text Generation and Next-Word Prediction)

Word-level Markov chains for Godot 4, trained on plain text (the sample corpus is
*Alice's Adventures in Wonderland*). The model learns which words follow which
short sequences of words, then uses those statistics to:

- **generate** new text that mimics the style of the corpus, and
- **predict** the most likely next words after a given phrase.

Based on code generated with Claude, then fixed and modified.

## How it works

A Markov chain of **order N** treats the last N words as the current *state* and
assumes the next word depends only on that state.

Training slides a window of N words across the text and counts what comes next:

```
corpus (order 2):  the cat sat on the mat. the cat sat on the rug. the cat ate the fish.

state "the cat"  ->  sat x2, ate x1      P(sat) = 2/3, P(ate) = 1/3
state "on the"   ->  mat x1, rug x1      P(mat) = 1/2, P(rug) = 1/2
state "cat sat"  ->  on x1               P(on)  = 1
```

Seen as a table, rows are states, columns are the vocabulary, and each cell holds
P(next word | state). This is the **transition (prediction) matrix**. Real corpora
fill only a tiny fraction of it, so it is stored sparsely, as a dictionary of rows.

To generate text, the model picks a start state, samples a next word from that
state's row, shifts the window one word forward, and repeats.

A higher order gives more coherent output that copies longer pieces of the source
verbatim. A lower order gives more novel output that makes less sense.

## Folder structure

```
markov-model/
├── training/                       # Every .txt here is used for training
│   ├── alice_in_wonderland.txt
│   ├── alice_in_wonderland.rules.json  # Cleanup rules for that one file
│   └── ...                         # Six more books, each with its .rules.json
├── data/
│   ├── markov-model.json           # Model saved by the basic version
│   └── markov-model-predic.json    # Model saved by the prediction version (v2 format)
├── scenes/
│   ├── markov-model-test.tscn          # Runs the basic model
│   ├── mmp_main.tscn                   # Loads the saved prediction model and runs the demo
│   └── markov_model__predic-test.tscn  # Same script with retrain on: trains, saves, runs the demo
└── scripts/
    ├── markov-model.gd                 # class_name MarkovModel: basic version
    ├── markov_model_predic.gd          # class_name MarkovModelPredic: prediction version (RefCounted)
    ├── mmp_main.gd                     # Scene script: paths, settings, load or train, demo
    ├── markov_training.gd              # class_name MarkovTraining: reading, cleaning, tokenizing (static)
    └── markov_model_predic_test.gd     # Headless test suite
```

## The two implementations

### `MarkovModel` (`markov-model.gd`): basic version

The first, minimal version, kept for comparison.

- Splits the text on spaces and replaces `. , ; ! ?` with spaces. Newlines are
  not treated as separators, so some tokens contain them (`"and\nMorcar"`).
- Each state stores a flat list of next words, one entry per occurrence
  (`"the_cat": ["sat", "sat", "ate"]`). Picking a random element weights the
  choice by frequency automatically.
- State keys join words with `_`.
- Only the first state of the whole text is recorded as a start state.
- A seed phrase is matched on its **first** N words. If those words are not in
  the model, generation starts from a random state.

### `MarkovModelPredic` (`markov_model_predic.gd`): prediction version

A rewrite built around an explicit transition matrix, with a prediction API.
It is a plain `RefCounted` object: it has no exported properties, no
`_ready()`, and no knowledge of where files live. `mmp_main.gd` decides which
folder to train from and where the model is saved.

**Training and tokenization**

- `load_from_folder(path)` trains on every `.txt` file in a folder, in
  alphabetical order. Each file is a separate stream, so the model never learns
  a jump from the last words of one book to the first words of the next.
  `load_from_file(path)` trains on a single file.
- Text is cleaned in two stages (see [Cleaning the training text](#cleaning-the-training-text)).
  Reading, cleaning and tokenizing live in `MarkovTraining` (`markov_training.gd`):
  static functions that depend only on their arguments, so they can be used
  without a model, for example to inspect a new book before training on it.
- The tokenizer keeps letters, digits, and apostrophes and hyphens that sit
  inside a word (`don't`, `daisy-chain`).
- Sentence endings (`. ! ?`) become internal break markers. Each sentence is
  learned on its own: its first state is recorded as a start state, no
  transition crosses into the next sentence, and its last state learns the
  special next word `<END>`. That is how the model knows where sentences end.
  Sentences shorter than `order` words ("Yes." at order 2) are skipped.
- `fold_case` (optional) merges `The` and `the`. This gives fewer dead-end states,
  at the cost of losing capitalization in the output.
- State keys are joined with the Unicode unit separator (`\u001F`) rather than
  `_`, so a word that contains an underscore cannot be confused with two words.
- Rows store counts (`{ "sat": 2, "ate": 1 }`) plus a cached row total, so
  probabilities are computed on demand.

**Cleaning the training text**

*Stage 1, for each source file* (`MarkovTraining.read_training_file`, used by
`load_from_file` and `load_from_folder`):

1. Typographic Unicode becomes plain ASCII: `‘ ’` → `'`, `“ ” « »` → `"`,
   `— –` → `--`, `…` → `...`. Byte order marks, soft hyphens and no-break
   spaces are removed, and Windows line endings become `\n`.
2. Project Gutenberg licence text is cut: only what lies between
   `*** START OF THE PROJECT GUTENBERG EBOOK … ***` and `*** END OF …` is kept.
3. If `<name>.rules.json` exists next to `<name>.txt`, its rules run in order.
   This is where anything that only one book needs goes: title pages, chapter
   headings, separators, editor's notes.

   ```json
   {
   	"replace": [
   		{ "note": "optional comment", "pattern": "(?m)^[ \\t]*THE END[ \\t]*$", "with": "" }
   	]
   }
   ```

   `pattern` is a PCRE regular expression (Godot `RegEx`). `with` defaults to
   `""` and can use `$1` or `${name}` groups. `note` is ignored by the code.
   The rules run after step 1, so write them with plain `'`, `"` and `--`,
   not curly quotes or real dashes.

   What the current rules files remove:

   | Book | Removed |
   |---|---|
   | Alice in Wonderland | Title block, chapter headings and titles, `*` rows, `[later editions…` labels, `THE END` |
   | Peter Pan | Title, edition note, contents, chapter headings and titles, `THE END` |
   | Pride and Prejudice | Publisher pages, dedication, George Saintsbury's preface, list of illustrations, `[Illustration: …]` blocks, chapter headings, `/* RIGHT` letter markers, printer's imprint |
   | The Adventures of Sherlock Holmes | Title, contents, story headings, section numbers inside stories |
   | The Wind in the Willows | Title, contents, chapter numbers and titles |
   | The Wonderful Wizard of Oz | Title, dedication, contents, Baum's introduction, chapter headings and titles |
   | Treasure Island | Title, dedication, opening poem, contents with page numbers, part headings, chapter numbers and titles |

   Numbers inside the stories (dates, sums of money, house numbers) are kept.
   Introductions and prefaces are removed because they are not part of the
   story, and Pride and Prejudice's preface is by another author.

*Stage 2, general rules* (`MarkovTraining.tokenize`). These also apply to seed phrases, so
a seed is split exactly like the training text:

| Rule | Example |
|---|---|
| Rejoin a word hyphenated across a line break | `WAISTCOAT-`⏎`POCKET` → `WAISTCOAT-POCKET` |
| A dash (`--`, or em/en dash) separates words | `think--but` → `think but` |
| Remove backticks and double quotes | `` `and `` → `and` |
| An apostrophe at the end of a word is a closing quote | `ME'` → `ME` |
| An apostrophe at the start of a word is an opening quote, unless the word is in `keep_elisions` (default `em`, `tis`, `twas`) | `'odd'` → `odd`, `'em` stays |
| Remove a hyphen that is not between two letters or digits | `well- made` → `well made` |
| `.` `!` `?` between digits are not a sentence end | `3.0` → `3 0`, no sentence break |
| The `.` of a title in `MarkovTraining.ABBREVIATIONS` (`Mr`, `Mrs`, `Dr`, `St`, …) is not a sentence end | `Mr. Darcy` → `Mr Darcy` |
| `No.` before a number is not a sentence end (`No.` alone still is) | `No. 27` → `No 27` |
| A single-capital initial followed by a capital is not a sentence end (`I` excluded, so `said I.` still ends one) | `J. M. Barrie` → `J M Barrie` |

**Prediction**

| Method | Returns |
|---|---|
| `predict(state_key)` | The full normalized row: `{ token: probability }` |
| `predict_top(state_key, k)` | Top-k ranked `[{token, count, probability}]` |
| `predict_from_text(text, k)` | The same, using the **last** N words of `text` |
| `predict_best_effort(text, k)` | Falls back to shorter contexts when the exact state is unknown (see below) |
| `transition_probability(state_key, token)` | A single cell: P(token \| state) |
| `state_key_from_text(text)` | The internal key for the last N words, or `""` if the text is too short |

**Back-off.** When the exact N-word state never appeared in the corpus,
`predict_best_effort` tries the last N-1 words, then N-2, and so on. It merges
the rows of every state that ends with that shorter context. The result reports
which context was used (`context`, `context_size`) and whether the match was
`exact`. For example, `"purple cat"` is unknown at order 2, so it backs off to
`"cat"` and predicts `sat, ate`.

**Generation and sampling**

- `generate_sentence(seed_text, max_words, temp)` produces one sentence: from
  the seed's state if the model knows it, otherwise from a random sentence
  start, until the model picks `<END>` (or `max_words` is reached).
- `generate_text(max_words, seed_text, temp)` chains whole sentences, each
  ending with `.`, until about `max_words` words. A sentence cut off by the
  word limit gets no `.`.
- `<END>` also appears in predictions, shown as `(end of sentence)` by
  `format_predictions()`.
- `temperature` controls the randomness of sampling:
  - `0.0`: greedy, always the most frequent next word
  - `1.0`: sample from the observed frequencies
  - `> 1.0`: flatter distribution, more surprising output
- `set_seed(value)` makes generation reproducible; `0` randomises it.

**Inspection and diagnostics**

- `get_stats()` returns the order, number of states, start states, vocabulary
  size, total observations, average branching factor, matrix density, and
  average entropy per row in bits. `sentences` counts the sentences learned.
- `build_probability_matrix(max_cells)` builds the dense states × vocabulary
  matrix (with a size limit). `matrix_to_csv()` dumps it as CSV, which is useful
  for small corpora.
- `debug_report(seed_text)` explains why a seed does or does not produce
  predictions: how it was tokenized, which key was looked up, whether that key
  was found, and what the back-off gives.

**Persistence**

- `save_model(path)` writes JSON in format version 2 (count dictionaries),
  including `order`, `fold_case` and `keep_elisions`, so a loaded model splits
  seed phrases the same way it was trained.
- `load_model(path)` reads version 2 and also migrates files written by
  `MarkovModel` (underscore-joined keys, list-valued rows).

## Usage

### From the scenes

Both prediction scenes use `mmp_main.gd`:

- `mmp_main.tscn` loads `data/markov-model-predic.json` and runs the demo.
  If the file does not exist yet, it trains from `training/` and saves first.
- `markov_model__predic-test.tscn` has `retrain` on: it always trains from
  `training/`, overwrites the saved model, then runs the demo.

Exported properties of `mmp_main.gd`:

| Property | Meaning |
|---|---|
| `training_folder_path` | Folder whose `.txt` files are used for training (default `training/`) |
| `model_path`, `model_file_name` | Where the model is saved and loaded (default `data/markov-model-predic.json`) |
| `retrain` | Train and overwrite the saved model even if it exists |
| `order`, `fold_case`, `keep_elisions` | Training settings. A loaded model keeps the values it was saved with. |
| `temperature`, `random_seed` | Generation settings, applied to loaded and trained models |
| `demo_seed_text`, `demo_length` | Seed phrase for the demo's debug report and predictions, and length of the generated passage |

The basic scene still trains on one file (`trainer_file_path`, now
`training/alice_in_wonderland.txt`) and saves to `data/markov-model.json`.

### Adding a training file

1. Copy the `.txt` file into `training/`. Plain-text Project Gutenberg
   downloads work as they are: the encoding and licence are handled.
2. Train once and look at the start of the tokens and the vocabulary for
   anything that is not story text: tables of contents, chapter headings,
   `[Illustration]` tags, page numbers.
3. Add `<name>.rules.json` with a rule for each of those. Use
   `alice_in_wonderland.rules.json` as the example.
4. If the problem is in ordinary punctuation and would affect any book, add a
   general rule in `MarkovTraining.normalize_punctuation()` and a case in
   `_test_tokenizer_rules()` instead.

Run a scene and read the results in the Output panel. The demo prints the
model's stats, the top predictions for the state with the most
continuations, a generated passage, and a debug report and top predictions
for `demo_seed_text`.

### From code

```gdscript
var markov := MarkovModelPredic.new()
markov.order = 2
markov.fold_case = true
markov.set_seed(1234)
markov.load_from_folder("res://assets/general-ai-topics/markov-model/training")
# or a single file:
# markov.load_from_file("res://assets/general-ai-topics/markov-model/training/alice_in_wonderland.txt")

print(markov.format_predictions(markov.predict_from_text("the white", 5)))
print(markov.predict_best_effort("a very odd rabbit", 3))
print(markov.generate_text(50, "Alice was"))
print(markov.get_stats())
```

### Running the tests

The test script extends `SceneTree`, so it runs headless from the project root:

```sh
godot --headless --path . --script res://assets/general-ai-topics/markov-model/scripts/markov_model_predic_test.gd
```

It uses a tiny corpus (`The cat sat on the mat. The cat sat on the rug. The cat ate the fish.`)
where every expected number can be checked by hand. It covers model shape,
row probabilities, sampling, back-off, the dense matrix, save/load,
migration of old model files, every general tokenizer rule, Gutenberg and
encoding cleanup, and folder training (rules files, no transitions across
files). Folder training uses temporary files in `user://`, not `training/`.

## Known issues

- **Models saved before sentence ends were added** have no `<END>`:
  generation then stops only at the word limit and adds no full stops, and
  `get_stats()` reports `sentences: 0`. Retrain (the `markov_model__predic-test`
  scene, or `retrain` on in `mmp_main`) to fix this.
- **Long generated sentences.** At order 2 the model only sees two words, so a
  sentence ends when those two words often ended one in the books. Generated
  sentences are often longer and wander more than the originals.
- **Exported builds.** `.txt` and `.json` files are not included when the
  project is exported unless the export preset's resource filter includes
  `*.txt, *.json`.
- **The saved JSON is not strict JSON.** State keys contain the raw `\u001F`
  separator. Godot reads the file back, but strict parsers such as Python's
  `json` module reject it.
- **The basic version's seed lookup.** `MarkovModel` matches a seed on its first
  N words and does not clean the seed's punctuation, so a seed such as
  `"Do Alice drink tea?"` almost never matches and generation starts from a
  random state.
