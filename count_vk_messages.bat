@echo off
setlocal EnableExtensions
chcp 65001 >nul

set "PS1_FILE=%TEMP%\count_vk_messages_%RANDOM%%RANDOM%.ps1"
set "BAT_FILE=%~f0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$lines = [IO.File]::ReadAllLines($env:BAT_FILE, [Text.Encoding]::UTF8); $marker = [Array]::IndexOf($lines, '### POWERSHELL ###'); if ($marker -lt 0) { throw 'PowerShell block not found.' }; $utf8 = New-Object System.Text.UTF8Encoding $false; [IO.File]::WriteAllLines($env:PS1_FILE, $lines[($marker + 1)..($lines.Length - 1)], $utf8)"
if errorlevel 1 exit /b %ERRORLEVEL%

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
    [int]$PauseMs = 350
)

$ErrorActionPreference = "Stop"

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

    try {
        $result = Invoke-RestMethod -Method Post -Uri "https://api.vk.com/method/$Method" -Body $body
    }
    catch {
        throw "Не удалось выполнить запрос к VK API: $($_.Exception.Message)"
    }

    if ($result.error) {
        $errorInfo = $result.error
        throw "VK API error $($errorInfo.error_code): $($errorInfo.error_msg)"
    }

    $result.response
}

function Get-ConversationTitle {
    param(
        [object]$Item,
        [hashtable]$Profiles,
        [hashtable]$Groups
    )

    $peer = $Item.conversation.peer
    if ($peer.type -eq "chat" -and $Item.conversation.chat_settings.title) {
        return $Item.conversation.chat_settings.title
    }

    if ($peer.type -eq "user" -and $Profiles.ContainsKey([string]$peer.id)) {
        $profile = $Profiles[[string]$peer.id]
        return "$($profile.first_name) $($profile.last_name)"
    }

    if ($peer.type -eq "group") {
        $groupId = [math]::Abs([int64]$peer.id)
        if ($Groups.ContainsKey([string]$groupId)) {
            return $Groups[[string]$groupId].name
        }
    }

    $peer.type
}

function Select-PeerId {
    Write-Host "Загружаю последние диалоги VK..."
    $response = Invoke-VkApi "messages.getConversations" @{
        count = 20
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
        $title = Get-ConversationTitle $item $profiles $groups
        $peer = $item.conversation.peer
        "{0,2}. {1} (peer_id: {2}, тип: {3})" -f ($i + 1), $title, $peer.id, $peer.type | Write-Host
    }

    Write-Host ""
    Write-Host "Можно ввести номер из списка или peer_id вручную."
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

if ($PageSize -lt 1 -or $PageSize -gt 200) {
    throw "PageSize должен быть от 1 до 200."
}

if (-not $Token) {
    Write-Host "Нужен VK access token с правом messages."
    Write-Host "Можно также заранее задать переменную окружения VK_ACCESS_TOKEN."
    $Token = Read-SecretText "Вставьте VK access token"
}

if (-not $Token) {
    throw "Access token не указан."
}

if ($PeerId -eq 0) {
    $PeerId = Select-PeerId
}

Write-Host ""
Write-Host "Сканирую все доступные сообщения в peer_id $PeerId..."

$offset = 0
$scanned = 0
$apiTotal = $null

while ($true) {
    $history = Invoke-VkApi "messages.getHistory" @{
        peer_id = $PeerId
        count = $PageSize
        offset = $offset
    }

    if ($null -eq $apiTotal) {
        $apiTotal = [int64]$history.count
        Write-Host "VK API сообщает доступный размер истории: $apiTotal"
    }

    $items = @($history.items)
    $batchCount = $items.Count
    $scanned += $batchCount

    if ($apiTotal -gt 0) {
        $percent = [math]::Min(100, [int](($scanned / $apiTotal) * 100))
        Write-Progress -Activity "Сканирование VK" -Status "$scanned / $apiTotal" -PercentComplete $percent
    }

    Write-Host ("Получено сообщений: {0}" -f $scanned)

    if ($batchCount -lt $PageSize) {
        break
    }

    $offset += $batchCount
    Start-Sleep -Milliseconds $PauseMs
}

Write-Progress -Activity "Сканирование VK" -Completed
Write-Host ""
Write-Host "Готово."
Write-Host "peer_id: $PeerId"
Write-Host "Просканировано сообщений: $scanned"
Write-Host "Число сообщений по данным VK API: $apiTotal"

if ($scanned -ne $apiTotal) {
    Write-Host ""
    Write-Host "Внимание: просканированное число отличается от count VK API."
    Write-Host "Обычно это связано с ограничениями доступа, удалёнными сообщениями или лимитами API."
}
