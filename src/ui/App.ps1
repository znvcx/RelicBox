#requires -Version 7.5
<#
.SYNOPSIS
Interface graphique de RelicBox (point d'entrée et câblage des contrôleurs).
.PARAMETER TestSetup
Réservé aux tests : script chargé dans le fil de travail pour y définir un faux compte. La fenêtre n'est alors pas affichée.
#>
param([string]$DataPath = (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'RelicBox'), [string]$TestSetup)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, System.Windows.Forms
$coreManifest = Join-Path $PSScriptRoot '../core/RelicBox.psd1'
Import-Module $coreManifest -Force -Global
Set-RBLogPath (Join-Path $DataPath 'logs')

foreach ($layer in 'Desktop', 'Models', 'AsyncRunner', 'Dialogs', 'BackupController', 'RestoreController', 'SettingsController') {
    . (Join-Path $PSScriptRoot "$layer.ps1")
}

# Thème de Windows 11, clair ou sombre selon le système, pour toutes les fenêtres.
$application = [Windows.Application]::Current ?? [Windows.Application]::new()
$application.ShutdownMode = 'OnExplicitShutdown'
$application.ThemeMode = [Windows.ThemeMode]::System

$ui = Import-Xaml 'MainWindow'
$app = @{
    Rows = @(); RestoreRows = @(); Nearby = $null; Identity = $null; Busy = $false; Task = $null
    Page = 'PageHome'; Flow = 'Backup'; StepId = $null; Return = $null; Current = @{ Backup = 'items'; Restore = 'source' }
    Schedule = $null; AutoSeen = $false; LastBackup = $null; NewItems = 0; Finished = $false
    IsArchive = $false; PlanReady = $false; PlanChanges = 0
    Root = Split-Path (Split-Path $PSScriptRoot)
    Groups = [ordered]@{ software = 'keep'; settings = 'keep'; browsers = 'keep'; windows = 'keep'; private = 'ask'; skipped = 'skip' }
    # Remplacés par les tests, pour répondre à la place de l'utilisateur.
    Confirm = { param($Text) (Show-Prompt $Text).Ok }
    Notify = { param($Text) $null = [Windows.MessageBox]::Show($ui.Window, $Text, 'RelicBox', 'OK', 'Information') }
    AskKey = { (Show-Prompt (Get-RBText 'ui.key.ask') -Secret).Value }
    FindBackup = { param($Folder) Find-RBBackupFolder $Folder }
    GetSchedule = { Get-RBSchedule }
    SetSchedule = { param($Time, $AtLogOn) Set-RBSchedule -Time $Time -AtLogOn:$AtLogOn }
}

$runner = Initialize-RBAsyncRunner -CoreManifest $coreManifest -DataPath $DataPath -TestSetup $TestSetup
$shared = $runner.Shared
$runspace = $runner.Runspace
$timer = Start-RBDispatchTimer

function Add-Click($Control, [scriptblock]$Action) {
    $Control.Tag = $Action
    $Control.Add_Click({ param($Source) try { & $Source.Tag } catch { & $app.Notify (Protect-RBText $_.Exception.Message) } })
}

function Add-ListClick($Control, [scriptblock]$Action) {
    $Control.Tag = $Action
    $Control.AddHandler([Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler] {
            param($Source, $EventArgs)
            try { & $Source.Tag $EventArgs.OriginalSource.DataContext } catch { & $app.Notify (Protect-RBText $_.Exception.Message) }
        })
}

function Add-GroupClick($Control, [scriptblock]$Action) {
    $Control.Tag = $Action
    $Control.AddHandler([Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler] {
            param($Source, $EventArgs)
            if ($EventArgs.OriginalSource -isnot [Windows.Controls.CheckBox]) { try { & $Source.Tag $EventArgs.OriginalSource.DataContext } catch { & $app.Notify (Protect-RBText $_.Exception.Message) } }
        })
}

# Retrait du bouton d'effacement sur les champs numériques étroits.
foreach ($box in $ui.KeepDaily, $ui.KeepWeekly, $ui.KeepMonthly, $ui.DailyTime) {
    $box.Add_GotKeyboardFocus({
            param($Source)
            $button = $Source.Template.FindName('DeleteButton', $Source)
            if ($button) { $button.Visibility = 'Collapsed' }
        })
}

# --- Définition des assistants --------------------------------------------

$app.Flows = @{
    Backup  = @(
        @{ Id = 'items'; Panel = 'StepItems'; Label = 'ui.items.label'; Title = 'ui.backup.title'; Hint = 'ui.backup.hint'
            Enter = { Show-Items $false; if (-not $app.Rows) { Start-Analysis } }; Complete = { [bool]$app.Rows }; Ready = { [bool]$app.Rows }
            Go = { if (-not ($app.Rows | Where-Object IsSelected)) { throw (Get-RBText 'ui.restore.nothingSelected') }; Save-Selection; $config = Get-RBConfig $DataPath; $config.sorted = $true; Save-RBConfig $DataPath $config; Complete-Step }
        }
        @{ Id = 'key'; Panel = 'StepKey'; Label = 'ui.key.short'; Title = 'ui.key.title'; Hint = 'ui.key.hint'; Default = $true
            Complete = { [bool](Get-RBConfig $DataPath).recipient }
            Next = { if (-not (Get-RBConfig $DataPath).recipient) { Get-RBText 'ui.key.create' } }
            Go = { if ((Get-RBConfig $DataPath).recipient -or (New-Key)) { Complete-Step } }
        }
        @{ Id = 'destination'; Panel = 'StepDestination'; Label = 'ui.destination.label'; Title = 'ui.dest.title'; Hint = 'ui.dest.hint'; Default = $true
            Enter = { Initialize-Destination; Find-Place }; Complete = { [bool](Get-RBConfig $DataPath).destination }
            Next = { if (Test-NewDestination) { Get-RBText $(if ($ui.DestDrive.IsChecked) { 'ui.dest.drive' } else { 'ui.dest.use' }) } }
            Ready = { $ui.DestDrive.IsChecked -or $ui.FolderPath.Text.Trim() }
            Go = { if (Test-NewDestination) { Set-Destination } else { Complete-Step } }
        }
        @{ Id = 'auto'; Panel = 'StepAuto'; Label = 'ui.schedule.short'; Title = 'ui.schedule.title'; Hint = 'ui.schedule.intro'; Default = $true
            Enter = { Initialize-Schedule }; Complete = { $app.Schedule.Active -or $app.AutoSeen -or $app.LastBackup }
            Next = { if (Test-NewSchedule) { Get-RBText $(if ($app.Return) { 'ui.save' } elseif ($ui.Daily.IsChecked -or $ui.AtLogOn.IsChecked) { 'ui.schedule.enable' } else { 'ui.schedule.disable' }) } }
            Go = { Save-Schedule; $app.AutoSeen = $true; Complete-Step }
        }
        @{ Id = 'backup'; Panel = 'StepBackup'; Label = 'ui.run.label'; Title = 'ui.run.title'; Hint = 'ui.run.hint'
            Enter = { $ui.SummaryCard.Visibility = 'Visible'; $ui.PortableCard.Visibility = 'Collapsed'; if (-not $app.Rows) { Start-Analysis { Update-Setup } } }
            Complete = { $app.Finished }; Ready = { [bool]$app.Rows }
            Next = { Get-RBText $(if ($app.Finished) { 'ui.finish' } else { 'ui.backup.now' }) }
            Go = { if ($app.Finished) { Show-Page 'PageHome' } else { Start-Backup } }
        }
    )
    Restore = @(
        @{ Id = 'source'; Panel = 'StepSource'; Label = 'ui.source.label'; Title = 'ui.source.title'; Hint = 'ui.source.hint'; Default = $true
            Enter = { Update-SourceControls }
            Next = { Get-RBText 'ui.restore.open' }; Ready = { [bool]$ui.SourcePath.Text.Trim() }; Go = { Open-Source }
        }
        @{ Id = 'date'; Panel = 'Snapshots'; Label = 'ui.date.label'; Title = 'ui.date.title'; Hint = 'ui.date.hint'; Default = $true
            Ready = { [bool]$ui.Snapshots.SelectedItem }; Go = { Open-Snapshot }
        }
        @{ Id = 'choose'; Panel = 'StepChoose'; Label = 'ui.choose.label'; Title = 'ui.choose.title'; Hint = 'ui.choose.hint'
            Enter = { Show-RestoreItems }
            Next = { Get-RBText 'ui.restore.plan' }; Ready = { @($app.RestoreRows).Count -gt 0 }; Go = { Start-Plan }
        }
        @{ Id = 'review'; Panel = 'StepReport'; Label = 'ui.review.label'; Title = 'ui.review.title'; Hint = 'ui.restore.hint'
            Next = { Get-RBText $(if ($app.PlanReady) { 'ui.restore.run' } else { 'ui.restore.planAgain' }) }
            Ready = { -not $app.PlanReady -or $app.PlanChanges -gt 0 }; Go = { if ($app.PlanReady) { Confirm-Restore } else { Start-Plan } }
        }
        @{ Id = 'result'; Panel = 'StepReport'; Label = 'ui.result.label'; Title = 'ui.result.title'; Hint = 'cli.signOut'
            Next = { Get-RBText 'ui.finish' }; Go = { Show-Page 'PageHome' }
        }
    )
}

function Get-Steps { @($app.Flows[$app.Flow] | Where-Object { $_.Id -ne 'date' -or -not $app.IsArchive }) }
function Get-Step { $app.Flows[$app.Flow] | Where-Object { $_.Id -eq $app.StepId } }

function Show-Step {
    param([string]$Id, [string]$Return)
    $app.Flow = if ($app.Flows.Backup.Id -contains $Id) { 'Backup' } else { 'Restore' }
    $app.StepId = $Id; $app.Return = $Return; $app.Finished = $Id -eq 'result'
    if (-not $Return) { $app.Current[$app.Flow] = $Id }
    $step = Get-Step
    foreach ($panel in $ui.Steps.Children) { $panel.Visibility = if ($panel.Name -eq $step.Panel) { 'Visible' } else { 'Collapsed' } }
    $ui.StepTitle.Text = Get-RBText $step.Title
    $ui.StepHint.Text = Get-RBText $step.Hint
    $ui.ProtectCard.Visibility = if ($Id -eq 'result' -and -not (Get-RBConfig $DataPath).destination) { 'Visible' } else { 'Collapsed' }
    $ui.NextButton.IsDefault = [bool]$step.Default
    Update-Setup
    Show-Page 'PageWizard'
    if ($step.Enter) { & $step.Enter }
    Update-Step
    $null = $ui.StepTitle.Focus()
}

function Update-Step {
    if (-not $app.StepId) { return }
    $step = Get-Step
    $label = if ($step.Next) { & $step.Next }
    $ui.NextButton.Content = if ($label) { $label } else { Get-RBText $(if ($app.Return) { 'ui.finish' } else { 'ui.next' }) }
    $ui.NextButton.IsEnabled = if ($step.Ready) { [bool](& $step.Ready) } else { $true }
    $steps = Get-Steps
    $index = [array]::IndexOf(@($steps.Id), $app.StepId)
    $ui.BackButton.Visibility = if ($app.Return -or ($index -gt 0 -and -not $app.Finished)) { 'Visible' } else { 'Collapsed' }
    $ui.Stepper.Visibility = if ($app.Return) { 'Collapsed' } else { 'Visible' }
    $open = $app.Flow -eq 'Backup'
    $ui.Stepper.ItemsSource = @(for ($i = 0; $i -lt $steps.Count; $i++) {
            $done = if ($app.Flow -eq 'Backup') { [bool](& $steps[$i].Complete) } else { $i -lt $index -or $app.Finished }
            $name = Get-RBText $steps[$i].Label
            [RelicBox.Step]@{
                Id = $steps[$i].Id; Label = $name; Current = $i -eq $index
                Enabled = -not $app.Finished -and $(if ($app.Flow -eq 'Backup') { $open } else { $i -le $index })
                Mark = if ($done -and $i -ne $index) { "$([char]0xE73E)" } else { "$($i + 1)" }
                Dimmed = -not $done -and -not $open -and $i -ne $index
                FullName = (Get-RBText 'ui.step' ($i + 1) $steps.Count $name) + $(if ($i -eq $index) { ', ' + (Get-RBText 'ui.step.current') } elseif ($done) { ', ' + (Get-RBText 'ui.step.done') })
            }
            $open = $open -and $done
        })
}

function Complete-Step {
    if ($app.Return) { Close-Step; return }
    $steps = Get-Steps
    $rest = @($steps | Select-Object -Skip ([array]::IndexOf(@($steps.Id), $app.StepId) + 1))
    $next = $rest | Where-Object { -not (& $_.Complete) } | Select-Object -First 1
    Show-Step ($next ?? $rest[-1]).Id
}

function Close-Step { if ($app.Return -like 'Page*') { Show-Page $app.Return } else { Show-Step $app.Return } }

function Show-Page([string]$Name) {
    $app.Page = $Name
    $ui.Status.Text = ''
    foreach ($page in $ui.Pages.Children) { $page.Visibility = if ($page.Name -eq $Name) { 'Visible' } else { 'Collapsed' } }
    $tag = switch ($Name) { 'PageHome' { 'Home' } 'PageWizard' { if (-not $app.Return) { $app.Flow } } default { 'Settings' } }
    if ($tag) { $app.Moving = $true; $ui.Nav.SelectedItem = $ui.Nav.Items | Where-Object Tag -EQ $tag; $app.Moving = $false }
    switch ($Name) { 'PageHome' { Update-Setup } 'PageSettings' { Update-Setup; Update-Telemetry } 'PageModules' { Update-Modules } 'PageLog' { Update-Log } }
}

function Update-SourceControls {
    $ui.SourceKeyHint.Text = Get-RBText $(if ($app.IsArchive) { 'ui.restore.keyHintArchive' } else { 'ui.restore.keyHint' })
    $ui.SourceDriveChange.Visibility = if (Test-Path -LiteralPath (Join-Path $DataPath 'rclone.conf')) { 'Visible' } else { 'Collapsed' }
}

function Open-Nav {
    if ($app.Moving -or $app.Busy) { return }
    try {
        switch ($ui.Nav.SelectedItem.Tag) {
            'Home' { Show-Page 'PageHome' }
            'Settings' { Show-Page 'PageSettings' }
            default { if ($app.Current.Restore -eq 'result') { $app.Current.Restore = 'source' }; Show-Step $app.Current[$_] }
        }
    }
    catch { & $app.Notify (Protect-RBText $_.Exception.Message) }
}

# --- Câblage des événements -----------------------------------------------

Add-Click $ui.NextButton { & (Get-Step).Go }
Add-Click $ui.BackButton {
    if ($app.Return) { Close-Step; return }
    $steps = Get-Steps
    Show-Step $steps[[array]::IndexOf(@($steps.Id), $app.StepId) - 1].Id
}
Add-ListClick $ui.Stepper { param($Row) Show-Step $Row.Id }
Add-ListClick $ui.HomeRows { param($Row) Show-Step $Row.Step 'PageHome' }
Add-ListClick $ui.SettingsRows { param($Row) Show-Step $Row.Step 'PageSettings' }
Add-ListClick $ui.SummaryRows { param($Row) Show-Step $Row.Step 'backup' }

Add-Click $ui.HomeBackupButton { Show-Step $app.Current.Backup }
Add-Click $ui.HomeRestoreButton { if ($app.Current.Restore -eq 'result') { $app.Current.Restore = 'source' }; Show-Step $app.Current.Restore }
Add-Click $ui.HomeNow { Start-Backup }
Add-Click $ui.HomeReview { Show-Step 'items' }
Add-Click $ui.HomeNewsButton { Show-Step 'items'; Show-Items $true; Select-Category '*new' }
Add-Click $ui.HomeScheduleFix {
    $s = $app.Schedule
    try { & $app.SetSchedule $s.Time ([bool]$s.AtLogOn) }
    finally { $app.Schedule = & $app.GetSchedule }
    Update-Setup
}

foreach ($c in $ui.AskGroups, $ui.KeepGroups, $ui.SkipGroups) { Add-GroupClick $c { param($Group) Open-Group $Group } }
Add-Click $ui.DetailButton { Show-Items $true; Select-Category '*' }
Add-Click $ui.SummaryButton { Show-Items $false }
Add-Click $ui.ResetButton {
    if (-not (& $app.Confirm (Get-RBText 'ui.triage.confirmReset'))) { return }
    $app.Bulk = $true; foreach ($r in $app.Rows) { $r.IsSelected = $r.Suggested }; $app.Bulk = $false
    Update-Selection; Save-Selection; Update-Groups
}
Add-Click $ui.AnalyzeButton { Start-Analysis }
Add-Click $ui.ExportButton {
    $dialog = [Microsoft.Win32.SaveFileDialog]::new()
    $dialog.Filter = 'RelicBox (*.relicbox.age)|*.relicbox.age'
    $dialog.FileName = "$([DateTime]::Now.ToString('yyyy-MM-dd_HHmm')).relicbox.age"
    if (-not $dialog.ShowDialog($ui.Window)) { return }
    Start-Backup $dialog.FileName
}
$ui.Categories.Add_SelectionChanged({ Update-Items })
$ui.Search.Add_TextChanged({ Update-Items })
Add-Click $ui.SelectAllButton { Set-Rows $ui.Items.ItemsSource $true }
Add-Click $ui.SelectNoneButton { Set-Rows $ui.Items.ItemsSource $false }

Add-Click $ui.KeyButton { if (New-Key) { Show-Step 'destination' } }
Add-Click $ui.KeyExistingButton { if (Use-ExistingKey) { Show-Step 'destination' } }
Add-Click $ui.FolderBrowse { $folder = Select-Folder; if ($folder) { $ui.FolderPath.Text = $folder; $ui.DestFolder.IsChecked = $true } }
Add-Click $ui.DestRelink { Initialize-Destination; Set-Destination }
$ui.FolderPath.Add_TextChanged({ Update-Step })
$ui.FolderPath.Add_GotKeyboardFocus({ $ui.DestFolder.IsChecked = $true })
foreach ($c in $ui.DestFolder, $ui.DestDrive) { $c.Add_Checked({ Select-Place $null }) }

Add-Click $ui.RetentionSave {
    $values = $ui.KeepDaily.Text, $ui.KeepWeekly.Text, $ui.KeepMonthly.Text
    if ($values | Where-Object { $_ -notmatch '^\d{1,3}$' }) { throw (Get-RBText 'ui.dest.badNumber') }
    if (-not ($values | Where-Object { [int]$_ -gt 0 })) { throw (Get-RBText 'ui.dest.badNumber') }
    $config = Get-RBConfig $DataPath
    $config.retention = @{ daily = [int]$values[0]; weekly = [int]$values[1]; monthly = [int]$values[2] }
    Save-RBConfig $DataPath $config
    $ui.Status.Text = Get-RBText 'ui.saved'
}
foreach ($c in $ui.PortableButton, $ui.PortableNow) { Add-Click $c { Copy-App } }
Add-Click $ui.ModulesButton { Show-Page 'PageModules' }
Add-Click $ui.LogButton { Show-Page 'PageLog' }
foreach ($c in $ui.ModulesBack, $ui.LogBack) { Add-Click $c { Show-Page 'PageSettings' } }

Add-GroupClick $ui.ChooseGroups { param($Group) Show-RestoreItems $Group.Id }
Add-Click $ui.ChooseDetailButton { Show-RestoreItems '*' }
Add-Click $ui.ChooseSummaryButton { Show-RestoreItems }
Add-Click $ui.SourceFolder { $folder = Select-Folder; if ($folder) { $ui.SourcePath.Text = $folder } }
Add-Click $ui.SourceArchive {
    $dialog = [Microsoft.Win32.OpenFileDialog]::new()
    $dialog.Filter = 'RelicBox (*.relicbox.age)|*.relicbox.age'
    if ($dialog.ShowDialog($ui.Window)) { $ui.SourcePath.Text = $dialog.FileName }
}
Add-Click $ui.SourceDrive {
    if (-not (Confirm-Rclone)) { return }
    Start-Work (Get-RBText 'ui.dest.driveWait') {
        try { $null = Get-RBRcloneEnvironment $dataPath; if (Test-Path -LiteralPath (Join-Path $dataPath 'rclone.conf')) { return 'rclone:relicbox-drive:RelicBox' } } catch { }
        Connect-RBDrive $dataPath
    } @() { param($Output) $ui.SourcePath.Text = "$($Output[-1])"; Update-SourceControls }
}
Add-Click $ui.SourceDriveChange {
    if (-not (Confirm-Rclone)) { return }
    Start-Work (Get-RBText 'ui.dest.driveWait') {
        Connect-RBDrive $dataPath
    } @() { param($Output) $ui.SourcePath.Text = "$($Output[-1])"; Update-SourceControls }
}
$ui.SourcePath.Add_TextChanged({ $app.IsArchive = $ui.SourcePath.Text.Trim() -like '*.relicbox.age'; Update-SourceControls; Update-Step })
Add-Click $ui.RestoreAllButton { foreach ($r in $ui.RestoreItems.ItemsSource) { $r.IsSelected = $true } }
Add-Click $ui.RestoreNoneButton { foreach ($r in $ui.RestoreItems.ItemsSource) { $r.IsSelected = $false } }
Add-Click $ui.ProtectButton { Show-Step 'items' }

foreach ($c in $ui.Daily, $ui.AtLogOn) { $c.Add_Checked({ Update-Step }); $c.Add_Unchecked({ Update-Step }) }
$ui.DailyTime.Add_TextChanged({ Update-Step })

$ui.ModuleList.Add_SelectionChanged({ $ui.ModuleRemove.IsEnabled = $ui.ModuleList.SelectedItem -and -not $ui.ModuleList.SelectedItem.Default })
Add-Click $ui.ModuleInstall { $folder = Select-Folder; if ($folder) { Install-Reviewed $folder } }
Add-Click $ui.ModuleRemove {
    $row = $ui.ModuleList.SelectedItem
    if (& $app.Confirm (Get-RBText 'ui.modules.confirmRemove' $row.Name)) { Uninstall-RBModule $row.Id; Update-Modules }
}
Add-Click $ui.ModuleNew {
    $answer = Show-Prompt (Get-RBText 'ui.modules.askName') -AskText
    if (-not $answer.Value) { return }
    $id = ConvertTo-RBModuleId $answer.Value
    $folder = New-RBModuleFromTemplate -Id $id -Name $answer.Value
    Update-Modules
    Start-Process explorer.exe $folder
}
Add-Click $ui.ModuleCatalog {
    Start-Work (Get-RBText 'ui.modules.loading') { Get-RBCatalog } @() {
        param($Output)
        $entries = @($Output | Where-Object { $_ })
        if (-not $entries) { & $app.Notify (Get-RBText 'ui.modules.emptyCatalog'); return }
        $answer = Show-Prompt (Get-RBText 'ui.modules.pick') -Choices @($entries | ForEach-Object { [RelicBox.Choice]@{ Label = "$(Get-RBLocalized $_.name) $($_.version) — $(Get-RBLocalized $_.description)"; Value = $_.id } })
        if (-not $answer.Value) { return }
        $entry = $entries | Where-Object { $_.id -eq $answer.Value }
        Start-Work (Get-RBText 'ui.modules.loading') { param($Entry) Save-RBCatalogModule $Entry } @($entry) {
            param($Folder)
            $path = $Folder[-1]
            try { Install-Reviewed $path }
            finally {
                $temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')
                $dir = [IO.Path]::GetFullPath($path)
                while ($dir -and (Split-Path $dir -Parent).TrimEnd('\') -ne $temp) { $dir = Split-Path $dir -Parent }
                if ($dir -and (Split-Path $dir -Leaf) -like 'relicbox-*') { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction Ignore }
            }
        }
    }
}

Add-Click $ui.AskYes { Complete-TelemetryQuestion $true }
Add-Click $ui.AskNo { Complete-TelemetryQuestion $false }
Add-Click $ui.TelemetryButton { Set-Telemetry (-not (Get-RBTelemetry $DataPath).Enabled); Update-Telemetry }
Add-Click $ui.TelemetryFigures { Start-Process 'https://ping.zrx.one/' }

Add-Click $ui.LogRefresh { Update-Log }
Add-Click $ui.LogFolder { Start-Process explorer.exe (Join-Path $DataPath 'logs') }

$ui.Nav.Add_PreviewMouseLeftButtonUp({ Open-Nav })
$ui.Nav.Add_KeyDown({
        param($Source, $EventArgs)
        if ($EventArgs.Key -in 'Enter', 'Space') { Open-Nav; $EventArgs.Handled = $true }
    })
$ui.Window.Add_Closing({
        param($Source, $EventArgs)
        if ($app.Busy -and -not (& $app.Confirm (Get-RBText 'ui.closeBusy'))) { $EventArgs.Cancel = $true }
    })

Show-Page 'PageHome'
Update-Selection
if ((Get-RBTelemetry $DataPath).Ask) { Show-TelemetryQuestion } else { Send-Telemetry }
if ($TestSetup) { return }
$null = $ui.Window.ShowDialog()
$timer.Stop()
[Environment]::Exit(0)
