# Contrôleur de la sauvegarde : accueil, triage, destination, planification et lancement.

function Get-DestinationLabel([string]$Location) { if ($Location -like 'rclone:*') { 'Google Drive' } else { $Location } }

function Get-ScheduleLabel {
    $s = $app.Schedule
    if (-not $s.Active) { return Get-RBText 'ui.schedule.off' }
    if ($s.Time -and $s.AtLogOn) { return Get-RBText 'ui.schedule.both' $s.Time }
    if ($s.Time) { Get-RBText 'ui.schedule.dailyAt' $s.Time } else { Get-RBText 'ui.schedule.logon' }
}

function New-Setting([string]$Label, [string]$Value, [string]$Step) {
    $action = Get-RBText 'ui.edit'
    [RelicBox.Setting]@{ Label = $Label; Value = $Value; Step = $Step; Action = $action; ActionName = "$action : $Label" }
}

function Find-NearbyBackup {
    if ($null -eq $app.Nearby) { $app.Nearby = "$(& $app.FindBackup (Split-Path $app.Root) | Select-Object -First 1)" }
    $app.Nearby
}

function Update-Setup {
    $config = Get-RBConfig $DataPath
    $state = Get-RBState $DataPath
    if (-not $app.Schedule) { $app.Schedule = & $app.GetSchedule }
    $sameRepo = -not $state.lastBackupLocation -or $state.lastBackupLocation -eq $config.destination
    $last = if ($sameRepo -and $state.lastBackup) { ([datetime]::Parse($state.lastBackup, [cultureinfo]::InvariantCulture)).ToLocalTime() }
    $app.LastBackup = $last

    $key = New-Setting (Get-RBText 'ui.key.title') (Get-RBText $(if ($config.recipient) { 'ui.row.keyReady' } else { 'ui.row.missing' })) 'key'
    $destination = New-Setting (Get-RBText 'ui.destination.label') $(if ($config.destination) { Get-DestinationLabel $config.destination } else { Get-RBText 'ui.row.missing' }) 'destination'
    $auto = New-Setting (Get-RBText 'ui.schedule.title') (Get-ScheduleLabel) 'auto'
    $chosen = @($app.Rows | Where-Object IsSelected)
    $items = New-Setting (Get-RBText 'ui.items.label') (Get-RBText 'ui.backup.selected' $chosen.Count $app.Rows.Count (Format-RBSize (($chosen | Measure-Object Size -Sum).Sum ?? 0))) 'items'
    $ui.HomeRows.ItemsSource = @($destination, $auto)
    $ui.SettingsRows.ItemsSource = @($key, $destination, $auto)
    $ui.SummaryRows.ItemsSource = @($items, $key, $destination, $auto)

    $nearby = if (-not $config.destination) { Find-NearbyBackup }
    $ready = [bool]($config.recipient -and $config.destination)
    $ui.HomeStart.Visibility = if ($ready) { 'Collapsed' } else { 'Visible' }
    $ui.HomeReady.Visibility = if ($ready) { 'Visible' } else { 'Collapsed' }
    if (-not $ready) {
        $ui.HomeTitle.Text = Get-RBText 'ui.home.welcome'
        $ui.HomeText.Text = Get-RBText 'ui.home.welcomeText'
        $ui.HomeBackupButton.Content = Get-RBText $(if ($config.recipient) { 'ui.home.resume' } else { 'ui.home.start' })
        $ui.HomeRestoreText.Text = if ($nearby) { Get-RBText 'ui.home.nearby' $nearby } else { Get-RBText 'ui.home.restoreText' }
        $first, $second = if ($nearby -and -not $config.recipient) { $ui.HomeRestoreButton, $ui.HomeBackupButton } else { $ui.HomeBackupButton, $ui.HomeRestoreButton }
        $first.SetResourceReference([Windows.FrameworkElement]::StyleProperty, 'AccentButtonStyle')
        $second.ClearValue([Windows.FrameworkElement]::StyleProperty)
    }
    else {
        $date = if ($last) { Get-RBText 'ui.backup.last' $last.ToString('dd.MM.yyyy HH:mm') }
        if ($state.lastError) { $ui.HomeTitle.Text = Get-RBText 'ui.home.failed'; $ui.HomeText.Text = (@((Get-RBText 'ui.backup.lastError' $state.lastError), $date) | Where-Object { $_ }) -join "`n" }
        elseif (-not $last) { $ui.HomeTitle.Text = Get-RBText 'ui.home.never'; $ui.HomeText.Text = Get-RBText 'ui.home.neverText' }
        elseif ($state.lastStatus -eq 'partial') {
            $ui.HomeTitle.Text = Get-RBText 'ui.home.partial'
            $omissions = if ($state.lastProblems) { (Get-RBText 'ui.backup.problems') + ' ' + (@($state.lastProblems) -join ' ; ') }
            $ui.HomeText.Text = (@($date, $omissions) | Where-Object { $_ }) -join "`n"
        }
        elseif (([datetime]::Now - $last).TotalDays -ge 14) { $ui.HomeTitle.Text = Get-RBText 'ui.home.old'; $ui.HomeText.Text = $date }
        else { $ui.HomeTitle.Text = Get-RBText 'ui.home.saved'; $ui.HomeText.Text = $date }
    }
    $ui.HomeNews.Visibility = if ($app.NewItems) { 'Visible' } else { 'Collapsed' }
    if ($app.NewItems) { $ui.HomeNewsText.Text = Get-RBText $(if ($config.sorted) { 'ui.home.added' } else { 'ui.home.news' }) $app.NewItems }
    $scheduleMoved = [bool]($app.Schedule.Active -and $app.Schedule.PSObject.Properties['WrongPath'] -and $app.Schedule.WrongPath)
    $ui.HomeScheduleMoved.Visibility = if ($scheduleMoved) { 'Visible' } else { 'Collapsed' }

    $ui.KeyText.Text = Get-RBText $(if ($config.recipient) { 'ui.key.present' } else { 'ui.key.absent' })
    $ui.KeyButton.Visibility = if ($config.recipient) { 'Visible' } else { 'Collapsed' }
    $ui.DestCurrent.Visibility = if ($config.destination) { 'Visible' } else { 'Collapsed' }
    if ($config.destination) { $ui.DestinationText.Text = Get-RBText 'ui.dest.current' (Get-DestinationLabel $config.destination) }
    $ui.KeepDaily.Text = "$($config.retention.daily)"; $ui.KeepWeekly.Text = "$($config.retention.weekly)"; $ui.KeepMonthly.Text = "$($config.retention.monthly)"
    if (-not $ui.SourcePath.Text) { $ui.SourcePath.Text = "$($config.destination ?? $nearby)" }
}

