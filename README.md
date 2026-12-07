<p align="center"><img src="branding/logo.png" alt="Lexi Reader" width="520"></p>

# Lexi Reader

iOS reader for English books. Tap a word to see what it means **in that sentence**, in Ukrainian or Russian. Runs on its own or as a module of the [Pocket](https://github.com/maksym-hrytsenko/pocket) hub.

[Українська версія](README.uk.md)

## Features

- **Word card:** translation in context, general translation, lemma, part of speech, CEFR level and pronunciation. Prepared books carry this data in the file, so it works offline.
- **Sentence translation** with a long press; the page itself stays in English.
- **Reading levels:** one book can hold the original and A2, B1, B2 and C1 versions.
- **Formats:** EPUB, FB2, TXT, Markdown, HTML, PDF with a text layer, and the app's own `.lexibook`.
- **Saved words:** CSV and JSON export, or one tap to send a word with its sentence to the [English Telegram bot](https://github.com/maksym-hrytsenko/english-telegram-bot-v2). Words wait in a queue while offline.
- **Reader:** fonts, spacing, themes, contents, search, bookmarks and progress.

## How AI is used

| Where | What happens |
|---|---|
| Book preparation on a Mac | `tools/lexi.py` splits the book into chunks. Claude Code translates or adapts them to a CEFR level and adds sentence translations and word meanings. The script then validates and assembles the `.lexibook` file |
| Books without preparation | The built-in dictionary and on-device translation work for free; with an API key, Claude translates words in context and the answers are cached |
| Preparation inside the app | Optional, through the Claude API |

Most of the AI work happens once, before reading, so a prepared book needs no network or API calls.

## Tech stack

Swift, SwiftUI, SQLite, Claude API (own client over URLSession), Swift Testing, Python for book preparation.

## Structure

| Path | Contents |
|---|---|
| `Sources/LexiReaderCore` | Book format, import, text analysis, prompts, Claude and bot clients, dictionary |
| `Sources/LexiReaderStorage` | Library, bookmarks, saved words, translation cache |
| `Sources/LexiReader` | Screens, services, module entry point |
| `Standalone/` | Standalone app around the same module |
| `tools/lexi.py` | Book preparation, standard library only |
| `examples/` | Prepared sample books with intermediate files |

## Run it

Requires Xcode, `xcodegen` and [`pocket-kit`](https://github.com/maksym-hrytsenko/pocket-kit) in `../pocket-kit`.

```bash
make test      # tests on the iOS Simulator
make app       # standalone app in the simulator
make device    # standalone app on an iPhone
```

Documentation (in Ukrainian): [architecture](docs/ARCHITECTURE.md), [book format](docs/BOOK_FORMAT.md), [translation workflow](docs/TRANSLATION_WORKFLOW.md), [API cost](docs/API_COST.md), [bot integration](docs/BOT_INTEGRATION.md).
