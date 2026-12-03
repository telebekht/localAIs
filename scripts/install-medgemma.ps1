# MedGemma 1.5 4B Q8_0 на i5-11500, 32 ГБ ОЗУ, RTX 3060 Ti 8 ГБ.
#
# Что делает за один запуск:
#   1. Берёт уже стоящий llama-server или скачивает готовую сборку CUDA.
#   2. Скачивает веса Q8_0 и файл зрения mmproj. Без второго файла картинки не читаются.
#   3. Кладёт ключ доступа, ярлык на рабочий стол и сразу запускает сервер.
#
# Модель читает бланк и снимки только как черновик перед врачом.
# На МРТ она пропускает часть находок и может назвать то, чего на снимке нет.
# Диагноз и лечение по её ответу не назначают.
#
# Windows по умолчанию запрещает файлы .ps1: «выполнение сценариев отключено».
# Двойной щелчок по файлу и команда .\install-medgemma.ps1 из-за этого не работают.
# Политику системы менять не нужно. Вставьте в PowerShell эту строку целиком:
# Invoke-WebRequest -Uri "https://raw.githubusercontent.com/telebekht/localAIs/master/scripts/install-medgemma.ps1" -OutFile "$env:USERPROFILE\install-medgemma.ps1"; & ([scriptblock]::Create((Get-Content -LiteralPath "$env:USERPROFILE\install-medgemma.ps1" -Raw)))
#
# Другой диск, в том же окне PowerShell после строки выше:
# & ([scriptblock]::Create((Get-Content -LiteralPath "$env:USERPROFILE\install-medgemma.ps1" -Raw))) -Root "E:\AI"
#
# Внутри скрипта скачивание идёт через curl.exe: в PowerShell имя curl — это Invoke-WebRequest.
param(
    [string]$Root = "D:\AI"
)

$ErrorActionPreference = "Stop"
# Windows PowerShell 5.1 иначе может отказаться от HTTPS.
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# 8080 — страница http://127.0.0.1:8080. Контекст 8192 оставляет место под картинку в 8 ГБ.
# 10 потоков: у i5-11500 их 12, два остаются Windows.
$Port = 8080
$Threads = 10
$Ctx = 8192
$ModelUrl = "https://huggingface.co/unsloth/medgemma-1.5-4b-it-GGUF/resolve/main/medgemma-1.5-4b-it-Q8_0.gguf"
$MmprojUrl = "https://huggingface.co/unsloth/medgemma-1.5-4b-it-GGUF/resolve/main/mmproj-F16.gguf"
$ModelName = "medgemma-1.5-4b-it-Q8_0.gguf"
$MmprojName = "mmproj-F16.gguf"

# Повторный запуск не качает файл заново, если он уже не меньше ожидаемого размера.
# Обрезок от оборванной загрузки удаляется. curl.exe, не команда curl из PowerShell.
function Get-CurlFile {
    param([string]$Url, [string]$Dest, [int64]$MinBytes)
    if (Test-Path -LiteralPath $Dest) {
        if ((Get-Item -LiteralPath $Dest).Length -ge $MinBytes) {
            Write-Host "Уже есть: $Dest"
            return
        }
        Remove-Item -LiteralPath $Dest -Force
    }
    $part = "$Dest.part"
    Write-Host "Скачивание: $Url"
    & curl.exe -fL --retry 3 --retry-delay 2 -A "localAIs-installer" -o $part $Url
    if ($LASTEXITCODE -ne 0) { throw "Не скачалось: $Url" }
    Move-Item -LiteralPath $part -Destination $Dest -Force
}

