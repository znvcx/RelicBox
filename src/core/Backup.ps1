# Sauvegarde : détection, sélection, collecte, archive.

function Get-RBEntryFiles {
    <# Fichiers réels d'une entrée, sans caches, liens ni motifs exclus. #>
    param(
        [Parameter(Mandatory)]$Entry,
        [Parameter(Mandatory)]$Context,
        [string[]]$Exclude = @(),
        [string[]]$ExcludedDirectories = $script:ExcludedDirectories,
        [string[]]$ExcludedFiles = $script:ExcludedFiles
    )
    $path = Resolve-RBPortablePath $Entry.path $Context.Roots
    if ($Entry.type -eq 'file') { return [pscustomobject]@{ Portable = $Entry.path; Path = $path } }
    $prefixLength = $path.TrimEnd('\').Length + 1
    $excludePatterns = @(foreach ($pattern in $Exclude) {
            if (-not $pattern) { continue }
            @{ Root = ($pattern -replace '^\*\*/', ''); Deep = '/' + ($pattern -replace '^\*\*/', '*/') }
        })
    :fileLoop foreach ($file in [RelicBox.Disk]::List($path, $ExcludedDirectories)) {
        $relative = $file.Substring($prefixLength).Replace('\', '/')
        $name = [IO.Path]::GetFileName($file)
        foreach ($pattern in $ExcludedFiles) { if ($name -like $pattern) { continue fileLoop } }
        # « **/x » vise un nom à n'importe quelle profondeur.
        foreach ($pattern in $excludePatterns) { if ("/$relative" -like $pattern.Deep -or $relative -like $pattern.Root) { continue fileLoop } }
        [pscustomobject]@{ Portable = "$($Entry.path)/$relative"; Path = $file }
    }
}

function New-RBManifest {
    param([Parameter(Mandatory)][string]$ProfileId, [Parameter(Mandatory)]$Context)
    $roots = [ordered]@{}
    foreach ($name in $Context.Roots.Keys) { if ($Context.Roots[$name]) { $roots[$name] = $Context.Roots[$name] } }
    [ordered]@{
        schemaVersion = 1
        runId         = [guid]::NewGuid().ToString()
        createdAt     = [DateTime]::UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [cultureinfo]::InvariantCulture)
        coreVersion   = $script:CoreVersion
        profileId     = $ProfileId
        machine       = Get-RBMachine
        status        = 'complete'
        roots         = $roots
        storage       = [ordered]@{ engine = 'archive'; filesPrefix = 'files/' }
        modules       = @()
    }
}

function New-RBBackup {
    <#
    .SYNOPSIS
    Sauvegarde les éléments cochés dans une archive chiffrée (Path) ou un dépôt (Repository). Ne modifie aucun réglage.
    .PARAMETER Known
    Éléments déjà vus. S'il est fourni, un élément nouveau et non choisi explicitement n'est pas sauvegardé, mais renvoyé dans NewItems.
    .PARAMETER Detections
    Détections déjà faites par Resolve-RBSelection : les modules concernés ne sont pas analysés une seconde fois.
    .OUTPUTS
    Résultat de Write-RBArchive, complété par le nombre d'éléments et l'état de chaque module.
    #>
    param(
        [Parameter(Mandatory)][object[]]$Module, [Parameter(Mandatory)][hashtable]$Config, [Parameter(Mandatory)][string]$ProfileId,
        [string]$Path, $Repository, [string[]]$Known, $Context = (New-RBContext), [scriptblock]$OnProgress, [switch]$Replace,
        [hashtable]$Detections = @{}
    )
    if (-not $Config.recipient) { throw (Get-RBText 'key.required') }
    $manifest = New-RBManifest $ProfileId $Context
    $files = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::OrdinalIgnoreCase)
    $detectedIds = @()
    $newItems = @()
    foreach ($m in $Module) {
        if ($OnProgress) { & $OnProgress $(if ($m.Manifest) { Get-RBLocalized $m.Manifest.name } else { $m.Id }) }
        $detected = $Detections[$m.Path] ?? (Invoke-RBDetect $m $Context)
        $detectedIds += @($detected.Items | ForEach-Object { "$($m.Id):$($_.Key)" })
        $chosen = @($detected.Items | Where-Object { Test-RBSelected "$($m.Id):$($_.Key)" $_.DefaultSelected $Config })
        if ($Known) {
            $unseen = @($chosen | Where-Object {
                $itemId = "$($m.Id):$($_.Key)"
                $itemId -notin $Known -and -not ($Config.include | Where-Object { $itemId -like $_ })
            })
            $newItems += @($unseen | ForEach-Object { "$($m.Id):$($_.Key)" })
            $chosen = @($chosen | Where-Object { $_ -notin $unseen })
        }
        if (-not $chosen -and $detected.Status -eq 'ok') { continue }
        $report = [ordered]@{
            id = $m.Id; version = $detected.Version; dataVersion = $(if ($m.Manifest) { $m.Manifest.dataVersion } else { 1 })
            status = $(if ($detected.Status -eq 'unavailable') { 'failed' } else { $detected.Status }); items = @()
        }
        $messages = @($detected.Messages)
        if ($chosen -and $m.Manifest.admin.collect -eq 'always' -and -not $Context.IsAdmin) {
            $report.status = 'needsAdmin'
            $messages += Get-RBText 'module.needsAdmin'
        }
        elseif ($chosen) {
            $run = Invoke-RBModuleFunction $m 'Collect' @{ Context = $Context; Items = $chosen }
            if ($run.Error) { $report.status = 'failed'; $messages += $run.Error }
            elseif ($run.Warnings) { $report.status = 'partial' }
            $messages += $run.Warnings
            $byKey = @{}; foreach ($i in $chosen) { $byKey[$i.Key] = $i }
            foreach ($collected in $run.Output | Where-Object { $_.PSTypeNames -contains 'RelicBox.Collected' }) {
                $item = $byKey[$collected.Key]
                if (-not $item) { continue }
                foreach ($entry in $collected.Entries | Where-Object { $_.type -in 'file', 'directory' }) {
                    $excludes = @(@($m.Manifest['excludes']) + @($entry['excludes']) | Where-Object { $_ })
                    foreach ($file in Get-RBEntryFiles $entry $Context $excludes) { $files[$file.Portable] = $file.Path }
                }
                $report.items += [ordered]@{ id = "$($m.Id):$($item.Key)"; name = $item.Name; sensitive = $item.Sensitive; entries = @($collected.Entries) }
            }
        }
        if ($messages) { $report.messages = @($messages) }
        if ($report.status -ne 'ok') { $manifest.status = 'partial' }
        $manifest.modules += $report
    }
    # « À classer » : aucun module ne connaît ces dossiers. Choisis explicitement, ils sont copiés tels quels.
    $loose = @(foreach ($id in $Config.include | Where-Object { $_ -match '^_unclassified:(UserProfile|RoamingAppData|LocalAppData)/([^/*?]+)$' }) {
            $null = $id -match '^_unclassified:(\w+)/(.+)$'
            $name = $Matches[2]
            $path = Join-Path $Context.Roots[$Matches[1]] $name
            if (-not (Test-Path -LiteralPath $path)) { continue }
            $entry = New-RBPathEntry $Context $path
            foreach ($file in Get-RBEntryFiles $entry $Context) { $files[$file.Portable] = $file.Path }
            [ordered]@{ id = $id; name = $name; sensitive = $true; entries = @($entry) }
        })
    if ($loose) { $manifest.modules += [ordered]@{ id = $script:LooseModule; version = $script:CoreVersion; dataVersion = 1; status = 'ok'; items = $loose } }
    $collectedCount = @($manifest.modules | ForEach-Object { $_.items }).Count
    if (-not $collectedCount) { throw (Get-RBText 'ui.restore.nothingSelected') }
    if ($OnProgress) { & $OnProgress (Get-RBText 'backup.writing') }
    $result = if ($Repository) { Write-RBSnapshot $manifest $files $Repository } else { Write-RBArchive $manifest $files $Config.recipient $Path -Replace:$Replace }
    $result | Add-Member -NotePropertyMembers @{
        Items = $collectedCount; Status = $manifest.status; Modules = $manifest.modules
        Detected = $detectedIds; NewItems = $newItems
    }
    Write-RBLog 'backup' @{ runId = $manifest.runId; status = $manifest.status; items = $result.Items; files = $result.Files; unreadable = $result.Unreadable.Count }
    $result
}
