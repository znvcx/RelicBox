#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5' }
# Pilote la vraie fenêtre, sans l'afficher : clé, destination, sauvegarde, puis restauration sur un autre faux compte.
# RELICBOX_CAPTURES : dossier où enregistrer une image de chaque page.

BeforeAll {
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
"@
    }
    $null = New-Item -ItemType Directory "$base\alice\.ssh", "$base\alice\AppData\Roaming\vlc", "$base\alice\AppData\Roaming\Inconnu"
    Set-Content "$base\alice\.gitconfig" 'alice'; Set-Content "$base\alice\.ssh\cle" 'privee'; Set-Content "$base\alice\AppData\Roaming\vlc\vlcrc" 'v'; Set-Content "$base\alice\AppData\Roaming\Inconnu\a" 'x'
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
        foreach ($v in 'ui', 'app', 'runspace', 'shared', 'timer') { Set-Variable $v (Get-Variable $v -ValueOnly) -Scope Script }
        # Les gestionnaires appellent ces fonctions par leur nom : elles doivent rester visibles après cette fonction.
        foreach ($f in Get-ChildItem function: | Where-Object { $_.ScriptBlock.File -like '*\ui\App.ps1' }) { Set-Item "function:script:$($f.Name)" $f.ScriptBlock }
        $script:DataPath = "$base\data-$Name"; $script:summarize = $summarize
    }
    Import-Module (Join-Path $repo 'src/core/RelicBox.psd1') -Force -Global
    $location = "$base\disque\RelicBox-depot"
    $key = New-RBRecoveryKey
}
AfterAll {
    [RelicBox.Credentials]::Delete((Get-RBCredentialName $location))
    if ($registry -like 'HKCU:\Software\RelicBoxTests-*') { Remove-Item $registry -Recurse }
    if ((Split-Path $base -Leaf) -like 'relicbox-test-*') { Remove-Item -LiteralPath $base -Recurse -Force }
}

Describe 'Compte d''origine' {
    BeforeAll { Open-App 'alice' }
    AfterAll { $timer.Stop(); $runspace.Dispose() }
    It 'demande la clé, puis la destination' {
        $ui.SetupText.Text | Should -BeLike '*clé*'
        Save-Capture '1-premier-lancement'
    }
    It 'n''accepte la clé que si elle est recollée' {
        $k = New-KeyWindow $key
        Save-Capture '2-cle' $k.Window 600 340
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
        Update-Setup
    }
    It 'relie la destination' {
        Show-Page 'PageDestination'
        $ui.FolderPath.Text = "$base\disque"
        Invoke-Click $ui.FolderUse
        (Get-RBConfig $DataPath).destination | Should -Be $location
        $ui.SetupCard.Visibility | Should -Be 'Collapsed'
        Save-Capture '3-destination'
    }
    It 'analyse, garde la sélection et sauvegarde' {
        Show-Page 'PageBackup'
        Invoke-Click $ui.AnalyzeButton
        $app.Rows.Id | Should -Contain '_unclassified:RoamingAppData/Inconnu' -Because "$messages"
        $secret = $app.Rows | Where-Object Id -EQ 'dotfiles:.ssh/cle'
        $secret.IsSelected | Should -BeFalse
        $secret.IsSelected = $true
        ($app.Rows | Where-Object Id -EQ '_unclassified:RoamingAppData/Inconnu').IsSelected = $true
        Save-Capture '4-sauvegarde'
        Invoke-Click $ui.BackupButton
        $messages[-1] | Should -BeLike 'Sauvegarde terminée*'
        (Get-RBConfig $DataPath).include | Should -Contain 'dotfiles:.ssh/cle'
    }
    It 'filtre par catégorie et par recherche' {
        $ui.Categories.SelectedItem = $ui.Categories.ItemsSource | Where-Object Value -EQ 'config'
        @($ui.Items.ItemsSource).Category | Select-Object -Unique | Should -Be 'config'
        $ui.Search.Text = 'gitconf'
        @($ui.Items.ItemsSource) | Should -HaveCount 1
    }
    It 'affiche les autres pages' {
        foreach ($p in 'PageSchedule', 'PageModules', 'PageLog') { Show-Page $p; Wait-Ui; Save-Capture "5-$p" }
        @($ui.ModuleList.ItemsSource).Count | Should -BeGreaterThan 10
        $ui.LogText.Text | Should -BeLike '*backup*'
        $ui.LogText.Text | Should -Not -Match 'AGE-SECRET'
        $messages | Should -HaveCount 2
    }
}

Describe 'Nouveau compte' {
    BeforeAll { Open-App 'bob' }
    AfterAll { $timer.Stop(); $runspace.Dispose() }
    It 'refuse une mauvaise clé avec un message clair' {
        Show-Page 'PageRestore'
        $ui.SourcePath.Text = "$base\disque"
        $ui.SourceKey.Password = New-RBRecoveryKey
        Invoke-Click $ui.OpenButton
        $messages[-1] | Should -BeLike '*n''ouvre pas*'
    }
    It 'ouvre, simule sans modifier, puis restaure' {
        $ui.SourceKey.Password = $key
        Invoke-Click $ui.OpenButton
        @($ui.Snapshots.ItemsSource) | Should -HaveCount 1
        $ui.RestoreButton.IsEnabled | Should -BeFalse
        Invoke-Click $ui.LoadButton
        $ui.RestoreItems.ItemsSource.Id | Should -Contain 'dotfiles:.ssh/cle' -Because "$messages"
        Invoke-Click $ui.PlanButton
        "$base\bob\.gitconfig" | Should -Not -Exist
        $ui.RestoreButton.IsEnabled | Should -BeTrue
        Save-Capture '6-simulation'
        $ui.RestoreItems.ItemsSource[0].IsSelected = $false
        $ui.RestoreButton.IsEnabled | Should -BeFalse
        $ui.RestoreItems.ItemsSource[0].IsSelected = $true
        Invoke-Click $ui.PlanButton
        Invoke-Click $ui.RestoreButton
        Wait-Ui
        $messages[-1] | Should -BeLike 'Restauration terminée*0 échecs*'
        Save-Capture '7-rapport'
        Get-Content "$base\bob\.gitconfig" | Should -Be 'alice'
        Get-Content "$base\bob\AppData\Roaming\Inconnu\a" | Should -Be 'x'
        Get-Content "$base\bob\.ssh\cle" | Should -Be 'privee'
        (Get-Item "$registry\bob\Environment").GetValue('EDITOR') | Should -Be 'code'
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