function Show-Items([bool]$Detail) {
    $ui.ItemsDetail.Visibility = if ($Detail) { 'Visible' } else { 'Collapsed' }
    $ui.ItemsSummary.Visibility = if ($Detail) { 'Collapsed' } else { 'Visible' }
    if (-not $Detail) { Update-Groups }
}

function Update-Group($Group, [string]$Id, [object[]]$Rows, [string]$TextKey, [bool]$CanToggle, [scriptblock]$Toggled) {
    $chosen = @($Rows | Where-Object IsSelected)
    $size = Format-RBSize (($Rows | Measure-Object Size -Sum).Sum ?? 0)
    if (-not $Group) {
        $view = Get-RBText 'ui.triage.view'
        $title = Get-RBText "ui.group.$Id"
        $Group = [RelicBox.Group]@{ Id = $Id; Title = $title; Text = Get-RBText $TextKey; Action = $view; ActionName = "$view : $title"; CanToggle = $CanToggle; Toggled = $Toggled }
    }
    $sorted = switch ($Id) { 'windows' { $Rows | Sort-Object { $_.Id -notlike 'windows-settings:*' } -Stable } 'skipped' { $Rows | Sort-Object Size -Descending } default { $Rows } }
    $names = @($sorted.Name | ForEach-Object { ($_ -replace '\s*\([^)]*\)' -replace '\s+(version\s+)?v?\d+(\.\d+)+.*$').Trim() } | Where-Object { $_ } | Select-Object -Unique)
    $Group.Examples = (@($names | Select-Object -First 6) -join ', ') + $(if ($names.Count -gt 6) { '…' })
    $Group.Refresh((Get-RBText 'ui.triage.count' $chosen.Count $Rows.Count) + $(if ($size) { "`n$size" }), $(if ($chosen.Count -eq $Rows.Count) { $true } elseif ($chosen) { $null } else { $false }))
    $Group
}

