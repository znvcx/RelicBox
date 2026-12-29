# Entrées sauvegardées (Collect) et opérations de restauration (Restore), communes à tous les modules.

function New-RBCollected {
    <# Résultat de Collect pour un élément : sa clé et ses entrées. #>
    param([Parameter(Mandatory)][string]$Key, [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Entries)
    [pscustomobject]@{ PSTypeName = 'RelicBox.Collected'; Key = $Key; Entries = $Entries }
}

function New-RBPathEntry {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$Path)
    $isFolder = Test-Path -LiteralPath $Path -PathType Container
    [ordered]@{ type = $(if ($isFolder) { 'directory' } else { 'file' }); path = ConvertTo-RBPortablePath $Path $Context.Roots }
}

function New-RBDataEntry {
    param([Parameter(Mandatory)]$Value)
    [ordered]@{ type = 'data'; value = $Value }
}

function New-RBRegistryEntry {
    <# Une entrée par valeur présente. Key est relative à HKCU. #>
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$Key, [string[]]$Name = '*')
    $path = Join-Path $Context.Hkcu $Key
    $values = Get-RBRegistryValues $path -Name $Name
    if (-not $values.Count) { return }
    $item = Get-Item -LiteralPath $path
    foreach ($valueName in $values.Keys) {
        $kind = "$($item.GetValueKind($valueName))"
        $raw = $values[$valueName]
        $data = switch ($kind) {
            'Binary' { [Convert]::ToBase64String([byte[]]$raw) }
            'QWord' { "$raw" }
            'MultiString' { , [string[]]$raw }
            { $_ -in 'String', 'ExpandString', 'DWord' } { $raw }
            default { continue }
        }
        [ordered]@{ type = 'registry'; key = "HKCU\$Key"; name = $valueName; kind = $kind; data = $data }
    }
}

