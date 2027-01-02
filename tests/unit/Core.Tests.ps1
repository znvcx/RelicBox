#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5' }

BeforeAll {
    $repo = Split-Path (Split-Path $PSScriptRoot)
    Import-Module (Join-Path $repo 'src/core/RelicBox.psd1') -Force -Global

    function New-TestModule([string]$Name, [string]$Script, [hashtable]$Override = @{}) {
        $folder = New-Item -ItemType Directory (Join-Path $TestDrive "modules/$Name") -Force
        $manifest = Get-Content (Join-Path $repo 'examples/module.json') -Raw | ConvertFrom-Json -AsHashtable
        $manifest.id = $Name; $manifest.minCoreVersion = '0.1.0'
        foreach ($k in $Override.Keys) { $manifest[$k] = $Override[$k] }
        $manifest | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $folder 'module.json')
        Set-Content (Join-Path $folder 'module.ps1') $Script
        Get-RBModule -Path (Join-Path $TestDrive 'modules') | Where-Object Id -EQ $Name
    }
}

Describe 'Schémas' {
    It 'accepte l''exemple <_>' -ForEach 'module', 'inventory', 'manifest' {
        Get-Content "$repo/examples/$_.json" -Raw | Test-Json -SchemaFile "$repo/schemas/$_.schema.json" | Should -BeTrue
    }
    It 'refuse <Label>' -ForEach @(
        @{ Label = 'une opération inconnue'; Schema = 'module'; Change = { $args[0].operations = @('shell.run') } }
        @{ Label = 'un script hors du dossier'; Schema = 'module'; Change = { $args[0].entry = '..\x.ps1' } }
        @{ Label = 'un champ inconnu'; Schema = 'module'; Change = { $args[0].foo = 1 } }
        @{ Label = 'un chemin qui remonte'; Schema = 'inventory'; Change = { $args[0].items[0].path = '{UserProfile}/../autre' } }
        @{ Label = 'un chemin absolu'; Schema = 'inventory'; Change = { $args[0].items[0].path = 'C:/Users/a' } }
        @{ Label = 'l''empreinte d''un secret'; Schema = 'inventory'; Change = { $args[0].items[1].fingerprint = 'sha256:' + 'a' * 64 } }
        @{ Label = 'une clé HKLM'; Schema = 'manifest'; Change = { $args[0].modules[1].items[0].entries[0].key = 'HKLM\Software\x' } }
    ) {
        $data = Get-Content "$repo/examples/$Schema.json" -Raw | ConvertFrom-Json -AsHashtable -DateKind String
        & $Change $data
        Test-Json -Json ($data | ConvertTo-Json -Depth 30) -SchemaFile "$repo/schemas/$Schema.schema.json" -ErrorAction Ignore | Should -BeFalse
    }
}

Describe 'Chemins portables' {
    BeforeAll { $roots = [ordered]@{ UserProfile = 'C:\Users\a'; RoamingAppData = 'C:\Users\a\AppData\Roaming'; Desktop = 'D:\OneDrive\Bureau' } }
    It 'choisit la racine la plus précise' {
        ConvertTo-RBPortablePath 'C:\Users\a\AppData\Roaming\X\y.ini' $roots | Should -Be '{RoamingAppData}/X/y.ini'
    }
    It 'ne confond pas deux comptes au nom proche' {
        { ConvertTo-RBPortablePath 'C:\Users\ab\x' $roots } | Should -Throw
    }
    It 'fait l''aller-retour vers un autre compte' {
        $portable = ConvertTo-RBPortablePath 'D:\OneDrive\Bureau\a.lnk' $roots
        Resolve-RBPortablePath $portable @{ Desktop = 'C:\Users\b\Desktop' } | Should -Be 'C:\Users\b\Desktop\a.lnk'
    }
    It 'refuse <_>' -ForEach '{UserProfile}/../b', '{UserProfile}/x\..\..\b', '{Inconnu}/x', 'C:\x', '{UserProfile}/C:/x' {
        { Resolve-RBPortablePath $_ $roots } | Should -Throw
    }
    It 'refuse une clé de registre hors HKCU <_>' -ForEach 'HKLM\Software\Test', 'HKCU\..\Test', 'HKCU\Software\..\..\Test' {
        { Get-RBRegistryPath @{ Hkcu = 'HKCU:' } $_ } | Should -Throw
    }
}

Describe 'Mesure des dossiers' {
    It 'ignore les caches et les jonctions' {
        $d = New-Item -ItemType Directory "$TestDrive/m/sub" -Force
        $null = New-Item -ItemType Directory "$TestDrive/m/node_modules", "$TestDrive/ailleurs"
        [IO.File]::WriteAllText("$TestDrive/m/sub/a", 'x' * 10)
        [IO.File]::WriteAllText("$TestDrive/m/node_modules/b", 'x' * 1000)
        [IO.File]::WriteAllText("$TestDrive/ailleurs/c", 'x' * 1000)
        $null = New-Item -ItemType Junction "$TestDrive/m/lien" -Target "$TestDrive/ailleurs"
        $stats = Measure-RBDirectory (Join-Path $TestDrive 'm')
        $stats.Bytes | Should -Be 10
        $stats.Files | Should -Be 1
    }
}

