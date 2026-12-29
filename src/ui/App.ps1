#requires -Version 7.5
<#
.SYNOPSIS
Interface graphique de RelicBox.
.PARAMETER TestSetup
Réservé aux tests : script chargé dans le fil de travail pour y définir un faux compte. La fenêtre n'est alors pas affichée.
#>
param([string]$DataPath = (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'RelicBox'), [string]$TestSetup)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, System.Windows.Forms
Import-Module (Join-Path $PSScriptRoot '../core/RelicBox.psd1') -Force -Global
Set-RBLogPath (Join-Path $DataPath 'logs')

if (-not ('RelicBox.Row' -as [type])) {
    Add-Type -ReferencedAssemblies PresentationCore, WindowsBase, System.ObjectModel, System.Runtime -TypeDefinition @'
using System.ComponentModel;
using System.Windows;
namespace RelicBox {
    public class Row : INotifyPropertyChanged {
        bool selected;
        public string Id { get; set; }
        public string Category { get; set; }
        public string Name { get; set; }
        public string Detail { get; set; }
        public string SizeText { get; set; }
        public string Badge { get; set; }
        public long Size { get; set; }
        public bool Default { get; set; }
        public bool IsNew { get; set; }
        public string Group { get; set; }
        public bool Suggested { get; set; }
        public Visibility BadgeVisibility { get { return string.IsNullOrEmpty(Badge) ? Visibility.Collapsed : Visibility.Visible; } }
        public bool IsSelected { get { return selected; } set { selected = value; if (PropertyChanged != null) PropertyChanged(this, new PropertyChangedEventArgs("IsSelected")); } }
        public event PropertyChangedEventHandler PropertyChanged;
    }
    public class Choice { public string Label { get; set; } public string Value { get; set; } }
    public class Setting { public string Label { get; set; } public string Value { get; set; } public string Step { get; set; } public string Action { get; set; } public string ActionName { get; set; } }
    public class Group : INotifyPropertyChanged {
        bool? state;
        public string Id { get; set; } public string Title { get; set; } public string Text { get; set; } public string Examples { get; set; } public string Count { get; set; }
        public string Action { get; set; } public string ActionName { get; set; } public bool CanToggle { get; set; }
        public Visibility ToggleVisibility { get { return CanToggle ? Visibility.Visible : Visibility.Collapsed; } }
        // Souris, clavier et lecteur d'écran passent tous par ici. Coché en partie : un clic garde tout le groupe.
        public bool? State { get { return state; } set { bool keep = state != true; state = keep; if (Toggled != null) Toggled(this, keep); } }
        public System.Action<Group, bool> Toggled { get; set; }
        public void Refresh(string count, bool? value) { Count = count; state = value; if (PropertyChanged != null) PropertyChanged(this, new PropertyChangedEventArgs(null)); }
        public event PropertyChangedEventHandler PropertyChanged;
    }
    public class Place : INotifyPropertyChanged {
        bool selected;
        public string Label { get; set; } public string Text { get; set; } public string Path { get; set; }
        public System.Action<Place> Chosen { get; set; }
        public bool IsSelected { get { return selected; } set { bool changed = selected != value; selected = value; if (changed && PropertyChanged != null) PropertyChanged(this, new PropertyChangedEventArgs("IsSelected")); if (changed && value && Chosen != null) Chosen(this); } }
        public event PropertyChangedEventHandler PropertyChanged;
    }
    public class Step { public string Id { get; set; } public string Label { get; set; } public string Mark { get; set; } public string FullName { get; set; } public bool Current { get; set; } public bool Enabled { get; set; } public bool Dimmed { get; set; } }
}
'@
}

# Thème de Windows 11, clair ou sombre selon le système, pour toutes les fenêtres.
$application = [Windows.Application]::Current ?? [Windows.Application]::new()
$application.ShutdownMode = 'OnExplicitShutdown'
$application.ThemeMode = [Windows.ThemeMode]::System

function Import-Xaml([string]$Name) {
    # Les textes viennent du fichier de langue : leur clé est entre doubles accolades.
    $xaml = [IO.File]::ReadAllText((Join-Path $PSScriptRoot "$Name.xaml"))
    $xaml = [regex]::Replace($xaml, '\{\{([\w.]+)\}\}', { param($m) [Security.SecurityElement]::Escape((Get-RBText $m.Groups[1].Value)) })
    $window = [Windows.Markup.XamlReader]::Parse($xaml)
    $controls = @{ Window = $window }
    foreach ($m in [regex]::Matches($xaml, 'x:Name="(\w+)"')) { $controls[$m.Groups[1].Value] = $window.FindName($m.Groups[1].Value) }
    $controls
}

$ui = Import-Xaml 'MainWindow'
$app = @{
    Rows = @(); RestoreRows = @(); Nearby = $null; Identity = $null; Busy = $false; Task = $null
    Page = 'PageHome'; Flow = 'Backup'; StepId = $null; Return = $null; Current = @{ Backup = 'items'; Restore = 'source' }
    Schedule = $null; AutoSeen = $false; LastBackup = $null; NewItems = 0; Finished = $false
    IsArchive = $false; PlanReady = $false; PlanChanges = 0
    Root = Split-Path (Split-Path $PSScriptRoot)
    # Remplacés par les tests, pour répondre à la place de l'utilisateur.
    Confirm = { param($Text) (Show-Prompt $Text).Ok }
    Notify = { param($Text) $null = [Windows.MessageBox]::Show($ui.Window, $Text, 'RelicBox', 'OK', 'Information') }
    AskKey = { (Show-Prompt (Get-RBText 'ui.key.ask') -Secret).Value }
    FindBackup = { param($Folder) Find-RBBackupFolder $Folder }
    GetSchedule = { Get-RBSchedule }
    SetSchedule = { param($Time, $AtLogOn) Set-RBSchedule -Time $Time -AtLogOn:$AtLogOn }
}

function Format-Size([long]$Bytes) {
    if ($Bytes -ge 1TB) { '{0:N1} To' -f ($Bytes / 1TB) } elseif ($Bytes -ge 1GB) { '{0:N1} Go' -f ($Bytes / 1GB) } elseif ($Bytes -ge 1MB) { '{0:N1} Mo' -f ($Bytes / 1MB) } elseif ($Bytes -gt 0) { '{0:N0} Ko' -f [Math]::Ceiling($Bytes / 1KB) } else { '' }
}

# --- Travail en arrière-plan ---------------------------------------------
# Un seul fil, gardé d'une tâche à l'autre : il conserve la sauvegarde ouverte et son plan.