function Convert-RBAccountPath {
    <#
    Remplace dans un texte les dossiers de l'ancien compte par ceux du nouveau.
    En une seule passe, et seulement sur un nom de dossier entier : « C:\Users\al » ne touche pas « C:\Users\alice ».
    #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text, [Parameter(Mandatory)]$Context)
    $map = @{}
    foreach ($root in $Context.SourceRoots.Keys) {
        $old = $Context.SourceRoots[$root].TrimEnd('\')
        if ($root -ne 'ProgramData' -and $Context.Roots[$root] -and -not $map.ContainsKey($old)) { $map[$old] = $Context.Roots[$root].TrimEnd('\') }
    }
    if (-not $map.Count) { return $Text }
    $pattern = '(?i)(' + (($map.Keys | Sort-Object Length -Descending | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')(?=[\\/;"''<>,\s]|$)'
    [regex]::Replace($Text, $pattern, [Text.RegularExpressions.MatchEvaluator] { param($m) $map[$m.Value] })
}

function New-RBOperation {
    <#
    .SYNOPSIS
    Une ligne de la simulation, exécutée telle quelle ensuite.
    .PARAMETER State
    create : n'existe pas encore ; replace : remplace une valeur différente ; same : déjà en place, donc sautée ;
    todo : consigne manuelle.
    #>
    param(
        [Parameter(Mandatory)][ValidateSet('file.write', 'registry.set', 'env.set', 'package.install', 'module.action', 'manual')][string]$Kind,
        [Parameter(Mandatory)]$Item,
        [Parameter(Mandatory)][string]$Label,
        [ValidateSet('create', 'replace', 'same', 'todo')][string]$State = $(if ($Kind -eq 'manual') { 'todo' } else { 'create' }),
        [System.Collections.IDictionary]$Data = @{},
        [switch]$NeedsAdmin
    )
    [pscustomobject]@{
        PSTypeName = 'RelicBox.Operation'; Module = $null; ItemId = $Item.id; ItemName = $Item.name
        Kind = $Kind; State = $State; Label = $Label; Data = $Data; NeedsAdmin = [bool]$NeedsAdmin
    }
}

function New-RBFileOperation {
    <# Écrit un fichier de l'archive vers un chemin portable, par défaut son emplacement d'origine. #>
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Item, [Parameter(Mandatory)][string]$ArchiveName, [Parameter(Mandatory)][string]$Target)
    $path = Resolve-RBPortablePath $Target $Context.Roots
    $state = 'create'
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        $state = 'replace'
        $expected = $Context.ArchiveFiles[$ArchiveName]
        if ((Get-Item -LiteralPath $path -Force).Length -eq $expected.Length) {
            try { if ((Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash -eq $expected.Sha256) { $state = 'same' } } catch { $state = 'replace' }
        }
    }
    New-RBOperation file.write $Item $Target -State $state -Data @{ source = $ArchiveName; target = $Target; sha256 = $Context.ArchiveFiles[$ArchiveName].Sha256 }
}

function Get-RBRegistryPath {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$Key)
    if ($Key -notmatch '^HKCU\\(.+)$' -or ($Matches[1] -split '[/\\]') -contains '..') { throw (Get-RBText 'restore.registryRefused' $Key) }
    Join-Path $Context.Hkcu $Matches[1]
}

function ConvertTo-RBRegistryData {
    <# Valeur du manifeste -> type .NET attendu par le registre. #>
    param([Parameter(Mandatory)][string]$Kind, [Parameter(Mandatory)][AllowNull()][AllowEmptyString()][AllowEmptyCollection()]$Data)
    switch ($Kind) {
        'DWord' { [int]$Data }
        'QWord' { [long]$Data }
        'Binary' { , [Convert]::FromBase64String("$Data") }
        'MultiString' { , [string[]]@($Data) }
        default { "$Data" }
    }
}

function Get-RBRegistryState {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][AllowEmptyString()][string]$Name, [Parameter(Mandatory)][string]$Kind, [AllowNull()]$Value)
    if (-not (Test-Path -LiteralPath $Path)) { return 'create' }
    $key = Get-Item -LiteralPath $Path
    if ($key.GetValueNames() -notcontains $Name) { return 'create' }
    $current = $key.GetValue($Name, $null, 'DoNotExpandEnvironmentNames')
    if ("$($key.GetValueKind($Name))" -eq $Kind -and (ConvertTo-Json @($current) -Compress) -ceq (ConvertTo-Json @($Value) -Compress)) { 'same' } else { 'replace' }
}

function Get-RBStandardOperations {
    <# Opérations des entrées file, directory, registry et env d'un élément. Les entrées data restent au module. #>
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Item)
    foreach ($entry in $Item.entries) {
        switch ($entry.type) {
            'file' {
                $name = ConvertTo-RBArchiveName $entry.path
                # Absent de l'archive : fichier illisible lors de la sauvegarde.
                if ($Context.ArchiveFiles.ContainsKey($name)) { New-RBFileOperation $Context $Item $name $entry.path }
                else { New-RBOperation manual $Item (Get-RBText 'restore.fileMissing' $entry.path) }
            }
            'directory' {
                $prefix = (ConvertTo-RBArchiveName $entry.path) + '/'
                foreach ($name in $Context.ArchiveFiles.Keys | Where-Object { $_.StartsWith($prefix, [StringComparison]::Ordinal) } | Sort-Object) {
                    New-RBFileOperation $Context $Item $name "$($entry.path)/$($name.Substring($prefix.Length))"
                }
            }
            'registry' {
                $data = $entry.data
                if ($entry.kind -in 'String', 'ExpandString') { $data = Convert-RBAccountPath $data $Context }
                elseif ($entry.kind -eq 'MultiString') { $data = @($data | ForEach-Object { Convert-RBAccountPath $_ $Context }) }
                $value = ConvertTo-RBRegistryData $entry.kind $data
                New-RBOperation registry.set $Item "$($entry.key)\$($entry.name)" -Data @{ key = $entry.key; name = $entry.name; kind = $entry.kind; data = $data } `
                    -State (Get-RBRegistryState (Get-RBRegistryPath $Context $entry.key) $entry.name $entry.kind $value)
            }
            'env' {
                $value = Convert-RBAccountPath $entry.value $Context
                $kind = if ($entry.expand) { 'ExpandString' } else { 'String' }
                New-RBOperation env.set $Item $entry.name -Data @{ key = 'HKCU\Environment'; name = $entry.name; kind = $kind; data = $value } `
                    -State (Get-RBRegistryState (Join-Path $Context.Hkcu 'Environment') $entry.name $kind $value)
            }
        }
    }
}

function ConvertTo-RBVerification {
    <# Un élément est en place quand son plan, recalculé, n'a plus rien à faire. #>
    param([Parameter(ValueFromPipeline)]$Operation)
    begin { $items = [ordered]@{} }
    process {
        if (-not $Operation) { return }
        if (-not $items.Contains($Operation.ItemId)) { $items[$Operation.ItemId] = 'ok' }
        if ($Operation.State -in 'create', 'replace') { $items[$Operation.ItemId] = 'missing' }
        elseif ($Operation.State -eq 'todo' -and $items[$Operation.ItemId] -eq 'ok') { $items[$Operation.ItemId] = 'manual' }
    }
    end { foreach ($id in $items.Keys) { [pscustomobject]@{ PSTypeName = 'RelicBox.Verification'; ItemId = $id; Status = $items[$id] } } }
}