Describe 'Secrets' {
    It 'reconnaît le nom <_>' -ForEach 'GITHUB_TOKEN', 'OPENAI_API_KEY', 'DB_PASSWORD', 'AWS_SECRET_ACCESS_KEY', 'MY_KEY' { Test-RBSecretName $_ | Should -BeTrue }
    It 'laisse passer le nom <_>' -ForEach 'Path', 'EDITOR', 'JAVA_HOME', 'KEYBOARD', 'PATHEXT' { Test-RBSecretName $_ | Should -BeFalse }
    It 'masque un secret dans un message' {
        Protect-RBText 'échec sur https://bob:motdepasse@exemple.org/x' | Should -Not -Match 'motdepasse'
        Protect-RBText 'token=abcdef123456' | Should -Not -Match 'abcdef'
        Protect-RBText (New-RBRecoveryKey) | Should -Be '[masqué]'
        Protect-RBText "AGE-SECRET-KEY-1$('Q' * 58)" | Should -Be '[masqué]'
    }
    It 'masque en entier <Label>' -ForEach @(
        @{ Label = 'une valeur entre guillemets avec des espaces'; Text = 'refus : password="abc def ghijkl" pour bob'; Expected = 'refus : [masqué] pour bob' }
        @{ Label = 'une valeur entre apostrophes'; Text = "token = 'abc def' pour bob"; Expected = '[masqué] pour bob' }
        @{ Label = 'une valeur JSON avec un guillemet échappé'; Text = '{"password": "abc\"def ghi","user":"bob"}'; Expected = '{"[masqué],"user":"bob"}' }
        @{ Label = 'une apostrophe doublée'; Text = "secret='ab''cd efghijk' pour bob"; Expected = '[masqué] pour bob' }
        @{ Label = 'une valeur au guillemet jamais refermé'; Text = "password=`"abcdef ghi`r`nsuite"; Expected = "[masqué]`r`nsuite" }
        @{ Label = 'un jeton npm'; Text = "échec avec npm_$('a1B2' * 9) pour bob"; Expected = 'échec avec [masqué] pour bob' }
        @{ Label = 'une clé privée'; Text = "avant -----BEGIN OPENSSH PRIVATE KEY-----`nb3BlbnNzaA`nQUJD`n-----END OPENSSH PRIVATE KEY----- après"; Expected = 'avant [masqué] après' }
        @{ Label = 'une clé privée tronquée'; Text = "avant -----BEGIN PRIVATE KEY-----`nb3BlbnNzaA"; Expected = 'avant [masqué]' }
        @{ Label = 'une clé privée entre guillemets'; Text = "secret=`"-----BEGIN PRIVATE KEY-----`nb3BlbnNzaA`n-----END PRIVATE KEY-----`" après"; Expected = '[masqué]" après' }
        @{ Label = 'un identifiant d''URL qui chevauche une valeur entre apostrophes'; Text = "refus : https://alice:MonSecret42;token='x@example.org/depot"; Expected = 'refus : https[masqué]' }
        @{ Label = 'deux secrets séparés'; Text = 'token=abcdef123456 puis password="abc def" fin'; Expected = '[masqué] puis [masqué] fin' }
    ) {
        Protect-RBText $Text | Should -BeExactly $Expected
        # Un message passe souvent deux fois par l'expurgation : à l'erreur, puis au journal.
        Protect-RBText $Expected | Should -BeExactly $Expected
    }
    It 'laisse intact <_>' -ForEach 'password="" user="bob"', 'Le jeton a expiré : reconnectez-vous.', 'npm_config_registry est absent' {
        Protect-RBText $_ | Should -BeExactly $_
    }
    It 'n''écrit pas dans le journal <Label> cité par un module en échec' -ForEach @(
        @{ Label = 'un mot de passe entre guillemets'; Id = 'bavard'; Message = 'refus : password="abc def ghijkl"'; Secret = 'abc|ghijkl' }
        @{ Label = 'un identifiant d''URL qui chevauche un jeton'; Id = 'bavard-url'; Message = "refus : https://alice:MonSecret42;token='x@example.org/depot"; Secret = 'alice|MonSecret42' }
        @{ Label = 'un champ préfixé par npm_'; Id = 'bavard-npm'; Message = 'refus : npm_mycompanyproductionAuthToken=MonSecret42'; Secret = 'MonSecret42' }
    ) {
        $m = New-TestModule $Id "function Restore { throw '$($Message.Replace("'", "''"))' }"
        $operation = New-RBOperation module.action @{ id = "${Id}:a"; name = 'a' } 'a'
        $operation.Module = $Id
        $previous = InModuleScope RelicBox { $script:LogPath }
        try {
            Set-RBLogPath "$TestDrive/journal-$Id"
            $rows = @(Invoke-RBRestore -Plan @($operation) -Archive @{} -Module @($m) -Context (New-RBContext))
        }
        finally { InModuleScope RelicBox -Parameters @{ Previous = $previous } { param($Previous) $script:LogPath = $Previous } }
        $rows[0].Result | Should -Be 'failed'
        $log = Get-Content "$TestDrive/journal-$Id/*.jsonl" -Raw
        $log | Should -Match 'refus : .*\[masqué\]'
        $log | Should -Not -Match $Secret
    }
    It 'marque sensible un fichier qui contient un secret, sans empreinte et décoché' {
        $file = "$TestDrive/conf.ini"; Set-Content $file 'password = hunter2hunter2'
        $item = New-RBItem -Key a -Name a -Path $file
        $item.Sensitive | Should -BeTrue
        $item.Fingerprint | Should -BeNullOrEmpty
        $item.DefaultSelected | Should -BeFalse
    }
}

Describe 'Modules' {
    It 'charge les modules fournis, tous valides' {
        $all = Get-RBModule
        $all.Count | Should -BeGreaterThan 10
        $all | Where-Object { -not $_.IsValid } | Should -BeNullOrEmpty
    }
    It 'signale un module invalide sans bloquer les autres' {
        (New-TestModule 'mauvais' 'function Detect {}' @{ operations = @('shell.run') }).IsValid | Should -BeFalse
        (New-TestModule 'bon' 'function Detect {}').IsValid | Should -BeTrue
    }
    It 'garde ce qu''un module a trouvé avant son échec, et expurge l''erreur' {
        $m = New-TestModule 'casse' 'function Detect { param($Context) New-RBItem -Key a -Name a; throw "token=abcdef123456" }'
        $run = Invoke-RBDetect $m (New-RBContext)
        $run.Status | Should -Be 'failed'
        $run.Items.Count | Should -Be 1
        "$($run.Messages)" | Should -Not -Match 'abcdef'
    }
    It 'passe en partiel sur un avertissement' {
        $m = New-TestModule 'avert' 'function Detect { param($Context) Write-Warning "attention" }'
        (Invoke-RBDetect $m (New-RBContext)).Status | Should -Be 'partial'
    }
    It 'ne lance pas un module qui exige des droits absents' {
        $m = New-TestModule 'adm' 'function Detect { throw "ne doit pas tourner" }' @{ admin = @{ detect = 'always'; collect = 'always'; restore = 'always' } }
        $context = New-RBContext; $context.IsAdmin = $false
        (Invoke-RBDetect $m $context).Status | Should -Be 'needsAdmin'
    }
    It 'signale une commande manquante' {
        $m = New-TestModule 'cmd' 'function Detect {}' @{ requires = @('commande-inexistante') }
        (Invoke-RBDetect $m (New-RBContext)).Status | Should -Be 'unavailable'
    }
    It 'isole les fonctions des modules' {
        $m = New-TestModule 'iso' 'function Detect { param($Context) }; function Fuite {}'
        $null = Invoke-RBDetect $m (New-RBContext)
        Get-Command Fuite, Detect -ErrorAction Ignore | Should -BeNullOrEmpty
    }
}

Describe 'Inventaire' {
    BeforeAll {
        $roots = [ordered]@{ UserProfile = "$TestDrive\u"; RoamingAppData = "$TestDrive\u\AppData\Roaming"; LocalAppData = "$TestDrive\u\AppData\Local" }
        foreach ($f in 'AppData\Roaming\Connu\a', 'AppData\Roaming\Inconnu\a', 'AppData\Local\Temp\a', '.outil\a') {
            $null = New-Item -ItemType File "$TestDrive\u\$f" -Value 'x' -Force
        }
        $null = New-Item -ItemType Directory "$TestDrive\u\AppData\Roaming\Vide"
        $context = New-RBContext -Roots $roots
        $m = New-TestModule 'inv' 'function Detect { param($Context) New-RBItem -Key c -Name c -Path (Join-Path $Context.Roots.RoamingAppData "Connu\a") }'
        $inventory = New-RBInventory -Module $m -ProfileId ([guid]::NewGuid().ToString()) -Context $context
    }
    It 'classe à part ce que personne ne connaît' {
        $unknown = @($inventory.items | Where-Object { $_.category -eq 'unclassified' })
        $unknown.id | Sort-Object | Should -Be '_unclassified:RoamingAppData/Inconnu', '_unclassified:UserProfile/.outil'
        $unknown.defaultSelected | Should -Not -Contain $true
    }
    It 's''enregistre et se relit' {
        Export-RBInventory $inventory "$TestDrive\sortie\i.json"
        (Import-RBInventory "$TestDrive\sortie\i.json").items.Count | Should -Be $inventory.items.Count
    }
    It 'n''écrit rien si l''inventaire est invalide' {
        { Export-RBInventory @{ schemaVersion = 1 } "$TestDrive\sortie\non.json" } | Should -Throw
        "$TestDrive\sortie\non.json" | Should -Not -Exist
    }
    It 'refuse un inventaire plus récent' {
        Set-Content "$TestDrive\futur.json" '{"schemaVersion":2}'
        { Import-RBInventory "$TestDrive\futur.json" } | Should -Throw '*plus récente*'
    }
}

Describe 'Comparaison' {
    BeforeAll {
        function Inv($Items, $Status = 'ok') { @{ modules = @(@{ id = 'm'; status = $Status }); items = @($Items) } }
        function Item($Key, $Print) { @{ id = "m:$Key"; module = 'm'; name = $Key; state = 'detected'; fingerprint = $Print } }
    }
    It 'trouve ajouts, suppressions et modifications' {
        $r = Compare-RBInventory (Inv (Item a 1), (Item b 1), (Item c 1)) (Inv (Item b 2), (Item c 1), (Item d 1))
        ($r | ForEach-Object { "$($_.Change):$($_.Name)" }) | Should -Be 'modified:b', 'added:d', 'removed:a'
    }
    It 'ne conclut pas à une suppression si le module a échoué' {
        (Compare-RBInventory (Inv (Item a 1)) (Inv @() 'failed')).Change | Should -Be 'unknown'
    }
}

Describe 'Configuration' {
    It 'garde les valeurs de rétention par défaut si une clé est absente ou nulle' {
        $dir = "$TestDrive\config-retention"
        $null = New-Item -ItemType Directory -Path $dir -Force
        @{ retention = @{ daily = 0; weekly = $null } } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $dir 'config.json') -Encoding utf8NoBOM
        $cfg = Get-RBConfig $dir
        $cfg.retention.daily | Should -Be 0
        $cfg.retention.weekly | Should -Be 4
        $cfg.retention.monthly | Should -Be 6
    }

    It 'retourne les valeurs par défaut si config.json est vide' {
        $dir = "$TestDrive\config-vide"
        $null = New-Item -ItemType Directory -Path $dir -Force
        Set-Content -LiteralPath (Join-Path $dir 'config.json') -Value '' -Encoding utf8NoBOM
        $cfg = Get-RBConfig $dir
        $cfg.retention.daily | Should -Be 7
        $cfg.include | Should -BeNullOrEmpty
        $cfg.exclude | Should -BeNullOrEmpty
    }

    It 'applique la priorité exact > motif et exclusion > inclusion pour <Label>' -ForEach @(
        @{ Label = 'défaut vrai sans règle'; Id = 'dotfiles:.gitconfig'; Default = $true; Include = @(); Exclude = @(); Expected = $true }
        @{ Label = 'défaut faux sans règle'; Id = 'dotfiles:.ssh/id'; Default = $false; Include = @(); Exclude = @(); Expected = $false }
        @{ Label = 'inclusion par motif'; Id = 'dotfiles:.ssh/id'; Default = $false; Include = @('dotfiles:.ssh/*'); Exclude = @(); Expected = $true }
        @{ Label = 'exclusion exacte sur inclusion exacte'; Id = 'dotfiles:.gitconfig'; Default = $true; Include = @('dotfiles:.gitconfig'); Exclude = @('dotfiles:.gitconfig'); Expected = $false }
        @{ Label = 'inclusion exacte sur exclusion par motif'; Id = 'dotfiles:.ssh/config'; Default = $false; Include = @('dotfiles:.ssh/config'); Exclude = @('dotfiles:.ssh/*'); Expected = $true }
        @{ Label = 'exclusion par motif sur inclusion par motif'; Id = 'dotfiles:.ssh/id'; Default = $true; Include = @('dotfiles:.ssh/*'); Exclude = @('dotfiles:*'); Expected = $false }
    ) {
        Test-RBSelected -Id $Id -Default $Default -Config @{ include = $Include; exclude = $Exclude } | Should -Be $Expected
    }
}

Describe 'Restauration de fichiers' {
    It 'préserve la cible et le fichier voisin si l''empreinte ne correspond pas' {
        $path = Join-Path $TestDrive 'reglages.ini'
        Set-Content -LiteralPath $path -Value 'réglages existants' -NoNewline
        $neighbor = "$path.relicbox-tmp"
        Set-Content -LiteralPath $neighbor -Value 'autre fichier' -NoNewline
        $expectedHash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash

        InModuleScope RelicBox -Parameters @{ Path = $path; ExpectedHash = $expectedHash } {
            $content = [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes('contenu altéré'))
            try {
                { Write-RBRestoredFile $content $Path $ExpectedHash ([DateTimeOffset]'2026-01-01T00:00:00Z') } |
                    Should -Throw 'Archive endommagée ou incomplète*'
            }
            finally { $content.Dispose() }
        }

        Get-Content -LiteralPath $path -Raw | Should -BeExactly 'réglages existants'
        Get-Content -LiteralPath $neighbor -Raw | Should -BeExactly 'autre fichier'
        @(Get-ChildItem -LiteralPath $TestDrive -Filter '*.relicbox-tmp' -File).FullName | Should -Be $neighbor
    }
}

Describe 'Restauration du registre' {
    It 'rend chaque type de valeur à l''identique après le passage par le manifeste' {
        InModuleScope RelicBox {
            $alice = New-RBContext -Roots ([ordered]@{ UserProfile = 'C:\Users\alice' }) -Hkcu 'TestRegistry:\reg-alice'
            $bob = New-RBContext -Roots ([ordered]@{ UserProfile = 'C:\Users\bob' }) -Hkcu 'TestRegistry:\reg-bob'
            $source = New-Item 'TestRegistry:\reg-alice\Test' -Force
            $values = [ordered]@{
                Binaire      = 'Binary', [byte[]](0, 1, 255)
                BinaireVide  = 'Binary', [byte[]]@()
                Entier       = 'DWord', -1
                Long         = 'QWord', [long]::MaxValue
                Lignes       = 'MultiString', [string[]]('un', 'C:\Users\alice\x')
                LigneSeule   = 'MultiString', [string[]]@('seule')
                Developpable = 'ExpandString', 'C:\Users\alice\bin;%TEMP%'
                Date         = 'String', '2026-01-02T03:04:05Z'
            }
            foreach ($name in $values.Keys) { $null = New-ItemProperty -LiteralPath $source.PSPath -Name $name -PropertyType $values[$name][0] -Value $values[$name][1] }

            $manifest = New-RBManifest ([guid]::NewGuid().ToString()) $alice
            $manifest.modules = @([ordered]@{ id = 'test'; version = '1.0.0'; dataVersion = 1; status = 'ok'
                    items = @([ordered]@{ id = 'test:registre'; name = 'registre'; sensitive = $false; entries = @(New-RBRegistryEntry $alice 'Test') })
                })
            $read = ConvertFrom-RBManifest ($manifest | ConvertTo-Json -Depth 30) 'test'
            $context = New-RBRestoreContext ([pscustomobject]@{ Manifest = $read; Files = @{} }) $bob
            $item = $read.modules[0].items[0]

            $operations = @(Get-RBStandardOperations $context $item)
            $operations.State | Should -Be (@('create') * $values.Count)
            foreach ($operation in $operations) { Set-RBRegistryValue $context $operation.Data }

            $restored = Get-Item -LiteralPath 'TestRegistry:\reg-bob\Test'
            foreach ($name in $values.Keys) {
                $kind, $expected = $values[$name]
                if ($name -in 'Lignes', 'Developpable') { $expected = @($expected) -replace 'alice', 'bob' }
                "$($restored.GetValueKind($name))" | Should -Be $kind -Because $name
                $actual = $restored.GetValue($name, $null, 'DoNotExpandEnvironmentNames')
                ConvertTo-Json @($actual) -Compress | Should -BeExactly (ConvertTo-Json @($expected) -Compress) -Because $name
            }
        # Une seconde simulation ne doit plus rien avoir à écrire.
            @(Get-RBStandardOperations $context $item).State | Should -Be (@('same') * $values.Count)
        }
    }

    It 'enregistre en échec un fichier du plan absent lors de la relecture' {
        InModuleScope RelicBox {
            $ctx = New-RBContext -Roots ([ordered]@{ UserProfile = $TestDrive }) -Hkcu 'TestRegistry:\reg-missing'
            $op = New-RBOperation file.write @{ id = 'dotfiles:absent'; name = 'absent' } 'UserProfile/absent' -State 'create' -Data @{ source = 'files/UserProfile/absent'; target = 'UserProfile/absent'; sha256 = ('0' * 64) }
            $op.Module = 'dotfiles'
            $archive = [pscustomobject]@{ Manifest = @{}; Files = @{} }
            Mock Read-RBSourceStream { }
            $rows = @(Invoke-RBRestore -Plan @($op) -Archive $archive -Identity '' -Module @([pscustomobject]@{ Id = 'dotfiles' }) -Context $ctx)
            $rows | Should -HaveCount 1
            $rows[0].Result | Should -Be 'failed'
            $rows[0].Message | Should -BeLike '*absent*'
        }
    }
}

Describe 'Catalogue de modules' {
    It 'nettoie le dossier temporaire si le téléchargement ou la vérification échoue' {
        $before = @(Get-ChildItem ([IO.Path]::GetTempPath()) -Filter 'relicbox-*' -Directory).FullName
        Mock -ModuleName RelicBox Invoke-WebRequest { Set-Content -LiteralPath $OutFile -Value 'pas-un-zip' }
        { Save-RBCatalogModule @{ url = 'https://example.invalid/m.zip'; sha256 = ('0' * 64) } } | Should -Throw '*empreinte*'
        $after = @(Get-ChildItem ([IO.Path]::GetTempPath()) -Filter 'relicbox-*' -Directory).FullName
        @($after | Where-Object { $_ -notin $before }) | Should -BeNullOrEmpty
    }

    It 'refuse les URL non HTTPS avant tout téléchargement' {
        Mock -ModuleName RelicBox Invoke-WebRequest { throw 'ne doit pas être appelé' }
        { Get-RBCatalog -Url 'http://example.invalid/catalog.json' } | Should -Throw '*HTTPS*'
        { Save-RBCatalogModule @{ url = 'http://example.invalid/m.zip'; sha256 = ('0' * 64) } } | Should -Throw '*HTTPS*'
        { Save-RBCatalogModule @{ url = 'file:///C:/m.zip'; sha256 = ('0' * 64) } } | Should -Throw '*HTTPS*'
        Should -Invoke -ModuleName RelicBox Invoke-WebRequest -Times 0
    }

    It 'refuse une empreinte SHA-256 invalide avant de télécharger le module' {
        Mock -ModuleName RelicBox Invoke-WebRequest { throw 'ne doit pas être appelé' }
        { Save-RBCatalogModule @{ url = 'https://example.invalid/m.zip'; sha256 = 'invalide' } } | Should -Throw '*empreinte*'
        Should -Invoke -ModuleName RelicBox Invoke-WebRequest -Times 0
    }

    It 'refuse un module dont l''identifiant ou la version diffère du catalogue' {
        $src = "$TestDrive\cat-mod"
        $null = New-RBModuleFromTemplate -Id 'autre-id' -Name 'Autre' -Path $src
        $zip = "$TestDrive\cat-mod.zip"
        [IO.Compression.ZipFile]::CreateFromDirectory("$src\autre-id", $zip)
        $hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
        { InModuleScope RelicBox -Parameters @{ Zip = $zip; Hash = $hash; Folder = "$TestDrive\cat-dl1" } {
                Expand-RBCatalogModule $Zip $Hash $Folder -ExpectedId 'attendu' -ExpectedVersion '1.0.0'
            } } | Should -Throw '*identifiant*'
        { InModuleScope RelicBox -Parameters @{ Zip = $zip; Hash = $hash; Folder = "$TestDrive\cat-dl2" } {
                Expand-RBCatalogModule $Zip $Hash $Folder -ExpectedId 'autre-id' -ExpectedVersion '9.9.9'
            } } | Should -Throw '*version*'
    }
}

Describe 'Sauvegarde avec motifs d''inclusion' {
    It 'inclut un nouvel élément correspondant à un motif explicite même si Known est fourni' {
        $modDir = "$TestDrive\motif-mod"
        $null = New-RBModuleFromTemplate -Id 'motif' -Name 'Motif' -Path $modDir
        $targetFile = "$TestDrive\nouveau-secret.txt"
        Set-Content -LiteralPath $targetFile -Value 'ok'
        Set-Content -LiteralPath "$modDir\motif\module.ps1" @"
function Detect { param(`$Context)
    New-RBItem -Key '.ssh/nouveau' -Name 'Nouveau' -DefaultSelected `$true
}
function Collect { param(`$Context, `$Items)
    New-RBCollected -Key '.ssh/nouveau' -Entries @((New-RBPathEntry `$Context '$($targetFile -replace '\\','\\')'))
}
"@
        $mod = @(Get-RBModule -Path $modDir)
        $ctx = New-RBContext -Roots ([ordered]@{ UserProfile = $TestDrive }) -Hkcu 'TestRegistry:\reg-motif'
        $cfg = @{ recipient = (Get-RBRecipient (New-RBRecoveryKey)); include = @('motif:.ssh/*'); exclude = @(); sorted = $false; private = $false }
        $out = Join-Path $TestDrive 'motif.relicbox.age'
        $res = New-RBBackup -Module $mod -Config $cfg -ProfileId ([guid]::NewGuid().ToString()) -Path $out -Known @('motif:ancien') -Context $ctx
        $res.NewItems | Should -BeNullOrEmpty
        $res.Items | Should -Be 1
    }
}

