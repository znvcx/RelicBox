#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5' }
# Chaque module tourne sur un faux compte : ni le vrai profil ni le vrai registre ne sont lus.

BeforeAll {
    $repo = Split-Path (Split-Path $PSScriptRoot)
    Import-Module (Join-Path $repo 'src/core/RelicBox.psd1') -Force -Global
    $u = "$TestDrive\u"
    $roots = [ordered]@{
        UserProfile = $u; RoamingAppData = "$u\AppData\Roaming"; LocalAppData = "$u\AppData\Local"; Desktop = "$u\Desktop"
        Documents = "$u\Documents"; StartMenu = "$u\AppData\Roaming\Microsoft\Windows\Start Menu"; Fonts = "$u\AppData\Local\Microsoft\Windows\Fonts"
    }
    foreach ($r in $roots.Values) { $null = New-Item -ItemType Directory $r -Force }
    $modules = @{}; Get-RBModule | ForEach-Object { $modules[$_.Id] = $_ }

    function Add-File([string]$Path, [string]$Content = 'x') { $null = New-Item -ItemType File "$u\$Path" -Value $Content -Force }
    function Add-Value([string]$Key, [string]$Name, $Value) {
        # New-Item -Force viderait une clé existante.
        if (-not (Test-Path "TestRegistry:\$Key")) { $null = New-Item "TestRegistry:\$Key" -Force }
        $null = New-ItemProperty "TestRegistry:\$Key" -Name $Name -Value $Value -Force
    }
    function Invoke-Module([string]$Id) {
        $run = Invoke-RBDetect $modules[$Id] (New-RBContext -Roots $roots -Hkcu 'TestRegistry:')
        $run.Messages | Should -BeNullOrEmpty
        $run.Status | Should -Be 'ok'
        $run
    }
}

Describe 'dotfiles' {
    It 'protège les clés privées et les jetons' {
        Add-File '.gitconfig' '[user]'; Add-File '.npmrc' 'registry=x'
        Add-File '.ssh\config'; Add-File '.ssh\cle_perso'; Add-File '.ssh\cle_perso.pub'
        $items = (Invoke-Module 'dotfiles').Items
        ($items | Where-Object Sensitive).Key | Sort-Object | Should -Be '.npmrc', '.ssh/cle_perso'
        ($items | Where-Object { -not $_.Sensitive }).Key | Sort-Object | Should -Be '.gitconfig', '.ssh/cle_perso.pub', '.ssh/config'
    }
}

Describe 'environment' {
    It 'ne révèle aucune valeur' {
        Add-Value 'Environment' 'EDITOR' 'valeur-editeur'; Add-Value 'Environment' 'X_TOKEN' 'valeur-secrete'; Add-Value 'Environment' 'TEMP' 'x'
        $items = (Invoke-Module 'environment').Items
        $items.Key | Sort-Object | Should -Be 'EDITOR', 'X_TOKEN'
        ($items | Where-Object Key -EQ 'X_TOKEN').Sensitive | Should -BeTrue
        $items | ConvertTo-Json -Depth 5 | Should -Not -Match 'valeur-'
    }
}

Describe 'startup' {
    It 'garde le programme mais pas ses arguments' {
        Add-Value 'Software\Microsoft\Windows\CurrentVersion\Run' 'App' '"C:\Mon App\a.exe" --cle xyz'
        Add-Value 'Software\Microsoft\Windows\CurrentVersion\Run' 'Autre' 'C:\Sans guillemets\b.exe /q xyz'
        $items = (Invoke-Module 'startup').Items
        $items.Details.program | Sort-Object | Should -Be 'C:\Mon App\a.exe', 'C:\Sans guillemets\b.exe'
        $items | ConvertTo-Json -Depth 5 | Should -Not -Match 'xyz'
    }
}

Describe 'windows-settings' {
    It 'lit les réglages présents et liste les associations' {
        Add-Value 'Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'AppsUseLightTheme' 0
        Add-Value 'Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\.txt\UserChoice' 'ProgId' 'Editeur.txt'
        $items = (Invoke-Module 'windows-settings').Items
        $items.Key | Should -Be 'theme', 'file-associations'
        $items[1].Details['.txt'] | Should -Be 'Editeur.txt'
    }
}

