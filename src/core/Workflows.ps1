# Orchestration partagée entre la CLI (relicbox.ps1) et l'interface WPF (src/ui/).

function ConvertTo-RBModuleId {
    <# Transforme un nom lisible en identifiant de module valide (minuscules, chiffres, tirets). #>
    param([Parameter(Mandatory)][string]$Name)
    ($Name.Normalize('FormD') -replace '\p{M}' -replace '[^A-Za-z0-9]+', '-').Trim('-').ToLowerInvariant()
}

function Format-RBSize {
    param([AllowNull()][double]$Bytes = 0)
    if (-not $Bytes -or $Bytes -le 0) { return '' }
    if ($Bytes -ge 1TB) { return '{0:N1} To' -f ($Bytes / 1TB) }
    if ($Bytes -ge 1GB) { return '{0:N1} Go' -f ($Bytes / 1GB) }
    if ($Bytes -ge 1MB) { return '{0:N1} Mo' -f ($Bytes / 1MB) }
    '{0:N0} Ko' -f [Math]::Ceiling($Bytes / 1KB)
}

function Invoke-RBAnalysis {
    <#
    .SYNOPSIS
    Inventorie le compte, trie les éléments et repère les nouveautés depuis le dernier inventaire/sauvegarde.
    #>
    param(
        [Parameter(Mandatory)][string]$DataPath,
        [Parameter(Mandatory)][object[]]$Module,
        $Context = (New-RBContext),
        [switch]$SkipUnclassified,
        [string]$OutputPath,
        [scriptblock]$OnProgress
    )
    $inventoryPath = Join-Path $DataPath 'inventories'
    $inventory = New-RBInventory -Module $Module -ProfileId (Get-RBProfileId $DataPath) -Context $Context -SkipUnclassified:$SkipUnclassified -OnProgress $OnProgress
    $new = @()
    if (-not $SkipUnclassified) {
        $previous = @(Get-ChildItem -Path $inventoryPath -Filter '*.inventory.json' -ErrorAction Ignore | Where-Object Name -NotLike '*.partiel.*' | Sort-Object Name) | Select-Object -Last 1
        if ($previous) {
            try { $new += @(Compare-RBInventory (Import-RBInventory $previous.FullName) $inventory | Where-Object Change -EQ 'added' | ForEach-Object Id) }
            catch { Write-Verbose "$_" }
        }
        $known = (Get-RBState $DataPath).known
        if ($known) {
            $new += @($inventory.items.id | Where-Object { $_ -notlike '_unclassified:*' -and $_ -notin $known })
        }
    }
    if (-not $OutputPath) {
        $name = "$([DateTime]::Now.ToString('yyyy-MM-dd_HHmmss'))$(if ($SkipUnclassified) { '.partiel' }).inventory.json"
        $OutputPath = Join-Path $inventoryPath $name
    }
    Export-RBInventory $inventory $OutputPath
    if ($OnProgress) { & $OnProgress (Get-RBText 'ui.triage.running') }
    $triage = Get-RBTriage $inventory.items $Context
    [pscustomobject]@{
        Inventory = $inventory
        Triage    = $triage
        New       = @($new | Where-Object { $_ } | Select-Object -Unique)
        Path      = $OutputPath
    }
}

function Invoke-RBArchiveBackup {
    <#
    .SYNOPSIS
    Sauvegarde vers un fichier d'archive chiffré en appliquant de façon identique les choix triés et la confidentialité.
    #>
    param(
        [Parameter(Mandatory)][string]$DataPath,
        [Parameter(Mandatory)][object[]]$Module,
        [Parameter(Mandatory)][string]$Path,
        $Context = (New-RBContext),
        [switch]$Reviewed,
        [switch]$Replace,
        [scriptblock]$OnProgress
    )
    $config = Get-RBConfig $DataPath
    $profileId = Get-RBProfileId $DataPath
    $known = if (-not $Reviewed -and -not $config.sorted) { [string[]](Get-RBState $DataPath).known }
    $detections = @{}
    if (-not $Reviewed -and $config.sorted) {
        $config = Resolve-RBSelection $config $Module $profileId $Context -Detections $detections
    }
    New-RBBackup -Module $Module -Config $config -ProfileId $profileId -Path $Path -Known $known -Context $Context -OnProgress $OnProgress -Replace:$Replace -Detections $detections
}

