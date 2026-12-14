# BSP 1C Atlas — скилл для 1С

Учит агента использовать библиотеку стандартных подсистем (БСП): проверяет версию, находит внедрённые подсистемы и публичный API вместо изобретения своих методов.

## Требования

- Агент, поддерживающий формат Agent Skills: `SKILL.md` с frontmatter. Например, OpenCode, Claude Code, Codex.
- [EDT MCP](https://github.com/DitriXNew/EDT-MCP) — плагин MCP-сервера для 1С:EDT, подключённый в агенте. HTTP-эндпоинт по умолчанию: `http://localhost:8765/mcp`.
- [1С:EDT](https://edt.1c.ru/), в котором конфигурация открыта как проект.

## Установка

Репозиторий и есть скилл: `SKILL.md` лежит в корне, авторизация не нужна, репозиторий публичный.

Скажите агенту: «Установи скилл из https://github.com/evsenkin/bsp-1c-atlas в каталог скиллов». Если агент ставит вручную, порядок такой:

1. Выбрать каталог скиллов: `.agents/skills/` в проекте или `~/.agents/skills/` глобально. Подходят также `.claude/skills/` и `.opencode/skills/` — пути по агентам ниже.
2. Создать родительский каталог. Без него `git clone` падает с ошибкой доступа Windows.
3. Клонировать репозиторий в `<каталог скиллов>/bsp-1c-atlas`.
4. Проверить, что `<каталог скиллов>/bsp-1c-atlas/SKILL.md` существует.

Windows, глобально:

```powershell
$dest = "$env:USERPROFILE\.agents\skills\bsp-1c-atlas"
New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
git clone https://github.com/evsenkin/bsp-1c-atlas.git $dest
Test-Path "$dest\SKILL.md"
```

Windows, в проект: замените `$dest` на `C:\path\to\project\.agents\skills\bsp-1c-atlas`.

macOS и Linux:

```bash
dest="$HOME/.agents/skills/bsp-1c-atlas"
mkdir -p "$(dirname "$dest")"
git clone https://github.com/evsenkin/bsp-1c-atlas.git "$dest"
test -f "$dest/SKILL.md" && echo OK
```

Если `git clone` уходит по SSH и падает на доступе, а git настроен на SSH для GitHub, ставьте из архива:

```powershell
$dest = "$env:USERPROFILE\.agents\skills\bsp-1c-atlas"
New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
Invoke-WebRequest https://github.com/evsenkin/bsp-1c-atlas/archive/refs/heads/main.zip -OutFile "$env:TEMP\bsp-atlas.zip"
Expand-Archive "$env:TEMP\bsp-atlas.zip" "$env:TEMP\bsp-atlas" -Force
Move-Item "$env:TEMP\bsp-atlas\bsp-1c-atlas-main" $dest -Force
Test-Path "$dest\SKILL.md"
```

```bash
dest="$HOME/.agents/skills/bsp-1c-atlas"
mkdir -p "$(dirname "$dest")"
curl -L https://github.com/evsenkin/bsp-1c-atlas/archive/refs/heads/main.zip -o /tmp/bsp-atlas.zip
unzip -q /tmp/bsp-atlas.zip -d /tmp/bsp-atlas
mv /tmp/bsp-atlas/bsp-1c-atlas-main "$dest"
test -f "$dest/SKILL.md" && echo OK
```

Каталог скиллов задаёт агент:

- Codex: `.agents/skills/` в проекте, `~/.agents/skills/` глобально. Старый `~/.codex/skills/` продолжает работать.
- OpenCode: `.opencode/skills/` в проекте, `~/.config/opencode/skills/` глобально, плюс совместимые `.agents/skills/` и `.claude/skills/`.
- Claude Code: `.claude/skills/` в проекте, `~/.claude/skills/` глобально.

Сверьтесь с документацией своего агента, если путь другой. `AGENTS.md`, `README.md` и `.gitignore` в каталоге скилла работе не мешают: агент читает `SKILL.md`.

## После установки

1. Кэш лежит в родительском каталоге EDT-проекта: `<родитель проекта>/.bsp/cache-<версия БСП>/`, например `.bsp/cache-3.1.2/`, чтобы не создавать `.bsp` в самом проекте. Скилл сам добавит `.bsp/` в `.gitignore` этого каталога, если правила там нет; можно добавить заранее.
2. Откройте проект в агенте и попросите задачу на 1С: «добавь печатную форму в документ», «разграничь права по ролям», «отправь счёт почтой». Скилл сработает сам и предложит подсистемы БСП вместо своего кода. В некоторых агентах его можно вызвать явно — по имени скилла, синтаксис смотрите в документации агента.

Скилл сам определит основную конфигурацию (для расширения — базовую), прочитает версию БСП и остановится, если её нет в перечне `2.1–3.2.1`. При первом запуске он соберёт кэш в каталог `.bsp/cache-<версия БСП>/`, например `.bsp/cache-3.1.2/`: подсистемы, модули, методы и поисковый индекс. При той же полной версии сбор заново не идёт, но проект и версия перечитываются через EDT.

Если вызвать скилл без задачи, он сначала проверит зависимости: доступность EDT MCP, наличие проекта в EDT и версию БСП. Если чего-то нет — явно скажет, что требуется, и остановится. Если всё на месте — покажет статус и спросит задачу.

Кэш полный: скилл собирает все подсистемы, модули и публичные методы библиотеки. Для каждого метода сохраняются `signature`, полный документирующий комментарий `comment` (назначение, параметры, возвращаемое значение) и `context`. Комментарии берутся через `get_symbol_info` — без чтения тел методов. Сборка выполняется при отсутствии кэша или смене полной версии БСП.

Состав кэша не зависит от задачи — задача влияет только на то, что из него выбирается.

## Поиск методов

Ищите по смыслу, имени, описанию, типам и контексту вызова. В кэше есть `search.json` — обратный индекс по словам из имён, сигнатур, комментариев, типов, модулей, подсистем и контекста. Индекс строит `scripts/build-index.ps1` детерминированно, по весам полей; агент его не пишет вручную. Синонимы («сравнить», «сопоставить», «найти различия») — в `references/search-synonyms.json`. Готовые связки «задача → подсистема» — в `references/task-index.md`. Результат показывается с сигнатурой, кратким комментарием и контекстом.

Если в EDT открыто несколько основных конфигураций, скилл покажет интерактивный выбор вариантами — через инструмент выбора, который есть в агенте. Расширения в выбор не попадают — они работают через основную конфигурацию.
