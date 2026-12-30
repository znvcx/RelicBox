# Contrôleur de la restauration : ouverture, sélection, simulation, exécution et rapport.

function Show-Opened($Items) {
    $rows = @(foreach ($i in $Items) {
            $row = [RelicBox.Row]::new()
            $row.Id = $i.Id; $row.Name = $i.Name; $row.Detail = $i.Module; $row.Group = $i.Group; $row.IsSelected = $true
            if ($i.Sensitive) { $row.Badge = Get-RBText 'ui.sensitive' }
            $row
        })
    $app.RestoreRows = $rows
    $ui.ChooseGroups.ItemsSource = $null
    Show-Step 'choose'
}

function Show-RestoreItems([string]$Group) {
    $ui.ChooseSummary.Visibility = if ($Group) { 'Collapsed' } else { 'Visible' }
    $ui.ChooseDetail.Visibility = if ($Group) { 'Visible' } else { 'Collapsed' }
    $ui.RestoreItems.ItemsSource = @($app.RestoreRows | Where-Object { $Group -in '', '*' -or $_.Group -eq $Group })
    if ($Group) { $ui.ChooseTitle.Text = Get-RBText $(if ($Group -eq '*') { 'ui.everything' } else { "ui.group.$Group" }) } else { Update-RestoreGroups }
}

function Update-RestoreGroups {
    $shown = @{}; foreach ($g in $ui.ChooseGroups.ItemsSource) { if ($g) { $shown[$g.Id] = $g } }
    $groups = @(foreach ($id in 'software', 'settings', 'browsers', 'windows', 'private') {
            $rows = @($app.RestoreRows | Where-Object Group -EQ $id)
            if (-not $rows) { continue }
            $textKey = if ($id -eq 'private') { "ui.group.$id.restore" } else { "ui.group.$id.text" }
            Update-Group $shown[$id] $id $rows $textKey $true { param($Group, $Keep) foreach ($r in $app.RestoreRows) { if ($r.Group -eq $Group.Id) { $r.IsSelected = $Keep } }; Update-RestoreGroups }
        })
    if ((@($ui.ChooseGroups.ItemsSource).Id -join ' ') -ne ($groups.Id -join ' ')) { $ui.ChooseGroups.ItemsSource = $groups }
    if ($app.StepId -eq 'choose') { $ui.StepHint.Text = Get-RBText 'ui.choose.count' @($app.RestoreRows | Where-Object IsSelected).Count $app.RestoreRows.Count }
}

