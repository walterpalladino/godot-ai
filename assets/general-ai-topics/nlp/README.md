# Natural Language Parser for Godot 4.5

## Project Structure

```
project_root/
├── scripts/
│   ├── nlp_parser.gd          # Main UI controller
│   └── syntax_parser.gd       # Parser class
├── scenes/
│   └── nlp_parser.tscn        # Main scene
└── data/
	└── lexicon.json           # Word categories database
```

## Setup Instructions

1. **Create Folders**: Create the following folders in your Godot project:
   - `scripts/`
   - `scenes/`
   - `data/`

2. **Save Files**:
   - Save `nlp_parser.gd` to `scripts/nlp_parser.gd`
   - Save `syntax_parser.gd` to `scripts/syntax_parser.gd`
   - Save `lexicon.json` to `data/lexicon.json`
   - Save `nlp_parser.tscn` to `scenes/nlp_parser.tscn`

3. **Set Main Scene**:
   - Open the project in Godot 4.5
   - Set `scenes/nlp_parser.tscn` as the main scene
   - Run the project

## Features

### Parser Capabilities

- **POS Tagging**: Identifies parts of speech for each word
- **Phrase Recognition**: Detects Noun Phrases (NP), Verb Phrases (VP), and Prepositional Phrases (PP)
- **Sentence Structure**: Validates S → NP VP pattern
- **Unknown Word Handling**: Marks unrecognized words but attempts to parse them based on position
- **Visual Parse Tree**: Displays hierarchical structure with color coding

### Grammar Rules Implemented

1. **S → NP VP** (Sentence structure)
2. **NP → (Det) (Adj)* N** (Noun phrase with optional determiner and adjectives)
3. **NP → PRP** (Pronoun as noun phrase)
4. **VP → V (NP) (PP)** (Verb phrase with optional object and prepositional phrase)
5. **PP → Prep NP** (Prepositional phrase)

### Example Sentences to Test

Valid sentences:
- `the cat ate the fish`
- `the fast cat ate the fish on the table`
- `i see the big dog`
- `she walks quickly`
- `the student reads a book in the library`

Invalid/Partial sentences:
- `cat the ate` (wrong word order)
- `the running` (incomplete)
- `quickly dog` (missing determiner/structure)

## Color Coding in Tree View

- **Blue**: Sentence (S) node
- **Purple**: Phrase nodes (NP, VP, PP)
- **White**: Recognized words
- **Red**: Unknown/unrecognized words

## Extending the Lexicon

To add more words, edit `data/lexicon.json` and add words to the appropriate arrays:
- `nouns`: Common and proper nouns
- `verbs`: Action and state verbs
- `adjectives`: Descriptive words
- `adverbs`: Manner, time, and place modifiers
- `determiners`: Articles and quantifiers
- `prepositions`: Spatial and temporal relations
- `pronouns`: Personal and demonstrative pronouns

## Technical Notes

- The parser uses recursive descent parsing
- Implements backtracking for alternative parse paths
- Handles partial parses when full sentence structure cannot be determined
- Case-insensitive word matching
- Automatically removes common punctuation marks
