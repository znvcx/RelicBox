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
        public Visibility BadgeVisibility { get { return string.IsNullOrEmpty(Badge) ? Visibility.Collapsed : Visibility.Visible; } }
        public bool IsSelected { get { return selected; } set { selected = value; if (PropertyChanged != null) PropertyChanged(this, new PropertyChangedEventArgs("IsSelected")); } }
        public event PropertyChangedEventHandler PropertyChanged;
    }
    public class Choice { public string Label { get; set; } public string Value { get; set; } }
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
    Rows = @(); Identity = $null; Source = $null; Busy = $false; Task = $null
    # Remplacés par les tests, pour répondre à la place de l'utilisateur.
    Confirm = { param($Text) (Show-Prompt $Text).Ok }
    Notify = { param($Text) $null = [Windows.MessageBox]::Show($ui.Window, $Text, 'RelicBox', 'OK', 'Information') }
    AskKey = { (Show-Prompt (Get-RBText 'ui.key.ask') -Secret).Value }
}

function Format-Size([long]$Bytes) {
    if ($Bytes -ge 1GB) { '{0:N1} Go' -f ($Bytes / 1GB) } elseif ($Bytes -ge 1MB) { '{0:N1} Mo' -f ($Bytes / 1MB) } elseif ($Bytes -gt 0) { '{0:N0} Ko' -f [Math]::Ceiling($Bytes / 1KB) } else { '' }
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
        if ($TestSetup) { . $TestSetup }
    }.ToString()).AddArgument((Join-Path $PSScriptRoot '../core/RelicBox.psd1')).AddArgument($TestSetup)
# L'encodage de la console échoue sans console : sans conséquence pour la suite.
try { $null = $setup.Invoke() } catch { throw } finally { $setup.Dispose() }

function Set-Busy([bool]$Busy, [string]$Text) {
    $app.Busy = $Busy
    $ui.Progress.Visibility = if ($Busy) { 'Visible' } else { 'Hidden' }
    $ui.Pages.IsEnabled = -not $Busy
    if ($Text) { $ui.Status.Text = $Text }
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
        if (-not $task.Handle.IsCompleted) { $ui.Status.Text = $shared.Progress; return }
        $app.Task = $null
        $output = @(); $problem = $null
        try { $output = @($task.Shell.EndInvoke($task.Handle)) }
        catch { $e = $_.Exception; while ($e.InnerException) { $e = $e.InnerException }; $problem = Protect-RBText $e.Message }
        finally { $task.Shell.Dispose() }
        Set-Busy $false ' '
        if ($problem) {
            Write-RBLog 'interface.error' @{ message = $problem }
            $ui.Status.Text = Get-RBText 'ui.failed'
            & $app.Notify $problem
        }
        elseif ($task.Done) { try { & $task.Done $output } catch { & $app.Notify (Protect-RBText $_.Exception.Message) } }
    })
$timer.Start()