function Open-Source {
    $path = $ui.SourcePath.Text.Trim()
    $key = $ui.SourceKey.Password.Trim()
    if (-not $path) { throw (Get-RBText 'ui.restore.noSource') }
    if ($key) { $null = Get-RBRecipient $key } elseif ($app.Identity) { $key = $app.Identity }
    $app.OpenKey = $key
    if ($path -like '*.relicbox.age') {
        if (-not $key) { throw (Get-RBText 'ui.restore.noKey') }
        Start-Work (Get-RBText 'ui.restore.opening') {
            param($Path, $Key)
            $shared.Identity = $Key
            $shared.Opened = Open-RBArchive $Path $Key
            $modules = @{}; $categories = @{}
            foreach ($m in $options.Module ?? @(Get-RBModule)) { if ($m.Manifest) { $modules[$m.Id] = Get-RBLocalized $m.Manifest.name; $categories[$m.Id] = $m.Manifest.category } }
            $items = @(foreach ($m in $shared.Opened.Manifest.modules) {
                    foreach ($i in $m.items) { @{ id = $i.id; name = $i.name; module = $(if ($m.id -ne 'unclassified') { $m.id }); category = $categories[$m.id] ?? 'other'; sensitive = $i.sensitive; defaultSelected = $true } }
                })
            $triage = Get-RBTriage $items ($options.Context ?? (New-RBContext))
            foreach ($i in $items) {
                $group = if (-not $i.module) { 'settings' } else { $triage[$i.id].Group }
                if ($group -eq 'skipped') { $group = if ($i.module -in 'winget', 'msstore') { 'software' } else { 'windows' } }
                [pscustomobject]@{ Id = $i.id; Name = $i.name; Module = $(if ($i.module) { $modules[$i.module] ?? $i.module } else { Get-RBText 'category.unclassified' }); Sensitive = $i.sensitive; Group = $group }
            }
        } @($path, $key) { param($Output) Show-Opened $Output }
        return
    }
    Start-Work (Get-RBText 'ui.restore.opening') {
        param($Path, $Key)
        $location = Resolve-RBLocation $Path
        if ($location -notlike 'rclone:*' -and -not (Test-Path -LiteralPath (Join-Path $location 'config'))) { throw (Get-RBText 'ui.restore.notFound' $Path) }
        $shared.Identity = $Key
        $shared.Repository = New-RBRepository $location $dataPath -Password $Key
        if (-not $shared.Repository.Password) { throw (Get-RBText 'ui.restore.noKey') }
        Get-RBSnapshot $shared.Repository
    } @($path, $key) {
        param($Output)
        if (-not $Output) { throw (Get-RBText 'ui.restore.empty') }
        $ui.Snapshots.ItemsSource = @($Output | ForEach-Object {
                $statusSuffix = if ($_.Status -eq 'partial') { " — $(Get-RBText 'status.partial')" } else { '' }
                [RelicBox.Choice]@{ Label = "$($_.Time.ToString('dd.MM.yyyy HH:mm')) — $($_.Machine) — $($_.User)$statusSuffix"; Value = $_.Id }
            })
        $ui.Snapshots.SelectedIndex = 0
        Show-Step 'date'
    }
}

function Open-Snapshot {
    Start-Work (Get-RBText 'ui.restore.reading') {
        param($Id)
        $shared.Opened = Open-RBSnapshot $shared.Repository $Id
        $modules = @{}; $categories = @{}
        foreach ($m in $options.Module ?? @(Get-RBModule)) { if ($m.Manifest) { $modules[$m.Id] = Get-RBLocalized $m.Manifest.name; $categories[$m.Id] = $m.Manifest.category } }
        $items = @(foreach ($m in $shared.Opened.Manifest.modules) {
                foreach ($i in $m.items) { @{ id = $i.id; name = $i.name; module = $(if ($m.id -ne 'unclassified') { $m.id }); category = $categories[$m.id] ?? 'other'; sensitive = $i.sensitive; defaultSelected = $true } }
            })
        $triage = Get-RBTriage $items ($options.Context ?? (New-RBContext))
        foreach ($i in $items) {
            $group = if (-not $i.module) { 'settings' } else { $triage[$i.id].Group }
            if ($group -eq 'skipped') { $group = if ($i.module -in 'winget', 'msstore') { 'software' } else { 'windows' } }
            [pscustomobject]@{ Id = $i.id; Name = $i.name; Module = $(if ($i.module) { $modules[$i.module] ?? $i.module } else { Get-RBText 'category.unclassified' }); Sensitive = $i.sensitive; Group = $group }
        }
    } @($ui.Snapshots.SelectedItem.Value) {
        param($Output)
        Show-Opened $Output
        if ($shared.Opened.Manifest.status -eq 'partial') { $ui.Status.Text = Get-RBText 'ui.restore.partialSnapshot' }
    }
}

