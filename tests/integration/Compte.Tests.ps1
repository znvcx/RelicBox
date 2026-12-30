#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5' }
# Scénario de référence : sauvegarde sur le faux compte A, restauration sur le faux compte B.
# Les dossiers sont dans TestDrive et le registre dans TestRegistry. Le vrai compte n'est jamais modifié.

BeforeAll {
    $repo = Split-Path (Split-Path $PSScriptRoot)
    Import-Module (Join-Path $repo 'src/core/RelicBox.psd1') -Force -Global
    # Ces modules ne lisent que les dossiers et le registre fournis par le contexte.
    $modules = @(Get-RBModule | Where-Object Id -In 'dotfiles', 'environment', 'startup', 'windows-settings', 'browsers', 'vscode', 'appdata', 'fonts', 'terminal', 'shortcuts')

    function New-Account([string]$Name) {
        $u = "$TestDrive\$Name"
        $roots = [ordered]@{
            UserProfile = $u; RoamingAppData = "$u\AppData\Roaming"; LocalAppData = "$u\AppData\Local"; Desktop = "$u\Desktop"
            Documents = "$u\Documents"; StartMenu = "$u\AppData\Roaming\Microsoft\Windows\Start Menu"; Fonts = "$u\AppData\Local\Microsoft\Windows\Fonts"
        }
        foreach ($r in $roots.Values) { $null = New-Item -ItemType Directory $r -Force }
        $null = New-Item "TestRegistry:\$Name\Environment" -Force
        New-RBContext -Roots $roots -Hkcu "TestRegistry:\$Name"
    }
    function Set-File($Context, [string]$Path, [string]$Content) { $null = New-Item -ItemType File (Join-Path $Context.Roots.UserProfile $Path) -Value $Content -Force }
    function Get-File($Context, [string]$Path) { Get-Content -LiteralPath (Join-Path $Context.Roots.UserProfile $Path) -Raw }
    function Set-Reg($Context, [string]$Key, [string]$Name, $Value, [string]$Kind = 'String') {
        $path = Join-Path $Context.Hkcu $Key
        if (-not (Test-Path $path)) { $null = New-Item $path -Force }
        $null = New-ItemProperty $path -Name $Name -Value $Value -PropertyType $Kind -Force
    }
    function Get-Reg($Context, [string]$Key, [string]$Name) { (Get-Item (Join-Path $Context.Hkcu $Key)).GetValue($Name, $null, 'DoNotExpandEnvironmentNames') }

    $run = 'Software\Microsoft\Windows\CurrentVersion\Run'
    $theme = 'Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
    $a = New-Account 'alice'
    $ua = $a.Roots.UserProfile
    Set-File $a '.gitconfig' '[user] name = Alice'
    Set-File $a '.ssh\cle' 'cle-privee-tres-secrete'
    Set-File $a 'AppData\Roaming\vlc\vlcrc' 'volume=80'
    Set-File $a 'AppData\Roaming\vlc\Cache\gros' 'cache'
    Set-File $a 'AppData\Roaming\vlc\bavard.log' 'journal'
    Set-File $a 'AppData\Roaming\vlc\été [1].txt' 'accents et crochets'
    Set-File $a 'AppData\Roaming\vlc\vide' ''
    Set-File $a 'AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Startup\partage.lnk' 'raccourci'
    Set-File $a 'AppData\Roaming\Code\User\settings.json' '{"a":1}'
    Set-File $a 'AppData\Local\Google\Chrome\User Data\Default\Bookmarks' '{"favoris":1}'
    Set-File $a 'AppData\Local\Google\Chrome\User Data\Default\AccountBookmarks' '{"compte":1}'
    Set-Reg $a 'Environment' 'EDITOR' 'code'
    Set-Reg $a 'Environment' 'X_TOKEN' 'jeton-tres-secret'
    Set-Reg $a 'Environment' 'Path' "$ua\bin;C:\Outils" 'ExpandString'
    Set-Reg $a $run 'App' "`"$ua\app.exe`" /min"
    Set-Reg $a $theme 'AppsUseLightTheme' 0 'DWord'

    $key = New-RBRecoveryKey
    $config = @{ recipient = Get-RBRecipient $key; include = @('dotfiles:.ssh/*', 'environment:X_TOKEN'); exclude = @() }
    $id = [guid]::NewGuid().ToString()
    $path = "$TestDrive\sorties\a.relicbox.age"
    Set-RBLogPath "$TestDrive\logs"
    $backup = New-RBBackup -Module $modules -Config $config -ProfileId $id -Path $path -Context $a
    $archive = Open-RBArchive $path $key
}

Describe 'Sauvegarde' {
    It 'est complète' { $backup.Status | Should -Be 'complete'; $backup.Unreadable | Should -BeNullOrEmpty }
    It 'rend le résultat de la sauvegarde même si le journal est verrouillé' {
        $logFile = Join-Path "$TestDrive\logs" "relicbox-$([DateTime]::Now.ToString('yyyy-MM-dd')).jsonl"
        $lock = [IO.File]::Open($logFile, 'OpenOrCreate', 'ReadWrite', 'None')
        try {
            $ErrorActionPreference = 'Stop'
            $result = New-RBBackup -Module $modules -Config $config -ProfileId $id -Path "$TestDrive\sorties-journal\a.relicbox.age" -Context $a
            $result.Status | Should -Be 'complete'
        }
        finally { $lock.Dispose() }
    }
    It 'écarte les caches et les journaux' { $archive.Files.Keys | Should -Not -Match 'Cache/|\.log$' }
    It 'ne laisse aucun secret lisible dans l''archive ni dans le journal' {
        $bytes = [Text.Encoding]::Latin1.GetString([IO.File]::ReadAllBytes($path))
        $bytes | Should -Not -Match 'secret'
        Get-Content "$TestDrive\logs\*" -Raw | Should -Not -Match 'tres-secret'
        Get-ChildItem "$TestDrive\sorties" | Should -HaveCount 1
    }
    It 'laisse de côté un secret non choisi' {
        $r = New-RBBackup -Module $modules -Config @{ recipient = $config.recipient; include = @(); exclude = @('dotfiles:.gitconfig') } -ProfileId $id -Path "$TestDrive\sorties2\b.relicbox.age" -Context $a
        $ids = $r.Modules | ForEach-Object { $_.items } | ForEach-Object { $_.id }
        $ids | Should -Contain 'environment:EDITOR'
        $ids | Should -Not -Contain 'environment:X_TOKEN'
        $ids | Should -Not -Contain 'dotfiles:.ssh/cle'
        $ids | Should -Not -Contain 'dotfiles:.gitconfig'
    }
    It 'refuse de sauvegarder sans clé de récupération' {
        { New-RBBackup -Module $modules -Config @{ recipient = $null; include = @(); exclude = @() } -ProfileId $id -Path "$TestDrive\x.age" -Context $a } | Should -Throw '*clé de récupération*'
    }
    It 'préserve le fichier partiel préexistant si une écriture échoue' {
        $folder = New-Item -ItemType Directory "$TestDrive\archives-partielles"
        $target = Join-Path $folder.FullName 'archive.relicbox.age'
        Set-Content -LiteralPath "$target.partiel" -Value 'archive en cours' -NoNewline
        { Write-RBArchive ([ordered]@{ schemaVersion = 1 }) @{} $config.recipient $target } | Should -Throw
        Get-Content -LiteralPath "$target.partiel" -Raw | Should -Be 'archive en cours'
        Get-ChildItem -LiteralPath $folder.FullName | Should -HaveCount 1
    }
    It 'signale un fichier verrouillé sans perdre le reste' {
        $lock = [IO.File]::Open("$ua\.gitconfig", 'Open', 'ReadWrite', 'None')
        try {
            $manifest = InModuleScope RelicBox -Parameters @{ ProfileId = $id; Context = $a } { New-RBManifest $ProfileId $Context }
            $r = Write-RBArchive $manifest ([ordered]@{ '{UserProfile}/.gitconfig' = "$ua\.gitconfig"; '{RoamingAppData}/vlc/vlcrc' = "$ua\AppData\Roaming\vlc\vlcrc" }) $config.recipient "$TestDrive\sorties3\c.age"
        }
        finally { $lock.Dispose() }
        $r.Unreadable | Should -Be '{UserProfile}/.gitconfig'
        $r.Files | Should -Be 1
        (Open-RBArchive "$TestDrive\sorties3\c.age" $key).Manifest.status | Should -Be 'partial'
    }
}

Describe 'Archive abîmée ou mauvaise clé' {
    It 'refuse une autre clé' { { Open-RBArchive $path (New-RBRecoveryKey) } | Should -Throw '*n''ouvre pas*' }
    It 'refuse une archive tronquée' {
        $bytes = [IO.File]::ReadAllBytes($path)
        [IO.File]::WriteAllBytes("$TestDrive\t.age", $bytes[0..($bytes.Length - 40)])
        { Open-RBArchive "$TestDrive\t.age" $key } | Should -Throw
    }
    It 'refuse une archive modifiée' {
        $bytes = [IO.File]::ReadAllBytes($path); $bytes[-100] = $bytes[-100] -bxor 1
        [IO.File]::WriteAllBytes("$TestDrive\m.age", $bytes)
        { Open-RBArchive "$TestDrive\m.age" $key } | Should -Throw
    }
}

Describe 'Restauration sur un autre compte' {
    BeforeAll {
        $b = New-Account 'bob'
        $ub = $b.Roots.UserProfile
        Set-File $b '.gitconfig' 'ancien contenu'
        Set-Reg $b 'Environment' 'Path' 'C:\Deja;C:\Outils' 'ExpandString'
        Set-Reg $b 'Environment' 'EDITOR' 'notepad'
        $context = New-RBRestoreContext $archive $b
        $plan = @(New-RBRestorePlan $archive $modules $context)
        $before = Get-File $b '.gitconfig'
        $undoPath = "$TestDrive\undo\u.relicbox.age"
        $undo = New-RBUndoArchive $plan $context $config.recipient $id $undoPath
        $rows = @(Invoke-RBRestore $plan $archive $key $modules $context)
    }
    It 'simule sans rien modifier' {
        $before | Should -Be 'ancien contenu'
        ($plan | Where-Object Label -EQ '{UserProfile}/.gitconfig').State | Should -Be 'replace'
        ($plan | Where-Object Label -EQ '{UserProfile}/.ssh/cle').State | Should -Be 'create'
    }
    It 'écrit une seule fois un fichier partagé par deux éléments' {
        ($rows | Where-Object Label -Like '*partage.lnk').Result | Should -Be 'done', 'done'
        Get-File $b 'AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Startup\partage.lnk' | Should -Be 'raccourci'
    }
    It 'n''a aucun échec' { $rows | Where-Object Result -EQ 'failed' | Should -BeNullOrEmpty }
    It 'restaure les fichiers à l''identique' {
        foreach ($f in '.gitconfig', '.ssh\cle', 'AppData\Roaming\vlc\vlcrc', 'AppData\Roaming\vlc\été [1].txt', 'AppData\Roaming\vlc\vide', 'AppData\Roaming\Code\User\settings.json', 'AppData\Local\Google\Chrome\User Data\Default\Bookmarks') {
            Get-File $b $f | Should -BeExactly (Get-File $a $f)
        }
        Get-ChildItem $ub -Recurse -Force -Filter '*.relicbox-tmp' | Should -BeNullOrEmpty
    }
    It 'restaure le registre et les variables' {
        Get-Reg $b $theme 'AppsUseLightTheme' | Should -Be 0
        Get-Reg $b 'Environment' 'EDITOR' | Should -Be 'code'
        Get-Reg $b 'Environment' 'X_TOKEN' | Should -Be 'jeton-tres-secret'
    }
    It 'remplace le dossier d''Alice par celui de Bob' { Get-Reg $b $run 'App' | Should -Be "`"$ub\app.exe`" /min" }
    It 'complète le PATH sans le remplacer' { Get-Reg $b 'Environment' 'Path' | Should -Be "C:\Deja;C:\Outils;$ub\bin" }
    It 'dépose à part les favoris du compte Google' {
        "$ub\AppData\Local\Google\Chrome\User Data\Default\AccountBookmarks" | Should -Not -Exist
        "$ub\AppData\Local\RelicBox\a-importer\chrome\Default\AccountBookmarks" | Should -Exist
    }
    It 'est vérifiée par les modules' { Test-RBRestore $archive $modules $context | Where-Object Status -EQ 'missing' | Should -BeNullOrEmpty }
    It 'retrouve l''inventaire d''Alice' {
        $keys = { param($c) $modules | ForEach-Object { $m = $_; (Invoke-RBDetect $m $c).Items | ForEach-Object { "$($m.Id):$($_.Key)" } } }
        $found = & $keys $b
        & $keys $a | Where-Object { $_ -notin $found -and $_ -notlike '*account-bookmarks' } | Should -BeNullOrEmpty
    }
    It 'ne fait plus rien la deuxième fois' {
        New-RBRestorePlan $archive $modules $context | Where-Object State -In 'create', 'replace' | Should -BeNullOrEmpty
    }
    It 's''annule avec la copie prise avant' {
        $opened = Open-RBArchive $undoPath $key
        $c = New-RBRestoreContext $opened $b
        $r = Invoke-RBRestore @(New-RBRestorePlan $opened $modules $c) $opened $key $modules $c
        $r.Result | Should -Not -Contain 'failed'
        Get-File $b '.gitconfig' | Should -Be 'ancien contenu'
        Get-Reg $b 'Environment' 'Path' | Should -Be 'C:\Deja;C:\Outils'
        Get-Reg $b 'Environment' 'EDITOR' | Should -Be 'notepad'
    }
}