# Une erreur dans un gestionnaire ne doit pas fermer la fenêtre.
function Add-Click($Control, [scriptblock]$Action) {
    # Pas de GetNewClosure ici : un tel bloc ne verrait plus les variables ni les fonctions de ce script.
    $Control.Tag = $Action
    $Control.Add_Click({ param($Source) try { & $Source.Tag } catch { & $app.Notify (Protect-RBText $_.Exception.Message) } })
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

function Update-Setup {
    $config = Get-RBConfig $DataPath
    $state = Get-RBState $DataPath
    $ui.SetupCard.Visibility = if ($config.recipient -and $config.destination) { 'Collapsed' } else { 'Visible' }
    if (-not $config.recipient) { $ui.SetupText.Text = Get-RBText 'ui.setup.key'; $ui.SetupButton.Content = Get-RBText 'ui.key.create' }
    elseif (-not $config.destination) { $ui.SetupText.Text = Get-RBText 'ui.setup.destination'; $ui.SetupButton.Content = Get-RBText 'ui.setup.choose' }
    $ui.KeyText.Text = Get-RBText $(if ($config.recipient) { 'ui.key.present' } else { 'ui.key.absent' })
    $ui.KeyButton.Content = Get-RBText $(if ($config.recipient) { 'ui.key.another' } else { 'ui.key.create' })
    $ui.DestinationText.Text = if ($config.destination) { Get-RBText 'ui.dest.current' (Get-DestinationLabel $config.destination) } else { Get-RBText 'ui.dest.none' }
    $ui.KeepDaily.Text = "$($config.retention.daily)"; $ui.KeepWeekly.Text = "$($config.retention.weekly)"; $ui.KeepMonthly.Text = "$($config.retention.monthly)"
    if (-not $ui.SourcePath.Text -and $config.destination) { $ui.SourcePath.Text = $config.destination }
    $last = if ($state.lastBackup) { ([datetime]::Parse($state.lastBackup, [cultureinfo]::InvariantCulture)).ToLocalTime().ToString('dd.MM.yyyy HH:mm') }
    $ui.BackupHint.Text = (Get-RBText 'ui.backup.hint') + $(if ($last) { ' ' + (Get-RBText 'ui.backup.last' $last) }) + $(if ($state.lastError) { ' ' + (Get-RBText 'ui.backup.lastError' $state.lastError) })
}

# --- Page Sauvegarde ------------------------------------------------------

function Update-Items {
    $category = $ui.Categories.SelectedItem?.Value
    $search = $ui.Search.Text.Trim()
    $ui.Items.ItemsSource = @($app.Rows | Where-Object {
            (-not $category -or $category -eq '*' -or $_.Category -eq $category) -and
            (-not $search -or "$($_.Name) $($_.Detail)".Contains($search, [StringComparison]::CurrentCultureIgnoreCase)) })
}

function Update-Selection {
    $chosen = @($app.Rows | Where-Object IsSelected)
    $ui.SelectionText.Text = Get-RBText 'ui.backup.selected' $chosen.Count $app.Rows.Count (Format-Size (($chosen | Measure-Object Size -Sum).Sum ?? 0))
}

function Save-Selection {
    # Seuls les écarts avec le choix par défaut sont notés. Les choix d'éléments absents aujourd'hui sont gardés.
    if (-not $app.Rows) { return }
    $config = Get-RBConfig $DataPath
    $present = @($app.Rows.Id)
    $config.include = @(@($config.include | Where-Object { $_ -notin $present }) + @($app.Rows | Where-Object { $_.IsSelected -and -not $_.Default } | ForEach-Object Id))
    $config.exclude = @(@($config.exclude | Where-Object { $_ -notin $present }) + @($app.Rows | Where-Object { -not $_.IsSelected -and $_.Default } | ForEach-Object Id))
    Save-RBConfig $DataPath $config
}

function Start-Analysis([scriptblock]$Then) {
    $app.Then = $Then
    Start-Work (Get-RBText 'ui.backup.analyzing') {
        $context = if ($options.Context) { $options.Context } else { New-RBContext }
        $modules = if ($options.Module) { $options.Module } else { @(Get-RBModule) }
        $inventory = New-RBInventory -Module $modules -ProfileId (Get-RBProfileId $dataPath) -Context $context -OnProgress { param($Id) $shared.Progress = Get-RBText 'cli.analyzing' $Id }
        $previous = @(Get-ChildItem -Path (Join-Path $dataPath 'inventories') -Filter '*.inventory.json' -ErrorAction Ignore | Where-Object Name -NotLike '*.partiel.*' | Sort-Object Name)[-1]
        $new = if ($previous) { try { @(Compare-RBInventory (Import-RBInventory $previous.FullName) $inventory | Where-Object Change -EQ 'added' | ForEach-Object Id) } catch { } }
        Export-RBInventory $inventory (Join-Path $dataPath "inventories/$([DateTime]::Now.ToString('yyyy-MM-dd_HHmmss')).inventory.json")
        @{ Inventory = $inventory; New = @($new) }
    } -Done {
        param($Output)
        $inventory = $Output[0].Inventory
        $config = Get-RBConfig $DataPath
        $app.Rows = @(foreach ($i in $inventory.items) {
                $row = [RelicBox.Row]::new()
                $row.Id = $i.id; $row.Category = $i.category; $row.Name = $i.name; $row.Default = $i.defaultSelected
                $row.Detail = (@($(if ($i.id -in $Output[0].New) { Get-RBText 'ui.new' }), $i['description'], $i['path'], $(if ($i['details'] -and $i.details['version']) { "v$($i.details.version)" })) | Where-Object { $_ }) -join ' · '
                if (-not $row.Detail) { $row.Detail = Get-RBText 'ui.detected' }
                $row.Size = [long]($i['sizeBytes'] ?? 0); $row.SizeText = Format-Size $row.Size
                if ($i.sensitive) { $row.Badge = Get-RBText 'ui.sensitive' }
                $row.IsSelected = Test-RBSelected $i.id $i.defaultSelected $config
                $row.add_PropertyChanged({ if (-not $app.Bulk) { Update-Selection; Save-Selection } })
                $row
            })
        $order = 'config', 'software', 'windows', 'system', 'network', 'browsers', 'appdata', 'other', 'unclassified'
        $choices = @([RelicBox.Choice]@{ Label = "$(Get-RBText 'ui.everything') ($($app.Rows.Count))"; Value = '*' }) +
        @($app.Rows | Group-Object Category | Sort-Object { $order.IndexOf($_.Name) } | ForEach-Object { [RelicBox.Choice]@{ Label = "$(Get-RBText "category.$($_.Name)") ($($_.Count))"; Value = $_.Name } })
        $ui.Categories.ItemsSource = $choices
        $ui.Categories.SelectedIndex = 0
        Update-Items
        Update-Selection
        $problems = @($inventory.modules | Where-Object { $_.status -ne 'ok' } | ForEach-Object { "$($_.id) : $($_['messages'] -join ' ')" })
        $ui.Status.Text = if ($problems) { Get-RBText 'ui.backup.analyzedPartly' ($problems -join ' ; ') } else { Get-RBText 'ui.backup.analyzed' $app.Rows.Count }
        if ($app.Then) { & $app.Then }
    }
}

function Start-Backup([string]$ArchivePath) {
    if (-not $app.Rows) { Start-Analysis { & $app.Notify (Get-RBText 'ui.backup.review') }; return }
    $config = Get-RBConfig $DataPath
    if (-not $config.recipient -and -not (New-Key)) { return }
    if (-not $ArchivePath -and -not (Get-RBConfig $DataPath).destination) { Show-Page 'PageDestination'; & $app.Notify (Get-RBText 'ui.setup.destination'); return }
    Save-Selection
    Start-Work (Get-RBText 'ui.backup.running') {
        param($ArchivePath)
        $extra = $options
        if ($ArchivePath) { New-RBBackup -Module ($options.Module ?? @(Get-RBModule)) -Config (Get-RBConfig $dataPath) -ProfileId (Get-RBProfileId $dataPath) -Path $ArchivePath -Context ($options.Context ?? (New-RBContext)) -OnProgress $progress -Replace }
        else { Invoke-RBRepositoryBackup -DataPath $dataPath -OnProgress $progress @extra }
    } @($ArchivePath) {
        param($Output)
        $r = $Output[0]
        Update-Setup
        $text = Get-RBText 'ui.backup.done' $r.Items $r.Files (Format-Size $r.Bytes) (Get-DestinationLabel $r.Path)
        if ($r.PSObject.Properties['Added']) { $text += ' ' + (Get-RBText 'ui.backup.added' $(if ($r.Added) { Format-Size $r.Added } else { '0 Ko' })) }
        $problems = @($r.Unreadable) + @($r.Modules | Where-Object { $_.status -ne 'ok' } | ForEach-Object { "$($_.id) : $($_['messages'] -join ' ')" })
        if ($problems) { $text += "`n`n" + (Get-RBText 'ui.backup.problems') + "`n" + ($problems -join "`n") }
        $ui.Status.Text = ($text -split "`n")[0]
        & $app.Notify $text
    }
}

Add-Click $ui.AnalyzeButton { Start-Analysis }
Add-Click $ui.BackupButton { Start-Backup }
Add-Click $ui.ExportButton {
    $dialog = [Microsoft.Win32.SaveFileDialog]::new()
    $dialog.Filter = 'RelicBox (*.relicbox.age)|*.relicbox.age'
    $dialog.FileName = "$([DateTime]::Now.ToString('yyyy-MM-dd_HHmm')).relicbox.age"
    if (-not $dialog.ShowDialog($ui.Window)) { return }
    # La boîte de dialogue a déjà demandé l'accord pour remplacer un fichier existant.
    # Le remplacement se fait en fin de Write-RBArchive pour ne rien perdre si la sauvegarde échoue ou est annulée.
    Start-Backup $dialog.FileName
}
Add-Click $ui.SetupButton { if (-not (Get-RBConfig $DataPath).recipient) { $null = New-Key } else { Show-Page 'PageDestination' } }
$ui.Categories.Add_SelectionChanged({ Update-Items })
$ui.Search.Add_TextChanged({ Update-Items })
function Set-Rows($Rows, [bool]$Value) { $app.Bulk = $true; foreach ($r in $Rows) { $r.IsSelected = $Value }; $app.Bulk = $false; Update-Selection; Save-Selection }
Add-Click $ui.SelectAllButton { Set-Rows $ui.Items.ItemsSource $true }
Add-Click $ui.SelectNoneButton { Set-Rows $ui.Items.ItemsSource $false }

# --- Page Destination -----------------------------------------------------

function Select-Folder {
    $dialog = [Microsoft.Win32.OpenFolderDialog]::new()
    if ($dialog.ShowDialog($ui.Window)) { $dialog.FolderName }
}

function Set-Destination([string]$Path, [switch]$Drive) {
    if (-not (Get-RBConfig $DataPath).recipient) { if (-not (New-Key)) { return } }
    if (-not $Drive) {
        if (-not $Path) { return }
        $null = Resolve-RBLocation $Path
        $home_ = [Environment]::GetFolderPath('UserProfile') + '\'
        if ("$Path\".StartsWith($home_, [StringComparison]::OrdinalIgnoreCase) -and -not (& $app.Confirm (Get-RBText 'ui.dest.insideProfile'))) { return }
    }
    if (-not $app.Identity) {
        $answer = & $app.AskKey
        if (-not $answer) { return }
        if ((Get-RBRecipient $answer) -ne (Get-RBConfig $DataPath).recipient) { throw (Get-RBText 'ui.key.other') }
        $app.Identity = $answer.Trim()
    }
    Start-Work (Get-RBText $(if ($Drive) { 'ui.dest.driveWait' } else { 'ui.dest.linking' })) {
        param($Path, $Identity)
        $location = if ($Path) { Resolve-RBLocation $Path } else { Connect-RBDrive $dataPath }
        $shared.Progress = Get-RBText 'ui.dest.linking'
        $null = Connect-RBRepository $location $Identity $dataPath
        $config = Get-RBConfig $dataPath
        $config.destination = $location
        Save-RBConfig $dataPath $config
        $location
    } @($(if (-not $Drive) { $Path }), $app.Identity) {
        param($Output)
        $ui.SourcePath.Text = "$($Output[-1])"
        Update-Setup
        $ui.Status.Text = Get-RBText 'ui.dest.linked' (Get-DestinationLabel $Output[-1])
        & $app.Notify (Get-RBText 'ui.dest.linked' (Get-DestinationLabel $Output[-1]))
    }
}

Add-Click $ui.KeyButton { $null = New-Key }
Add-Click $ui.FolderBrowse { $folder = Select-Folder; if ($folder) { $ui.FolderPath.Text = $folder } }
Add-Click $ui.FolderUse { Set-Destination $ui.FolderPath.Text.Trim() }
Add-Click $ui.DriveUse { Set-Destination -Drive }
Add-Click $ui.RetentionSave {
    $values = $ui.KeepDaily.Text, $ui.KeepWeekly.Text, $ui.KeepMonthly.Text
    if ($values | Where-Object { $_ -notmatch '^\d{1,3}$' }) { throw (Get-RBText 'ui.dest.badNumber') }
    if (-not ($values | Where-Object { [int]$_ -gt 0 })) { throw (Get-RBText 'ui.dest.badNumber') }
    $config = Get-RBConfig $DataPath
    $config.retention = @{ daily = [int]$values[0]; weekly = [int]$values[1]; monthly = [int]$values[2] }
    Save-RBConfig $DataPath $config
    $ui.Status.Text = Get-RBText 'ui.saved'
}
Add-Click $ui.PortableButton {
    $destination = (Get-RBConfig $DataPath).destination
    $folder = if ($destination -and $destination -notlike 'rclone:*') { Split-Path $destination } else { Select-Folder }
    if (-not $folder) { return }
    Start-Work (Get-RBText 'ui.dest.copying') { param($Folder) Copy-RBPortable $Folder } @($folder) { param($Output) & $app.Notify (Get-RBText 'ui.dest.copied' $Output[-1]) }
}

# --- Page Restauration ----------------------------------------------------

function Reset-Restore { $ui.RestoreItems.ItemsSource = $null; $ui.PlanButton.IsEnabled = $ui.RestoreButton.IsEnabled = $false; $ui.Report.Text = ''; $ui.ReportTitle.Text = Get-RBText 'ui.restore.step3' }

function Show-Opened($Items) {
    $rows = @(foreach ($i in $Items) {
            $row = [RelicBox.Row]::new()
            $row.Id = $i.Id; $row.Name = $i.Name; $row.Detail = $i.Module; $row.IsSelected = $true
            if ($i.Sensitive) { $row.Badge = Get-RBText 'ui.sensitive' }
            # Changer la sélection périme la simulation : il faut la refaire avant de restaurer.
            $row.add_PropertyChanged({ $ui.RestoreButton.IsEnabled = $false })
            $row
        })
    $ui.RestoreItems.ItemsSource = $rows
    $ui.PlanButton.IsEnabled = $rows.Count -gt 0
    $ui.Status.Text = Get-RBText 'ui.restore.loaded' $rows.Count
}

$summarize = {
    # Exécuté dans le fil de travail : la sauvegarde ouverte y reste.
    $modules = @{}; foreach ($m in $options.Module ?? @(Get-RBModule)) { if ($m.Manifest) { $modules[$m.Id] = Get-RBLocalized $m.Manifest.name } }
    foreach ($m in $global:opened.Manifest.modules) { foreach ($i in $m.items) { [pscustomobject]@{ Id = $i.id; Name = $i.name; Module = $(if ($m.id -eq 'unclassified') { Get-RBText 'category.unclassified' } else { $modules[$m.id] ?? $m.id }); Sensitive = $i.sensitive } } }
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
$ui.SourcePath.Add_TextChanged({ $ui.SnapshotRow.Visibility = 'Collapsed'; Reset-Restore })

Add-Click $ui.OpenButton {
    Reset-Restore
    $path = $ui.SourcePath.Text.Trim()
    $key = $ui.SourceKey.Password.Trim()
    if (-not $path) { throw (Get-RBText 'ui.restore.noSource') }
    if ($key) { $null = Get-RBRecipient $key } elseif ($app.Identity) { $key = $app.Identity }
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
        $ui.SnapshotRow.Visibility = 'Visible'
        $ui.Status.Text = Get-RBText 'ui.restore.found' $Output.Count
    }
}
$ui.Snapshots.Add_SelectionChanged({ Reset-Restore })
Add-Click $ui.LoadButton {
    Start-Work (Get-RBText 'ui.restore.reading') ([scriptblock]::Create('param($Id) $global:opened = Open-RBSnapshot $global:repository $Id;' + $summarize)) @($ui.Snapshots.SelectedItem.Value) { param($Output) Show-Opened $Output }
}
Add-Click $ui.RestoreAllButton { foreach ($r in $ui.RestoreItems.ItemsSource) { $r.IsSelected = $true } }
Add-Click $ui.RestoreNoneButton { foreach ($r in $ui.RestoreItems.ItemsSource) { $r.IsSelected = $false } }

Add-Click $ui.PlanButton {
    $ids = @($ui.RestoreItems.ItemsSource | Where-Object IsSelected | ForEach-Object Id)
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
        $ui.ReportTitle.Text = Get-RBText 'ui.restore.step3'
        $ui.Report.Text = (Get-RBText 'cli.planTitle') + "`r`n" + (Get-RBText 'cli.planCounts' $c.create $c.replace $c.same $c.todo) + "`r`n`r`n" + $Output[0].Text
        $ui.Report.ScrollToHome()
        $ui.RestoreButton.IsEnabled = ($c.create + $c.replace) -gt 0
        $ui.Status.Text = Get-RBText 'cli.planCounts' $c.create $c.replace $c.same $c.todo
    }
}

function Start-Restore {
    $ui.RestoreButton.IsEnabled = $false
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
        Update-Setup
        $ui.ReportTitle.Text = Get-RBText 'ui.restore.report'
        $ui.Report.Text = $r.Text + "`r`n`r`n" + (Get-RBText 'cli.report' $r.Report)
        $ui.Report.ScrollToHome()
        $ui.Status.Text = Get-RBText 'ui.restore.done' $r.Done $r.Failed
        & $app.Notify ((Get-RBText 'ui.restore.done' $r.Done $r.Failed) + "`n" + (Get-RBText 'cli.signOut'))
    }
}