function Start-Plan {
    $ids = @($app.RestoreRows | Where-Object IsSelected | ForEach-Object Id)
    if (-not $ids) { throw (Get-RBText 'ui.restore.nothingSelected') }
    Start-Work (Get-RBText 'ui.restore.planning') {
        param($Ids)
        $shared.Context = New-RBRestoreContext $shared.Opened ($options.Context ?? (New-RBContext))
        $shared.Include = [string[]]@($Ids | ForEach-Object { [WildcardPattern]::Escape($_) })
        $shared.Plan = @(New-RBRestorePlan $shared.Opened ($options.Module ?? @(Get-RBModule)) $shared.Context -Include $shared.Include)
        Format-RBRestorePlan $shared.Plan
    } @(, $ids) {
        param($Output)
        $c = $Output[0].Count
        $app.PlanReady = $true; $app.PlanChanges = $c.create + $c.replace; $app.PlanReplaces = $c.replace
        Show-Step 'review'
        $ui.StepHint.Text = (Get-RBText 'cli.planCounts' $c.create $c.replace $c.same $c.todo) + ' ' + (Get-RBText $(if ($app.PlanChanges) { 'ui.restore.hint' } else { 'cli.nothingToDo' }))
        $ui.Report.Text = $Output[0].Text
        $ui.Report.ScrollToHome()
    }
}

function Start-Restore {
    $app.PlanReady = $false
    Start-Work (Get-RBText 'ui.restore.running') {
        $config = Get-RBConfig $dataPath
        $recipient = if ($shared.Identity) { Get-RBRecipient $shared.Identity } else { $config.recipient }
        if (-not $recipient) { throw (Get-RBText 'ui.restore.noKey') }
        if (-not $config.recipient) { $config.recipient = $recipient; Save-RBConfig $dataPath $config }
        $stamp = [DateTime]::Now.ToString('yyyy-MM-dd_HHmmss')
        $modules = $options.Module ?? @(Get-RBModule)
        $undo = New-RBUndoArchive $shared.Plan $shared.Context $recipient (Get-RBProfileId $dataPath) (Join-Path $dataPath "undo/$stamp.relicbox.age")
        $rows = @(Invoke-RBRestore $shared.Plan $shared.Opened $shared.Identity $modules $shared.Context -OnProgress $progress)
        $shared.Progress = Get-RBText 'ui.restore.verifying'
        $missing = @(Test-RBRestore $shared.Opened $modules $shared.Context -Include $shared.Include | Where-Object Status -EQ 'missing' | ForEach-Object ItemId)
        Save-RBRestoreReport -DataPath $dataPath -Stamp $stamp -ArchivePath $shared.Opened.Path -Rows $rows -Missing $missing -UndoPath $undo?.Path -UndoRecipient $(if ($undo) { $recipient })
    } @() {
        param($Output)
        $r = $Output[0]
        if ($app.OpenKey -and (Get-RBRecipient $app.OpenKey) -eq (Get-RBConfig $DataPath).recipient) { $app.Identity = $app.OpenKey }
        $app.Rows = @()
        Show-Step 'result'
        if ($r.Failed) { $ui.StepTitle.Text = Get-RBText 'ui.result.titleFailed' }
        $ui.StepHint.Text = (Get-RBText 'ui.restore.done' $r.Done $r.Failed) + ' ' + (Get-RBText 'cli.signOut')
        $ui.Report.Text = $r.Text + "`r`n`r`n" + (Get-RBText 'cli.report' $r.TextPath)
        $ui.Report.ScrollToHome()
    }
}

function Confirm-Restore {
    if ($app.PlanReplaces -gt 0 -and -not $shared.Identity) {
        $undoKey = & $app.AskKey
        if (-not $undoKey) { return }
        $undoKey = $undoKey.Trim()
        $null = Get-RBRecipient $undoKey
        if ($shared.Repository) {
            $null = Invoke-RBRestic $shared.Repository 'cat', 'config', '--no-lock' -Password $undoKey
        }
        $shared.Identity = $undoKey
    }
    if (-not (& $app.Confirm (Get-RBText 'ui.restore.confirm'))) { return }
    Start-Work (Get-RBText 'cli.restorePoint') { [bool](& $restorePoint) } @() {
        param($Output)
        if ($Output[-1] -or (& $app.Confirm (Get-RBText 'ui.restore.noRestorePoint'))) { Start-Restore }
    }
}