$shared = [hashtable]::Synchronized(@{ Progress = '' })
$runspace = [runspacefactory]::CreateRunspace()
$runspace.Open()
$runspace.SessionStateProxy.SetVariable('shared', $shared)
$runspace.SessionStateProxy.SetVariable('dataPath', $DataPath)
$setup = [powershell]::Create()
$setup.Runspace = $runspace
$null = $setup.AddScript({
        param($Core, $TestSetup)
        $ErrorActionPreference = 'Stop'
        [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
        Import-Module $Core -Global
        Set-RBLogPath (Join-Path $dataPath 'logs')
        $global:progress = { param($Text) $shared.Progress = "$Text" }
        $global:options = @{}
        $global:restorePoint = { New-RBRestorePoint }
        $global:findPlaces = { Get-RBPlace }
        if ($TestSetup) { . $TestSetup }
    }.ToString()).AddArgument((Join-Path $PSScriptRoot '../core/RelicBox.psd1')).AddArgument($TestSetup)
# L'encodage de la console échoue sans console : sans conséquence pour la suite.
try { $null = $setup.Invoke() } catch { throw } finally { $setup.Dispose() }

function Set-Busy([bool]$Busy, [string]$Text) {
    $app.Busy = $Busy
    $ui.BusyCard.Visibility = if ($Busy) { 'Visible' } else { 'Collapsed' }
    $ui.Pages.IsEnabled = $ui.Nav.IsEnabled = -not $Busy
    $ui.Pages.Opacity = if ($Busy) { 0.4 } else { 1 }
    if ($Busy) { $ui.BusyTitle.Text = $Text; $ui.BusyText.Text = ''; $ui.Status.Text = '' }
}

function Start-Work {
    <# Exécute Script hors du fil de l'interface, puis Done(résultats) dans celui-ci. En cas d'erreur, affiche un message. #>
    param([string]$Text, [scriptblock]$Script, [object[]]$Arguments = @(), [scriptblock]$Done)
    if ($app.Busy) { return }
    $shared.Progress = $Text
    Set-Busy $true $Text
    $shell = [powershell]::Create()
    $shell.Runspace = $runspace
    $null = $shell.AddScript("`$ErrorActionPreference = 'Stop'; & { $Script } @args")
    foreach ($a in $Arguments) { $null = $shell.AddArgument($a) }
    $app.Task = @{ Shell = $shell; Handle = $shell.BeginInvoke(); Done = $Done }
}

$timer = [Windows.Threading.DispatcherTimer]::new()
$timer.Interval = [timespan]::FromMilliseconds(100)
$timer.Add_Tick({
        $task = $app.Task
        if (-not $task) { return }
        if (-not $task.Handle.IsCompleted) { if ($shared.Progress -ne $ui.BusyTitle.Text) { $ui.BusyText.Text = $shared.Progress }; return }
        $app.Task = $null
        $output = @(); $problem = $null
        try { $output = @($task.Shell.EndInvoke($task.Handle)) }
        catch { $e = $_.Exception; while ($e.InnerException) { $e = $e.InnerException }; $problem = Protect-RBText $e.Message }
        finally { $task.Shell.Dispose() }
        Set-Busy $false
        if ($problem) {
            Write-RBLog 'interface.error' @{ message = $problem }
            $ui.Status.Text = Get-RBText 'ui.failed'
            & $app.Notify $problem
        }
        elseif ($task.Done) { try { & $task.Done $output } catch { & $app.Notify (Protect-RBText $_.Exception.Message) } }
        Update-Step
    })
$timer.Start()

# Une erreur dans un gestionnaire ne doit pas fermer la fenêtre.
function Add-Click($Control, [scriptblock]$Action) {
    # Pas de GetNewClosure ici : un tel bloc ne verrait plus les variables ni les fonctions de ce script.
    $Control.Tag = $Action
    $Control.Add_Click({ param($Source) try { & $Source.Tag } catch { & $app.Notify (Protect-RBText $_.Exception.Message) } })
}

# Le thème ajoute un bouton d'effacement au champ actif. Dans un champ étroit, il prend toute la place et cache la valeur.
# Retiré à chaque prise de focus : un changement de thème recrée le champ avec son bouton.
foreach ($box in $ui.KeepDaily, $ui.KeepWeekly, $ui.KeepMonthly, $ui.DailyTime) {
    $box.Add_GotKeyboardFocus({
            param($Source)
            $button = $Source.Template.FindName('DeleteButton', $Source)
            if ($button) { $button.Visibility = 'Collapsed' }
        })
}

# --- Fenêtres secondaires -------------------------------------------------

function Show-Prompt([string]$Text, [switch]$Secret, [switch]$AskText, [string]$Code, [object[]]$Choices) {
    $p = Import-Xaml 'PromptWindow'
    if ($ui.Window.IsVisible) { $p.Window.Owner = $ui.Window }
    $p.Message.Text = $Text
    if ($Secret) { $p.Secret.Visibility = 'Visible'; $null = $p.Secret.Focus() }
    if ($AskText) { $p.Text.Visibility = 'Visible'; $null = $p.Text.Focus() }
    if ($Code) { $p.Code.Visibility = 'Visible'; $p.Code.Text = $Code; $p.Window.Width = 860 }
    if ($Choices) { $p.Choice.Visibility = 'Visible'; $p.Choice.ItemsSource = $Choices; $p.Choice.SelectedIndex = 0; $null = $p.Choice.Focus() }
    $p.OkButton.Add_Click({ $p.Window.DialogResult = $true }.GetNewClosure())
    $ok = [bool]$p.Window.ShowDialog()
    [pscustomobject]@{ Ok = $ok; Value = $(if (-not $ok) { $null } elseif ($Secret) { $p.Secret.Password } elseif ($AskText) { $p.Text.Text } elseif ($Choices) { $p.Choice.SelectedItem.Value }) }
}

function Copy-Private([string]$Text) {
    # Ni historique du presse-papiers, ni presse-papiers en ligne.
    $data = [Windows.DataObject]::new()
    $data.SetText($Text)
    foreach ($format in 'ExcludeClipboardContentFromMonitorProcessing', 'CanIncludeInClipboardHistory', 'CanUploadToCloudClipboard') {
        $data.SetData($format, [IO.MemoryStream]::new([byte[]](0, 0, 0, 0)))
    }
    [Windows.Clipboard]::SetDataObject($data, $true)
}

function New-KeyWindow([string]$Key) {
    $k = Import-Xaml 'KeyWindow'
    if ($ui.Window.IsVisible) { $k.Window.Owner = $ui.Window }
    $k.KeyBox.Text = $Key
    $state = @{ Copied = $false; Confirmed = $false }
    $clear = { if ($state.Copied) { try { [Windows.Clipboard]::Clear() } catch { Write-Verbose "$_" }; $state.Copied = $false } }.GetNewClosure()
    $copy = ${function:Copy-Private}
    $k.CopyButton.Add_Click({ try { & $copy $Key; $state.Copied = $true; $k.CopyButton.Content = Get-RBText 'ui.key.copied' } catch { $k.KeyBox.SelectAll(); $null = $k.KeyBox.Focus() } }.GetNewClosure())
    $k.NextButton.Add_Click({
            # Presse-papiers vidé et clé masquée : la réponse vient forcément du gestionnaire de mots de passe.
            & $clear
            $k.KeyBox.Text = ''; $k.Step1.Visibility = 'Collapsed'; $k.Step2.Visibility = 'Visible'; $null = $k.Answer.Focus()
        }.GetNewClosure())
    $k.BackButton.Add_Click({ $k.KeyBox.Text = $Key; $k.CopyButton.Content = Get-RBText 'ui.key.copy'; $k.Problem.Text = ''; $k.Step2.Visibility = 'Collapsed'; $k.Step1.Visibility = 'Visible' }.GetNewClosure())
    $k.ConfirmButton.Add_Click({
            if ($k.Answer.Password.Trim() -ceq $Key) { $state.Confirmed = $true; $k.Window.Close() } else { $k.Problem.Text = Get-RBText 'ui.key.mismatch' }
        }.GetNewClosure())
    $k.Window.Add_Closed({ & $clear }.GetNewClosure())
    $k.State = $state
    $k
}

function New-Key {
    <# Crée et fait confirmer la clé de récupération. Renvoie $true si elle est confirmée. #>
    $config = Get-RBConfig $DataPath
    if ($config.recipient -and -not (& $app.Confirm (Get-RBText 'ui.key.replace'))) { return $false }
    $key = New-RBRecoveryKey
    $k = New-KeyWindow $key
    $null = $k.Window.ShowDialog()
    if (-not $k.State.Confirmed) { return $false }
    $config.recipient = Get-RBRecipient $key
    # Une nouvelle clé n'ouvre pas l'ancien dépôt : il faudra relier la destination.
    $config.destination = $null
    Save-RBConfig $DataPath $config
    $app.Identity = $key
    Update-Setup
    $true
}

# --- État général ---------------------------------------------------------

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
    # À côté de RelicBox d'abord, s'il a été copié avec les sauvegardes, puis sur les disques. Cherché une fois par ouverture.
    if ($null -eq $app.Nearby) { $app.Nearby = "$(& $app.FindBackup (Split-Path $app.Root) | Select-Object -First 1)" }
    $app.Nearby
}

