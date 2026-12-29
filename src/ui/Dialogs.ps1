# Chargement XAML et fenêtres secondaires (saisie, clé de récupération, choix de dossier).

function Import-Xaml([string]$Name) {
    # Les textes viennent du fichier de langue : leur clé est entre doubles accolades.
    $xaml = [IO.File]::ReadAllText((Join-Path $PSScriptRoot "$Name.xaml"))
    $xaml = [regex]::Replace($xaml, '\{\{([\w.]+)\}\}', { param($m) [Security.SecurityElement]::Escape((Get-RBText $m.Groups[1].Value)) })
    $window = [Windows.Markup.XamlReader]::Parse($xaml)
    $controls = @{ Window = $window }
    foreach ($m in [regex]::Matches($xaml, 'x:Name="(\w+)"')) { $controls[$m.Groups[1].Value] = $window.FindName($m.Groups[1].Value) }
    $controls
}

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

function New-KeyWindow([string]$Key) {
    $k = Import-Xaml 'KeyWindow'
    if ($ui.Window.IsVisible) { $k.Window.Owner = $ui.Window }
    $k.KeyBox.Text = $Key
    $state = @{ Copied = $false; Confirmed = $false }
    $clear = { if ($state.Copied) { Clear-RBClipboard; $state.Copied = $false } }.GetNewClosure()
    $copy = { param($Text) Set-RBPrivateClipboard $Text }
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

function Select-Folder {
    $dialog = [Microsoft.Win32.OpenFolderDialog]::new()
    if ($dialog.ShowDialog($ui.Window)) { $dialog.FolderName }
}
