@echo off
setlocal EnableExtensions
chcp 65001 >nul

set "PS1_FILE=%TEMP%\count_vk_messages_%RANDOM%%RANDOM%.ps1"
set "BAT_FILE=%~f0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$lines = [IO.File]::ReadAllLines($env:BAT_FILE, [Text.Encoding]::UTF8); $marker = [Array]::IndexOf($lines, '### POWERSHELL ###'); if ($marker -lt 0) { throw 'PowerShell block not found.' }; $utf8 = New-Object System.Text.UTF8Encoding $true; [IO.File]::WriteAllLines($env:PS1_FILE, $lines[($marker + 1)..($lines.Length - 1)], $utf8)"
if errorlevel 1 (
    echo Failed to extract PowerShell block.
    pause
    exit /b %ERRORLEVEL%
)

powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1_FILE%" %*
set "EXIT_CODE=%ERRORLEVEL%"
del "%PS1_FILE%" >nul 2>&1
echo.
pause
exit /b %EXIT_CODE%

### POWERSHELL ###
param(
    [string]$Token = $env:VK_ACCESS_TOKEN,
    [long]$PeerId = 0,
    [string]$ApiVersion = "5.199",
    [int]$PageSize = 200,
    [int]$PauseMs = 350,
    [switch]$QuickCount
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function Read-SecretText {
    param([string]$Prompt)

    $secure = Read-Host $Prompt -AsSecureString
    $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try {
        [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr)
    }
    finally {
        if ($ptr -ne [IntPtr]::Zero) {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr)
        }
    }
}

function Invoke-VkApi {
    param(
        [string]$Method,
        [hashtable]$Params
    )

    $body = @{
        access_token = $Token
        v = $ApiVersion
    }

    foreach ($key in $Params.Keys) {
        $body[$key] = $Params[$key]
    }

    $maxAttempts = 5
    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
        try {
            $result = Invoke-RestMethod -Method Post -Uri "https://api.vk.com/method/$Method" -Body $body -TimeoutSec 60
        }
        catch {
            if ($attempt -eq $maxAttempts) {
                throw "Не удалось выполнить запрос к VK API: $($_.Exception.Message)"
            }
            Start-Sleep -Milliseconds (500 * $attempt)
            continue
        }

        if ($result.error) {
            $code = [int]$result.error.error_code
            # 6 = Too many requests per second, 9 = Flood control, 10 = Internal server error
            if (($code -eq 6 -or $code -eq 9 -or $code -eq 10) -and $attempt -lt $maxAttempts) {
                Start-Sleep -Milliseconds (700 * $attempt)
                continue
            }
            throw "VK API error $($result.error.error_code): $($result.error.error_msg)"
        }

        return $result.response
    }
}

function Format-PeerTitle {
    param(
        [object]$Item,
        [hashtable]$Profiles,
        [hashtable]$Groups
    )

    $peer = $Item.conversation.peer
    if ($peer.type -eq "chat" -and $Item.conversation.chat_settings.title) {
        return [string]$Item.conversation.chat_settings.title
    }

    if ($peer.type -eq "user" -and $Profiles.ContainsKey([string]$peer.id)) {
        $profile = $Profiles[[string]$peer.id]
        return "$($profile.first_name) $($profile.last_name)"
    }

    if ($peer.type -eq "group") {
        $groupId = [math]::Abs([int64]$peer.id)
        if ($Groups.ContainsKey([string]$groupId)) {
            return [string]$Groups[[string]$groupId].name
        }
    }

    return [string]$peer.type
}

function Select-PeerId {
    Write-Host "Загружаю последние диалоги VK..."
    $response = Invoke-VkApi "messages.getConversations" @{
        count = 50
        extended = 1
    }

    $profiles = @{}
    foreach ($profile in @($response.profiles)) {
        $profiles[[string]$profile.id] = $profile
    }

    $groups = @{}
    foreach ($group in @($response.groups)) {
        $groups[[string]$group.id] = $group
    }

    $items = @($response.items)
    if ($items.Count -eq 0) {
        throw "VK API не вернул диалоги. Укажите peer_id вручную через -PeerId."
    }

    Write-Host ""
    Write-Host "Выберите чат:"
    for ($i = 0; $i -lt $items.Count; $i++) {
        $item = $items[$i]
        $title = Format-PeerTitle $item $profiles $groups
        $peer = $item.conversation.peer
        "{0,3}. {1} (peer_id: {2}, тип: {3})" -f ($i + 1), $title, $peer.id, $peer.type | Write-Host
    }

    Write-Host ""
    Write-Host "Введите номер из списка или peer_id вручную."
    $answer = Read-Host "Ваш выбор"
    $number = [int64]0
    if ([int64]::TryParse($answer, [ref]$number)) {
        if ($number -ge 1 -and $number -le $items.Count) {
            return [int64]$items[$number - 1].conversation.peer.id
        }

        return [int64]$number
    }

    throw "Некорректный выбор: $answer"
}

