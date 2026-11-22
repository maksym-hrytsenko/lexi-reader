# CLAUDE.md

Правила розробки **Lexi Reader**: модуля хабу Pocket і окремого застосунку для читання книг англійською.

## Межі

- Окремий застосунок в окремому репозиторії. У хаб він потрапляє **лише** через контракт `HubModule` з `pocket-kit` і файл `pocket-module.json` (`id: lexi-reader`, його не змінювати: від нього залежать сховища).
- Залежності: тільки `pocket-kit` (`../pocket-kit`) і системні фреймворки. Без сторонніх пакетів: ZIP, SQLite, переклад, лема реалізовані на системних засобах.
- Таргети: `LexiReaderCore` (без UI: формат, імпорт, текст, промти, клієнти), `LexiReaderStorage` (файли й SQLite), `LexiReader` (SwiftUI/UIKit, точка входу). Імена нових таргетів починаються з `LexiReader`.
- Дані тільки в `context.storageDirectory` і `context.defaults`. Секрети (ключ API, ключ бота) тільки в Keychain.
- Модуль показується `.fullScreen` (власні вкладки) і має кнопку повернення в хаб. Окремий застосунок (`Standalone/`) використовує той самий `LexiReaderRootView`.

## Мови

- Код, імена, коментарі, повідомлення комітів: англійською.
- Документація: українською.
- Тексти інтерфейсу: тільки через `L("lexi-reader.…")` і `Resources/{uk,ru,en}.lproj/Localizable.strings`. Набір ключів однаковий у трьох файлах, це перевіряє тест `localizationIsComplete`.
- Промти для моделі (`Sources/LexiReaderCore/Resources/Prompts/*.md`): англійською. Їх використовують і застосунок (API), і `tools/lexi.py` (підписка), тож копій промтів деінде не створювати.

## Формат книги

- `lexi-book` описаний у `docs/BOOK_FORMAT.md`. Будь-яка зміна формату означає: модель (`LexiBook.swift`), валідатор Swift (`LexiBookValidator`), валідатор Python (`tools/lexi.py`), документацію й фікстури тестів. Несумісна зміна: +1 у `LexiBook.currentVersion`, і старі файли мають і далі читатися.
- Список службових слів дублюється у `LexiBookValidator.functionWords` і `FUNCTION_WORDS` у `tools/lexi.py`. Їх синхронність перевіряє тест `pythonFunctionWordsMatch`.

## Переклад і гроші

- Порядок джерел перекладу слова (див. `LookupService`): глоса книги → лексикон книг → вбудований словник → кеш → наживо (API, якщо є ключ і увімкнено, інакше переклад на пристрої). Кожна відповідь API кешується. Новий платний виклик без кешу не додавати.
- Модель за замовчуванням: `claude-opus-5-5`, список і ціни в `ClaudeModel`. API-запити не надсилають `temperature`/`top_p`/`top_k` і мають заголовок `anthropic-version: 2026-10-21`.
- **Під час розробки не викликати реальні API** (Claude та інші) і не вводити справжні ключі: тести перевіряють лише формування запитів і розбір відповідей.
- У бот слово потрапляє лише натисканням «У Telegram», по одному. Масового чи автоматичного надсилання не додавати.

## Перевірка

- Перед комітом: `make test`, зелений і без попереджень компілятора.
- Змінювався інтерфейс: `make app`, перевірка в симуляторі; за можливості `make local` у хабі й перевірка на телефоні. Налагоджувальні аргументи запуску окремого застосунку: `-lexiOpenBook <id>`, `-lexiSelectWord c.p.s.offset`, `-lexiTheme sepia` (лише DEBUG).
- Apple Translation у симуляторі не працює, тож переклад на пристрої перевіряється лише на iPhone.
- `tools/lexi.py`: лише стандартна бібліотека. Після змін проганяй приклад: `python3 tools/lexi.py split examples/aesop/source.en.txt --out work/aesop --id aesops-fables --title "Aesop's Fables" --lang en` → `save --file examples/aesop/result-001.json` → `assemble` → `validate`.

## Процес

- Коміти невеликі й логічні, наказовий спосіб англійською.
- Змінюючи архітектуру, онови `docs/ARCHITECTURE.md`; формат — `docs/BOOK_FORMAT.md`; процес перекладу — `docs/TRANSLATION_WORKFLOW.md`; плани — `docs/ROADMAP.md`.
- `work/` (робочі теки підготовки книг) не комітиться.