Describe 'browsers' {
    It 'signale un catalogue illisible pendant la détection et la restauration' {
        $entry = Join-Path $TestDrive 'browsers-module.ps1'
        Copy-Item -LiteralPath $modules['browsers'].Entry -Destination $entry
        $module = $modules['browsers'] | Select-Object *
        $module.Entry = $entry
        $context = New-RBContext -Roots $roots

        $run = Invoke-RBDetect $module $context
        $run.Status | Should -Be 'failed'
        $run.Messages -join ' ' | Should -Match 'browsers\.json'

        $run = Invoke-RBModuleFunction $module 'Restore' @{ Context = $context; Phase = 'Plan'; Items = @() }
        $run.Error | Should -Match 'browsers\.json'

        Set-Content -LiteralPath (Join-Path $TestDrive 'browsers.json') -Value '{'
        (Invoke-RBDetect $module $context).Status | Should -Be 'failed'
    }

    It 'lit les profils et traduit le nom des extensions' {
        $data = 'AppData\Local\Google\Chrome\User Data'; $ext = "$data\Default\Extensions\$('a' * 32)\1.0"
        Add-File "$data\Local State" '{"profile":{"info_cache":{"Default":{"name":"Perso"}}}}'
        Add-File "$data\Default\Bookmarks" '{}'; Add-File "$data\Default\Preferences" '{}'; Add-File "$data\Default\Login Data" 'x'
        Add-File "$ext\manifest.json" '{"name":"__MSG_appName__","version":"1.0","default_locale":"en"}'
        Add-File "$ext\_locales\en\messages.json" '{"appname":{"message":"Mon extension"}}'
        $items = (Invoke-Module 'browsers').Items
        $items.Key | Should -Be 'chrome/Default/bookmarks', 'chrome/Default/preferences', 'chrome/Default/extensions'
        $items[1].Sensitive | Should -BeTrue
        $items[2].Details.extensions[0].name | Should -Be 'Mon extension'
        $items.Path | Should -Not -Match 'Login Data'
    }

    It 'signale un Local State illisible et conserve la détection de secours de Default' {
        $data = 'AppData\Local\Google\Chrome\User Data'
        Add-File "$data\Local State" '{"profile":{'
        Add-File "$data\Default\Bookmarks" '{}'
        Add-File "$data\Profile 1\Bookmarks" '{}'
        $run = Invoke-RBDetect $modules['browsers'] (New-RBContext -Roots $roots)
        $run.Status | Should -Be 'partial'
        $run.Messages -join ' ' | Should -Match 'Local State'
        $run.Items.Key | Should -Contain 'chrome/Default/bookmarks'
        $ref = @{ modules = @(@{ id = 'browsers'; status = 'ok' }); items = @(@{ id = 'browsers:chrome/Profile 1/bookmarks'; module = 'browsers'; name = 'Chrome (Travail) : favoris'; state = 'detected' }) }
        $diff = @{ modules = @(@{ id = 'browsers'; status = $run.Status }); items = @() }
        (Compare-RBInventory $ref $diff).Change | Should -Be 'unknown'
    }
}

Describe 'vscode' {
    It 'trouve réglages et extensions' {
        Add-File 'AppData\Roaming\Code\User\settings.json' '{}'; Add-File 'AppData\Roaming\Code\User\mcp.json' '{}'
        Add-File '.vscode\extensions\extensions.json' '[{"identifier":{"id":"b.b"},"version":"1"},{"identifier":{"id":"a.a"},"version":"2"}]'
        $items = (Invoke-Module 'vscode').Items
        $items.Key | Should -Be 'code/settings.json', 'code/mcp.json', 'code/extensions'
        $items[1].Sensitive | Should -BeTrue
        $items[2].Details.extensions.id | Should -Be 'a.a', 'b.b'
    }
}

Describe 'appdata' {
    It 'propose les applications connues et écarte jeux et caches' {
        Add-File 'AppData\Roaming\vlc\vlcrc'; Add-File 'AppData\Roaming\FileZilla\sitemanager.xml'
        Add-File 'AppData\Local\Steam\a'; Add-File 'AppData\Local\truc-updater\a'
        $run = Invoke-Module 'appdata'
        $run.Items.Name | Sort-Object | Should -Be 'FileZilla', 'VLC'
        ($run.Items | Where-Object Name -EQ 'FileZilla').DefaultSelected | Should -BeFalse
        $run.Claims.Path | Split-Path -Leaf | Sort-Object | Should -Be 'Steam', 'truc-updater'
    }
}