function Get-PeerTitle {
    param([long]$PeerId)

    try {
        $response = Invoke-VkApi "messages.getConversationsById" @{
            peer_ids = $PeerId
            extended = 1
        }
    }
    catch {
        return $null
    }

    $items = @($response.items)
    if ($items.Count -eq 0) {
        return $null
    }

    $profiles = @{}
    foreach ($profile in @($response.profiles)) {
        $profiles[[string]$profile.id] = $profile
    }

    $groups = @{}
    foreach ($group in @($response.groups)) {
        $groups[[string]$group.id] = $group
    }

    return Format-PeerTitle $items[0] $profiles $groups
}

if ($PageSize -lt 1) {
    throw "PageSize должен быть положительным."
}
if ($PageSize -gt 200) {
    $PageSize = 200
}

if (-not $Token) {
    Write-Host "Нужен VK access token с правом messages."
    Write-Host "Также можно заранее задать переменную окружения VK_ACCESS_TOKEN."
    $Token = Read-SecretText "Вставьте VK access token"
}

if (-not $Token) {
    throw "Access token не указан."
}

if ($PeerId -eq 0) {
    $PeerId = Select-PeerId
}

$peerTitle = Get-PeerTitle -PeerId $PeerId
if ($peerTitle) {
    Write-Host ""
    Write-Host "Выбран чат: $peerTitle (peer_id: $PeerId)"
}

Write-Host ""

# Первый запрос: получаем самые свежие сообщения и узнаём общий count, заявленный VK API.
$first = Invoke-VkApi "messages.getHistory" @{
    peer_id = $PeerId
    count = $PageSize
    offset = 0
}

$apiTotal = [int64]$first.count
Write-Host "VK API сообщает доступный размер истории: $apiTotal"

if ($QuickCount) {
    Write-Host ""
    Write-Host "Готово (быстрый режим, без сканирования)."
    Write-Host "peer_id: $PeerId"
    Write-Host "Число сообщений по данным VK API: $apiTotal"
    return
}

Write-Host "Сканирую все доступные сообщения в peer_id $PeerId..."

$items = @($first.items)
$scanned = $items.Count
$oldestId = $null
if ($scanned -gt 0) {
    $oldestId = [int64]($items | Measure-Object -Property id -Minimum).Minimum
}

if ($apiTotal -gt 0) {
    $percent = [int]([math]::Min(100, ($scanned / $apiTotal) * 100))
    Write-Progress -Activity "Сканирование VK" -Status "$scanned / $apiTotal" -PercentComplete $percent
}
Write-Host ("Получено сообщений: {0}" -f $scanned)

# Дальше идём по start_message_id, чтобы обойти ограничения offset на больших историях.
while ($items.Count -ge $PageSize -and $oldestId -ne $null) {
    Start-Sleep -Milliseconds $PauseMs

    $page = Invoke-VkApi "messages.getHistory" @{
        peer_id = $PeerId
        count = $PageSize
        start_message_id = $oldestId
        offset = 1
    }

    $items = @($page.items)
    $batchCount = $items.Count
    if ($batchCount -eq 0) {
        break
    }

    $scanned += $batchCount
    $oldestId = [int64]($items | Measure-Object -Property id -Minimum).Minimum

    if ($apiTotal -gt 0) {
        $percent = [int]([math]::Min(100, ($scanned / $apiTotal) * 100))
        Write-Progress -Activity "Сканирование VK" -Status "$scanned / $apiTotal" -PercentComplete $percent
    }
    Write-Host ("Получено сообщений: {0}" -f $scanned)
}

Write-Progress -Activity "Сканирование VK" -Completed
Write-Host ""
Write-Host "Готово."
Write-Host "peer_id: $PeerId"
if ($peerTitle) {
    Write-Host "Название чата: $peerTitle"
}
Write-Host "Просканировано сообщений: $scanned"
Write-Host "Число сообщений по данным VK API: $apiTotal"

if ($apiTotal -gt 0 -and $scanned -ne $apiTotal) {
    Write-Host ""
    Write-Host "Внимание: просканированное число отличается от count VK API."
    Write-Host "Обычно это связано с ограничениями доступа, удалёнными сообщениями или лимитами API."
}