function Update-Groups {
    $byGroup = @{}
    foreach ($g in $app.Rows | Group-Object Group) { $byGroup[$g.Name] = @($g.Group) }
    $lists = @{ ask = @(); keep = @(); skip = @() }
    $shown = @{}; foreach ($g in @($ui.AskGroups.ItemsSource) + @($ui.KeepGroups.ItemsSource) + @($ui.SkipGroups.ItemsSource)) { if ($g) { $shown[$g.Id] = $g } }
    foreach ($id in $app.Groups.Keys) {
        $rows = $byGroup[$id]
        if (-not $rows) { continue }
        $group = Update-Group $shown[$id] $id $rows "ui.group.$id.text" ($app.Groups[$id] -eq 'ask') { param($Group, $Keep) Set-Rows @($app.Rows | Where-Object Group -EQ $Group.Id) $Keep; Update-Groups }
        $lists[$app.Groups[$id]] += $group
    }
    foreach ($pair in @($ui.AskGroups, $lists.ask), @($ui.KeepGroups, $lists.keep), @($ui.SkipGroups, $lists.skip)) {
        if ((@($pair[0].ItemsSource).Id -join ' ') -ne (@($pair[1]).Id -join ' ')) { $pair[0].ItemsSource = $pair[1] }
    }
    $ui.AskCard.Visibility = if ($lists.ask) { 'Visible' } else { 'Collapsed' }
    $ui.SkipCard.Visibility = if ($lists.skip) { 'Visible' } else { 'Collapsed' }
    $ui.ResetButton.Visibility = if ($app.Rows | Where-Object { $_.IsSelected -ne $_.Suggested }) { 'Visible' } else { 'Collapsed' }
    if ($app.StepId -eq 'items' -and $app.Rows) {
        $kept = @($app.Rows | Where-Object IsSelected)
        $ui.StepHint.Text = Get-RBText 'ui.triage.hint' $app.Rows.Count $kept.Count (Format-RBSize (($kept | Measure-Object Size -Sum).Sum ?? 0))
    }
}

function Open-Group($Group) {
    if (-not $Group) { return }
    Show-Items $true
    $ui.Search.Text = ''
    Select-Category $Group.Id
}

function Select-Category([string]$Value) {
    $choice = $ui.Categories.ItemsSource | Where-Object Value -EQ $Value
    if ($choice) { $ui.Categories.SelectedItem = $choice }
}

function Update-Items {
    $category = $ui.Categories.SelectedItem?.Value
    $search = $ui.Search.Text.Trim()
    $rows = switch ($category) {
        { $_ -in $null, '*' } { $app.Rows }
        '*new' { $app.Rows | Where-Object IsNew }
        'skipped' { $app.Rows | Where-Object Group -EQ $category | Sort-Object Size -Descending -Stable }
        default { $app.Rows | Where-Object Group -EQ $category }
    }
    $ui.Items.ItemsSource = @($rows | Where-Object { -not $search -or "$($_.Name) $($_.Detail)".Contains($search, [StringComparison]::CurrentCultureIgnoreCase) })
    $ui.SearchEmpty.Visibility = if ($search -and $ui.Items.Items.Count -eq 0) { 'Visible' } else { 'Collapsed' }
}

function Update-Selection {
    $chosen = @($app.Rows | Where-Object IsSelected)
    $ui.SelectionText.Text = Get-RBText 'ui.backup.selected' $chosen.Count $app.Rows.Count (Format-RBSize (($chosen | Measure-Object Size -Sum).Sum ?? 0))
}

function Set-Rows($Rows, [bool]$Value) {
    $app.Bulk = $true; foreach ($r in $Rows) { $r.IsSelected = $Value }; $app.Bulk = $false
    Update-Selection; Save-Selection
}

function Save-Selection {
    if (-not $app.Rows) { return }
    $config = Get-RBConfig $DataPath
    $present = @($app.Rows.Id)
    $config.include = @(@($config.include | Where-Object { $_ -notin $present }) + @($app.Rows | Where-Object { $_.IsSelected -and -not ($_.Default -and $_.Suggested) } | ForEach-Object Id))
    $config.exclude = @(@($config.exclude | Where-Object { $_ -notin $present }) + @($app.Rows | Where-Object { -not $_.IsSelected -and ($_.Default -or $_.Suggested) } | ForEach-Object Id))
    $private = @($app.Rows | Where-Object Group -EQ 'private')
    if ($private) { $config.private = -not ($private | Where-Object { -not $_.IsSelected }) }
    Save-RBConfig $DataPath $config
}