function Update-Setup {
    <# Met à jour tout ce qui dépend de la configuration : accueil, réglages et récapitulatif. #>
    $config = Get-RBConfig $DataPath
    $state = Get-RBState $DataPath
    if (-not $app.Schedule) { $app.Schedule = & $app.GetSchedule }
    $last = if ($state.lastBackup) { ([datetime]::Parse($state.lastBackup, [cultureinfo]::InvariantCulture)).ToLocalTime() }
    $app.LastBackup = $last

    $key = New-Setting (Get-RBText 'ui.key.title') (Get-RBText $(if ($config.recipient) { 'ui.row.keyReady' } else { 'ui.row.missing' })) 'key'
    $destination = New-Setting (Get-RBText 'ui.destination.label') $(if ($config.destination) { Get-DestinationLabel $config.destination } else { Get-RBText 'ui.row.missing' }) 'destination'
    $auto = New-Setting (Get-RBText 'ui.schedule.title') (Get-ScheduleLabel) 'auto'
    $chosen = @($app.Rows | Where-Object IsSelected)
    $items = New-Setting (Get-RBText 'ui.items.label') (Get-RBText 'ui.backup.selected' $chosen.Count $app.Rows.Count (Format-Size (($chosen | Measure-Object Size -Sum).Sum ?? 0))) 'items'
    $ui.HomeRows.ItemsSource = @($destination, $auto)
    $ui.SettingsRows.ItemsSource = @($key, $destination, $auto)
    $ui.SummaryRows.ItemsSource = @($items, $key, $destination, $auto)

    # Accueil
    $nearby = if (-not $config.destination) { Find-NearbyBackup }
    $ready = [bool]($config.recipient -and $config.destination)
    $ui.HomeStart.Visibility = if ($ready) { 'Collapsed' } else { 'Visible' }
    $ui.HomeReady.Visibility = if ($ready) { 'Visible' } else { 'Collapsed' }
    if (-not $ready) {
        $ui.HomeTitle.Text = Get-RBText 'ui.home.welcome'
        $ui.HomeText.Text = Get-RBText 'ui.home.welcomeText'
        $ui.HomeBackupButton.Content = Get-RBText $(if ($config.recipient) { 'ui.home.resume' } else { 'ui.home.start' })
        $ui.HomeRestoreText.Text = if ($nearby) { Get-RBText 'ui.home.nearby' $nearby } else { Get-RBText 'ui.home.restoreText' }
        # Un seul bouton mis en avant : la restauration si une sauvegarde est là, sinon la configuration.
        $first, $second = if ($nearby -and -not $config.recipient) { $ui.HomeRestoreButton, $ui.HomeBackupButton } else { $ui.HomeBackupButton, $ui.HomeRestoreButton }
        $first.SetResourceReference([Windows.FrameworkElement]::StyleProperty, 'AccentButtonStyle')
        $second.ClearValue([Windows.FrameworkElement]::StyleProperty)
    }
    else {
        $date = if ($last) { Get-RBText 'ui.backup.last' $last.ToString('dd.MM.yyyy HH:mm') }
        if ($state.lastError) { $ui.HomeTitle.Text = Get-RBText 'ui.home.failed'; $ui.HomeText.Text = (@((Get-RBText 'ui.backup.lastError' $state.lastError), $date) | Where-Object { $_ }) -join "`n" }
        elseif (-not $last) { $ui.HomeTitle.Text = Get-RBText 'ui.home.never'; $ui.HomeText.Text = Get-RBText 'ui.home.neverText' }
        elseif (([datetime]::Now - $last).TotalDays -ge 14) { $ui.HomeTitle.Text = Get-RBText 'ui.home.old'; $ui.HomeText.Text = $date }
        else { $ui.HomeTitle.Text = Get-RBText 'ui.home.saved'; $ui.HomeText.Text = $date }
    }
    $ui.HomeNews.Visibility = if ($app.NewItems) { 'Visible' } else { 'Collapsed' }
    if ($app.NewItems) { $ui.HomeNewsText.Text = Get-RBText $(if ($config.sorted) { 'ui.home.added' } else { 'ui.home.news' }) $app.NewItems }

    # Étapes
    $ui.KeyText.Text = Get-RBText $(if ($config.recipient) { 'ui.key.present' } else { 'ui.key.absent' })
    $ui.KeyButton.Visibility = if ($config.recipient) { 'Visible' } else { 'Collapsed' }
    $ui.DestCurrent.Visibility = if ($config.destination) { 'Visible' } else { 'Collapsed' }
    if ($config.destination) { $ui.DestinationText.Text = Get-RBText 'ui.dest.current' (Get-DestinationLabel $config.destination) }
    $ui.KeepDaily.Text = "$($config.retention.daily)"; $ui.KeepWeekly.Text = "$($config.retention.weekly)"; $ui.KeepMonthly.Text = "$($config.retention.monthly)"
    if (-not $ui.SourcePath.Text) { $ui.SourcePath.Text = "$($config.destination ?? $nearby)" }
}

# --- Assistants -----------------------------------------------------------
# Chaque étape décrit son cadre, ses textes, et le bouton principal : Next (libellé), Ready (actif ou non), Go (action).
# Le bouton principal fait toujours l'action attendue, puis passe à la suite.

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
            # Une restauration interrompue périme la simulation : il faut la refaire avant de recommencer.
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
    <# Ouvre une étape. Return : page ou étape où revenir quand on ne modifie qu'un seul réglage. #>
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
    # Le lecteur d'écran annonce la nouvelle étape, et le clavier repart du haut de la page.
    $null = $ui.StepTitle.Focus()
}

function Update-Step {
    <# Met à jour les étapes affichées en haut et les boutons du bas. #>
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
            # Sauvegarde : une étape s'ouvre dès que les précédentes sont réglées. Restauration : seul le retour en arrière est permis.
            $done = if ($app.Flow -eq 'Backup') { [bool](& $steps[$i].Complete) } else { $i -lt $index -or $app.Finished }
            $name = Get-RBText $steps[$i].Label
            [RelicBox.Step]@{
                Id = $steps[$i].Id; Label = $name; Current = $i -eq $index
                Enabled = -not $app.Finished -and $(if ($app.Flow -eq 'Backup') { $open } else { $i -le $index })
                Mark = if ($done -and $i -ne $index) { "$([char]0xE73E)" } else { "$($i + 1)" }
                # Étape pas encore accessible, à distinguer d'une étape terminée.
                Dimmed = -not $done -and -not $open -and $i -ne $index
                FullName = (Get-RBText 'ui.step' ($i + 1) $steps.Count $name) + $(if ($i -eq $index) { ', ' + (Get-RBText 'ui.step.current') } elseif ($done) { ', ' + (Get-RBText 'ui.step.done') })
            }
            $open = $open -and $done
        })
}