Describe 'Garde-fous' {
    BeforeAll {
        $guard = New-Account 'garde'
        $c = New-RBRestoreContext $archive $guard
        $item = @{ id = 'm:x'; name = 'x' }
        function New-Fake([string]$Restore) {
            $null = New-Item -ItemType Directory "$TestDrive\faux\faux" -Force
            $m = Get-Content "$repo/examples/module.json" -Raw | ConvertFrom-Json -AsHashtable
            $m.id = 'faux'; $m.operations = @('file.write'); $m | ConvertTo-Json -Depth 9 | Set-Content "$TestDrive\faux\faux\module.json"
            Set-Content "$TestDrive\faux\faux\module.ps1" "function Detect {}; function Restore { param(`$Context, `$Phase, `$Items, `$Operation) $Restore }"
            Get-RBModule -Path "$TestDrive\faux"
        }
        $saved = [pscustomobject]@{ Files = @{}; Manifest = @{ roots = @{}; modules = @(@{ id = 'faux'; dataVersion = 1; items = @(@{ id = 'faux:x'; name = 'x'; entries = @() }) }) } }
    }
    It 'refuse une opération que le module n''a pas déclarée' {
        $m = New-Fake 'New-RBOperation package.install $Items[0] "x" -Data @{ id = "x" }'
        $p = @(New-RBRestorePlan $saved $m $c)
        $p.Kind | Should -Be 'manual'
        $p.Label | Should -BeLike '*package.install*'
    }
    It 'refuse des données plus récentes que le module' {
        $m = New-Fake ''
        $saved.Manifest.modules[0].dataVersion = 9
        (New-RBRestorePlan $saved $m $c).Label | Should -BeLike '*trop ancien*'
        $saved.Manifest.modules[0].dataVersion = 1
    }
    It 'refuse d''écrire hors de HKCU ou des dossiers du compte' {
        { Set-RBRegistryValue $c @{ key = 'HKLM\Software\x'; name = 'a'; kind = 'String'; data = 'b' } } | Should -Throw
        { Resolve-RBPortablePath '{UserProfile}/../alice/x' $c.Roots } | Should -Throw
    }
    It 'refuse un identifiant de logiciel suspect' { { InModuleScope RelicBox { Install-RBPackage '--override x' } } | Should -Throw '*refusé*' }
    It 'laisse à l''utilisateur ce qui demande des droits administrateur' {
        $c.IsAdmin = $false
        (Invoke-RBRestore @(New-RBOperation module.action $item 'x' -NeedsAdmin) $archive $key $modules $c).Result | Should -Be 'manual'
    }
    It 'continue après un échec' {
        $ops = @(
            New-RBOperation registry.set $item 'mauvais' -Data @{ key = 'HKLM\x'; name = 'a'; kind = 'String'; data = 'b' }
            New-RBOperation registry.set $item 'bon' -Data @{ key = 'HKCU\Test'; name = 'a'; kind = 'String'; data = 'b' }
        )
        (Invoke-RBRestore $ops $archive $key $modules $c).Result | Should -Be 'failed', 'done'
    }
    It 'ne confond pas deux comptes au nom proche' {
        $x = [pscustomobject]@{ SourceRoots = @{ UserProfile = 'C:\Users\al' }; Roots = @{ UserProfile = 'C:\Users\bob' } }
        Convert-RBAccountPath 'C:\Users\alice\a;C:\Users\al\b;C:\Users\AL' $x | Should -Be 'C:\Users\alice\a;C:\Users\bob\b;C:\Users\bob'
    }
}

