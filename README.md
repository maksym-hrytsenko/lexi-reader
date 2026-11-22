# Margin

Застосунок для [Pocket](https://github.com/maksym-hrytsenko/pocket), мого особистого iPhone-хабу.
Окремо не встановлюється: хаб підтягує цей репозиторій і вбудовує його через контракт `HubModule`.

## Структура

| Шлях | Що там |
| --- | --- |
| `pocket-module.json` | Ідентифікатор, Swift-модуль, точка входу, системні дозволи — читає хаб під час збірки |
| `Sources/Margin/MarginModule.swift` | Точка входу: назва, іконка, налаштування, перший екран |
| `Sources/Margin/Resources/*.lproj` | Тексти інтерфейсу uk / ru / en |
| `Tests/MarginTests` | Тести (`make test`, iOS Simulator) |

## Розробка

1. Тримай [`pocket-kit`](https://github.com/maksym-hrytsenko/pocket-kit) поруч: `../pocket-kit` (пакет посилається на нього відносним шляхом).
2. Тести: `make test` (iOS Simulator; назву симулятора можна змінити: `make test SIM="iPhone 16"`), екрани — через `#Preview` у Xcode (`open Package.swift`).
3. На телефоні: у теці хабу `make local` — збере хаб із робочої копії цього репозиторію.
4. Готове — коміт і `git push`. Щотижневий `make weekly` у хабі забере версію з гілки `main`.