function Complete-Step {
    <# Passe à la première étape qui reste à régler, ou revient d'où l'on vient. #>
    if ($app.Return) { Close-Step; return }
    $steps = Get-Steps
    $rest = @($steps | Select-Object -Skip ([array]::IndexOf(@($steps.Id), $app.StepId) + 1))
    $next = $rest | Where-Object { -not (& $_.Complete) } | Select-Object -First 1
    Show-Step ($next ?? $rest[-1]).Id
}

function Close-Step { if ($app.Return -like 'Page*') { Show-Page $app.Return } else { Show-Step $app.Return } }

Add-Click $ui.NextButton { & (Get-Step).Go }
Add-Click $ui.BackButton {
    if ($app.Return) { Close-Step; return }
    $steps = Get-Steps
    Show-Step $steps[[array]::IndexOf(@($steps.Id), $app.StepId) - 1].Id
}

function Add-ListClick($Control, [scriptblock]$Action) {
    # Boutons créés par un modèle : l'action reçoit la ligne cliquée.
    $Control.Tag = $Action
    $Control.AddHandler([Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler] {
            param($Source, $EventArgs)
            try { & $Source.Tag $EventArgs.OriginalSource.DataContext } catch { & $app.Notify (Protect-RBText $_.Exception.Message) }
        })
}
Add-ListClick $ui.Stepper { param($Row) Show-Step $Row.Id }
Add-ListClick $ui.HomeRows { param($Row) Show-Step $Row.Step 'PageHome' }
Add-ListClick $ui.SettingsRows { param($Row) Show-Step $Row.Step 'PageSettings' }
Add-ListClick $ui.SummaryRows { param($Row) Show-Step $Row.Step 'backup' }

# --- Accueil --------------------------------------------------------------

Add-Click $ui.HomeBackupButton { Show-Step $app.Current.Backup }
Add-Click $ui.HomeRestoreButton { Show-Step $app.Current.Restore }
Add-Click $ui.HomeNow { Start-Backup }
Add-Click $ui.HomeReview { Show-Step 'items' }
Add-Click $ui.HomeNewsButton { Show-Step 'items'; Show-Items $true; Select-Category '*new' }

# --- Étape Éléments -------------------------------------------------------

# Vue simple : des groupes déjà triés. Vue détaillée : la liste, pour qui veut tout contrôler.
$app.Groups = [ordered]@{
    software = 'keep'; settings = 'keep'; browsers = 'keep'; windows = 'keep'; private = 'ask'; skipped = 'skip'
}

function Show-Items([bool]$Detail) {
    $ui.ItemsDetail.Visibility = if ($Detail) { 'Visible' } else { 'Collapsed' }
    $ui.ItemsSummary.Visibility = if ($Detail) { 'Collapsed' } else { 'Visible' }
    if (-not $Detail) { Update-Groups }
}

function Update-Group($Group, [string]$Id, [object[]]$Rows, [string]$TextKey, [bool]$CanToggle, [scriptblock]$Toggled) {
    <# Crée ou met à jour un groupe affiché : textes, exemples, nombre et case. #>
    $chosen = @($Rows | Where-Object IsSelected)
    $size = Format-Size (($Rows | Measure-Object Size -Sum).Sum ?? 0)
    if (-not $Group) {
        $view = Get-RBText 'ui.triage.view'
        $title = Get-RBText "ui.group.$Id"
        $Group = [RelicBox.Group]@{ Id = $Id; Title = $title; Text = Get-RBText $TextKey; Action = $view; ActionName = "$view : $title"; CanToggle = $CanToggle; Toggled = $Toggled }
    }
    # Les noms suffisent souvent à reconnaître le groupe : les plus parlants d'abord, sans version ni parenthèses.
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
    # Les groupes affichés sont gardés d'une mise à jour à l'autre, pour ne pas perdre le focus du clavier.
    $shown = @{}; foreach ($g in @($ui.AskGroups.ItemsSource) + @($ui.KeepGroups.ItemsSource) + @($ui.SkipGroups.ItemsSource)) { if ($g) { $shown[$g.Id] = $g } }
    foreach ($id in $app.Groups.Keys) {
        $rows = $byGroup[$id]
        if (-not $rows) { continue }
        # Seule la question a une case : le reste est déjà décidé, et se change élément par élément.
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
        $ui.StepHint.Text = Get-RBText 'ui.triage.hint' $app.Rows.Count $kept.Count (Format-Size (($kept | Measure-Object Size -Sum).Sum ?? 0))
    }
}

function Open-Group($Group) {
    if (-not $Group) { return }
    Show-Items $true
    $ui.Search.Text = ''
    Select-Category $Group.Id
}
function Add-GroupClick($Control, [scriptblock]$Action) {
    # La case à cocher est aussi un bouton : elle agit par la liaison, seul « Voir » ouvre le détail.
    $Control.Tag = $Action
    $Control.AddHandler([Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler] {
            param($Source, $EventArgs)
            if ($EventArgs.OriginalSource -isnot [Windows.Controls.CheckBox]) { try { & $Source.Tag $EventArgs.OriginalSource.DataContext } catch { & $app.Notify (Protect-RBText $_.Exception.Message) } }
        })
}
foreach ($c in $ui.AskGroups, $ui.KeepGroups, $ui.SkipGroups) { Add-GroupClick $c { param($Group) Open-Group $Group } }
Add-Click $ui.DetailButton { Show-Items $true; Select-Category '*' }
Add-Click $ui.SummaryButton { Show-Items $false }
Add-Click $ui.ResetButton {
    if (-not (& $app.Confirm (Get-RBText 'ui.triage.confirmReset'))) { return }
    $app.Bulk = $true; foreach ($r in $app.Rows) { $r.IsSelected = $r.Suggested }; $app.Bulk = $false
    Update-Selection; Save-Selection; Update-Groups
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
        # Les plus gros d'abord : ce sont les seuls qui méritent un coup d'œil.
        'skipped' { $app.Rows | Where-Object Group -EQ $category | Sort-Object Size -Descending -Stable }
        default { $app.Rows | Where-Object Group -EQ $category }
    }
    $ui.Items.ItemsSource = @($rows | Where-Object { -not $search -or "$($_.Name) $($_.Detail)".Contains($search, [StringComparison]::CurrentCultureIgnoreCase) })
}

function Update-Selection {
    $chosen = @($app.Rows | Where-Object IsSelected)
    $ui.SelectionText.Text = Get-RBText 'ui.backup.selected' $chosen.Count $app.Rows.Count (Format-Size (($chosen | Measure-Object Size -Sum).Sum ?? 0))
}

