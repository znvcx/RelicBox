#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5' }
# Dépôt restic dans TestDrive. Les identifiants de test sont retirés du Gestionnaire d'identifiants à la fin.

BeforeAll { . (Join-Path $PSScriptRoot 'DepotCommun.ps1') }
AfterAll { if ($location) { [RelicBox.Credentials]::Delete((InModuleScope RelicBox -Parameters @{ Loc = $location } { Get-RBCredentialName $Loc })) } }

Describe 'Dépôt' {
    It 'sauvegarde et liste' {
        $first.Status | Should -Be 'complete'
        $snapshots | Should -HaveCount 1
        $snapshots[0].Machine | Should -Be ([Environment]::MachineName)
    }
    It 's''ouvre avec la clé de récupération seule' {
        @(Get-RBSnapshot (New-RBRepository $location 'x' -Password $key)) | Should -HaveCount 1
    }
    It 'refuse une autre clé' { { Connect-RBRepository $location (New-RBRecoveryKey) 'x' } | Should -Throw '*n''ouvre pas*' }
    It 'ne contient aucun texte lisible' { Get-ChildItem $location -Recurse -File | Get-Content -Raw | Should -Not -Match 'gitconfig|alice' }
    It 'se rattache sans recréer de mot de passe' {
        (Connect-RBRepository $location $key (Get-Data 'alice')).Password | Should -Be $depot.Password
    }
    It 'signale un support débranché au lieu d''en créer un autre' {
        $absent = New-RBRepository "$TestDrive\debranche\RelicBox-depot" 'x' -Password 'x'
        { Invoke-RBRepositoryBackup -DataPath (Get-Data 'alice') -Context $a -Module $modules -Repository $absent } | Should -Throw '*introuvable*'
        "$TestDrive\debranche" | Should -Not -Exist
    }
    It 'refuse deux sauvegardes en même temps' {
        $lock = [IO.File]::Open("$(Get-Data 'alice')\backup.lock", 'OpenOrCreate', 'ReadWrite', 'None')
        try { { Invoke-RBRepositoryBackup -DataPath (Get-Data 'alice') -Context $a -Module $modules } | Should -Throw '*en cours*' } finally { $lock.Dispose() }
    }
}

Describe 'Restauration depuis le dépôt vers un autre compte' {
    BeforeAll {
        $b = New-Account 'bob'
        $opened = Open-RBSnapshot (New-RBRepository $location 'x' -Password $key) $snapshots[0].Id
        $context = New-RBRestoreContext $opened $b
        $rows = @(Invoke-RBRestore @(New-RBRestorePlan $opened $modules $context) $opened $key $modules $context)
    }
    It 'rend tout à l''identique' {
        $rows.Result | Should -Not -Contain 'failed'
        foreach ($f in '.gitconfig', 'AppData\Roaming\vlc\été [1].txt', 'AppData\Roaming\vlc\vide', 'AppData\Roaming\vlc\gros') {
            (Get-FileHash -LiteralPath (Join-Path $b.Roots.UserProfile $f)).Hash | Should -Be (Get-FileHash -LiteralPath (Join-Path $a.Roots.UserProfile $f)).Hash
        }
        (Get-Item 'TestRegistry:\bob\Environment').GetValue('EDITOR') | Should -Be 'code'
    }
    It 'ne fait plus rien la deuxième fois' { New-RBRestorePlan $opened $modules $context | Where-Object State -In 'create', 'replace' | Should -BeNullOrEmpty }
}