function Start-Analysis([scriptblock]$Then) {
    $app.Then = $Then
    Start-Work (Get-RBText 'ui.backup.analyzing') {
        $context = if ($options.Context) { $options.Context } else { New-RBContext }
        $modules = if ($options.Module) { $options.Module } else { @(Get-RBModule) }
        $names = @{}; foreach ($m in $modules) { if ($m.Manifest) { $names[$m.Id] = Get-RBLocalized $m.Manifest.name } }
        Invoke-RBAnalysis -DataPath $dataPath -Module $modules -Context $context -OnProgress { param($Id) $shared.Progress = $names[$Id] ?? $Id }
    } -Done {
        param($Output)
        $inventory = $Output[0].Inventory
        $config = Get-RBConfig $DataPath
        $app.Rows = @(foreach ($i in $inventory.items) {
                $row = [RelicBox.Row]::new()
                $triage = $Output[0].Triage[$i.id]
                $row.Group = $triage.Group; $row.Suggested = $triage.Keep
                $row.Id = $i.id; $row.Category = $i.category; $row.Name = $i.name; $row.Default = $i.defaultSelected; $row.IsNew = $i.id -in $Output[0].New
                $row.Detail = (@($(if ($row.IsNew) { Get-RBText 'ui.new' }), $triage.Reason, $i['description'], $i['path'], $(if ($i['details'] -and $i.details['version']) { "v$($i.details.version)" })) | Where-Object { $_ }) -join ' · '
                if (-not $row.Detail) { $row.Detail = Get-RBText 'ui.detected' }
                $row.Size = [long]($i['sizeBytes'] ?? 0); $row.SizeText = Format-RBSize $row.Size
                if ($i.sensitive) { $row.Badge = Get-RBText 'ui.sensitive' }
                $row.IsSelected = Test-RBSelected $i.id ($triage.Keep -or ($triage.Group -eq 'private' -and $config.private)) $config
                $row.add_PropertyChanged({ if (-not $app.Bulk) { Update-Selection; Save-Selection } })
                $row
            })
        $new = @($app.Rows | Where-Object IsNew)
        $choices = @([RelicBox.Choice]@{ Label = "$(Get-RBText 'ui.everything') ($($app.Rows.Count))"; Value = '*' }) +
        @(if ($new) { [RelicBox.Choice]@{ Label = "$(Get-RBText 'ui.backup.newOnly') ($($new.Count))"; Value = '*new' } }) +
        @(foreach ($id in $app.Groups.Keys) { $count = @($app.Rows | Where-Object Group -EQ $id).Count; if ($count) { [RelicBox.Choice]@{ Label = "$(Get-RBText "ui.group.$id") ($count)"; Value = $id } } })
        $ui.Categories.ItemsSource = $choices
        $ui.Categories.SelectedIndex = 0
        if ($app.NewItems) { Select-Category '*new' }
        Update-Items; Update-Selection; Update-Groups
        $problems = @($inventory.modules | Where-Object { $_.status -ne 'ok' } | ForEach-Object { "$($_.id) : $($_['messages'] -join ' ')" })
        $ui.Status.Text = if ($problems) { Get-RBText 'ui.backup.analyzedPartly' ($problems -join ' ; ') } else { Get-RBText 'ui.backup.analyzed' $app.Rows.Count }
        if ($app.Then) { & $app.Then }
    }
}