function Save-Selection {
    # Seuls les écarts sont notés : avec le choix par défaut, que suit la sauvegarde automatique, et avec le tri proposé,
    # pour qu'une nouvelle analyse ne revienne pas sur un choix. Les choix d'éléments absents aujourd'hui sont gardés.
    if (-not $app.Rows) { return }
    $config = Get-RBConfig $DataPath
    $present = @($app.Rows.Id)
    $config.include = @(@($config.include | Where-Object { $_ -notin $present }) + @($app.Rows | Where-Object { $_.IsSelected -and -not ($_.Default -and $_.Suggested) } | ForEach-Object Id))
    $config.exclude = @(@($config.exclude | Where-Object { $_ -notin $present }) + @($app.Rows | Where-Object { -not $_.IsSelected -and ($_.Default -or $_.Suggested) } | ForEach-Object Id))
    # Tout gardé : les prochains accès seront gardés aussi.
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
        $inventory = New-RBInventory -Module $modules -ProfileId (Get-RBProfileId $dataPath) -Context $context -OnProgress { param($Id) $shared.Progress = $names[$Id] ?? $Id }
        $previous = @(Get-ChildItem -Path (Join-Path $dataPath 'inventories') -Filter '*.inventory.json' -ErrorAction Ignore | Where-Object Name -NotLike '*.partiel.*' | Sort-Object Name)[-1]
        $new = if ($previous) { try { @(Compare-RBInventory (Import-RBInventory $previous.FullName) $inventory | Where-Object Change -EQ 'added' | ForEach-Object Id) } catch { } }
        Export-RBInventory $inventory (Join-Path $dataPath "inventories/$([DateTime]::Now.ToString('yyyy-MM-dd_HHmmss')).inventory.json")
        # Un élément encore jamais sauvegardé ni écarté reste signalé, même si une analyse l'a déjà vu.
        $known = (Get-RBState $dataPath).known
        if ($known) { $new = @($new) + @($inventory.items.id | Where-Object { $_ -notlike '_unclassified:*' -and $_ -notin $known }) }
        $shared.Progress = Get-RBText 'ui.triage.running'
        @{ Inventory = $inventory; Triage = Get-RBTriage $inventory.items $context; New = @($new | Where-Object { $_ } | Select-Object -Unique) }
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
                $row.Size = [long]($i['sizeBytes'] ?? 0); $row.SizeText = Format-Size $row.Size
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
        Update-Items
        Update-Selection
        Update-Groups
        $problems = @($inventory.modules | Where-Object { $_.status -ne 'ok' } | ForEach-Object { "$($_.id) : $($_['messages'] -join ' ')" })
        $ui.Status.Text = if ($problems) { Get-RBText 'ui.backup.analyzedPartly' ($problems -join ' ; ') } else { Get-RBText 'ui.backup.analyzed' $app.Rows.Count }
        if ($app.Then) { & $app.Then }
    }
}

function Start-Backup([string]$ArchivePath) {
    <# Sauvegarde les éléments affichés, ou les choix déjà faits si la liste n'a pas été ouverte : le tri validé est alors refait, et les nouveautés utiles sont ajoutées. #>
    $config = Get-RBConfig $DataPath
    $reviewed = [bool]$app.Rows
    if (-not $reviewed -and -not (Get-RBState $DataPath).known) {
        Show-Step 'items'
        if ($ArchivePath) { & $app.Notify (Get-RBText 'ui.backup.review') }
        return
    }
    if (-not $config.recipient -and -not (New-Key)) { return }
    if (-not $ArchivePath -and -not (Get-RBConfig $DataPath).destination) { Show-Step 'destination'; return }
    Save-Selection
    $app.ToArchive = [bool]$ArchivePath
    Start-Work (Get-RBText 'ui.backup.running') {
        param($ArchivePath, $Reviewed)
        $extra = $options
        if ($ArchivePath) {
            $config = Get-RBConfig $dataPath
            $context = $options.Context ?? (New-RBContext)
            $modules = $options.Module ?? @(Get-RBModule)
            $known = if (-not $Reviewed -and -not $config.sorted) { [string[]](Get-RBState $dataPath).known }
            if (-not $Reviewed -and $config.sorted) { $config = Resolve-RBSelection $config $modules (Get-RBProfileId $dataPath) $context }
            New-RBBackup -Module $modules -Config $config -ProfileId (Get-RBProfileId $dataPath) -Path $ArchivePath -Known $known -Context $context -OnProgress $progress -Replace
        }
        else { Invoke-RBRepositoryBackup -DataPath $dataPath -Automatic:(-not $Reviewed) -OnProgress $progress @extra }
    } @($ArchivePath, $reviewed) {
        param($Output)
        $r = $Output[0]
        $app.NewItems = @($r.NewItems | Where-Object { $_ }).Count
        $text = Get-RBText 'ui.backup.done' $r.Items $r.Files (Format-Size $r.Bytes) (Get-DestinationLabel $r.Path)
        if ($r.PSObject.Properties['Added']) { $text += ' ' + (Get-RBText 'ui.backup.added' $(if ($r.Added) { Format-Size $r.Added } else { '0 Ko' })) }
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
        if ($problems) { & $app.Notify ($text + "`n`n" + (Get-RBText 'ui.backup.problems') + "`n" + ($problems -join "`n")) }
        elseif ($app.ToArchive) { & $app.Notify $text }
    }
}

Add-Click $ui.AnalyzeButton { Start-Analysis }
Add-Click $ui.ExportButton {
    $dialog = [Microsoft.Win32.SaveFileDialog]::new()
    $dialog.Filter = 'RelicBox (*.relicbox.age)|*.relicbox.age'
    $dialog.FileName = "$([DateTime]::Now.ToString('yyyy-MM-dd_HHmm')).relicbox.age"
    if (-not $dialog.ShowDialog($ui.Window)) { return }
    # La boîte de dialogue a déjà demandé l'accord pour remplacer un fichier existant.
    # Le remplacement se fait en fin de Write-RBArchive pour ne rien perdre si la sauvegarde échoue ou est annulée.
    Start-Backup $dialog.FileName
}
$ui.Categories.Add_SelectionChanged({ Update-Items })
$ui.Search.Add_TextChanged({ Update-Items })
function Set-Rows($Rows, [bool]$Value) { $app.Bulk = $true; foreach ($r in $Rows) { $r.IsSelected = $Value }; $app.Bulk = $false; Update-Selection; Save-Selection }
Add-Click $ui.SelectAllButton { Set-Rows $ui.Items.ItemsSource $true }
Add-Click $ui.SelectNoneButton { Set-Rows $ui.Items.ItemsSource $false }

# --- Étapes Clé et Destination --------------------------------------------

function Select-Folder {
    $dialog = [Microsoft.Win32.OpenFolderDialog]::new()
    if ($dialog.ShowDialog($ui.Window)) { $dialog.FolderName }
}

function Initialize-Destination {
    <# Reflète la destination reliée, ou la meilleure proposition, dans les choix affichés. #>
    $current = (Get-RBConfig $DataPath).destination
    # Après une restauration, la même destination est proposée.
    if (-not $current -and -not $ui.FolderPath.Text -and $app.Identity -and -not $app.IsArchive) { $current = $ui.SourcePath.Text }
    if (-not $current -and $ui.DestDrive.IsChecked) { return }
    if ($current -like 'rclone:*') { $ui.DestDrive.IsChecked = $true; return }
    $path = if ($current) { $current } else { $ui.FolderPath.Text.Trim() }
    $places = @($ui.Places.ItemsSource | Where-Object { $_ })
    $place = if ($path) { $places | Where-Object { try { (Resolve-RBLocation $_.Path) -eq (Resolve-RBLocation $path) } catch { $false } } | Select-Object -First 1 }
    # Un disque sûr est choisi d'avance. Le disque de Windows, jamais : il ne protège pas d'une panne.
    elseif ($app.BestPlace) { $app.BestPlace }
    if ($place) { $place.IsSelected = $true; Select-Place $place }
    else { $ui.DestFolder.IsChecked = $true; $ui.FolderPath.Text = $path }
}