Describe 'shortcuts, terminal et fonts' {
    It 'trouve les raccourcis' {
        Add-File 'Desktop\App.lnk'; Add-File 'Desktop\photo.jpg'
        (Invoke-Module 'shortcuts').Items.Key | Should -Contain 'desktop/App.lnk'
        (Invoke-Module 'shortcuts').Items.Key | Should -Not -Contain 'desktop/photo.jpg'
    }
    It 'trouve le profil PowerShell' {
        Add-File 'Documents\PowerShell\profile.ps1' 'Set-Alias a b'
        (Invoke-Module 'terminal').Items.Key | Should -Be 'PowerShell/profile.ps1'
    }
    It 'ne garde que les polices de l''utilisateur' {
        Add-File 'AppData\Local\Microsoft\Windows\Fonts\a.ttf'; Add-File 'Adobe\b.otf'
        Add-Value 'Software\Microsoft\Windows NT\CurrentVersion\Fonts' 'A' "$u\AppData\Local\Microsoft\Windows\Fonts\a.ttf"
        Add-Value 'Software\Microsoft\Windows NT\CurrentVersion\Fonts' 'B' "$u\Adobe\b.otf"
        (Invoke-Module 'fonts').Items.Key | Should -Be 'A'
    }
}

Describe 'winget' {
    BeforeAll {
        $global:wingetTable = @(
            "   - `r   \ `rNom              ID                     Version Disponible Source"
            '--------------------------------------------------------------------'
            'Mon Éditeur      Exemple.Editeur        1.2     1.3        winget'
            'Runtime C++      Microsoft.VCRedist.x64 14                 winget'
            'Logiciel maison  ARP\User\X64\Maison    2.0'
            'Météo            MSIX\Microsoft.Meteo   1'
        )
        # Fonction globale : elle remplace winget.exe pour le module.
        Set-Item function:global:winget -Value { $global:LASTEXITCODE = 0; $global:wingetTable }
        Set-Item function:global:Start-Sleep -Value {}  # pas d'attente réelle entre deux essais
    }
    AfterAll { Remove-Item function:global:winget, function:global:Start-Sleep }
    It 'lit le tableau en français et sépare ce qui se réinstalle à la main' {
        $items = (Invoke-Module 'winget').Items
        $items.Key | Should -Be 'Exemple.Editeur', 'Microsoft.VCRedist.x64', 'manual/User/Maison'
        $items[0].Details.version | Should -Be '1.2'
        $items[1].DefaultSelected | Should -BeFalse
    }
    It 'réessaie quand winget échoue, puis réussit' {
        $global:calls = 0
        Set-Item function:global:winget -Value { $global:calls++; if ($global:calls -lt 2) { $global:LASTEXITCODE = -1978335231 } else { $global:LASTEXITCODE = 0; $global:wingetTable } }
        (Invoke-Module 'winget').Items.Count | Should -Be 3
    }
    It 'n''en déduit jamais que rien n''est installé' {
        Set-Item function:global:winget -Value { $global:LASTEXITCODE = -1978335231 }
        $item = @{ id = 'winget:A.B'; name = 'A'; entries = @(@{ type = 'data'; value = @{ source = 'winget'; packageId = 'A.B' } }) }
        $run = Invoke-RBModuleFunction $modules['winget'] 'Restore' @{ Context = (New-RBContext -Roots $roots); Phase = 'Plan'; Items = @($item) }
        $run.Output | Should -BeNullOrEmpty
        $run.Error | Should -BeLike '*indisponible*'
    }
}

Describe 'wifi' {
    AfterEach { Remove-Item function:global:netsh }
    It 'lit les réseaux quelle que soit la langue' {
        Set-Item function:global:netsh -Value { $global:LASTEXITCODE = 0; 'Profils sur l''interface Wi-Fi :', '    <Aucun>', '    Profil Tous les utilisateurs     : Maison 5G', '    All User Profile     : Cafe' }
        $items = (Invoke-Module 'wifi').Items
        $items.Key | Should -Be 'Maison 5G', 'Cafe'
        $items.Sensitive | Should -Not -Contain $false
    }
    It 'est partiel sans carte Wi-Fi' {
        Set-Item function:global:netsh -Value { $global:LASTEXITCODE = 1 }
        (Invoke-RBDetect $modules['wifi'] (New-RBContext -Roots $roots)).Status | Should -Be 'partial'
    }
}