function Start-Backup([string]$ArchivePath) {
    $config = Get-RBConfig $DataPath
    $reviewed = [bool]$app.Rows
    if (-not $reviewed -and -not (Get-RBState $DataPath).known) {
        Show-Step 'items'
        if ($ArchivePath) { & $app.Notify (Get-RBText 'ui.backup.review') }
        return
    }
    if (-not $config.recipient -and -not (New-Key)) { return }
    if (-not $ArchivePath -and -not (Get-RBConfig $DataPath).destination) { Show-Step 'destination'; return }
    if ($reviewed -and -not ($app.Rows | Where-Object IsSelected)) { throw (Get-RBText 'ui.restore.nothingSelected') }
    Save-Selection
    $app.ToArchive = [bool]$ArchivePath
    Start-Work (Get-RBText 'ui.backup.running') {
        param($ArchivePath, $Reviewed)
        $extra = $options
        if ($ArchivePath) {
            $context = $options.Context ?? (New-RBContext)
            $modules = $options.Module ?? @(Get-RBModule)
            Invoke-RBArchiveBackup -DataPath $dataPath -Module $modules -Path $ArchivePath -Context $context -Reviewed:$Reviewed -Replace -OnProgress $progress
        }
        else { Invoke-RBRepositoryBackup -DataPath $dataPath -Automatic:(-not $Reviewed) -OnProgress $progress @extra }
    } @($ArchivePath, $reviewed) {
        param($Output)
        $r = $Output[0]
        $app.NewItems = @($r.NewItems | Where-Object { $_ }).Count
        $text = Get-RBText 'ui.backup.done' $r.Items $r.Files (Format-RBSize $r.Bytes) (Get-DestinationLabel $r.Path)
        if ($r.PSObject.Properties['Added']) { $text += ' ' + (Get-RBText 'ui.backup.added' $(if ($r.Added) { Format-RBSize $r.Added } else { '0 Ko' })) }
        if (-not $app.ToArchive -and $app.Page -eq 'PageWizard') {
            $app.Finished = $true
            $app.Current.Backup = 'items'
            $ui.StepTitle.Text = Get-RBText 'ui.run.doneTitle'
            $ui.StepHint.Text = $text
            $ui.SummaryCard.Visibility = 'Collapsed'; $ui.PortableCard.Visibility = 'Visible'
            $null = $ui.StepTitle.Focus()
        }
        else { $ui.Status.Text = $text }
        Update-Setup
        $problems = @($r.Unreadable) + @($r.Modules | Where-Object { $_.status -ne 'ok' } | ForEach-Object { "$($_.id) : $($_['messages'] -join ' ')" }) | Where-Object { $_ }
        if ($r.PSObject.Properties['MaintenanceError'] -and $r.MaintenanceError) { $problems += Get-RBText 'auto.maintenanceFailed' $r.MaintenanceError }
        if ($problems) { & $app.Notify ($text + "`n`n" + (Get-RBText 'ui.backup.problems') + "`n" + ($problems -join "`n")) }
        elseif ($app.ToArchive) { & $app.Notify $text }
    }
}

function Initialize-Destination {
    $current = (Get-RBConfig $DataPath).destination
    if (-not $current -and -not $ui.FolderPath.Text -and $app.Identity -and -not $app.IsArchive) { $current = $ui.SourcePath.Text }
    if (-not $current -and $ui.DestDrive.IsChecked) { return }
    if ($current -like 'rclone:*') { $ui.DestDrive.IsChecked = $true; return }
    $path = if ($current) { $current } else { $ui.FolderPath.Text.Trim() }
    $places = @($ui.Places.ItemsSource | Where-Object { $_ })
    $place = if ($path) { $places | Where-Object { try { (Resolve-RBLocation $_.Path) -eq (Resolve-RBLocation $path) } catch { $false } } | Select-Object -First 1 }
    elseif ($app.BestPlace) { $app.BestPlace }
    if ($place) { $place.IsSelected = $true; Select-Place $place }
    else { $ui.DestFolder.IsChecked = $true; $ui.FolderPath.Text = $path }
}

function Select-Place($Place) {
    foreach ($p in $ui.Places.ItemsSource) { if ($p -and $p -ne $Place) { $p.IsSelected = $false } }
    if ($Place) {
        $ui.DestFolder.IsChecked = $false; $ui.DestDrive.IsChecked = $false
        $ui.FolderPath.Text = $Place.Path
    }
    $ui.FolderPanel.Visibility = if ($ui.DestFolder.IsChecked) { 'Visible' } else { 'Collapsed' }
    Update-Step
}

function Find-Place {
    Start-Work (Get-RBText 'ui.dest.searching') { & $findPlaces } @() {
        param($Output)
        $app.BestPlace = $null
        $ui.Places.ItemsSource = @(foreach ($d in $Output | Where-Object { $_ }) {
                $place = [RelicBox.Place]@{ Path = $d.Path; Chosen = { param($Place) Select-Place $Place } }
                $safe = $d.Kind -in 'removable', 'otherDisk'
                $advised = $safe -and -not $app.BestPlace
                if ($advised) { $app.BestPlace = $place }
                $place.Label = (Get-RBText 'ui.place.name' $d.Drive) + $(if ($d.Label) { " ($($d.Label))" }) + $(if ($advised) { ' · ' + (Get-RBText 'ui.place.advised') })
                $place.Text = (Get-RBText "ui.place.$($d.Kind)") + ' ' + (Get-RBText 'ui.place.free' (Format-RBSize $d.Free) $d.Path)
                $place
            })
        $ui.PlacesCard.Visibility = if ($ui.Places.ItemsSource) { 'Visible' } else { 'Collapsed' }
        $ui.DestFolder.Content = Get-RBText $(if ($ui.Places.ItemsSource) { 'ui.dest.otherFolder' } else { 'ui.dest.folder' })
        Initialize-Destination
    }
}