# Страница github.com/.../releases/download/ на части сетей отвечает 404,
# хотя api.github.com тот же файл отдаёт. Сначала качаем через API.
function Save-GithubAsset {
    param($Asset, [string]$Dest, [int64]$MinBytes)
    if (Test-Path -LiteralPath $Dest) {
        if ((Get-Item -LiteralPath $Dest).Length -ge $MinBytes) {
            Write-Host "Уже есть: $Dest"
            return
        }
        Remove-Item -LiteralPath $Dest -Force
    }
    $part = "$Dest.part"
    $attempts = @(
        @{ Url = $Asset.url; Accept = "application/octet-stream" },
        @{ Url = $Asset.browser_download_url; Accept = "" }
    )
    $saved = $false
    foreach ($attempt in $attempts) {
        if (-not $attempt.Url) { continue }
        if (Test-Path -LiteralPath $part) { Remove-Item -LiteralPath $part -Force }
        Write-Host "Скачивание: $($attempt.Url)"
        $curlArgs = @("-fL", "--retry", "3", "--retry-delay", "2", "-A", "localAIs-installer", "-o", $part)
        if ($attempt.Accept) { $curlArgs += @("-H", "Accept: $($attempt.Accept)") }
        $curlArgs += $attempt.Url
        & curl.exe @curlArgs
        if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $part) -and ((Get-Item -LiteralPath $part).Length -ge $MinBytes)) {
            $saved = $true
            break
        }
        Write-Host "Эта ссылка не открылась."
    }
    if (-not $saved) { throw "Не скачалось: $($Asset.name)" }
    Move-Item -LiteralPath $part -Destination $Dest -Force
}

Write-Host "MedGemma 1.5 4B читает бланк и снимки только как черновик перед врачом."
Write-Host "Она пропускает находки на МРТ и может назвать то, чего на снимке нет."
Write-Host "Диагноз и лечение по её ответу не назначают."
Write-Host ""