Add-Click $ui.RestoreButton {
    if (-not (& $app.Confirm (Get-RBText 'ui.restore.confirm'))) { return }
    Start-Work (Get-RBText 'cli.restorePoint') { [bool](& $restorePoint) } @() {
        param($Output)
        if ($Output[-1] -or (& $app.Confirm (Get-RBText 'ui.restore.noRestorePoint'))) { Start-Restore }
    }
}

# --- Page Planification ---------------------------------------------------

function Update-Schedule {
    $s = Get-RBSchedule
    $ui.Daily.IsChecked = [bool]$s.Time
    if ($s.Time) { $ui.DailyTime.Text = $s.Time }
    $ui.AtLogOn.IsChecked = [bool]$s.AtLogOn
    $ui.ScheduleText.Text = if (-not $s.Active) { Get-RBText 'ui.schedule.off' } elseif ($s.NextRun) { Get-RBText 'ui.schedule.next' $s.NextRun.ToString('dd.MM.yyyy HH:mm') } else { Get-RBText 'ui.schedule.on' }
}
Add-Click $ui.ScheduleSave {
    $time = if ($ui.Daily.IsChecked) { $ui.DailyTime.Text.Trim() }
    if ($time -and $time -notmatch '^([01]\d|2[0-3]):[0-5]\d$') { throw (Get-RBText 'ui.schedule.badTime') }
    $active = $time -or $ui.AtLogOn.IsChecked
    if ($active -and -not (Get-RBConfig $DataPath).destination) { Show-Page 'PageDestination'; throw (Get-RBText 'ui.setup.destination') }
    if (-not (& $app.Confirm (Get-RBText $(if ($active) { 'ui.schedule.confirm' } else { 'ui.schedule.confirmOff' })))) { return }
    Set-RBSchedule -Time $time -AtLogOn:([bool]$ui.AtLogOn.IsChecked)
    Update-Schedule
    $ui.Status.Text = Get-RBText 'ui.saved'
}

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

function Show-Page([string]$Name) { $ui.Nav.SelectedItem = $ui.Nav.Items | Where-Object Tag -EQ $Name }
$ui.Nav.Add_SelectionChanged({
        $name = $ui.Nav.SelectedItem.Tag
        foreach ($page in $ui.Pages.Children) { $page.Visibility = if ($page.Name -eq $name) { 'Visible' } else { 'Collapsed' } }
        try { switch ($name) { 'PageSchedule' { Update-Schedule } 'PageModules' { Update-Modules } 'PageLog' { Update-Log } } } catch { & $app.Notify $_.Exception.Message }
    })
$ui.Window.Add_Closing({
        param($Source, $EventArgs)
        if ($app.Busy -and -not (& $app.Confirm (Get-RBText 'ui.closeBusy'))) { $EventArgs.Cancel = $true }
    })

Update-Setup
Update-Selection
if ($TestSetup) { return }
$ui.Window.Add_ContentRendered({ if (-not $app.Rows -and -not $app.Busy) { Start-Analysis } })
$null = $ui.Window.ShowDialog()
$timer.Stop()
# Une tâche encore en cours a été confirmée comme abandonnée : l'archive ou l'instantané incomplet n'est jamais proposé.
[Environment]::Exit(0)