function Test-NewDestination {
    $current = (Get-RBConfig $DataPath).destination
    if ($ui.DestDrive.IsChecked) { return $current -notlike 'rclone:*' }
    try { (Resolve-RBLocation $ui.FolderPath.Text.Trim()) -ne $current } catch { $true }
}

function Set-Destination {
    $drive = [bool]$ui.DestDrive.IsChecked
    $path = $ui.FolderPath.Text.Trim()
    if (-not (Get-RBConfig $DataPath).recipient) { if (-not (New-Key)) { return } }
    if (-not $drive) {
        if (-not $path) { return }
        $null = Resolve-RBLocation $path
        $home_ = [Environment]::GetFolderPath('UserProfile') + '\'
        if ("$path\".StartsWith($home_, [StringComparison]::OrdinalIgnoreCase) -and -not (& $app.Confirm (Get-RBText 'ui.dest.insideProfile'))) { return }
    }
    if ($drive -and -not (Confirm-Rclone)) { return }
    if (-not $app.Identity) {
        $answer = & $app.AskKey
        if (-not $answer) { return }
        if ((Get-RBRecipient $answer) -ne (Get-RBConfig $DataPath).recipient) { throw (Get-RBText 'ui.key.other') }
        $app.Identity = $answer.Trim()
    }
    Start-Work (Get-RBText $(if ($drive) { 'ui.dest.driveWait' } else { 'ui.dest.linking' })) {
        param($Path, $Identity)
        $location = if ($Path) { Resolve-RBLocation $Path } else { Connect-RBDrive $dataPath }
        $shared.Progress = Get-RBText 'ui.dest.linking'
        $null = Connect-RBRepository $location $Identity $dataPath
        $config = Get-RBConfig $dataPath
        $config.destination = $location
        Save-RBConfig $dataPath $config
        $location
    } @($(if (-not $drive) { $path }), $app.Identity) {
        param($Output)
        $ui.SourcePath.Text = "$($Output[-1])"
        Complete-Step
        $ui.Status.Text = Get-RBText 'ui.dest.linked' (Get-DestinationLabel $Output[-1])
    }
}

function Initialize-Schedule {
    $s = $app.Schedule = & $app.GetSchedule
    $suggest = -not $s.Active -and -not $app.AutoSeen -and -not $app.LastBackup
    $ui.Daily.IsChecked = $suggest -or [bool]$s.Time
    if ($s.Time) { $ui.DailyTime.Text = $s.Time }
    $ui.AtLogOn.IsChecked = [bool]$s.AtLogOn
    if ($s.NextRun) { $ui.Status.Text = Get-RBText 'ui.schedule.next' $s.NextRun.ToString('dd.MM.yyyy HH:mm') }
}

function Get-WantedTime { if ($ui.Daily.IsChecked) { $ui.DailyTime.Text.Trim() } else { '' } }
function Test-NewSchedule { (Get-WantedTime) -ne "$($app.Schedule.Time)" -or [bool]$ui.AtLogOn.IsChecked -ne [bool]$app.Schedule.AtLogOn }

function Save-Schedule {
    if (-not (Test-NewSchedule)) { return }
    $time = Get-WantedTime
    if ($ui.Daily.IsChecked -and $time -notmatch '^([01]\d|2[0-3]):[0-5]\d$') { throw (Get-RBText 'ui.schedule.badTime') }
    if (($time -or $ui.AtLogOn.IsChecked) -and -not (Get-RBConfig $DataPath).destination) { Show-Step 'destination'; throw (Get-RBText 'ui.setup.destination') }
    try { & $app.SetSchedule $time ([bool]$ui.AtLogOn.IsChecked) }
    finally { $app.Schedule = & $app.GetSchedule }
}
