#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5' }
# Pilote la vraie fenêtre, sans l'afficher : clé, destination, sauvegarde, puis restauration sur un autre faux compte.
# RELICBOX_CAPTURES : dossier où enregistrer une image de chaque page.

BeforeAll {
    $env:RELICBOX_PING_URL = 'non'  # aucune question, aucun envoi ; voir Participation.Tests.ps1
    $repo = Split-Path (Split-Path $PSScriptRoot)
    # TestDrive est vidé entre deux Describe : la sauvegarde d'Alice disparaîtrait avant Bob.
    $base = Join-Path ([IO.Path]::GetTempPath()) "relicbox-test-$([guid]::NewGuid().ToString('N'))"
    # Vrai registre de test, hors de TestRegistry : le fil de travail ne voit pas ce lecteur.
    $registry = "HKCU:\Software\RelicBoxTests-$([guid]::NewGuid().ToString('N'))"
    foreach ($name in 'alice', 'bob') {
        foreach ($d in 'AppData\Roaming', 'AppData\Local', 'Documents', 'Desktop') { $null = New-Item -ItemType Directory "$base\$name\$d" -Force }
        $null = New-Item "$registry\$name\Environment" -Force
        Set-Content "$base\$name.ps1" @"
`$roots = [ordered]@{ UserProfile = '$base\$name'; RoamingAppData = '$base\$name\AppData\Roaming'; LocalAppData = '$base\$name\AppData\Local'; Documents = '$base\$name\Documents'; Desktop = '$base\$name\Desktop'; StartMenu = '$base\$name\Menu'; Fonts = '$base\$name\Fonts' }
`$global:options = @{ Context = New-RBContext -Roots `$roots -Hkcu '$registry\$name'; Module = @(Get-RBModule -Path '$repo\modules' | Where-Object Id -In 'dotfiles', 'environment', 'appdata') }
`$global:restorePoint = { `$false }
`$global:findPlaces = { if (Test-Path '$base\disques.txt') {
    [pscustomobject]@{ Drive = 'X:'; Label = 'Externe'; Free = 2TB; Kind = 'otherDisk'; Path = '$base\externe' }
    [pscustomobject]@{ Drive = 'C:'; Label = ''; Free = 50GB; Kind = 'system'; Path = '$base\interne' } } }
"@
    }
    $null = New-Item -ItemType Directory "$base\alice\.ssh", "$base\alice\AppData\Roaming\vlc", "$base\alice\AppData\Roaming\Inconnu"
    Set-Content "$base\alice\.gitconfig" 'alice'; Set-Content "$base\alice\.ssh\cle" 'privee'; Set-Content "$base\alice\AppData\Roaming\vlc\vlcrc" 'v'; Set-Content "$base\alice\AppData\Roaming\Inconnu\a" 'x'
    (Get-Item "$base\alice\AppData\Roaming\Inconnu\a").LastWriteTime = [datetime]::Now.AddDays(-400)
    $null = New-ItemProperty "$registry\alice\Environment" -Name EDITOR -Value code

    function Wait-Ui {
        $end = [DateTime]::Now.AddSeconds(60)
        do {
            $frame = [Windows.Threading.DispatcherFrame]::new()
            $null = [Windows.Threading.Dispatcher]::CurrentDispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::ApplicationIdle, [Action] { $frame.Continue = $false }.GetNewClosure())
            [Windows.Threading.Dispatcher]::PushFrame($frame)
            Start-Sleep -Milliseconds 20
        } while ($app.Busy -and [DateTime]::Now -lt $end)
        $app.Busy | Should -BeFalse
    }
    function Invoke-Click($Button) { $Button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent)); Wait-Ui }
    function Save-Capture([string]$Name, $Window = $ui.Window, [int]$Width = 1120, [int]$Height = 760) {
        if (-not $env:RELICBOX_CAPTURES) { return }
        $content = $Window.Content
        $content.Measure([Windows.Size]::new($Width, $Height)); $content.Arrange([Windows.Rect]::new(0, 0, $Width, $Height)); $content.UpdateLayout(); Wait-Ui
        $visual = [Windows.Media.DrawingVisual]::new(); $dc = $visual.RenderOpen()
        $rect = [Windows.Rect]::new(0, 0, $Width, $Height)
        $dc.DrawRectangle($Window.Background, $null, $rect); $dc.DrawRectangle([Windows.Media.VisualBrush]::new($content), $null, $rect); $dc.Close()
        $bitmap = [Windows.Media.Imaging.RenderTargetBitmap]::new($Width, $Height, 96, 96, [Windows.Media.PixelFormats]::Pbgra32); $bitmap.Render($visual)
        $png = [Windows.Media.Imaging.PngBitmapEncoder]::new(); $png.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
        $stream = [IO.File]::Create("$env:RELICBOX_CAPTURES\$Name.png"); try { $png.Save($stream) } finally { $stream.Dispose() }
    }
    function Open-App([string]$Name) {
        . "$repo\src\ui\App.ps1" -DataPath "$base\data-$Name" -TestSetup "$base\$Name.ps1"
        $script:messages = [Collections.Generic.List[string]]::new()
        $app.Notify = { param($Text) $script:messages.Add($Text) }
        $app.Confirm = { param($Text) $true }
        # Jamais la vraie tâche planifiée du compte qui lance les tests.
        $script:schedule = [pscustomobject]@{ Active = $false; Time = $null; AtLogOn = $false; NextRun = $null }
        $app.GetSchedule = { $script:schedule }
        $app.SetSchedule = { param($Time, $AtLogOn) $script:schedule = [pscustomobject]@{ Active = [bool]($Time -or $AtLogOn); Time = $Time; AtLogOn = $AtLogOn; NextRun = $null } }
        $app.Schedule = $null
        foreach ($v in 'ui', 'app', 'runspace', 'shared', 'timer') { Set-Variable $v (Get-Variable $v -ValueOnly) -Scope Script }
        # Les gestionnaires appellent ces fonctions par leur nom : elles doivent rester visibles après cette fonction.
        foreach ($f in Get-ChildItem function: | Where-Object { $_.ScriptBlock.File -like '*\src\ui\*.ps1' }) { Set-Item "function:script:$($f.Name)" $f.ScriptBlock }
        # Le dossier de travail peut avoir une vraie sauvegarde à côté.
        $app.Root = "$base\disque\RelicBox-application"
        $app.FindBackup = { param($Folder) Find-RBBackupFolder $Folder -Drive @() }
        $app.Nearby = $null
        $script:DataPath = "$base\data-$Name"
        $ui.SourcePath.Text = ''
        Show-Page 'PageHome'
    }
    Import-Module (Join-Path $repo 'src/core/RelicBox.psd1') -Force -Global
    $location = "$base\disque\RelicBox-depot"
    $key = New-RBRecoveryKey
}
AfterAll {
    Remove-Item Env:RELICBOX_PING_URL -ErrorAction Ignore
    [RelicBox.Credentials]::Delete((InModuleScope RelicBox -Parameters @{ Loc = $location } { Get-RBCredentialName $Loc }))
    if ($registry -like 'HKCU:\Software\RelicBoxTests-*') { Remove-Item $registry -Recurse }
    if ((Split-Path $base -Leaf) -like 'relicbox-test-*') { Remove-Item -LiteralPath $base -Recurse -Force }
}