$Root = $Root.TrimEnd("\")
$BinDir = Join-Path $Root "llama.cpp\bin"
$ModelDir = Join-Path $Root "models\medgemma"
$Scripts = Join-Path $Root "scripts"
New-Item -ItemType Directory -Force -Path $BinDir, $ModelDir, $Scripts | Out-Null

# Сервер от BioMistral в D:\AI уже подходит: ту же сборку второй раз не качаем.
$Server = Join-Path $BinDir "llama-server.exe"
if (-not (Test-Path -LiteralPath $Server)) {
    # CUDA 13.5 требует драйвер 580 или новее. На более старом драйвере берём 12.4.
    $cudaTag = "12.4"
    $smi = Get-Command nvidia-smi -ErrorAction SilentlyContinue
    if ($smi) {
        $driver = (& nvidia-smi --query-gpu=driver_version --format=csv,noheader | Select-Object -First 1)
        $major = 0
        if ($driver -match "^(\d+)") { $major = [int]$Matches[1] }
        if ($major -ge 580) { $cudaTag = "13.5" }
    } else {
        Write-Host "nvidia-smi не найден. Беру сборку CUDA 12.4."
    }
    Write-Host "Скачиваю llama.cpp Windows CUDA $cudaTag"
    $releaseJson = & curl.exe -fsSL -A "localAIs-installer" "https://api.github.com/repos/ggml-org/llama.cpp/releases?per_page=5"
    if ($LASTEXITCODE -ne 0) { throw "Не открылся список релизов llama.cpp." }
    $binAsset = $null
    $rtAsset = $null
    foreach ($rel in @($releaseJson | ConvertFrom-Json)) {
        foreach ($asset in @($rel.assets)) {
            if (-not $binAsset -and $asset.name -like "llama-*-bin-win-cuda-$cudaTag-x64.zip") { $binAsset = $asset }
            if (-not $rtAsset -and $asset.name -eq "cudart-llama-bin-win-cuda-$cudaTag-x64.zip") { $rtAsset = $asset }
        }
        if ($binAsset -and $rtAsset) { break }
    }
    if (-not $binAsset -or -not $rtAsset) { throw "Не найден архив llama.cpp CUDA $cudaTag." }
    $binZip = Join-Path $BinDir "llama-cuda.zip"
    $rtZip = Join-Path $BinDir "cudart-cuda.zip"
    Save-GithubAsset $binAsset $binZip 1000000
    Save-GithubAsset $rtAsset $rtZip 1000000
    & tar.exe -xf $binZip -C $BinDir
    & tar.exe -xf $rtZip -C $BinDir
    $found = Get-ChildItem -LiteralPath $BinDir -Recurse -Filter "llama-server.exe" | Select-Object -First 1
    if (-not $found) { throw "В архиве нет llama-server.exe." }
    # DLL CUDA должны лежать рядом с exe, иначе сервер молча не запускается.
    $payload = @(Get-ChildItem -LiteralPath $BinDir -Recurse -File | Where-Object {
        $_.DirectoryName -ne $BinDir -and ($_.Extension -eq ".exe" -or $_.Extension -eq ".dll")
    })
    foreach ($file in $payload) {
        Copy-Item -LiteralPath $file.FullName -Destination (Join-Path $BinDir $file.Name) -Force
    }
    if (-not (Test-Path -LiteralPath $Server)) { throw "Не удалось положить llama-server.exe в $BinDir." }
} else {
    Write-Host "llama-server уже стоит: $Server"
}

# Q8_0 — самый точный квант этой модели, который вместе с mmproj входит в 8 ГБ.
# Порог размера отсекает оборванный файл: целый Q8_0 около 4,1 ГБ, mmproj около 0,85 ГБ.
$ModelPath = Join-Path $ModelDir $ModelName
$MmprojPath = Join-Path $ModelDir $MmprojName
Get-CurlFile $ModelUrl $ModelPath 3500000000
Get-CurlFile $MmprojUrl $MmprojPath 700000000

# Тот же ключ, что уже вставлен в браузер для BioMistral. Новый создаётся, только если старого нет.
$KeyFile = Join-Path $Scripts "medgemma-api-key.txt"
$OldKey = Join-Path $Scripts "biomistral-api-key.txt"
if (-not (Test-Path -LiteralPath $KeyFile)) {
    if (Test-Path -LiteralPath $OldKey) {
        Copy-Item -LiteralPath $OldKey -Destination $KeyFile
    } else {
        $rng = New-Object System.Security.Cryptography.RNGCryptoServiceProvider
        $bytes = New-Object byte[] 32
        $rng.GetBytes($bytes)
        $text = -join ($bytes | ForEach-Object { $_.ToString("x2") })
        [System.IO.File]::WriteAllText($KeyFile, $text)
    }
}

# Поле System Message на веб-странице попадает только в чат, которого ещё не было.
# Поэтому фраза «отвечай по-русски» вшита в каждый вопрос пользователя.
# Шаблон — тот же Gemma, что лежит в файле модели, плюс эта фраза.
$Template = Join-Path $Scripts "medgemma-ru.jinja"
$templateText = @'
{{ bos_token }}
{%- if messages[0]['role'] == 'system' -%}
    {%- if messages[0]['content'] is string -%}
        {%- set first_user_prefix = messages[0]['content'] + '

' -%}
    {%- else -%}
        {%- set first_user_prefix = messages[0]['content'][0]['text'] + '

' -%}
    {%- endif -%}
    {%- set loop_messages = messages[1:] -%}
{%- else -%}
    {%- set first_user_prefix = '' -%}
    {%- set loop_messages = messages -%}
{%- endif -%}
{%- for message in loop_messages -%}
    {%- if (message['role'] == 'user') != (loop.index0 % 2 == 0) -%}
        {{ raise_exception('Conversation roles must alternate user/assistant/user/assistant/...') }}
    {%- endif -%}
    {%- if (message['role'] == 'assistant') -%}
        {%- set role = 'model' -%}
    {%- else -%}
        {%- set role = message['role'] -%}
    {%- endif -%}
    {{ '<start_of_turn>' + role + '
' + (first_user_prefix if loop.first else '') }}
    {%- if message['role'] == 'user' -%}
Отвечай только по-русски. Латинские названия можно оставить, пояснение пиши по-русски. Не ставь диагноз и не назначай лечение.

    {%- endif -%}
    {%- if message['content'] is string -%}
        {{ message['content'] | trim }}
    {%- elif message['content'] is iterable -%}
        {%- for item in message['content'] -%}
            {%- if item['type'] == 'image' -%}
                {{ '<start_of_image>' }}
            {%- elif item['type'] == 'text' -%}
                {{ item['text'] | trim }}
            {%- endif -%}
        {%- endfor -%}
    {%- elif message['content'] -%}
        {{ raise_exception('Invalid content type') }}
    {%- endif -%}
    {{ '<end_of_turn>
' }}
{%- endfor -%}
{%- if add_generation_prompt -%}
    {{ '<start_of_turn>model
Отвечаю по-русски. ' }}
{%- endif -%}
'@
# Без метки BOM: парсер шаблона llama.cpp спотыкается о первые три байта UTF-8.
$utf8 = New-Object System.Text.UTF8Encoding $false
[System.IO.File]::WriteAllText($Template, $templateText, $utf8)

# --jinja обязателен до --chat-template-file, иначе свой шаблон не примется.
# Температура 0.2 меньше выдумывает цифры на бланке. Повторный штраф 1.05 не даёт зациклиться.
$Launcher = Join-Path $Scripts "Start-MedGemma.ps1"
@"
# Запуск MedGemma. Картинки идут через --mmproj, русский ответ через шаблон.
# Окно не закрывать: в нём работает сервер. Второй llama-server в 8 ГБ не помещается.
`$ErrorActionPreference = "Stop"
`$env:Path = "$BinDir;" + `$env:Path
Get-Process llama-server -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Seconds 2
Write-Host "MODEL: $ModelPath"
Write-Host "MMPROJ: $MmprojPath"
Write-Host "KEY: $KeyFile"
& "$Server" --jinja --chat-template-file "$Template" --model "$ModelPath" --mmproj "$MmprojPath" --host 0.0.0.0 --port $Port --api-key-file "$KeyFile" --alias "medgemma-1.5-4b" --ctx-size $Ctx --n-gpu-layers 99 --parallel 1 --threads $Threads --temp 0.2 --top-p 0.9 --repeat-penalty 1.05
"@ | Set-Content -LiteralPath $Launcher -Encoding UTF8

# Двойной щелчок по .ps1 система блокирует. .cmd такого запрета не имеет:
# он сам вызывает PowerShell с Bypass и после старта открывает страницу.
$CmdLauncher = Join-Path $Scripts "Start-MedGemma.cmd"
$powershellExe = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
$cmdText = @"
@echo off
title MedGemma
cd /d "$Root"
start "" "$powershellExe" -NoProfile -WindowStyle Hidden -Command "Start-Sleep -Seconds 6; Start-Process 'http://127.0.0.1:$Port'"
"$powershellExe" -NoExit -NoProfile -ExecutionPolicy Bypass -File "$Launcher"
"@
# Без BOM: cmd.exe воспринимает метку UTF-8 как символы в первой строке и не запускается.
[System.IO.File]::WriteAllText($CmdLauncher, (($cmdText -replace "`r`n", "`n") -replace "`n", "`r`n"), $utf8)

$shell = New-Object -ComObject WScript.Shell
$lnk = $shell.CreateShortcut((Join-Path ([Environment]::GetFolderPath("Desktop")) "MedGemma.lnk"))
$lnk.TargetPath = $CmdLauncher
$lnk.WorkingDirectory = $Root
$lnk.WindowStyle = 1
$lnk.Description = "MedGemma: сервер и страница в браузере"
$lnk.IconLocation = "$powershellExe,0"
$lnk.Save()

# 0.0.0.0 слушает домашнюю сеть. Правило пускает только LocalSubnet, не весь интернет.
# Без прав администратора установка продолжится, правило просто не создастся.
try {
    $rule = Get-NetFirewallRule -DisplayName "MedGemma $Port LAN" -ErrorAction SilentlyContinue
    if (-not $rule) {
        New-NetFirewallRule -DisplayName "MedGemma $Port LAN" -Direction Inbound -Protocol TCP -LocalPort $Port -RemoteAddress LocalSubnet -Action Allow | Out-Null
    }
} catch {
    Write-Host "Правило брандмауэра не создано. Для телефона в домашней сети откройте порт $Port только для локальной подсети."
}

Write-Host ""
Write-Host "Ярлык: рабочий стол, MedGemma"
Write-Host "Ключ: $KeyFile"
Write-Host (Get-Content -LiteralPath $KeyFile -Raw)
Write-Host "Веб: http://127.0.0.1:$Port"
Write-Host "Картинку прикрепляйте кнопкой + . Бланк по одной странице, МРТ несколькими срезами PNG."
Write-Host "После запуска откройте новый чат: старый диалог уже на английском, модель его продолжит."
Write-Host "Запускаю сервер. Окно не закрывайте."
Write-Host ""

# Тот же запрет, что у двойного щелчка: & файл.ps1 система не пускает.
# Содержимое читается как текст и выполняется в этом окне.
& ([scriptblock]::Create((Get-Content -LiteralPath $Launcher -Raw)))