function Select-Place($Place) {
    <# Un seul choix à la fois entre les disques, un autre dossier et Google Drive. #>
    foreach ($p in $ui.Places.ItemsSource) { if ($p -and $p -ne $Place) { $p.IsSelected = $false } }
    if ($Place) {
        $ui.DestFolder.IsChecked = $false; $ui.DestDrive.IsChecked = $false
        $ui.FolderPath.Text = $Place.Path
    }
    $ui.FolderPanel.Visibility = if ($ui.DestFolder.IsChecked) { 'Visible' } else { 'Collapsed' }
    Update-Step
}

function Find-Place {
    # À chaque ouverture de l'étape : une clé USB a pu être branchée entre-temps.
    Start-Work (Get-RBText 'ui.dest.searching') { & $findPlaces } @() {
        param($Output)
        $app.BestPlace = $null
        $ui.Places.ItemsSource = @(foreach ($d in $Output | Where-Object { $_ }) {
                $place = [RelicBox.Place]@{ Path = $d.Path; Chosen = { param($Place) Select-Place $Place } }
                $safe = $d.Kind -in 'removable', 'otherDisk'
                $advised = $safe -and -not $app.BestPlace
                if ($advised) { $app.BestPlace = $place }
                $place.Label = (Get-RBText 'ui.place.name' $d.Drive) + $(if ($d.Label) { " ($($d.Label))" }) + $(if ($advised) { ' · ' + (Get-RBText 'ui.place.advised') })
                $place.Text = (Get-RBText "ui.place.$($d.Kind)") + ' ' + (Get-RBText 'ui.place.free' (Format-Size $d.Free) $d.Path)
                $place
            })
        $ui.PlacesCard.Visibility = if ($ui.Places.ItemsSource) { 'Visible' } else { 'Collapsed' }
        $ui.DestFolder.Content = Get-RBText $(if ($ui.Places.ItemsSource) { 'ui.dest.otherFolder' } else { 'ui.dest.folder' })
        Initialize-Destination
    }
}