Describe 'Compte d''origine' {
    BeforeAll { Open-App 'alice' }
    AfterAll { $timer.Stop(); $runspace.Dispose() }
    It 'accueille avec deux points de départ' {
        $ui.HomeStart.Visibility | Should -Be 'Visible'
        $ui.HomeReady.Visibility | Should -Be 'Collapsed'
        Save-Capture '01-accueil'
    }
    It 'analyse en ouvrant l''assistant, sans donner accès aux étapes suivantes' {
        Invoke-Click $ui.HomeBackupButton
        $app.StepId | Should -Be 'items'
        $ui.Nav.SelectedItem.Tag | Should -Be 'Backup'
        $app.Rows.Id | Should -Contain '_unclassified:RoamingAppData/Inconnu' -Because "$messages"
        @($ui.Stepper.ItemsSource | Where-Object Enabled).Id | Should -Be 'items', 'key'
        $ui.BackButton.Visibility | Should -Be 'Collapsed'
    }
    It 'trie tout, et ne pose qu''une question' {
        $ui.ItemsSummary.Visibility | Should -Be 'Visible'
        @($ui.AskGroups.ItemsSource).Id | Should -Be 'private'
        @($ui.KeepGroups.ItemsSource).Id | Should -Be 'settings', 'windows'
        @($ui.SkipGroups.ItemsSource).Id | Should -Be 'skipped'
        $ui.AskGroups.ItemsSource[0].State | Should -BeFalse
        $group = $ui.AskGroups.ItemsSource[0]
        $group.State = $true
        ($app.Rows | Where-Object Id -EQ 'dotfiles:.ssh/cle').IsSelected | Should -BeTrue
        $ui.AskGroups.ItemsSource[0] | Should -Be $group
        $group.State | Should -BeTrue
        (Get-RBConfig $DataPath).private | Should -BeTrue
        $ui.KeepGroups.ItemsSource | ForEach-Object CanToggle | Should -Not -Contain $true
        # Un choix fait dans le détail se voit dans le résumé.
        ($app.Rows | Where-Object Id -EQ 'dotfiles:.gitconfig').IsSelected = $false; Update-Groups
        $ui.KeepGroups.ItemsSource[0].State | Should -BeNullOrEmpty
        Invoke-Click $ui.ResetButton
        ($app.Rows | Where-Object Id -EQ 'dotfiles:.ssh/cle').IsSelected | Should -BeFalse
        (Get-RBConfig $DataPath).private | Should -BeFalse
        $ui.ResetButton.Visibility | Should -Be 'Collapsed'
        Save-Capture '02-tri'
        Open-Group $ui.SkipGroups.ItemsSource[0]
        $ui.ItemsDetail.Visibility | Should -Be 'Visible'
        @($ui.Items.ItemsSource).Id | Should -Be '_unclassified:RoamingAppData/Inconnu'
        Select-Category '*'
    }
    It 'garde un choix contraire au tri après une nouvelle analyse' {
        $row = $app.Rows | Where-Object Id -EQ 'dotfiles:.gitconfig'
        $row.Suggested = $false; $row.IsSelected = $false; $row.IsSelected = $true
        (Get-RBConfig $DataPath).include | Should -Contain 'dotfiles:.gitconfig'
        $row.Suggested = $true; Save-Selection
        (Get-RBConfig $DataPath).include | Should -Not -Contain 'dotfiles:.gitconfig'
    }
    It 'garde la sélection, puis demande la clé' {
        $secret = $app.Rows | Where-Object Id -EQ 'dotfiles:.ssh/cle'
        $secret.IsSelected | Should -BeFalse
        Select-Category 'private'
        @($ui.Items.ItemsSource).Id | Should -Contain 'dotfiles:.ssh/cle'
        Select-Category '*'
        $secret.IsSelected = $true
        ($app.Rows | Where-Object Id -EQ '_unclassified:RoamingAppData/Inconnu').IsSelected = $true
        Save-Capture '02-elements'
        Invoke-Click $ui.NextButton
        (Get-RBConfig $DataPath).include | Should -Contain 'dotfiles:.ssh/cle'
        (Get-RBConfig $DataPath).sorted | Should -BeTrue
        $app.StepId | Should -Be 'key'
        $ui.NextButton.Content | Should -Be (Get-RBText 'ui.key.create')
        Save-Capture '03-cle'
    }
    It 'filtre par catégorie et par recherche' {
        Show-Step 'items'
        Select-Category 'settings'
        @($ui.Items.ItemsSource).Group | Select-Object -Unique | Should -Be 'settings'
        $ui.Search.Text = 'gitconf'
        @($ui.Items.ItemsSource) | Should -HaveCount 1
        $ui.SearchEmpty.Visibility | Should -Be 'Collapsed'
        $ui.Search.Text = 'recherche-sans-correspondance'
        @($ui.Items.ItemsSource) | Should -HaveCount 0
        $ui.SearchEmpty.Visibility | Should -Be 'Visible'
        $ui.Search.Text = ''; Select-Category '*'
        $ui.SearchEmpty.Visibility | Should -Be 'Collapsed'
    }
    It 'n''accepte la clé que si elle est recollée' {
        $k = New-KeyWindow $key
        Save-Capture '03-cle-fenetre' $k.Window 600 340
        $k.NextButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent))
        $k.KeyBox.Text | Should -BeNullOrEmpty
        $click = { $k.ConfirmButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent)) }
        $k.Answer.Password = 'faux'; & $click
        $k.State.Confirmed | Should -BeFalse
        $k.Problem.Text | Should -Not -BeNullOrEmpty
        $k.Answer.Password = $key; & $click
        $k.State.Confirmed | Should -BeTrue
        Save-RBConfig $DataPath @{ recipient = Get-RBRecipient $key }
        $app.Identity = $key
        Show-Step 'key'
        Invoke-Click $ui.NextButton
        $app.StepId | Should -Be 'destination'
    }
    It 'propose les disques, et choisit d''avance le plus sûr' {
        Set-Content "$base\disques.txt" 'x'
        Show-Step 'destination'; Wait-Ui
        $external, $internal = $ui.Places.ItemsSource
        $external.IsSelected | Should -BeTrue
        $ui.FolderPath.Text | Should -Be "$base\externe"
        $ui.FolderPanel.Visibility | Should -Be 'Collapsed'
        $ui.NextButton.IsEnabled | Should -BeTrue
        Save-Capture '04-disques'
        $internal.IsSelected = $true
        $external.IsSelected | Should -BeFalse
        $ui.FolderPath.Text | Should -Be "$base\interne"
        $ui.DestDrive.IsChecked = $true
        $internal.IsSelected | Should -BeFalse
        $external.IsSelected = $true
        $ui.DestDrive.IsChecked | Should -BeFalse
        # Revenir à l'étape garde le choix.
        $internal.IsSelected = $true
        Show-Step 'destination'; Wait-Ui
        $ui.Places.ItemsSource[1].IsSelected | Should -BeTrue
        Remove-Item "$base\disques.txt"
        $app.BestPlace = $null; $ui.FolderPath.Text = ''; $ui.DestFolder.IsChecked = $true
        Show-Step 'destination'; Wait-Ui
        $ui.PlacesCard.Visibility | Should -Be 'Collapsed'
    }
    It 'relie la destination, puis propose la sauvegarde automatique' {
        $ui.NextButton.IsEnabled | Should -BeFalse
        $ui.DestDrive.IsChecked = $true
        $ui.NextButton.Content | Should -Be (Get-RBText 'ui.dest.drive')
        $ui.DestFolder.IsChecked = $true
        $ui.FolderPath.Text = "$base\disque"
        $ui.NextButton.IsEnabled | Should -BeTrue
        Save-Capture '04-destination'
        Invoke-Click $ui.NextButton
        (Get-RBConfig $DataPath).destination | Should -Be $location -Because "$messages"
        $app.StepId | Should -Be 'auto'
        $ui.Daily.IsChecked | Should -BeTrue
        $schedule.Active | Should -BeFalse
        Save-Capture '05-automatique'
    }
    It 'refuse une heure invalide, puis active la planification' {
        $ui.DailyTime.Text = '25:00'
        Invoke-Click $ui.NextButton
        $messages[-1] | Should -Be (Get-RBText 'ui.schedule.badTime')
        $app.StepId | Should -Be 'auto'
        $ui.DailyTime.Text = '18:30'
        Invoke-Click $ui.NextButton
        $schedule.Time | Should -Be '18:30'
        $app.StepId | Should -Be 'backup'
        Save-Capture '06-recapitulatif'
    }
    It 'modifie un seul réglage depuis le récapitulatif, puis y revient' {
        Show-Step 'auto' 'backup'
        $ui.Stepper.Visibility | Should -Be 'Collapsed'
        $ui.AtLogOn.IsChecked = $true
        Invoke-Click $ui.NextButton
        $schedule.AtLogOn | Should -BeTrue
        $app.StepId | Should -Be 'backup'
        $ui.Stepper.Visibility | Should -Be 'Visible'
    }
    It 'sauvegarde et propose de préparer un autre compte' {
        $before = $messages.Count
        Invoke-Click $ui.NextButton
        $messages | Should -HaveCount $before
        $ui.StepHint.Text | Should -BeLike 'Sauvegarde terminée*'
        $ui.PortableCard.Visibility | Should -Be 'Visible'
        Save-Capture '07-sauvegarde-faite'
        Invoke-Click $ui.NextButton
        $ui.PageHome.Visibility | Should -Be 'Visible'
        $ui.HomeReady.Visibility | Should -Be 'Visible'
        $ui.HomeTitle.Text | Should -Be (Get-RBText 'ui.home.saved')
        Save-Capture '08-accueil-configure'
    }
    It 'va droit au récapitulatif quand tout est déjà réglé' {
        Invoke-Click $ui.HomeReview
        Invoke-Click $ui.NextButton
        $app.StepId | Should -Be 'backup'
    }
    It 'sauvegarde depuis l''accueil et ajoute les nouveautés utiles' {
        $app.Rows = @()
        Set-Content "$base\alice\.vimrc" 'x=1'
        Show-Page 'PageHome'
        Invoke-Click $ui.HomeNow
        $app.NewItems | Should -Be 1 -Because "$messages"
        $ui.HomeNews.Visibility | Should -Be 'Visible'
        $ui.HomeNewsText.Text | Should -Be (Get-RBText 'ui.home.added' 1)
        Save-Capture '09-accueil-nouveautes'
        Invoke-Click $ui.HomeNewsButton
        @($ui.Items.ItemsSource).Id | Should -Contain 'dotfiles:.vimrc'
        Remove-Item "$base\alice\.vimrc"
        $app.Rows = @(); $app.NewItems = 0
    }
    It 'garde la valeur des petits champs visible pendant la saisie' {
        foreach ($box in $ui.KeepDaily, $ui.KeepWeekly, $ui.KeepMonthly, $ui.DailyTime) {
            $null = $box.ApplyTemplate()
            $button = $box.Template.FindName('DeleteButton', $box)
            $button | Should -Not -BeNullOrEmpty
            $focus = [Windows.Input.KeyboardFocusChangedEventArgs]::new([Windows.Input.Keyboard]::PrimaryDevice, 0, $null, $box)
            $focus.RoutedEvent = [Windows.Input.Keyboard]::GotKeyboardFocusEvent
            $box.RaiseEvent($focus)
            # Valeur locale : elle l'emporte sur le déclencheur du thème, qui affiche le bouton.
            $button.ReadLocalValue([Windows.UIElement]::VisibilityProperty) | Should -Be 'Collapsed'
        }
    }
    It 'affiche les réglages et leurs pages' {
        $ui.Nav.SelectedItem = $ui.Nav.Items | Where-Object Tag -EQ 'Settings'; Open-Nav
        Wait-Ui; Save-Capture '10-reglages'
        Show-Step 'destination' 'PageSettings'; Wait-Ui
        $ui.NextButton.Content | Should -Be (Get-RBText 'ui.finish')
        Save-Capture '11-modifier-destination'
        Invoke-Click $ui.BackButton
        $ui.PageSettings.Visibility | Should -Be 'Visible'
        Invoke-Click $ui.ModulesButton; Save-Capture '12-modules'
        @($ui.ModuleList.ItemsSource).Count | Should -BeGreaterThan 10
        Invoke-Click $ui.ModulesBack
        Invoke-Click $ui.LogButton; Save-Capture '13-journal'
        $ui.LogText.Text | Should -BeLike '*backup*'
        $ui.LogText.Text | Should -Not -Match 'AGE-SECRET'
        Invoke-Click $ui.LogBack
        $ui.PageSettings.Visibility | Should -Be 'Visible'
    }
}

