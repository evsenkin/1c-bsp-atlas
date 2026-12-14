#requires -Version 5.1
<#
.SYNOPSIS
    Строит search.json по собранному кэшу БСП.

.DESCRIPTION
    Читает каталог кэша (<корень кэша>/.bsp/cache-<bspVersionBase>/), где index.json,
    subsystems/*.json и modules/*.json уже заполнены через EDT MCP, и строит
    обратный индекс search.json. Токенизация детерминированная: результат одного
    и того же кэша совпадает побайтно.

    Вес токена = максимум по полям, а не сумма: первое слово имени 6,
    остальные слова имени 5, сигнатура и параметры 3, типы 3, комментарий 2,
    модуль и подсистема 2, контекст 1. Рядом с токенами скрипт пишет df,
    documents и lengths: поиск считает IDF и делит вес на sqrt(длины имени),
    чтобы частые слова и длинные имена не перевешивали точные.

.PARAMETER CachePath
    Каталог кэша <корень кэша>/.bsp/cache-<bspVersionBase>/, где корень кэша —
    родитель каталога EDT-проекта. Обязателен: скрипт запускается из корня скилла,
    рядом со скиллом кэша нет.

.PARAMETER PrefixLength
    Длина префикса токена. Должна совпадать с references/search-synonyms.json.

#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$CachePath,
    [int]$PrefixLength = 5
)

$ErrorActionPreference = 'Stop'

$weights = @{
    NameFirst = 6
    Name      = 5
    Signature = 3
    Type      = 3
    Comment   = 2
    Module    = 2
    Subsystem = 2
    Context   = 1
}

$problems = New-Object System.Collections.Generic.List[string]

function Resolve-CachePath([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) {
        Write-Host "Ошибка: каталог кэша не найден: $path"
        exit 1
    }
    return (Resolve-Path -LiteralPath $path).Path
}

function Read-Json([string]$path) {
    try {
        $raw = Get-Content -LiteralPath $path -Raw -Encoding UTF8
        return $raw | ConvertFrom-Json
    } catch {
        Write-Host "Ошибка: не читается JSON: $path"
        exit 1
    }
}

function Split-Words([string]$text) {
    if ([string]::IsNullOrWhiteSpace($text)) { return @() }
    # Между строчной и прописной начинается новое слово: АвторизованныйПользователь.
    $spaced = [regex]::Replace($text, '(?<=\p{Ll})(?=\p{Lu})', ' ')
    return @($spaced.ToLowerInvariant().Replace([char]0x0451, [char]0x0435) -split '[^\p{L}\p{N}]+' | Where-Object { $_.Length -gt 0 })
}

function Get-Prefix([string]$word) {
    if ($word.Length -le $PrefixLength) { return $word }
    return $word.Substring(0, $PrefixLength)
}

function Add-Postings($target, [string]$text, [int]$weight, [string]$id) {
    foreach ($word in Split-Words $text) {
        $prefix = Get-Prefix $word
        $current = 0
        if ($target.ContainsKey($prefix)) {
            $current = $target[$prefix].Weight
        }
        if ($weight -gt $current) {
            $target[$prefix] = [pscustomobject]@{ Weight = $weight; Id = $id }
        }
    }
}

function Clean-Text([string]$text) {
    if ([string]::IsNullOrWhiteSpace($text)) { return '' }
    # get_symbol_info отдаёт markdown-ссылки двух видов:
    #   [Тип](v8help:/...)
    #   [\[Параметр\]](^/param0)
    # Плюс экранирование \[ \] \< \>. Всё это в тексте не нужно.
    $t = $text
    $t = [regex]::Replace($t, '\[\\\[([^\]]*?)\\\]\]\([^)]*\)', '$1')
    $t = [regex]::Replace($t, '\[([^\]]*)\]\([^)]*\)', '$1')
    $t = [regex]::Replace($t, '\(\^/param\d+\)', '')
    $t = [regex]::Replace($t, 'v8help:\S+', '')
    $t = $t.Replace('\[', '[').Replace('\]', ']').Replace('\<', '<').Replace('\>', '>')
    return $t
}

function Get-TypeTokens([string]$signature) {
    if ([string]::IsNullOrWhiteSpace($signature)) { return '' }
    # Типы стоят в угловых скобках: <Тип1 | СправочникСсылка.Тип2>.
    $types = New-Object System.Collections.Generic.List[string]
    foreach ($m in [regex]::Matches($signature, '<([^>]+)>')) {
        foreach ($part in ($m.Groups[1].Value -split '\|')) {
            $name = $part.Trim()
            if (-not $name) { continue }
            $dot = $name.LastIndexOf('.')
            if ($dot -ge 0) { $name = $name.Substring($dot + 1) }
            $types.Add($name)
        }
    }
    return ($types -join ' ')
}

function ConvertTo-JsonString([string]$value) {
    return $value.Replace('\', '\\').Replace('"', '\"')
}

function Write-Utf8NoBom([string]$path, [string]$text) {
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($path, $text, $enc)
}

$cache = Resolve-CachePath $CachePath
$indexPath = Join-Path $cache 'index.json'
if (-not (Test-Path -LiteralPath $indexPath)) { Write-Host "Ошибка: нет index.json в $cache"; exit 1 }
$index = Read-Json $indexPath

# Непустой errors означает неполный кэш: сборка неполного индекса запрещена.
foreach ($err in @($index.errors)) {
    if ($null -eq $err) { continue }
    $fqn = if ($err.fqn) { [string]$err.fqn } else { '?' }
    $message = if ($err.error) { [string]$err.error } else { 'ошибка без описания' }
    $problems.Add("index.json errors: $fqn — $message")
}

# Длина префикса должна совпадать с синонимами, иначе расширение запросов промахнётся.
$synonymsPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'references/search-synonyms.json'
if (Test-Path -LiteralPath $synonymsPath) {
    $synonyms = Read-Json $synonymsPath
    if ($null -ne $synonyms.prefixLength -and [int]$synonyms.prefixLength -ne $PrefixLength) {
        $problems.Add("PrefixLength=$PrefixLength, а в references/search-synonyms.json prefixLength=$($synonyms.prefixLength)")
    }
}

$subsystemsDir = Join-Path $cache 'subsystems'
$modulesDir = Join-Path $cache 'modules'
foreach ($dir in @($subsystemsDir, $modulesDir)) {
    if (-not (Test-Path -LiteralPath $dir)) { Write-Host "Ошибка: нет каталога $dir"; exit 1 }
}

# Подсистема для модуля: первый файл подсистемы, где модуль упомянут.
$moduleSubsystem = @{}
$moduleFileRef = @{}
foreach ($file in @(Get-ChildItem -LiteralPath $subsystemsDir -Filter '*.json' -File)) {
    $sub = Read-Json $file.FullName
    foreach ($module in @($sub.modules)) {
        if ($null -eq $module -or -not $module.name) { continue }
        $name = [string]$module.name
        if (-not $moduleSubsystem.ContainsKey($name)) {
            $moduleSubsystem[$name] = [string]$sub.name
        }
        if ($module.file) { $moduleFileRef[$name] = [string]$module.file }
    }
}

# Ссылки на файлы модулей должны указывать на существующие файлы.
foreach ($name in $moduleFileRef.Keys) {
    $refPath = Join-Path $cache ($moduleFileRef[$name] -replace '/', '\')
    if (-not (Test-Path -LiteralPath $refPath)) {
        $problems.Add("подсистема ссылается на файл, которого нет: $($moduleFileRef[$name])")
    }
}

$tokens = New-Object 'System.Collections.Generic.SortedDictionary[string,object]' ([StringComparer]::Ordinal)
$nameLengths = New-Object 'System.Collections.Generic.SortedDictionary[string,int]' ([StringComparer]::Ordinal)
$seen = New-Object 'System.Collections.Generic.HashSet[string]'
$moduleFiles = @(Get-ChildItem -LiteralPath $modulesDir -Filter '*.json' -File)
$methodTotal = 0

# Полнота кэша: каждая ссылка из подсистем ведёт на существующий файл,
# и каждый файл модуля кем-то упомянут. Имя модуля берётся из поля name файла.
$fileModuleNames = @{}
foreach ($file in $moduleFiles) {
    $doc = Read-Json $file.FullName
    if ($doc.name) { $fileModuleNames[[string]$doc.name] = $file.FullName }
}
foreach ($refName in $moduleSubsystem.Keys) {
    if (-not $fileModuleNames.ContainsKey($refName)) {
        $problems.Add("подсистема ссылается на отсутствующий модуль: $refName")
    }
}
foreach ($fileName in $fileModuleNames.Keys) {
    if (-not $moduleSubsystem.ContainsKey($fileName)) {
        $problems.Add("файл модуля не упомянут ни в одной подсистеме: $fileName")
    }
}

foreach ($file in $moduleFiles) {
    $doc = Read-Json $file.FullName
    $moduleName = [string]$doc.name
    if (-not $moduleName) {
        $problems.Add("modules/$($file.Name): нет поля name")
        continue
    }
    if ($doc.methodsCollected -ne $true) {
        $problems.Add("modules/$($file.Name): methodsCollected не true, кэш метода не собран")
    }
    $subsystemName = $moduleSubsystem[$moduleName]
    if (-not $subsystemName) { $subsystemName = '' }

    foreach ($method in @($doc.methods)) {
        if ($null -eq $method) { continue }
        $methodName = [string]$method.name
        if (-not $methodName) {
            $problems.Add("modules/$($file.Name): метод без имени")
            continue
        }
        $id = '{0}::{1}' -f $moduleName, $methodName
        if (-not $seen.Add($id)) {
            $problems.Add("дубль метода: $id")
            continue
        }
        $methodTotal++

        $postings = @{}
        # Первое слово имени весит больше: Заблокировать… важнее, чем …Заблокированных.
        $nameWords = Split-Words $methodName
        $nameLengths[$id] = $nameWords.Count
        for ($i = 0; $i -lt $nameWords.Count; $i++) {
            $wordWeight = $weights.Name
            if ($i -eq 0) { $wordWeight = $weights.NameFirst }
            Add-Postings $postings $nameWords[$i] $wordWeight $id
        }
        $signature = Clean-Text ([string]$method.signature)
        Add-Postings $postings $signature $weights.Signature $id
        Add-Postings $postings (Get-TypeTokens $signature) $weights.Type $id
        Add-Postings $postings (Clean-Text ([string]$method.comment)) $weights.Comment $id
        Add-Postings $postings $moduleName $weights.Module $id
        Add-Postings $postings $subsystemName $weights.Subsystem $id
        Add-Postings $postings ([string]$method.context) $weights.Context $id

        if ($postings.Count -eq 0) {
            $problems.Add("нет токенов: $id")
            continue
        }

        foreach ($prefix in $postings.Keys) {
            $entry = $postings[$prefix]
            if (-not $tokens.ContainsKey($prefix)) {
                $tokens[$prefix] = New-Object 'System.Collections.Generic.SortedDictionary[string,int]' ([StringComparer]::Ordinal)
            }
            $tokens[$prefix][$entry.Id] = $entry.Weight
        }
    }
}

# Частота префикса: по ней поиск считает IDF и не даёт частым словам
# вроде «объект» и «получить» перевешивать редкие.
$documentFrequency = New-Object 'System.Collections.Generic.SortedDictionary[string,int]' ([StringComparer]::Ordinal)
foreach ($prefix in $tokens.Keys) {
    $documentFrequency[$prefix] = $tokens[$prefix].Count
}

if ($index.modulesCount -and [int]$index.modulesCount -ne $moduleFiles.Count) {
    $problems.Add("modulesCount в index.json: $($index.modulesCount), файлов: $($moduleFiles.Count)")
}
if ($index.methodsCount -and [int]$index.methodsCount -ne $methodTotal) {
    $problems.Add("methodsCount в index.json: $($index.methodsCount), собрано методов: $methodTotal")
}

if ($methodTotal -eq 0) {
    $problems.Add("в кэше нет ни одного публичного метода")
}

if ($problems.Count -gt 0) {
    Write-Host 'FAIL'
    foreach ($p in $problems) { Write-Host " - $p" }
    Write-Host "search.json не записан; файл от прошлого успешного прогона, если он есть, остаётся старым."
    exit 1
}
# Ручная сериализация: ConvertTo-Json не держит порядок ключей и глубину.
$sb = New-Object System.Text.StringBuilder
[void]$sb.Append('{"version":"')
[void]$sb.Append((ConvertTo-JsonString ([string]$index.bspVersion)))
[void]$sb.Append('","prefixLength":')
[void]$sb.Append($PrefixLength)
[void]$sb.Append(',"documents":')
[void]$sb.Append($methodTotal)
[void]$sb.Append(',"df":{')
$firstDf = $true
foreach ($prefix in $documentFrequency.Keys) {
    if (-not $firstDf) { [void]$sb.Append(',') }
    $firstDf = $false
    [void]$sb.Append('"')
    [void]$sb.Append((ConvertTo-JsonString $prefix))
    [void]$sb.Append('":')
    [void]$sb.Append($documentFrequency[$prefix])
}
[void]$sb.Append('}')
[void]$sb.Append(',"lengths":{')
$firstLength = $true
foreach ($id in $nameLengths.Keys) {
    if (-not $firstLength) { [void]$sb.Append(',') }
    $firstLength = $false
    [void]$sb.Append('"')
    [void]$sb.Append((ConvertTo-JsonString $id))
    [void]$sb.Append('":')
    [void]$sb.Append($nameLengths[$id])
}
[void]$sb.Append('},"tokens":{')
$firstPrefix = $true
foreach ($prefix in $tokens.Keys) {
    if (-not $firstPrefix) { [void]$sb.Append(',') }
    $firstPrefix = $false
    [void]$sb.Append('"')
    [void]$sb.Append((ConvertTo-JsonString $prefix))
    [void]$sb.Append('":{')
    $postings = $tokens[$prefix]
    $firstPosting = $true
    foreach ($id in $postings.Keys) {
        if (-not $firstPosting) { [void]$sb.Append(',') }
        $firstPosting = $false
        [void]$sb.Append('"')
        [void]$sb.Append((ConvertTo-JsonString $id))
        [void]$sb.Append('":')
        [void]$sb.Append($postings[$id])
    }
    [void]$sb.Append('}')
}
[void]$sb.Append('}}')

$searchPath = Join-Path $cache 'search.json'
$tmpPath = Join-Path $cache 'search.json.tmp'
$json = $sb.ToString()
Write-Utf8NoBom $tmpPath $json
Move-Item -LiteralPath $tmpPath -Destination $searchPath -Force

# Перечитать результат и сверить с тем, что записали.
$check = Read-Json $searchPath
$prefixCount = @($check.tokens.PSObject.Properties).Count
$dfCount = @($check.df.PSObject.Properties).Count
$lengthCount = @($check.lengths.PSObject.Properties).Count
if (($prefixCount -ne $tokens.Count) -or ($dfCount -ne $tokens.Count) -or ($lengthCount -ne $nameLengths.Count) -or ([int]$check.documents -ne $methodTotal)) {
    Remove-Item -LiteralPath $searchPath -Force -ErrorAction SilentlyContinue
    Write-Host 'FAIL'
    Write-Host " - после записи префиксов $prefixCount, df $dfCount, lengths $lengthCount, documents $($check.documents), ожидалось $($tokens.Count), $($nameLengths.Count) и $methodTotal; search.json удалён"
    exit 1
}

$index | Add-Member -NotePropertyName searchTokens -NotePropertyValue $prefixCount -Force
$index | Add-Member -NotePropertyName methodsCount -NotePropertyValue $methodTotal -Force
$index | Add-Member -NotePropertyName modulesCount -NotePropertyValue $moduleFiles.Count -Force
$indexTmp = Join-Path $cache 'index.json.tmp'
Write-Utf8NoBom $indexTmp ($index | ConvertTo-Json -Depth 10)
Move-Item -LiteralPath $indexTmp -Destination $indexPath -Force

Write-Host ('OK: {0} модулей, {1} методов, {2} префиксов, {3:N0} байт' -f $moduleFiles.Count, $methodTotal, $prefixCount, $json.Length)
exit 0