Describe 'Logiciels et extensions' {
    BeforeAll { $c = New-RBRestoreContext $archive (New-Account 'logiciels') }
    AfterAll { Remove-Item function:global:winget -ErrorAction Ignore }
    It 'n''installe que ce qui manque' {
        Set-Item function:global:winget -Value {
            $global:LASTEXITCODE = 0
            if ($args[0] -eq 'list') { 'Nom      ID         Version Source'; '-----------------------------------'; 'Présent  A.Present  1       winget' }
        }
        $winget = Get-RBModule | Where-Object Id -EQ 'winget'
        $entry = { param($i, $s) @{ id = "winget:$i"; name = $i; entries = @(@{ type = 'data'; value = @{ source = $s; packageId = $i } }) } }
        $data = [pscustomobject]@{ Path = $path; Files = @{}; Manifest = @{ modules = @(@{ id = 'winget'; dataVersion = 1; items = @((& $entry 'A.Present' 'winget'), (& $entry 'B.Absent' 'winget'), (& $entry 'Maison' 'manual')) }) } }
        $p = @(New-RBRestorePlan $data @($winget) $c)
        $p.State | Should -Be 'same', 'create', 'todo'
        $global:installed = $null
        $results = InModuleScope RelicBox -Parameters @{ Plan = $p; Data = $data; Key = $key; Modules = @($winget); Context = $c } {
            Mock Invoke-RBTool { $global:installed = $Arguments; [pscustomobject]@{ ExitCode = 0; Output = ''; Error = '' } }
            Invoke-RBRestore $Plan $Data $Key $Modules $Context
        }
        $results.Result | Sort-Object | Should -Be 'done', 'manual', 'skipped'
        $global:installed | Should -Contain 'B.Absent'
    }
}