Describe 'Tri automatique' {
    BeforeAll {
        $hkcu = "HKCU:\Software\RelicBoxTests-$([guid]::NewGuid().ToString('N'))"
        $count = New-Item "$hkcu\Software\Microsoft\Windows\CurrentVersion\Explorer\UserAssist\{F4E57C4B-2036-45F0-A9AB-443BCFE33D9F}\Count" -Force
        # Noms décalés de 13 lettres, comme le fait Windows.
        $write = {
            param($Name, $Days)
            $data = [byte[]]::new(72); [BitConverter]::GetBytes([datetime]::Now.AddDays(-$Days).ToFileTime()).CopyTo($data, 60)
            $null = New-ItemProperty -LiteralPath $count.PSPath -Name $Name -Value $data -PropertyType Binary
        }
        & $write 'P:\Ivrhk.yax' 300; & $write 'P:\Erprag.yax' 10; & $write 'P:\Nhgb.yax' 300
        $context = [pscustomobject]@{ Hkcu = $hkcu }
        $item = { param($Id, $Name, $Category = 'software', $Default = $true, $Sensitive = $false, $Size = 0)
            $module = $Id.Split(':')[0]; @{ id = $Id; module = $(if ($module -ne '_unclassified') { $module }); category = $Category; name = $Name; defaultSelected = $Default; sensitive = $Sensitive; sizeBytes = $Size } }
        $items = @(
            & $item 'winget:A.Vieux' 'Vieux 2.1.0 (x64)'; & $item 'winget:A.Recent' 'Recent'; & $item 'winget:A.Auto' 'Auto'; & $item 'winget:A.Muet' 'Muet'
            & $item 'winget:Microsoft.Edge' 'Microsoft Edge'; & $item 'winget:Microsoft.VCRedist' 'VC' -Default $false
            & $item 'winget:manual/Machine/Steam App 12' 'Un jeu'; & $item 'winget:manual/Machine/x' 'Truc Service'; & $item 'winget:manual/Machine/y' 'Studio'
            & $item 'msstore:Microsoft.Paint_8wekyb3d8bbwe' 'Paint'; & $item 'startup:run/Auto' 'Auto' 'system'; & $item 'startup:run/u' 'Machin Update' 'system'
            & $item 'appdata:a' 'Secret' 'appdata' $false $true; & $item 'appdata:b' 'VLC' 'appdata'
            & $item '_unclassified:RoamingAppData/Recent' 'Recent' 'unclassified' $false; & $item '_unclassified:LocalAppData/Recent' 'Recent' 'unclassified' $false $false 200MB
            & $item '_unclassified:RoamingAppData/Oublie' 'Oublie' 'unclassified' $false; & $item '_unclassified:RoamingAppData/Jeton' 'Recent jeton' 'unclassified' $false $true
            foreach ($d in 10, 200) { (& $item "_unclassified:RoamingAppData/Projet$d" "Projet$d" 'unclassified' $false) + @{ details = @{ modified = [datetime]::Now.AddDays(-$d).ToString('yyyy-MM-dd') } } }
        )
        $triage = Get-RBTriage $items $context
    }
    AfterAll { if ($hkcu -like 'HKCU:\Software\RelicBoxTests-*') { Remove-Item $hkcu -Recurse } }
    It 'classe <Id> dans <Group>' -ForEach @(
        @{ Id = 'winget:A.Vieux'; Group = 'software'; Keep = $true }
        @{ Id = 'winget:A.Recent'; Group = 'software'; Keep = $true }
        @{ Id = 'winget:A.Auto'; Group = 'software'; Keep = $true }
        @{ Id = 'winget:A.Muet'; Group = 'software'; Keep = $true }
        @{ Id = 'winget:Microsoft.Edge'; Group = 'skipped'; Keep = $false }
        @{ Id = 'winget:Microsoft.VCRedist'; Group = 'skipped'; Keep = $false }
        @{ Id = 'winget:manual/Machine/Steam App 12'; Group = 'skipped'; Keep = $false }
        @{ Id = 'winget:manual/Machine/x'; Group = 'skipped'; Keep = $false }
        @{ Id = 'winget:manual/Machine/y'; Group = 'software'; Keep = $true }
        @{ Id = 'msstore:Microsoft.Paint_8wekyb3d8bbwe'; Group = 'skipped'; Keep = $false }
        @{ Id = 'startup:run/Auto'; Group = 'windows'; Keep = $true }
        @{ Id = 'startup:run/u'; Group = 'skipped'; Keep = $false }
        @{ Id = 'appdata:a'; Group = 'private'; Keep = $false }
        @{ Id = 'appdata:b'; Group = 'settings'; Keep = $true }
        @{ Id = '_unclassified:RoamingAppData/Recent'; Group = 'settings'; Keep = $true }
        @{ Id = '_unclassified:LocalAppData/Recent'; Group = 'skipped'; Keep = $false }
        @{ Id = '_unclassified:RoamingAppData/Oublie'; Group = 'skipped'; Keep = $false }
        @{ Id = '_unclassified:RoamingAppData/Projet10'; Group = 'settings'; Keep = $true }
        @{ Id = '_unclassified:RoamingAppData/Projet200'; Group = 'skipped'; Keep = $false }
        @{ Id = '_unclassified:RoamingAppData/Jeton'; Group = 'private'; Keep = $false }
    ) {
        $triage[$Id].Group | Should -Be $Group
        $triage[$Id].Keep | Should -Be $Keep
    }
    It 'donne une raison à tout élément laissé de côté' {
        $triage.Values | Where-Object { $_.Group -in 'skipped' -and -not $_.Reason } | Should -BeNullOrEmpty
    }
    It 'repère un secret dans un dossier inconnu' {
        $null = New-Item "$TestDrive\sain\a.json", "$TestDrive\texte\sous\a.json", "$TestDrive\nom\credentials.json" -Force
        Set-Content "$TestDrive\sain\a.json" '{"theme":"dark"}'; Set-Content "$TestDrive\texte\sous\a.json" '{"password":"abcdefgh"}'
        Test-RBSecretFolder "$TestDrive\sain" | Should -BeFalse
        Test-RBSecretFolder "$TestDrive\texte" | Should -BeTrue
        Test-RBSecretFolder "$TestDrive\nom" | Should -BeTrue
    }
    It 'garde la valeur par défaut d''une clé demandée par son nom vide' {
        $key = "$hkcu\Defaut"
        $null = New-Item $key -Force
        $null = New-ItemProperty -LiteralPath $key -Name '(default)' -Value 'Aero'
        $entry = New-RBRegistryEntry ([pscustomobject]@{ Hkcu = $hkcu }) 'Defaut' -Name ''
        $entry.name | Should -Be ''
        $entry.data | Should -Be 'Aero'
    }
    It 'fonctionne sans historique Windows ni élément' {
        (Get-RBTriage @() ([pscustomobject]@{ Hkcu = "$hkcu\absent" })).Count | Should -Be 0
    }
    It 'résout la sélection même si include ou exclude sont absents de la configuration' {
        $m = New-TestModule 'triage-sel' 'function Detect { param($Context) New-RBItem -Key a -Name a -DefaultSelected $true }'
        $res = Resolve-RBSelection -Config @{} -Module $m -ProfileId ([guid]::NewGuid().ToString()) -Context (New-RBContext -Roots @{ UserProfile = "$TestDrive\u"; RoamingAppData = "$TestDrive\r"; LocalAppData = "$TestDrive\l" })
        $res.include | Should -Contain 'triage-sel:a'
        $res.exclude | Should -BeNullOrEmpty
    }
}