function Get-RBRestoreItem {
    <# Éléments d'une sauvegarde ouverte, avec le nom de leur module et leur groupe de tri. #>
    param(
        [Parameter(Mandatory)]$Manifest,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Module,
        $Context = (New-RBContext)
    )
    $modules = @{}; $categories = @{}
    foreach ($m in $Module) { if ($m.Manifest) { $modules[$m.Id] = Get-RBLocalized $m.Manifest.name; $categories[$m.Id] = $m.Manifest.category } }
    $items = @(foreach ($m in $Manifest.modules) {
            foreach ($i in $m.items) { @{ id = $i.id; name = $i.name; module = $(if ($m.id -ne $script:LooseModule) { $m.id }); category = $categories[$m.id] ?? 'other'; sensitive = $i.sensitive; defaultSelected = $true } }
        })
    $triage = Get-RBTriage $items $Context
    foreach ($i in $items) {
        $group = if (-not $i.module) { 'settings' } else { $triage[$i.id].Group }
        if ($group -eq 'skipped') { $group = if ($i.module -in 'winget', 'msstore') { 'software' } else { 'windows' } }
        [pscustomobject]@{ Id = $i.id; Name = $i.name; Module = $(if ($i.module) { $modules[$i.module] ?? $i.module } else { Get-RBText 'category.unclassified' }); Sensitive = $i.sensitive; Group = $group }
    }
}

function Format-RBRestorePlan {
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Plan, [switch]$Detail)
    $lines = @(foreach ($group in $Plan | Group-Object Kind) {
            $shown = @($group.Group | Where-Object { $Detail -or $_.State -ne 'same' })
            if (-not $shown) { continue }
            "$(Get-RBText "kind.$($group.Name)") ($($shown.Count))"
            foreach ($o in $shown) {
                if ($o.State -eq 'todo') { "  $($o.Label)" } else { "  $(Get-RBText "state.$($o.State)") : $($o.Label)" }
            }
            ''
        })
    $count = @{}
    foreach ($s in 'create', 'replace', 'same', 'todo') { $count[$s] = @($Plan | Where-Object State -EQ $s).Count }
    [pscustomobject]@{
        Text  = ($lines -join "`r`n").TrimEnd()
        Count = $count
    }
}

function Save-RBRestoreReport {
    <# Génère le rapport texte et JSON d'une restauration dans $DataPath/reports/. #>
    param(
        [Parameter(Mandatory)][string]$DataPath,
        [Parameter(Mandatory)][string]$Stamp,
        [Parameter(Mandatory)][string]$ArchivePath,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows,
        [string[]]$Missing = @(),
        [string]$UndoPath,
        [string]$UndoRecipient
    )
    $lines = @(
        foreach ($name in 'failed', 'manual', 'done', 'skipped') {
            $group = @($Rows | Where-Object Result -EQ $name)
            if (-not $group) { continue }
            "$(Get-RBText "result.$name") : $($group.Count)"
            if ($name -in 'failed', 'manual') { foreach ($r in $group) { "  $($r.Label)$(if ($r.Message) { " — $($r.Message)" })" } }
            ''
        }
        if ($Missing) { Get-RBText 'cli.notInPlace' ($Missing -join ', '); '' }
        if ($UndoPath) {
            Get-RBText 'cli.undoSaved' $UndoPath
            if ($UndoRecipient) { Get-RBText 'cli.undoRecipient' $UndoRecipient }
            ''
        }
        Get-RBText 'cli.signOut'
    )
    $dir = Join-Path $DataPath 'reports'
    $null = New-Item -ItemType Directory -Path $dir -Force
    $textPath = Join-Path $dir "$Stamp.txt"
    $jsonPath = Join-Path $dir "$Stamp.json"
    $lines | Set-Content -LiteralPath $textPath -Encoding utf8NoBOM
    [ordered]@{ archive = $ArchivePath; operations = @($Rows); missing = @($Missing); undo = $UndoPath; undoRecipient = $UndoRecipient } |
        ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $jsonPath -Encoding utf8NoBOM
    [pscustomobject]@{
        Text     = ($lines -join "`r`n").TrimEnd()
        TextPath = $textPath
        JsonPath = $jsonPath
        Done     = @($Rows | Where-Object Result -EQ 'done').Count
        Failed   = @($Rows | Where-Object Result -EQ 'failed').Count
    }
}