function Test-NewDestination {
    <# Vrai si le choix affiché n'est pas la destination déjà reliée. #>
    $current = (Get-RBConfig $DataPath).destination
    if ($ui.DestDrive.IsChecked) { return $current -notlike 'rclone:*' }
    # Un chemin invalide compte comme nouveau : Set-Destination expliquera le problème.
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

Add-Click $ui.KeyButton {
    if (-not (New-Key)) { return }
    # L'ancienne destination ne s'ouvre pas avec la nouvelle clé : la suite logique est d'en choisir une.
    Show-Step 'destination'
}
Add-Click $ui.FolderBrowse { $folder = Select-Folder; if ($folder) { $ui.FolderPath.Text = $folder; $ui.DestFolder.IsChecked = $true } }
Add-Click $ui.DestRelink { Initialize-Destination; Set-Destination }
$ui.FolderPath.Add_TextChanged({ Update-Step })
$ui.FolderPath.Add_GotKeyboardFocus({ $ui.DestFolder.IsChecked = $true })
foreach ($c in $ui.DestFolder, $ui.DestDrive) { $c.Add_Checked({ Select-Place $null }) }

# --- Réglages -------------------------------------------------------------

Add-Click $ui.RetentionSave {
    $values = $ui.KeepDaily.Text, $ui.KeepWeekly.Text, $ui.KeepMonthly.Text
    if ($values | Where-Object { $_ -notmatch '^\d{1,3}$' }) { throw (Get-RBText 'ui.dest.badNumber') }
    if (-not ($values | Where-Object { [int]$_ -gt 0 })) { throw (Get-RBText 'ui.dest.badNumber') }
    $config = Get-RBConfig $DataPath
    $config.retention = @{ daily = [int]$values[0]; weekly = [int]$values[1]; monthly = [int]$values[2] }
    Save-RBConfig $DataPath $config
    $ui.Status.Text = Get-RBText 'ui.saved'
}
function Copy-App {
    $destination = (Get-RBConfig $DataPath).destination
    $folder = if ($destination -and $destination -notlike 'rclone:*') { Split-Path $destination } else { Select-Folder }
    if (-not $folder) { return }
    Start-Work (Get-RBText 'ui.dest.copying') { param($Folder) Copy-RBPortable $Folder } @($folder) { param($Output) & $app.Notify (Get-RBText 'ui.dest.copied' $Output[-1]) }
}
foreach ($c in $ui.PortableButton, $ui.PortableNow) { Add-Click $c { Copy-App } }
Add-Click $ui.ModulesButton { Show-Page 'PageModules' }
Add-Click $ui.LogButton { Show-Page 'PageLog' }
foreach ($c in $ui.ModulesBack, $ui.LogBack) { Add-Click $c { Show-Page 'PageSettings' } }

# --- Étapes de la restauration --------------------------------------------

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
    <# Sans groupe : le résumé. Avec un groupe, ou « * » pour tout : la liste détaillée. #>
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
Add-GroupClick $ui.ChooseGroups { param($Group) Show-RestoreItems $Group.Id }
Add-Click $ui.ChooseDetailButton { Show-RestoreItems '*' }
Add-Click $ui.ChooseSummaryButton { Show-RestoreItems }

$summarize = {
    # Exécuté dans le fil de travail : la sauvegarde ouverte y reste.
    $modules = @{}; $categories = @{}
    foreach ($m in $options.Module ?? @(Get-RBModule)) { if ($m.Manifest) { $modules[$m.Id] = Get-RBLocalized $m.Manifest.name; $categories[$m.Id] = $m.Manifest.category } }
    $items = @(foreach ($m in $global:opened.Manifest.modules) {
            foreach ($i in $m.items) { @{ id = $i.id; name = $i.name; module = $(if ($m.id -ne 'unclassified') { $m.id }); category = $categories[$m.id] ?? 'other'; sensitive = $i.sensitive; defaultSelected = $true } }
        })
    # Mêmes groupes qu'à la sauvegarde. Tout ce qui est dans la sauvegarde y a été choisi : rien n'est écarté ici.
    $triage = Get-RBTriage $items ($options.Context ?? (New-RBContext))
    foreach ($i in $items) {
        $group = if (-not $i.module) { 'settings' } else { $triage[$i.id].Group }
        if ($group -eq 'skipped') { $group = if ($i.module -in 'winget', 'msstore') { 'software' } else { 'windows' } }
        [pscustomobject]@{ Id = $i.id; Name = $i.name; Module = $(if ($i.module) { $modules[$i.module] ?? $i.module } else { Get-RBText 'category.unclassified' }); Sensitive = $i.sensitive; Group = $group }
    }
}.ToString()

Add-Click $ui.SourceFolder { $folder = Select-Folder; if ($folder) { $ui.SourcePath.Text = $folder } }
Add-Click $ui.SourceArchive {
    $dialog = [Microsoft.Win32.OpenFileDialog]::new()
    $dialog.Filter = 'RelicBox (*.relicbox.age)|*.relicbox.age'
    if ($dialog.ShowDialog($ui.Window)) { $ui.SourcePath.Text = $dialog.FileName }
}
Add-Click $ui.SourceDrive {
    Start-Work (Get-RBText 'ui.dest.driveWait') {
        # Déjà connecté sur ce compte : ne pas redemander l'autorisation.
        try { $null = Get-RBRcloneEnvironment $dataPath; if (Test-Path -LiteralPath (Join-Path $dataPath 'rclone.conf')) { return 'rclone:relicbox-drive:RelicBox' } } catch { }
        Connect-RBDrive $dataPath
    } @() { param($Output) $ui.SourcePath.Text = "$($Output[-1])" }
}
$ui.SourcePath.Add_TextChanged({ $app.IsArchive = $ui.SourcePath.Text.Trim() -like '*.relicbox.age'; Update-Step })

function Open-Source {
    $path = $ui.SourcePath.Text.Trim()
    $key = $ui.SourceKey.Password.Trim()
    if (-not $path) { throw (Get-RBText 'ui.restore.noSource') }
    if ($key) { $null = Get-RBRecipient $key } elseif ($app.Identity) { $key = $app.Identity }
    $app.OpenKey = $key
    if ($path -like '*.relicbox.age') {
        if (-not $key) { throw (Get-RBText 'ui.restore.noKey') }
        Start-Work (Get-RBText 'ui.restore.opening') ([scriptblock]::Create('param($Path, $Key) $global:identity = $Key; $global:opened = Open-RBArchive $Path $Key;' + $summarize)) @($path, $key) { param($Output) Show-Opened $Output }
        return
    }
    Start-Work (Get-RBText 'ui.restore.opening') {
        param($Path, $Key)
        $location = Resolve-RBLocation $Path
        if ($location -notlike 'rclone:*' -and -not (Test-Path -LiteralPath (Join-Path $location 'config'))) { throw (Get-RBText 'ui.restore.notFound' $Path) }
        $global:identity = $Key
        $global:repository = New-RBRepository $location $dataPath -Password $Key
        if (-not $global:repository.Password) { throw (Get-RBText 'ui.restore.noKey') }
        Get-RBSnapshot $global:repository
    } @($path, $key) {
        param($Output)
        if (-not $Output) { throw (Get-RBText 'ui.restore.empty') }
        $ui.Snapshots.ItemsSource = @($Output | ForEach-Object { [RelicBox.Choice]@{ Label = "$($_.Time.ToString('dd.MM.yyyy HH:mm')) — $($_.Machine) — $($_.User)"; Value = $_.Id } })
        $ui.Snapshots.SelectedIndex = 0
        Show-Step 'date'
    }
}
function Open-Snapshot {
    Start-Work (Get-RBText 'ui.restore.reading') ([scriptblock]::Create('param($Id) $global:opened = Open-RBSnapshot $global:repository $Id;' + $summarize)) @($ui.Snapshots.SelectedItem.Value) { param($Output) Show-Opened $Output }
}
Add-Click $ui.RestoreAllButton { foreach ($r in $ui.RestoreItems.ItemsSource) { $r.IsSelected = $true } }
Add-Click $ui.RestoreNoneButton { foreach ($r in $ui.RestoreItems.ItemsSource) { $r.IsSelected = $false } }

function Start-Plan {
    # Toujours refaite en quittant le choix des éléments : ce qui est affiché est exactement ce qui sera restauré.
    $ids = @($app.RestoreRows | Where-Object IsSelected | ForEach-Object Id)
    if (-not $ids) { throw (Get-RBText 'ui.restore.nothingSelected') }
    Start-Work (Get-RBText 'ui.restore.planning') {
        param($Ids)
        $global:context = New-RBRestoreContext $global:opened ($options.Context ?? (New-RBContext))
        $global:include = [string[]]@($Ids | ForEach-Object { [WildcardPattern]::Escape($_) })
        $global:plan = @(New-RBRestorePlan $global:opened ($options.Module ?? @(Get-RBModule)) $global:context -Include $global:include)
        $lines = @(foreach ($group in $global:plan | Group-Object Kind) {
                $shown = @($group.Group | Where-Object State -NE 'same')
                if (-not $shown) { continue }
                "$(Get-RBText "kind.$($group.Name)") ($($shown.Count))"
                foreach ($o in $shown) { if ($o.State -eq 'todo') { "  $($o.Label)" } else { "  $(Get-RBText "state.$($o.State)") : $($o.Label)" } }
                ''
            })
        $count = @{}; foreach ($s in 'create', 'replace', 'same', 'todo') { $count[$s] = @($global:plan | Where-Object State -EQ $s).Count }
        [pscustomobject]@{ Text = $lines -join "`r`n"; Count = $count }
    } @(, $ids) {
        param($Output)
        $c = $Output[0].Count
        $app.PlanReady = $true; $app.PlanChanges = $c.create + $c.replace
        Show-Step 'review'
        $ui.StepHint.Text = (Get-RBText 'cli.planCounts' $c.create $c.replace $c.same $c.todo) + ' ' + (Get-RBText $(if ($app.PlanChanges) { 'ui.restore.hint' } else { 'cli.nothingToDo' }))
        $ui.Report.Text = $Output[0].Text
        $ui.Report.ScrollToHome()
    }
}

function Start-Restore {
    $app.PlanReady = $false
    Start-Work (Get-RBText 'ui.restore.running') {
        # Sur un compte neuf, la clé qui vient d'ouvrir la sauvegarde protège aussi la copie d'annulation et les prochaines sauvegardes.
        $config = Get-RBConfig $dataPath
        $recipient = if ($global:identity) { Get-RBRecipient $global:identity } else { $config.recipient }
        if (-not $recipient) { throw (Get-RBText 'ui.restore.noKey') }
        if (-not $config.recipient) { $config.recipient = $recipient; Save-RBConfig $dataPath $config }
        $stamp = [DateTime]::Now.ToString('yyyy-MM-dd_HHmmss')
        $modules = $options.Module ?? @(Get-RBModule)
        $undo = New-RBUndoArchive $global:plan $global:context $recipient (Get-RBProfileId $dataPath) (Join-Path $dataPath "undo/$stamp.relicbox.age")
        $rows = @(Invoke-RBRestore $global:plan $global:opened $global:identity $modules $global:context -OnProgress $progress)
        $shared.Progress = Get-RBText 'ui.restore.verifying'
        $missing = @(Test-RBRestore $global:opened $modules $global:context -Include $global:include | Where-Object Status -EQ 'missing' | ForEach-Object ItemId)
        $lines = @(
            foreach ($name in 'failed', 'manual', 'done', 'skipped') {
                $group = @($rows | Where-Object Result -EQ $name)
                if (-not $group) { continue }
                "$(Get-RBText "result.$name") : $($group.Count)"
                if ($name -in 'failed', 'manual') { foreach ($r in $group) { "  $($r.Label)$(if ($r.Message) { " — $($r.Message)" })" } }
                ''
            }
            if ($missing) { Get-RBText 'cli.notInPlace' ($missing -join ', '); '' }
            if ($undo) { Get-RBText 'cli.undoSaved' $undo.Path; '' }
            Get-RBText 'cli.signOut'
        )
        $report = Join-Path $dataPath "reports/$stamp.txt"
        $null = New-Item -ItemType Directory -Path (Split-Path $report) -Force
        $lines | Set-Content -LiteralPath $report -Encoding utf8
        [pscustomobject]@{ Text = $lines -join "`r`n"; Failed = @($rows | Where-Object Result -EQ 'failed').Count; Done = @($rows | Where-Object Result -EQ 'done').Count; Report = $report }
    } @() {
        param($Output)
        $r = $Output[0]
        # La clé qui a ouvert la sauvegarde sert à configurer la suite, sans la redemander.
        if ($app.OpenKey -and (Get-RBRecipient $app.OpenKey) -eq (Get-RBConfig $DataPath).recipient) { $app.Identity = $app.OpenKey }
        $app.Rows = @()
        Show-Step 'result'
        if ($r.Failed) { $ui.StepTitle.Text = Get-RBText 'ui.result.titleFailed' }
        $ui.StepHint.Text = (Get-RBText 'ui.restore.done' $r.Done $r.Failed) + ' ' + (Get-RBText 'cli.signOut')
        $ui.Report.Text = $r.Text + "`r`n`r`n" + (Get-RBText 'cli.report' $r.Report)
        $ui.Report.ScrollToHome()
    }
}

Add-Click $ui.ProtectButton { Show-Step 'items' }

function Confirm-Restore {
    if (-not (& $app.Confirm (Get-RBText 'ui.restore.confirm'))) { return }
    Start-Work (Get-RBText 'cli.restorePoint') { [bool](& $restorePoint) } @() {
        param($Output)
        if ($Output[-1] -or (& $app.Confirm (Get-RBText 'ui.restore.noRestorePoint'))) { Start-Restore }
    }
}

# --- Étape Automatique ----------------------------------------------------

function Initialize-Schedule {
    $s = $app.Schedule = & $app.GetSchedule
    # Première configuration : une sauvegarde quotidienne est proposée. Rien n'est créé avant le clic sur « Activer ».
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
    & $app.SetSchedule $time ([bool]$ui.AtLogOn.IsChecked)
    $app.Schedule = & $app.GetSchedule
}
foreach ($c in $ui.Daily, $ui.AtLogOn) { $c.Add_Checked({ Update-Step }); $c.Add_Unchecked({ Update-Step }) }
$ui.DailyTime.Add_TextChanged({ Update-Step })

# --- Page Modules ---------------------------------------------------------

function Update-Modules {
    $ui.ModuleList.ItemsSource = @(Get-RBModule | ForEach-Object {
            $row = [RelicBox.Row]::new()
            $row.Id = $_.Id; $row.Name = if ($_.Manifest) { Get-RBLocalized $_.Manifest.name } else { $_.Id }
            $row.Badge = "$($_.Manifest?['version'])"; $row.Default = $_.IsBuiltIn
            $row.SizeText = Get-RBText $(if ($_.IsBuiltIn) { 'ui.modules.builtin' } else { 'ui.modules.added' })
            $row.Detail = if ($_.IsValid) { Get-RBLocalized $_.Manifest.description } else { $_.Errors -join ' ' }
            $row
        })
}
function Install-Reviewed([string]$Folder) {
    $preview = Get-RBModulePreview $Folder
    $answer = Show-Prompt (Get-RBText 'ui.modules.review' (Get-RBLocalized $preview.Manifest.name) $preview.Hash) -Code $preview.Code
    if (-not $answer.Ok) { return }
    $null = Install-RBModule $preview.Path $preview.Hash
    Update-Modules
    $ui.Status.Text = Get-RBText 'ui.modules.installed'
}
$ui.ModuleList.Add_SelectionChanged({ $ui.ModuleRemove.IsEnabled = $ui.ModuleList.SelectedItem -and -not $ui.ModuleList.SelectedItem.Default })
Add-Click $ui.ModuleInstall { $folder = Select-Folder; if ($folder) { Install-Reviewed $folder } }
Add-Click $ui.ModuleRemove {
    $row = $ui.ModuleList.SelectedItem
    if (& $app.Confirm (Get-RBText 'ui.modules.confirmRemove' $row.Name)) { Uninstall-RBModule $row.Id; Update-Modules }
}
Add-Click $ui.ModuleNew {
    $answer = Show-Prompt (Get-RBText 'ui.modules.askName') -AskText
    if (-not $answer.Value) { return }
    $id = ($answer.Value.Normalize('FormD') -replace '\p{M}' -replace '[^A-Za-z0-9]+', '-').Trim('-').ToLowerInvariant()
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
        Start-Work (Get-RBText 'ui.modules.loading') { param($Entry) Save-RBCatalogModule $Entry } @($entry) { param($Folder) Install-Reviewed $Folder[-1] }
    }
}