Describe 'Disques' {
    It 'range les endroits du plus sûr au moins sûr' {
        InModuleScope RelicBox {
            Mock Get-RBLocalDrive {
                foreach ($d in @("$env:SystemDrive\", 'Fixed', 900GB), @('Q:\', 'Fixed', 100GB), @('R:\', 'Fixed', 500GB), @('U:\', 'Removable', 30GB), @('V:\', 'Removable', 1GB)) {
                    [pscustomobject]@{ Name = $d[0]; DriveType = $d[1]; AvailableFreeSpace = [long]$d[2]; VolumeLabel = '' }
                }
            }
            Mock Get-Partition { foreach ($p in @($env:SystemDrive[0], 0), @('Q', 0), @('R', 1)) { [pscustomobject]@{ DriveLetter = $p[0]; DiskNumber = $p[1] } } }
            $places = @(Get-RBPlace)
            $places.Kind | Should -Be 'removable', 'otherDisk', 'sameDisk', 'system'
            $places[1].Path | Should -Be 'R:\RelicBox'
            $places[3].Path | Should -Be "$env:SystemDrive\Sauvegardes"
        }
    }
    It 'retrouve une sauvegarde dans les emplacements habituels' {
        $null = New-Item "$TestDrive\disque\RelicBox\RelicBox-depot\config" -ItemType File -Force
        Find-RBBackupFolder -Folder "$TestDrive\rien" -Drive "$TestDrive\disque" | Should -Be "$TestDrive\disque\RelicBox"
        Find-RBBackupFolder -Folder "$TestDrive\rien" -Drive @() | Should -BeNullOrEmpty
    }
}

Describe 'Schémas config/state et workflows partagés' {
    It 'valide config.schema.json et state.schema.json' {
        '{"recipient":null,"destination":"E:\\RelicBox","retention":{"daily":7,"weekly":4,"monthly":6},"include":[],"exclude":[],"sorted":true,"private":false}' |
            Test-Json -SchemaFile "$repo/schemas/config.schema.json" | Should -BeTrue
        '{"known":["dotfiles:.gitconfig"],"lastBackup":"2026-12-29T10:00:00Z","lastBackupLocation":"E:\\RelicBox","lastStatus":"partial","lastProblems":["mod : erreur"],"lastMaintenance":null,"lastError":null}' |
            Test-Json -SchemaFile "$repo/schemas/state.schema.json" | Should -BeTrue
        '{"inconnu":1}' | Test-Json -SchemaFile "$repo/schemas/config.schema.json" -ErrorAction Ignore | Should -BeFalse
        '{"inconnu":1}' | Test-Json -SchemaFile "$repo/schemas/state.schema.json" -ErrorAction Ignore | Should -BeFalse
    }

    It 'normalise les identifiants de modules et formate les tailles' {
        ConvertTo-RBModuleId 'Mon Appli — Édition 2!' | Should -Be 'mon-appli-edition-2'
        Format-RBSize 0 | Should -Be ''
        Format-RBSize 1024 | Should -Be '1 Ko'
    }

    It 'applique excludes par entrée dans New-RBBackup' {
        $src = New-Item -ItemType Directory "$TestDrive\entry-excl" -Force
        Set-Content "$src\garde.txt" 'ok'
        Set-Content "$src\ignore.log" 'skip'
        $ctx = New-RBContext -Roots @{ UserProfile = $src.FullName }
        $m = New-TestModule 'excl-mod' @'
function Detect { param($Context) New-RBItem -Key cfg -Name 'Cfg' -Path $Context.Roots.UserProfile -DefaultSelected $true }
function Collect {
    param($Context, $Items)
    $entry = New-RBPathEntry $Context $Context.Roots.UserProfile
    $entry.excludes = @('*.log')
    New-RBCollected -Key cfg -Entries @($entry)
}
'@
        $key = New-RBRecoveryKey
        $recipient = Get-RBRecipient $key
        $archivePath = "$TestDrive\excl.relicbox.age"
        $null = New-RBBackup -Module @($m) -Config @{ recipient = $recipient; include = @(); exclude = @() } -ProfileId ([guid]::NewGuid().ToString()) -Path $archivePath -Context $ctx
        $opened = Open-RBArchive $archivePath $key
        $opened.Files.Keys | Should -Contain 'files/UserProfile/garde.txt'
        $opened.Files.Keys | Should -Not -Contain 'files/UserProfile/ignore.log'
    }
}

Describe 'Google Drive (Connect-RBDrive)' {
    It 'lève drive.encryptionFailed si rclone config touch échoue' {
        $dir = "$TestDrive\drive-touch-fail"
        InModuleScope RelicBox -Parameters @{ Dir = $dir } {
            Mock Invoke-RBTool { [pscustomobject]@{ ExitCode = 1; Output = ''; Error = 'erreur touch' } }
            { Connect-RBDrive $Dir } | Should -Throw "*n'a pas pu être chiffrée*"
            Test-Path -LiteralPath (Join-Path $Dir 'rclone.conf') | Should -BeFalse
        }
    }

    It 'nettoie rclone.conf et l''identifiant si rclone config create échoue' {
        $dir = "$TestDrive\drive-create-fail"
        $prev = [RelicBox.Credentials]::Read('RelicBox:rclone')
        try {
            InModuleScope RelicBox -Parameters @{ Dir = $dir } {
                Mock Invoke-RBTool {
                    param($Tool, $Arguments, $Environment)
                    if ($Arguments -contains 'touch') {
                        Set-Content -LiteralPath $Environment.RCLONE_CONFIG -Value '' -Encoding utf8NoBOM
                        return [pscustomobject]@{ ExitCode = 0; Output = ''; Error = '' }
                    }
                    if ($Arguments -contains 'encryption') {
                        Set-Content -LiteralPath $Environment.RCLONE_CONFIG -Value 'RCLONE_ENCRYPT_V0:' -Encoding utf8NoBOM
                        return [pscustomobject]@{ ExitCode = 0; Output = ''; Error = '' }
                    }
                    [pscustomobject]@{ ExitCode = 1; Output = ''; Error = 'autorisation refusée' }
                }
                { Connect-RBDrive $Dir } | Should -Throw '*autorisation refusée*'
                Test-Path -LiteralPath (Join-Path $Dir 'rclone.conf') | Should -BeFalse
                [RelicBox.Credentials]::Read('RelicBox:rclone') | Should -BeNullOrEmpty
            }
        }
        finally {
            if ($prev) { [RelicBox.Credentials]::Write('RelicBox:rclone', $prev) }
        }
    }

    It 'préserve la configuration et l''identifiant précédents si une reconnexion échoue' {
        $dir = New-Item -ItemType Directory "$TestDrive\drive-reconnect-fail" -Force
        $conf = Join-Path $dir 'rclone.conf'
        Set-Content -LiteralPath $conf -Value 'ANCIENNE_CONFIG_CHIFFREE' -Encoding utf8NoBOM
        $prev = [RelicBox.Credentials]::Read('RelicBox:rclone')
        [RelicBox.Credentials]::Write('RelicBox:rclone', 'ancien-mot-de-passe')
        try {
            InModuleScope RelicBox -Parameters @{ Dir = $dir.FullName } {
                Mock Invoke-RBTool {
                    param($Tool, $Arguments, $Environment)
                    if ($Arguments -contains 'touch') {
                        Set-Content -LiteralPath $Environment.RCLONE_CONFIG -Value '' -Encoding utf8NoBOM
                        return [pscustomobject]@{ ExitCode = 0; Output = ''; Error = '' }
                    }
                    if ($Arguments -contains 'encryption') {
                        Set-Content -LiteralPath $Environment.RCLONE_CONFIG -Value 'RCLONE_ENCRYPT_V0:' -Encoding utf8NoBOM
                        return [pscustomobject]@{ ExitCode = 0; Output = ''; Error = '' }
                    }
                    [pscustomobject]@{ ExitCode = 1; Output = ''; Error = 'échec réseau' }
                }
                { Connect-RBDrive $Dir } | Should -Throw '*échec réseau*'
                (Get-Content -LiteralPath (Join-Path $Dir 'rclone.conf') -Raw).Trim() | Should -Be 'ANCIENNE_CONFIG_CHIFFREE'
                [RelicBox.Credentials]::Read('RelicBox:rclone') | Should -Be 'ancien-mot-de-passe'
            }
        }
        finally {
            if ($prev) { [RelicBox.Credentials]::Write('RelicBox:rclone', $prev) }
            else { [RelicBox.Credentials]::Delete('RelicBox:rclone') }
        }
    }

    It 'remet l''ancienne configuration si la nouvelle ne peut pas être mise en place' {
        $dir = New-Item -ItemType Directory "$TestDrive\drive-move-fail" -Force
        Set-Content -LiteralPath (Join-Path $dir 'rclone.conf') -Value 'ANCIENNE_CONFIG_CHIFFREE' -Encoding utf8NoBOM
        InModuleScope RelicBox -Parameters @{ Dir = $dir.FullName } {
            Mock Invoke-RBTool {
                param($Tool, $Arguments, $Environment)
                if ($Arguments -contains 'touch' -or $Arguments -contains 'encryption') {
                    Set-Content -LiteralPath $Environment.RCLONE_CONFIG -Value 'RCLONE_ENCRYPT_V0:' -Encoding utf8NoBOM
                }
                [pscustomobject]@{ ExitCode = 0; Output = ''; Error = '' }
            }
            Mock Move-Item {
                if ($LiteralPath -like '*.new.*') { throw 'fichier verrouillé' }
                [IO.File]::Move($LiteralPath, $Destination, $true)
            }
            { Connect-RBDrive $Dir } | Should -Throw '*fichier verrouillé*'
            (Get-Content -LiteralPath (Join-Path $Dir 'rclone.conf') -Raw).Trim() | Should -Be 'ANCIENNE_CONFIG_CHIFFREE'
            @(Get-ChildItem -LiteralPath $Dir).Name | Should -Be 'rclone.conf'
        }
    }
}

Describe 'Correctifs issues #16-#29' {
    It 'Enumerate ignore les caches et les jonctions sans trier' {
        $d = New-Item -ItemType Directory "$TestDrive\enum\sub" -Force
        $null = New-Item -ItemType Directory "$TestDrive\enum\node_modules", "$TestDrive\enum-ailleurs"
        [IO.File]::WriteAllText("$TestDrive\enum\sub\a.txt", 'ok')
        [IO.File]::WriteAllText("$TestDrive\enum\node_modules\b.txt", 'skip')
        [IO.File]::WriteAllText("$TestDrive\enum-ailleurs\c.txt", 'skip')
        $null = New-Item -ItemType Junction "$TestDrive\enum\lien" -Target "$TestDrive\enum-ailleurs"
        $found = @([RelicBox.Disk]::Enumerate("$TestDrive\enum", [string[]]@('node_modules')))
        $found.Count | Should -Be 1
        $found[0] | Should -Match 'a\.txt$'
    }

    It 'New-RBBackup refuse de publier un manifeste vide' {
        $src = New-Item -ItemType Directory "$TestDrive\empty-backup" -Force
        $ctx = New-RBContext -Roots @{ UserProfile = $src.FullName }
        $m = New-TestModule 'vide-mod' 'function Detect { param($Context) }; function Collect { param($Context, $Items) }'
        $key = New-RBRecoveryKey
        $archivePath = "$TestDrive\vide.relicbox.age"
        { New-RBBackup -Module @($m) -Config @{ recipient = (Get-RBRecipient $key); include = @(); exclude = @() } -ProfileId ([guid]::NewGuid().ToString()) -Path $archivePath -Context $ctx } |
            Should -Throw '*Cochez au moins un élément*'
        Test-Path -LiteralPath $archivePath | Should -BeFalse
    }

    It 'une sauvegarde triée ne détecte chaque module qu''une fois' {
        $root = New-Item -ItemType Directory "$TestDrive\une-fois" -Force
        $ctx = New-RBContext -Roots @{ UserProfile = $root.FullName; RoamingAppData = "$root\r"; LocalAppData = "$root\l" }
        $trace = "$TestDrive\une-fois-trace.txt"
        $m = New-TestModule 'une-fois' @"
function Detect { param(`$Context) Add-Content '$trace' 'x'; New-RBItem -Key a -Name a }
function Collect { param(`$Context, `$Items) New-RBCollected a @(New-RBDataEntry 'v') }
"@
        $data = "$TestDrive\une-fois-data"
        Save-RBConfig $data @{ recipient = (Get-RBRecipient (New-RBRecoveryKey)); sorted = $true }
        $result = Invoke-RBArchiveBackup -DataPath $data -Module @($m) -Path "$TestDrive\une-fois.relicbox.age" -Context $ctx
        $result.Items | Should -Be 1
        @(Get-Content $trace).Count | Should -Be 1
    }

    It 'Connect-RBRepository propage un dépôt verrouillé au lieu de recréer un mot de passe' {
        $loc = Join-Path $TestDrive 'repo-locked'
        $data = Join-Path $TestDrive 'data-locked'
        $key = New-RBRecoveryKey
        $credName = InModuleScope RelicBox -Parameters @{ Loc = $loc } { Get-RBCredentialName $Loc }
        $prev = [RelicBox.Credentials]::Read($credName)
        [RelicBox.Credentials]::Write($credName, 'stored-pass')
        try {
            InModuleScope RelicBox -Parameters @{ Loc = $loc; Key = $key; Data = $data } {
                Mock Invoke-RBRestic {
                    param($Repository, $Arguments, $InputText, $Password, $Accept)
                    if ($Password -eq 'stored-pass') { throw (Get-RBText 'repo.failed' (Get-RBText 'repo.locked')) }
                    if ($Arguments -contains 'add') { throw 'ne doit pas ajouter de mot de passe' }
                    [pscustomobject]@{ ExitCode = 0; Output = ''; Error = '' }
                }
                { Connect-RBRepository $Loc $Key $Data } | Should -Throw '*déjà utilisée*'
            }
        }
        finally {
            if ($prev) { [RelicBox.Credentials]::Write($credName, $prev) }
            else { [RelicBox.Credentials]::Delete($credName) }
        }
    }

    It 'Connect-RBRepository se rattache avec la clé de récupération après une création interrompue' {
        $loc = Join-Path $TestDrive 'repo-interrompu'
        $data = Join-Path $TestDrive 'data-interrompu'
        $key = New-RBRecoveryKey
        $credName = InModuleScope RelicBox -Parameters @{ Loc = $loc } { Get-RBCredentialName $Loc }
        try {
            InModuleScope RelicBox -Parameters @{ Loc = $loc; Key = $key; Data = $data } {
                $script:fake = @{ Passwords = @(); Interrupt = $true }
                Mock Invoke-RBRestic {
                    param($Repository, $Arguments, $InputText, $Password, $Accept)
                    $used = if ($Password) { $Password } else { $Repository.Password }
                    if ($Arguments[0] -eq 'init') { $script:fake.Passwords = @($used) }
                    elseif (-not $script:fake.Passwords) { return [pscustomobject]@{ ExitCode = 10; Output = ''; Error = '' } }
                    elseif ($used -notin $script:fake.Passwords) { throw (Get-RBText 'archive.wrongKey') }
                    elseif ($Arguments -contains 'add') {
                        if ($script:fake.Interrupt) { throw 'coupure' }
                        $script:fake.Passwords += $InputText.Trim()
                    }
                    [pscustomobject]@{ ExitCode = 0; Output = ''; Error = '' }
                }
                { Connect-RBRepository $Loc $Key $Data } | Should -Throw '*coupure*'
                $script:fake.Interrupt = $false
                $repository = Connect-RBRepository $Loc $Key $Data
                $script:fake.Passwords | Should -Be @($Key, $repository.Password)
            }
        }
        finally { [RelicBox.Credentials]::Delete($credName) }
    }

    It 'Save-RBRestoreReport consigne le destinataire de la copie d''annulation sans clé secrète' {
        $dir = Join-Path $TestDrive 'report-undo'
        $key = New-RBRecoveryKey
        $recipient = Get-RBRecipient $key
        $report = Save-RBRestoreReport -DataPath $dir -Stamp '2026-12-30_120000' -ArchivePath 'depot' -Rows @() -UndoPath "$dir\undo.relicbox.age" -UndoRecipient $recipient
        $report.Text | Should -Match ([regex]::Escape($recipient))
        $report.Text | Should -Not -Match 'AGE-SECRET-KEY-'
        $json = Get-Content -LiteralPath $report.JsonPath -Raw | ConvertFrom-Json
        $json.undoRecipient | Should -Be $recipient
    }
}

Describe 'Correctifs issues #30-#32' {
    It 'refuse une configuration invalide comme private="false"' {
        $dir = Join-Path $TestDrive 'config-invalide'
        $null = New-Item -ItemType Directory -Path $dir -Force
        Set-Content -LiteralPath (Join-Path $dir 'config.json') -Value '{"private":"false"}' -Encoding utf8NoBOM
        { Get-RBConfig $dir } | Should -Throw
    }

    It 'écrit les fichiers JSON de façon atomique et préserve le premier profile.json' {
        $dir = Join-Path $TestDrive 'atomic-json'
        $null = New-Item -ItemType Directory -Path $dir -Force
        $target = Join-Path $dir 'config.json'
        Save-RBConfig $dir @{ recipient = $null; destination = 'E:\RelicBox'; include = @(); exclude = @(); sorted = $true; private = $false }
        (Get-RBConfig $dir).sorted | Should -BeTrue
        @(Get-ChildItem -LiteralPath $dir -Force -Filter '*.tmp') | Should -BeNullOrEmpty

        $first = Get-RBProfileId $dir
        $second = Get-RBProfileId $dir
        $second | Should -Be $first

        InModuleScope RelicBox -Parameters @{ Path = (Join-Path $dir 'profile.json'); Expected = $first } {
            (Write-RBTextFileAtomic -Path $Path -Content '{"profileId":"autre"}' -NoOverwrite) | Should -BeFalse
            (Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json).profileId | Should -Be $Expected
        }

        @(Get-ChildItem -LiteralPath $dir -Force -Filter '*.tmp') | Should -BeNullOrEmpty
    }

    It 'montre et couvre par l''empreinte les fichiers cachés d''un module' {
        $src = New-RBModuleFromTemplate -Id 'cache' -Name 'Caché' -Path (Join-Path $TestDrive 'modules-caches')
        $before = (Get-RBModulePreview $src).Hash
        $file = Join-Path $src 'cache.ps1'
        Set-Content -LiteralPath $file -Value '# code-cache' -Encoding utf8NoBOM
        (Get-Item -LiteralPath $file).Attributes = 'Hidden'

        $preview = Get-RBModulePreview $src
        $preview.Code | Should -Match 'code-cache'
        $preview.Hash | Should -Not -Be $before
    }

    It 'signale dans l''aperçu chaque fichier installé, même d''un autre type' {
        $src = New-RBModuleFromTemplate -Id 'annexes' -Name 'Annexes' -Path (Join-Path $TestDrive 'modules-annexes')
        $null = New-Item -ItemType Directory -Path (Join-Path $src 'lib')
        Set-Content -LiteralPath (Join-Path $src 'lib\outil.psd1') -Value '# code-psd1' -Encoding utf8NoBOM
        Set-Content -LiteralPath (Join-Path $src 'lib\outil.dll') -Value 'contenu-binaire' -Encoding utf8NoBOM

        $code = (Get-RBModulePreview $src).Code
        $code | Should -Match 'code-psd1'
        $code | Should -Match ([regex]::Escape('### lib\outil.dll'))
        $code | Should -Not -Match 'contenu-binaire'
    }

    It 'préserve la version installée d''un module si la mise à jour échoue pendant la copie' {
        $dest = Join-Path $TestDrive 'modules-installes'
        $src = New-RBModuleFromTemplate -Id 'mon-test' -Name 'Mon Test' -Path (Join-Path $TestDrive 'modules-src')
        $v1 = Get-RBModulePreview $src
        Install-RBModule $src $v1.Hash $dest | Should -Be 'mon-test'

        Set-Content -LiteralPath (Join-Path $src 'module.ps1') -Value '# v2' -Encoding utf8NoBOM
        $v2 = Get-RBModulePreview $src
        InModuleScope RelicBox -Parameters @{ Src = $src; Hash = $v2.Hash; Dest = $dest } {
            Mock Copy-Item {
                param($LiteralPath, $Destination, $Recurse, $ErrorAction)
                $null = New-Item -ItemType Directory -Path $Destination -Force
                Set-Content -LiteralPath (Join-Path $Destination 'module.ps1') -Value '# partiel' -Encoding utf8NoBOM
                throw 'copie interrompue'
            }
            { Install-RBModule $Src $Hash $Dest } | Should -Throw '*copie interrompue*'
        }

        (Get-RBModulePreview (Join-Path $dest 'mon-test')).Hash | Should -Be $v1.Hash
        @(Get-ChildItem -LiteralPath $dest -Force -Directory).Name | Should -Be 'mon-test'
    }
}
