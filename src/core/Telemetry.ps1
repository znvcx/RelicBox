# Être compté parmi les utilisateurs : avec leur accord, et seulement avec lui, RelicBox envoie une fois par semaine
# au plus son nom, sa version et un numéro tiré au hasard. Rien ne part tant que la question n'a pas reçu un oui.

function Get-RBTelemetryUrl {
    <# Vide : ni question, ni envoi. RELICBOX_PING_URL = « non » coupe tout. #>
    $url = $env:RELICBOX_PING_URL
    if (-not $url) { return 'https://ping.zrx.one/' }
    if ($url -eq 'non') { '' } else { $url }
}

function Read-RBTelemetry([string]$DataPath) {
    # Fichier à part de config.json. Absent ou illisible : la question n'a pas encore été posée.
    try { $saved = Get-Content -LiteralPath (Join-Path $DataPath 'participation.json') -Raw -ErrorAction Stop | ConvertFrom-Json -AsHashtable -DateKind String } catch { return }
    if ($saved -isnot [System.Collections.IDictionary] -or $saved['enabled'] -isnot [bool]) { return }
    $state = @{}
    foreach ($key in 'enabled', 'instance', 'lastSentAt', 'forget', 'forgetUntil') { $state[$key] = $saved[$key] }
    $state
}

function Write-RBTelemetry([string]$DataPath, [hashtable]$State) {
    $null = New-Item -ItemType Directory -Path $DataPath -Force
    $State | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $DataPath 'participation.json') -Encoding utf8NoBOM
}

function Get-RBTelemetry {
    param([Parameter(Mandatory)][string]$DataPath)
    $available = [bool](Get-RBTelemetryUrl)
    $state = Read-RBTelemetry $DataPath
    [pscustomobject]@{
        Available = $available; Ask = $available -and -not $state; Enabled = [bool]($state -and $state.enabled)
        LastSentAt = if ($state) { $state.lastSentAt }; Version = $script:CoreVersion
    }
}

function Set-RBTelemetry {
    <# Enregistre la réponse. L'envoi ou le retrait se fait ensuite, avec Send-RBTelemetry. #>
    param([Parameter(Mandatory)][string]$DataPath, [Parameter(Mandatory)][bool]$Enabled)
    $state = Read-RBTelemetry $DataPath
    if ($Enabled) {
        if ($state -and $state.enabled) { return }
        $number = if ($state -and $state.forget) { $state.forget } else { [guid]::NewGuid().ToString() }
        Write-RBTelemetry $DataPath @{ enabled = $true; instance = $number }
        return
    }
    $next = @{ enabled = $false }
    if ($state -and ($state.instance -or $state.forget)) {
        $next.forget = $state.instance ?? $state.forget
        $next.forgetUntil = $state.forgetUntil ?? [DateTime]::UtcNow.AddDays(30).ToString('o')
    }
    Write-RBTelemetry $DataPath $next
}

function Send-RBTelemetryBody([hashtable]$Body) {
    $answer = Invoke-RestMethod -Uri (Get-RBTelemetryUrl) -Method Post -ContentType 'application/json' -Body ($Body | ConvertTo-Json -Compress) `
        -UserAgent "relicbox/$script:CoreVersion" -MaximumRedirection 0 -TimeoutSec 10 -ErrorAction Stop
    if ($answer.ok -ne $true) { throw 'Réponse inattendue.' }
}

function Send-RBTelemetry {
    <# Envoie ce qui doit l'être. Un échec n'a aucun effet : nouvel essai à la prochaine utilisation. #>
    param([Parameter(Mandatory)][string]$DataPath)
    if (-not (Get-RBTelemetryUrl)) { return }
    try {
        $state = Read-RBTelemetry $DataPath
        if ($state -and $state.forget) {
            # Au-delà de 30 jours, le service a déjà effacé une installation silencieuse.
            if (-not (Test-RBOlderThan $state.forgetUntil ([timespan]::Zero))) { Send-RBTelemetryBody @{ instance = $state.forget; retirer = $true } }
            $now = Read-RBTelemetry $DataPath
            if ($now -and $now.forget -eq $state.forget) { $now.forget = $now.forgetUntil = $null; Write-RBTelemetry $DataPath $now }
            $state = Read-RBTelemetry $DataPath
        }
        if (-not $state -or -not $state.enabled -or -not (Test-RBOlderThan $state.lastSentAt ([timespan]::FromDays(7)))) { return }
        Send-RBTelemetryBody @{ instance = $state.instance; app = 'relicbox'; version = $script:CoreVersion }
        $now = Read-RBTelemetry $DataPath
        if ($now -and $now.instance -eq $state.instance) { $now.lastSentAt = [DateTime]::UtcNow.ToString('o'); Write-RBTelemetry $DataPath $now }
        # Accord retiré pendant l'envoi : on efface ce qui vient de partir.
        else { Send-RBTelemetryBody @{ instance = $state.instance; retirer = $true } }
    }
    catch { Write-Verbose "Comptage impossible pour le moment : $_" }
}
