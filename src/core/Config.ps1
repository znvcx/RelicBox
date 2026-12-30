# Configuration locale (sans secret) et clé de récupération.

function Get-RBConfig {
    param([Parameter(Mandatory)][string]$DataPath)
    $file = Join-Path $DataPath 'config.json'
    $raw = if (Test-Path -LiteralPath $file) { Get-Content -LiteralPath $file -Raw -ErrorAction Stop } else { $null }
    $config = @{}
    if (-not [string]::IsNullOrWhiteSpace($raw)) {
        $parsed = $raw | ConvertFrom-Json -AsHashtable -ErrorAction Stop
        # Anciens formats tolérés : clés de rétention nulles ramenées aux valeurs par défaut avant validation du schéma.
        if ($parsed -is [System.Collections.IDictionary] -and $parsed['retention'] -is [System.Collections.IDictionary] -and @($parsed['retention'].Values | Where-Object { $null -eq $_ }).Count -gt 0) {
            $normalized = @{}
            foreach ($entry in $parsed.GetEnumerator()) { $normalized[$entry.Key] = $entry.Value }
            $retentionCopy = @{}
            foreach ($entry in $parsed['retention'].GetEnumerator()) {
                if ($null -ne $entry.Value) { $retentionCopy[$entry.Key] = $entry.Value }
            }
            $normalized['retention'] = $retentionCopy
            $jsonToValidate = $normalized | ConvertTo-Json -Depth 10
            $config = $normalized
        }
        else {
            $jsonToValidate = $raw
            $config = $parsed
        }
        $null = Test-Json -Json $jsonToValidate -SchemaFile (Join-Path $script:RepoRoot 'schemas/config.schema.json') -ErrorAction Stop
    }
    # include et exclude : identifiants « module:clé », « * » accepté. Ils l'emportent sur la case par défaut.
    $retention = @{ daily = 7; weekly = 4; monthly = 6 }
    if ($config['retention']) { foreach ($key in @($retention.Keys)) { if ($null -ne $config.retention[$key] -and $config.retention[$key] -ge 0) { $retention[$key] = [int]$config.retention[$key] } } }
    @{
        recipient = $config['recipient']; destination = $config['destination']; retention = $retention
        include = @($config['include'] | Where-Object { $_ }); exclude = @($config['exclude'] | Where-Object { $_ })
        # sorted : le tri automatique a été validé, les sauvegardes automatiques le suivent. private : garder aussi les éléments sensibles.
        sorted = [bool]$config['sorted']; private = [bool]$config['private']
    }
}

function Save-RBConfig {
    param([Parameter(Mandatory)][string]$DataPath, [Parameter(Mandatory)][hashtable]$Config)
    $null = Write-RBTextFileAtomic -Path (Join-Path $DataPath 'config.json') -Content ($Config | ConvertTo-Json)
}

function Test-RBSelected {
    <# Un choix exact l'emporte sur un motif ; à précision égale, l'exclusion gagne. #>
    param([Parameter(Mandatory)][string]$Id, [Parameter(Mandatory)][bool]$Default, [Parameter(Mandatory)][hashtable]$Config)
    if ($Config['exclude'] -contains $Id) { return $false }
    if ($Config['include'] -contains $Id) { return $true }
    if ($Config['exclude'] | Where-Object { $Id -like $_ }) { return $false }
    if ($Config['include'] | Where-Object { $Id -like $_ }) { return $true }
    $Default
}

function New-RBRecoveryKey {
    <# Crée une identité age en mémoire. Elle n'est jamais écrite sur le disque par RelicBox. #>
    $result = Invoke-RBTool 'age-keygen' @()
    $key = ($result.Output -split "`r?`n") | Where-Object { $_ -like 'AGE-SECRET-KEY-*' } | Select-Object -First 1
    if ($result.ExitCode -ne 0 -or -not $key) { throw (Get-RBText 'key.generationFailed') }
    $key.Trim()
}

function Get-RBRecipient {
    <# Partie publique d'une clé de récupération. Échoue si la clé est mal formée. #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Identity)
    $clean = $Identity.Trim()
    if ($clean -notmatch '^AGE-SECRET-KEY-(PQ-)?1[0-9A-Z]{40,}$') { throw (Get-RBText 'key.invalid') }
    $result = Invoke-RBTool 'age-keygen' @('-y') -InputText "$clean`n"
    $recipient = $result.Output.Trim()
    if ($result.ExitCode -ne 0 -or -not $recipient) { throw (Get-RBText 'key.invalid') }
    $recipient
}
