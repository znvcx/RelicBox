#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5' }
# Dépôt restic dans TestDrive. Les identifiants de test sont retirés du Gestionnaire d'identifiants à la fin.

BeforeAll { . (Join-Path $PSScriptRoot 'DepotCommun.ps1') }
AfterAll { if ($location) { [RelicBox.Credentials]::Delete((InModuleScope RelicBox -Parameters @{ Loc = $location } { Get-RBCredentialName $Loc })) } }

Describe 'Sauvegardes suivantes' {
    It 'n''ajoute que ce qui change' {
        Set-File $a '.gitconfig' 'version 2'
        $second = Invoke-RBRepositoryBackup -DataPath (Get-Data 'alice') -Context $a -Module $modules
        $second.Added | Should -BeLessThan $first.Bytes
        $second.Files | Should -Be $first.Files
    }
    It 'n''ajoute pas en silence un élément nouveau' {
        Set-File $a '.bashrc' 'alias x=y'
        $auto = Invoke-RBRepositoryBackup -DataPath (Get-Data 'alice') -Context $a -Module $modules -Automatic
        $auto.NewItems | Should -Be 'dotfiles:.bashrc'
        @($auto.Modules | ForEach-Object { $_.items } | ForEach-Object { $_.id }) | Should -Not -Contain 'dotfiles:.bashrc'
    }
    It 'suit le tri une fois validé : ajoute l''utile, laisse l''inutile, respecte les choix' {
        $data = Get-Data 'alice'
        Set-File $a '.npmrc' '//x/:_authToken=abcdefghijk'
        Set-File $a 'AppData\Roaming\Projet\notes' 'x'
        Set-File $a 'AppData\Roaming\Vieux\reste' 'x'
        (Get-Item (Join-Path $a.Roots.RoamingAppData 'Vieux\reste')).LastWriteTime = [datetime]::Now.AddDays(-400)
        $saved = Get-RBConfig $data
        $save = { param($Change) $c = Get-RBConfig $data; $c.sorted = $true; foreach ($k in $Change.Keys) { $c[$k] = $Change[$k] }; Save-RBConfig $data $c
            $r = Invoke-RBRepositoryBackup -DataPath $data -Context $a -Module $modules -Automatic
            [pscustomobject]@{ New = $r.NewItems; Ids = @($r.Modules | ForEach-Object { $_.items } | ForEach-Object { $_.id }) } }
        $r = & $save @{ exclude = @('dotfiles:.gitconfig') }
        $r.New | Should -Be 'dotfiles:.bashrc'
        $r.Ids | Should -Contain 'dotfiles:.bashrc'
        $r.Ids | Should -Contain '_unclassified:RoamingAppData/Projet'
        $r.Ids | Should -Not -Contain '_unclassified:RoamingAppData/Vieux'
        $r.Ids | Should -Not -Contain 'dotfiles:.npmrc'
        $r.Ids | Should -Not -Contain 'dotfiles:.gitconfig'
        $r = & $save @{ private = $true }
        $r.Ids | Should -Contain 'dotfiles:.npmrc'
        (Get-RBConfig $data).include | Should -BeNullOrEmpty
        Save-RBConfig $data $saved
        Remove-Item -Recurse (Join-Path $a.Roots.UserProfile '.npmrc'), (Join-Path $a.Roots.UserProfile '.bashrc'), (Join-Path $a.Roots.RoamingAppData 'Projet'), (Join-Path $a.Roots.RoamingAppData 'Vieux')
        $null = Invoke-RBRepositoryBackup -DataPath $data -Context $a -Module $modules
    }
    It 'applique la rétention sans laisser d''orphelin, et le dépôt reste sain' {
        # Trois sauvegardes le même jour : restic garde la dernière, et la plus ancienne tant que les quotas ne sont pas pleins.
        $kept = @(Get-RBSnapshot $depot)
        $kept | Should -HaveCount 2
        $all = @(InModuleScope RelicBox -Parameters @{ Depot = $depot } { (Invoke-RBRestic $Depot 'snapshots', '--json').Output | ConvertFrom-Json })
        @($all | Where-Object { $_.tags -contains 'kind:files' } | ForEach-Object id | Sort-Object) | Should -Be @($kept.Files | Sort-Object)
        { InModuleScope RelicBox -Parameters @{ Depot = $depot; Profile = (Get-RBProfileId (Get-Data 'alice')) } { Invoke-RBMaintenance $Depot $Profile @{ daily = 7; weekly = 4; monthly = 6 } -Full } } | Should -Not -Throw
        (Open-RBSnapshot $depot (Get-RBSnapshot $depot)[0].Id).Files.Count | Should -Be $first.Files
    }
    It 'ne touche pas aux sauvegardes d''un autre compte' {
        $bob = New-Account 'bob'
        Set-Content (Join-Path $bob.Roots.UserProfile '.gitconfig') 'bob'
        Save-RBConfig (Get-Data 'bob') @{ recipient = Get-RBRecipient $key; destination = $location; include = @(); exclude = @() }
        $null = Invoke-RBRepositoryBackup -DataPath (Get-Data 'bob') -Context $bob -Module $modules
        @(Get-RBSnapshot $depot) | Should -HaveCount 3
    }
}
