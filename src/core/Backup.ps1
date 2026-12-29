# Sauvegarde : détection, sélection, collecte, archive.

function Get-RBEntryFiles {
    <# Fichiers réels d'une entrée, sans caches, liens ni motifs exclus. #>
    param([Parameter(Mandatory)]$Entry, [Parameter(Mandatory)]$Context, [string[]]$Exclude = @())
    $path = Resolve-RBPortablePath $Entry.path $Context.Roots
    if ($Entry.type -eq 'file') { return [pscustomobject]@{ Portable = $Entry.path; Path = $path } }
    foreach ($file in [RelicBox.Disk]::List($path, $script:ExcludedDirectories)) {
        $relative = $file.Substring($path.TrimEnd('\').Length + 1).Replace('\', '/')
        $name = [IO.Path]::GetFileName($file)
        if ($script:ExcludedFiles | Where-Object { $name -like $_ }) { continue }
        # « **/x » vise un nom à n'importe quelle profondeur.
        if ($Exclude | Where-Object { "/$relative" -like ('/' + ($_ -replace '^\*\*/', '*/')) -or $relative -like ($_ -replace '^\*\*/', '') }) { continue }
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
    Sauvegarde les éléments cochés dans une archive chiffrée. Ne modifie aucun réglage.
    .OUTPUTS
    Résultat de Write-RBArchive, complété par le nombre d'éléments et l'état de chaque module.
    #>
    param(
        [Parameter(Mandatory)][object[]]$Module, [Parameter(Mandatory)][hashtable]$Config, [Parameter(Mandatory)][string]$ProfileId,
        [Parameter(Mandatory)][string]$Path, $Context = (New-RBContext), [scriptblock]$OnProgress
    )
    if (-not $Config.recipient) { throw (Get-RBText 'key.required') }
    $manifest = New-RBManifest $ProfileId $Context
    $files = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($m in $Module) {
        if ($OnProgress) { & $OnProgress $m.Id }
        $detected = Invoke-RBDetect $m $Context
        $chosen = @($detected.Items | Where-Object { Test-RBSelected "$($m.Id):$($_.Key)" $_.DefaultSelected $Config })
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
                    foreach ($file in Get-RBEntryFiles $entry $Context @($m.Manifest['excludes'] | Where-Object { $_ })) { $files[$file.Portable] = $file.Path }
                }
                $report.items += [ordered]@{ id = "$($m.Id):$($item.Key)"; name = $item.Name; sensitive = $item.Sensitive; entries = @($collected.Entries) }
            }
        }
        if ($messages) { $report.messages = @($messages) }
        if ($report.status -ne 'ok') { $manifest.status = 'partial' }
        $manifest.modules += $report
    }
    if ($OnProgress) { & $OnProgress 'archive' }
    $result = Write-RBArchive $manifest $files $Config.recipient $Path
    $result | Add-Member -NotePropertyMembers @{
        Items = @($manifest.modules | ForEach-Object { $_.items }).Count; Status = $manifest.status; Modules = $manifest.modules
    }
    Write-RBLog 'backup' @{ runId = $manifest.runId; status = $manifest.status; items = $result.Items; files = $result.Files; unreadable = $result.Unreadable.Count }
    $result
}