# --- Page Journal ---------------------------------------------------------

function Update-Log {
    $files = @(Get-ChildItem -LiteralPath (Join-Path $DataPath 'logs') -Filter '*.jsonl' | Sort-Object Name | Select-Object -Last 7)
    $lines = @($files | Get-Content -Encoding utf8 | Select-Object -Last 400 | ForEach-Object {
            try {
                $entry = $_ | ConvertFrom-Json -AsHashtable
                $rest = @($entry.Keys | Where-Object { $_ -notin 'time', 'event' -and "$($entry[$_])" } | ForEach-Object { "$_=$($entry[$_])" }) -join '  '
                "$(([datetime]$entry.time).ToLocalTime().ToString('dd.MM HH:mm:ss'))  $($entry.event)  $rest"
            }
            catch { }
        })
    [array]::Reverse($lines)
    $ui.LogText.Text = if ($lines) { $lines -join "`r`n" } else { Get-RBText 'ui.log.empty' }
}
Add-Click $ui.LogRefresh { Update-Log }
Add-Click $ui.LogFolder { Start-Process explorer.exe (Join-Path $DataPath 'logs') }

# --- Navigation -----------------------------------------------------------

function Show-Page([string]$Name) {
    $app.Page = $Name
    # Le message du bas concerne la page quittée.
    $ui.Status.Text = ''
    foreach ($page in $ui.Pages.Children) { $page.Visibility = if ($page.Name -eq $Name) { 'Visible' } else { 'Collapsed' } }
    # Modifier un seul réglage ne change pas l'entrée du menu : on revient ensuite d'où l'on vient.
    $tag = switch ($Name) { 'PageHome' { 'Home' } 'PageWizard' { if (-not $app.Return) { $app.Flow } } default { 'Settings' } }
    if ($tag) { $app.Moving = $true; $ui.Nav.SelectedItem = $ui.Nav.Items | Where-Object Tag -EQ $tag; $app.Moving = $false }
    switch ($Name) { 'PageHome' { Update-Setup } 'PageSettings' { Update-Setup } 'PageModules' { Update-Modules } 'PageLog' { Update-Log } }
}

function Open-Nav {
    if ($app.Moving -or $app.Busy) { return }
    try {
        switch ($ui.Nav.SelectedItem.Tag) {
            'Home' { Show-Page 'PageHome' }
            'Settings' { Show-Page 'PageSettings' }
            # Une restauration terminée ne se reprend pas : on repart du début.
            default { if ($app.Current.Restore -eq 'result') { $app.Current.Restore = 'source' }; Show-Step $app.Current[$_] }
        }
    }
    catch { & $app.Notify (Protect-RBText $_.Exception.Message) }
}
$ui.Nav.Add_SelectionChanged({ Open-Nav })
# Cliquer sur l'entrée déjà active ramène à sa page, par exemple depuis le journal.
$ui.Nav.Add_PreviewMouseLeftButtonUp({ Open-Nav })
$ui.Window.Add_Closing({
        param($Source, $EventArgs)
        if ($app.Busy -and -not (& $app.Confirm (Get-RBText 'ui.closeBusy'))) { $EventArgs.Cancel = $true }
    })

Show-Page 'PageHome'
Update-Selection
if ($TestSetup) { return }
$null = $ui.Window.ShowDialog()
$timer.Stop()
# Une tâche encore en cours a été confirmée comme abandonnée : l'archive ou l'instantané incomplet n'est jamais proposé.
[Environment]::Exit(0)
