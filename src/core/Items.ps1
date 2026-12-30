# Objets que les modules renvoient depuis Detect.

function Get-RBSha256 {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    'sha256:' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text))).ToLowerInvariant()
}

function New-RBItem {
    <#
    .SYNOPSIS
    Décrit un élément détecté. Le cœur complète le module et la catégorie.
    .DESCRIPTION
    Avec -Path, la taille et l'empreinte sont calculées. Un fichier texte dont le contenu ressemble à un secret
    est marqué sensible, même si le module ne l'a pas demandé. Un élément sensible n'a jamais d'empreinte
    et n'est jamais coché par défaut.
    #>
    param(
        [Parameter(Mandatory)][string]$Key,
        [Parameter(Mandatory)][string]$Name,
        [string]$Description,
        [string]$Path,
        [System.Collections.IDictionary]$Details,
        [string]$FingerprintText,
        [switch]$Sensitive,
        [switch]$NeedsAdmin,
        [bool]$DefaultSelected = $true
    )
    $isSensitive = [bool]$Sensitive
    $size = $null
    $modified = $null
    $parts = @()
    if ($Path) {
        $info = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if ($info.PSIsContainer) {
            $stats = Measure-RBDirectory $Path
            $size = $stats.Bytes
            if ($stats.LastWriteTicks) { $modified = [datetime]::new($stats.LastWriteTicks, 'Utc') }
            $parts += "$($stats.Files)|$($stats.Bytes)|$($stats.LastWriteTicks)"
        }
        else {
            $size = $info.Length
            $modified = $info.LastWriteTimeUtc
            if (-not $isSensitive -and $size -le 1MB) {
                # Lecture partagée : le fichier peut être ouvert par son application.
                $stream = [IO.FileStream]::new($info.FullName, 'Open', 'Read', 'ReadWrite, Delete')
                $reader = [IO.StreamReader]::new($stream)
                try { $content = $reader.ReadToEnd() } finally { $reader.Dispose() }
                $isSensitive = Test-RBSecretText $content
                $parts += Get-RBSha256 $content
            }
            else { $parts += "$size|$($info.LastWriteTimeUtc.Ticks)" }
        }
    }
    if ($Details) { $parts += $Details | ConvertTo-Json -Depth 10 -Compress }
    if ($FingerprintText) { $parts += $FingerprintText }

    [pscustomobject]@{
        PSTypeName      = 'RelicBox.Item'
        Key             = $Key
        Name            = $Name
        Description     = $Description
        Path            = $Path
        SizeBytes       = $size
        Modified        = $modified
        Sensitive       = $isSensitive
        NeedsAdmin      = [bool]$NeedsAdmin
        DefaultSelected = $DefaultSelected -and -not $isSensitive
        Details         = $Details
        Fingerprint     = if (-not $isSensitive -and $parts) { Get-RBSha256 ($parts -join "`n") }
    }
}

function New-RBClaim {
    <# Déclare un dossier connu du module mais volontairement non proposé (cache, jeu…). Il n'ira pas dans « À classer ». #>
    param([Parameter(Mandatory)][string]$Path)
    [pscustomobject]@{ PSTypeName = 'RelicBox.Claim'; Path = $Path }
}

function Get-RBRegistryValues {
    <# Valeurs d'une clé, variables non développées. Table vide si la clé n'existe pas. #>
    param([Parameter(Mandatory)][string]$Key, [string[]]$Name = '*')
    $result = [ordered]@{}
    if (-not (Test-Path -LiteralPath $Key)) { return $result }
    $item = Get-Item -LiteralPath $Key
    foreach ($valueName in $item.GetValueNames() | Sort-Object) {
        # .Count : la valeur par défaut est demandée par un nom vide, que « if » prendrait pour une absence.
        if (@($Name | Where-Object { $valueName -like $_ }).Count) {
            $result[$valueName] = $item.GetValue($valueName, $null, 'DoNotExpandEnvironmentNames')
        }
    }
    $result
}
