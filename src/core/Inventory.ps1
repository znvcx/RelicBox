# Inventaire : construction, enregistrement, relecture, comparaison.

function Get-RBProfileId {
    <# Identifiant aléatoire du couple PC + compte, créé au premier lancement. #>
    param([Parameter(Mandatory)][string]$DataPath)
    $file = Join-Path $DataPath 'profile.json'
    if (Test-Path -LiteralPath $file) { return (Get-Content -LiteralPath $file -Raw | ConvertFrom-Json).profileId }
    $id = [guid]::NewGuid().ToString()
    if (Write-RBTextFileAtomic -Path $file -Content (@{ profileId = $id } | ConvertTo-Json) -NoOverwrite) { return $id }
    (Get-Content -LiteralPath $file -Raw | ConvertFrom-Json).profileId
}

function Get-RBMachine {
    $key = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    [ordered]@{
        name         = [Environment]::MachineName
        windowsBuild = "$($key.CurrentBuildNumber).$($key.UBR)"
        edition      = $key.EditionID
        architecture = [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString().ToLowerInvariant()
    }
}

function Get-RBUnclassified {
    <# Dossiers d'applications et dotfiles qu'aucun module ne connaît. #>
    param([Parameter(Mandatory)]$Context, [string[]]$KnownPaths = @(), [long]$LooseLimit = $script:LooseLimit)
    $system = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'data/system-folders.json') -Raw | ConvertFrom-Json -AsHashtable
    foreach ($rootName in 'UserProfile', 'RoamingAppData', 'LocalAppData') {
        $root = $Context.Roots[$rootName]
        if (-not $root -or -not (Test-Path -LiteralPath $root)) { continue }
        $prefix = "$root\"
        # Connaître un sous-dossier suffit pour que le dossier de premier niveau soit considéré comme connu.
        $known = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($path in $KnownPaths) {
            if ($path.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
                $null = $known.Add($path.Substring($prefix.Length).Split('\')[0])
            }
        }
        foreach ($name in $system[$rootName]) { $null = $known.Add($name) }
        $entries = if ($rootName -eq 'UserProfile') { Get-ChildItem -LiteralPath $root -Force -Filter '.*' }
        else { Get-ChildItem -LiteralPath $root -Force -Directory }
        foreach ($entry in $entries) {
            if ($known.Contains($entry.Name) -or $entry.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) { continue }
            try { $item = New-RBItem -Key "$rootName/$($entry.Name)" -Name $entry.Name -Path $entry.FullName -DefaultSelected $false }
            catch { continue }
            if (-not $item.SizeBytes) { continue }
            # Date et secrets servent au tri. Hors de l'empreinte : elle resterait instable, et interdite pour un élément sensible.
            if ($item.Modified) { $item.Details = @{ modified = $item.Modified.ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture) } }
            if (-not $item.Sensitive -and $entry -is [IO.DirectoryInfo] -and $item.SizeBytes -le $LooseLimit -and (Test-RBSecretFolder $entry.FullName)) { $item.Sensitive = $true; $item.Fingerprint = $null }
            $item
        }
    }
}

function ConvertTo-RBInventoryItem {
    param([Parameter(Mandatory)]$Item, [AllowNull()][string]$ModuleId, [Parameter(Mandatory)][string]$Category, [Parameter(Mandatory)]$Context)
    $result = [ordered]@{
        id              = "$(if ($ModuleId) { $ModuleId } else { '_unclassified' }):$($Item.Key)"
        module          = if ($ModuleId) { $ModuleId } else { $null }
        category        = $Category
        name            = $Item.Name
        state           = 'detected'
        sensitive       = $Item.Sensitive
        defaultSelected = $Item.DefaultSelected
    }
    if ($Item.Description) { $result.description = $Item.Description }
    if ($Item.NeedsAdmin) { $result.needsAdmin = $true }
    if ($null -ne $Item.SizeBytes) { $result.sizeBytes = $Item.SizeBytes }
    if ($Item.Path) { $result.path = ConvertTo-RBPortablePath $Item.Path $Context.Roots }
    if ($Item.Fingerprint) { $result.fingerprint = $Item.Fingerprint }
    if ($Item.Details) { $result.details = $Item.Details }
    $result
}

function New-RBInventory {
    <#
    .SYNOPSIS
    Analyse le compte et renvoie l'inventaire. Lecture seule.
    .PARAMETER OnProgress
    Appelé avec l'identifiant du module avant son exécution.
    .PARAMETER Detections
    Table remplie avec le résultat de chaque détection réussie, par chemin de module, pour New-RBBackup.
    #>
    param(
        [Parameter(Mandatory)][object[]]$Module,
        [Parameter(Mandatory)][string]$ProfileId,
        $Context = (New-RBContext),
        [switch]$SkipUnclassified,
        [scriptblock]$OnProgress,
        [hashtable]$Detections
    )
    $moduleReports = @()
    $items = [Collections.Generic.List[object]]::new()
    $knownPaths = [Collections.Generic.List[string]]::new()
    $seen = [Collections.Generic.HashSet[string]]::new()
    foreach ($m in $Module) {
        if ($OnProgress) { & $OnProgress $m.Id }
        $run = Invoke-RBDetect $m $Context
        # Un échec n'est pas retenu : la sauvegarde réessaiera. Copie : le statut peut changer ci-dessous.
        if ($null -ne $Detections -and $run.Status -ne 'failed') { $Detections[$m.Path] = $run.PSObject.Copy() }
        foreach ($item in $run.Items) {
            if ($item.Path) { $knownPaths.Add($item.Path) }
            try { $converted = ConvertTo-RBInventoryItem $item $m.Id $m.Manifest.category $Context }
            catch { $run.Status = 'partial'; $run.Messages += $_.Exception.Message; continue }
            if ($seen.Add($converted.id)) { $items.Add($converted) }
        }
        foreach ($claim in $run.Claims) { $knownPaths.Add($claim.Path) }
        $report = [ordered]@{ id = $m.Id; version = $run.Version; status = $run.Status }
        if ($run.Messages) { $report.messages = @($run.Messages) }
        $moduleReports += $report
    }
    if (-not $SkipUnclassified) {
        if ($OnProgress) { & $OnProgress '_unclassified' }
        foreach ($item in Get-RBUnclassified $Context $knownPaths) {
            $items.Add((ConvertTo-RBInventoryItem $item $null 'unclassified' $Context))
        }
    }
    [ordered]@{
        schemaVersion = 1
        inventoryId   = [guid]::NewGuid().ToString()
        createdAt     = [DateTime]::UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [cultureinfo]::InvariantCulture)
        coreVersion   = $script:CoreVersion
        profileId     = $ProfileId
        machine       = Get-RBMachine
        modules       = @($moduleReports)
        items         = @($items)
    }
}

