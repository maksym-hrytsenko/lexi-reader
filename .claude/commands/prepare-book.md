---
description: Prepare a book for Lexi Reader (translate/adapt to a CEFR level, uk/ru translations, glosses, lexicon) and build a .lexibook
argument-hint: <path to book> <A2|B1|B2|C1|original> [--lang uk|ru|en] [--title "…"]
---

Prepare the book for Lexi Reader: $ARGUMENTS

You do the language work yourself (this runs on the user's subscription; never call any API). `tools/lexi.py` cuts the book, builds the prompts, checks every answer and assembles the book. Follow docs/TRANSLATION_WORKFLOW.md and docs/BOOK_FORMAT.md.

1. Split, unless `work/<slug>/source.json` already exists for this book (then resume):
   `python3 tools/lexi.py split <path> [--lang …] [--title …]` and note the work directory it prints.
2. Read the instructions once: `python3 tools/lexi.py system --level <LEVEL> --dir <workdir>`. Follow them exactly for every chunk.
3. Loop until `status` says all chunks are done:
   - `python3 tools/lexi.py prompt <workdir> --level <LEVEL>` prints the next chunk (with the known lexicon keys).
   - Write your answer (one JSON object, exactly the requested shape) to `<workdir>/answers/<LEVEL>/<chunk>.json` with the Write tool.
   - `python3 tools/lexi.py save <workdir> --level <LEVEL> --file <that file>`. If it reports problems, fix the answer file and save again. Never use `--force`.
   - Every ~10 chunks report progress in one short line (`status`).
4. `python3 tools/lexi.py assemble <workdir> --level <LEVEL> --model <your model id>` and fix any reported problem in the chunk results.
5. Tell the user the path of the .lexibook and how to import it (AirDrop / Files → Lexi Reader, or + in the library).

Quality rules: keep the whole story (simplify language, never content), keep every paragraph id, natural Ukrainian and Russian, gloss every non-function word with its translation in this very sentence, phrasal verbs and idioms as one gloss. If the session runs out, the next run resumes from the first chunk without a result.