Describe 'Nouveau compte' {
    BeforeAll { Open-App 'bob' }
    AfterAll { $timer.Stop(); $runspace.Dispose() }
    It 'trouve la sauvegarde placée à côté de RelicBox' {
        $ui.HomeRestoreText.Text | Should -BeLike "*$base\disque*"
        $ui.SourcePath.Text | Should -Be "$base\disque"
        Save-Capture '20-nouveau-compte'
        Invoke-Click $ui.HomeRestoreButton
        $app.StepId | Should -Be 'source'
    }
    It 'refuse une mauvaise clé avec un message clair' {
        $ui.SourceKey.Password = New-RBRecoveryKey
        Invoke-Click $ui.NextButton
        $messages[-1] | Should -BeLike '*n''ouvre pas*'
        $app.StepId | Should -Be 'source'
    }
    It 'ouvre, simule sans modifier, puis restaure' {
        $ui.SourceKey.Password = $key
        Save-Capture '21-emplacement'
        Invoke-Click $ui.NextButton
        $app.StepId | Should -Be 'date' -Because "$messages"
        @($ui.Snapshots.ItemsSource) | Should -HaveCount 2
        Save-Capture '22-date'
        Invoke-Click $ui.NextButton
        $app.RestoreRows.Id | Should -Contain 'dotfiles:.ssh/cle' -Because "$messages"
        @($ui.ChooseGroups.ItemsSource).Id | Should -Be 'settings', 'windows', 'private'
        $ui.ChooseGroups.ItemsSource | ForEach-Object State | Should -Not -Contain $false
        Save-Capture '23-elements'
        Invoke-Click $ui.NextButton
        $app.StepId | Should -Be 'review'
        "$base\bob\.gitconfig" | Should -Not -Exist
        $changes = $app.PlanChanges
        Save-Capture '24-verification'
        # Revenir changer le choix refait la simulation.
        Invoke-Click $ui.BackButton
        $app.StepId | Should -Be 'choose'
        # Même en regardant un seul groupe, la simulation porte sur tous les éléments cochés.
        $group = $ui.ChooseGroups.ItemsSource[0]
        $group.State = $false
        $group.State | Should -BeFalse
        Show-RestoreItems 'private'
        @($ui.RestoreItems.ItemsSource) | Should -HaveCount 1
        Invoke-Click $ui.NextButton
        $app.PlanChanges | Should -Be ($changes - @($app.RestoreRows | Where-Object Group -EQ 'settings').Count)
        Invoke-Click $ui.BackButton
        $group.State = $true
        Invoke-Click $ui.NextButton
        $before = $messages.Count
        Invoke-Click $ui.NextButton
        $app.StepId | Should -Be 'result' -Because "$messages"
        $messages | Should -HaveCount $before
        $ui.StepHint.Text | Should -BeLike 'Restauration terminée*0 échecs*'
        Save-Capture '25-resultat'
        Get-Content "$base\bob\.gitconfig" | Should -Be 'alice'
        Get-Content "$base\bob\AppData\Roaming\Inconnu\a" | Should -Be 'x'
        Get-Content "$base\bob\.ssh\cle" | Should -Be 'privee'
        (Get-Item "$registry\bob\Environment").GetValue('EDITOR') | Should -Be 'code'
    }
    It 'enchaîne sur la sauvegarde du nouveau compte, avec la même clé et la même destination' {
        $ui.ProtectCard.Visibility | Should -Be 'Visible'
        Invoke-Click $ui.ProtectButton
        Invoke-Click $ui.NextButton
        $app.StepId | Should -Be 'destination'
        $ui.FolderPath.Text | Should -Be "$base\disque"
        $app.Identity | Should -Be $key
        $ui.Nav.SelectedItem = $ui.Nav.Items | Where-Object Tag -EQ 'Restore'; Open-Nav
        $app.StepId | Should -Be 'source'
    }
}

Describe 'Lanceur' {
    It 'fonctionne avec Windows PowerShell 5.1' {
        $out = powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$repo\src\ui\Start.ps1" -Check
        "$out" | Should -BeLike 'Manquants : 0*pwsh.exe'
    }
    It 'a tous les textes de l''interface' {
        $lang = Get-Content "$repo\src\lang\fr.json" -Raw | ConvertFrom-Json -AsHashtable
        $used = Get-ChildItem "$repo\src", "$repo\relicbox.ps1" -Recurse -Include *.ps1, *.xaml | Get-Content -Raw | ForEach-Object {
            [regex]::Matches($_, "\{\{([\w.]+)\}\}|Get-RBText '([\w.]+)'|'(ui\.[\w.]+)'") | ForEach-Object { $_.Groups[1].Value + $_.Groups[2].Value + $_.Groups[3].Value } } | Sort-Object -Unique
        $used | Where-Object { -not $lang.ContainsKey($_) } | Should -BeNullOrEmpty
    }
}