function Export-RBInventory {
    <# Valide l'inventaire contre son schéma, puis l'écrit. Rien n'est écrit s'il est invalide. #>
    param([Parameter(Mandatory)]$Inventory, [Parameter(Mandatory)][string]$Path)
    $json = $Inventory | ConvertTo-Json -Depth 20
    $null = Test-Json -Json $json -SchemaFile (Join-Path $script:RepoRoot 'schemas/inventory.schema.json') -ErrorAction Stop
    $null = Write-RBTextFileAtomic -Path $Path -Content $json
}

function Import-RBInventory {
    param([Parameter(Mandatory)][string]$Path)
    $json = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
    $data = $json | ConvertFrom-Json -AsHashtable -DateKind String
    if ($data.schemaVersion -gt 1) { throw (Get-RBText 'inventory.tooRecent' $Path) }
    $null = Test-Json -Json $json -SchemaFile (Join-Path $script:RepoRoot 'schemas/inventory.schema.json') -ErrorAction Stop
    $data
}

function Compare-RBInventory {
    <#
    .SYNOPSIS
    Renvoie les éléments ajoutés, supprimés ou modifiés.
    .DESCRIPTION
    Si un module n'a pas pu finir, ses éléments manquants sont « unknown » et non « removed » :
    ne pas avoir pu regarder ne prouve pas une suppression.
    #>
    param([Parameter(Mandatory)]$Reference, [Parameter(Mandatory)]$Difference)
    $old = @{}; foreach ($i in $Reference.items) { if ($i.state -eq 'detected') { $old[$i.id] = $i } }
    $new = @{}; foreach ($i in $Difference.items) { if ($i.state -eq 'detected') { $new[$i.id] = $i } }
    $complete = @($Difference.modules | Where-Object { $_.status -eq 'ok' } | ForEach-Object { $_.id })
    $change = { param($Kind, $Item) [pscustomobject]@{ Change = $Kind; Id = $Item.id; Module = $Item.module; Name = $Item.name } }
    foreach ($id in $new.Keys | Sort-Object) {
        if (-not $old.ContainsKey($id)) { & $change 'added' $new[$id]; continue }
        $a = $old[$id]; $b = $new[$id]
        if ($a['fingerprint'] -ne $b['fingerprint'] -or $a['sizeBytes'] -ne $b['sizeBytes']) { & $change 'modified' $b }
    }
    foreach ($id in $old.Keys | Sort-Object) {
        if ($new.ContainsKey($id)) { continue }
        $module = $old[$id].module
        & $change $(if (-not $module -or $module -in $complete) { 'removed' } else { 'unknown' }) $old[$id]
    }
}
