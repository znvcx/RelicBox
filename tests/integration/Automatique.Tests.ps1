#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5' }
# Dépôt restic dans TestDrive. Les identifiants de test sont retirés du Gestionnaire d'identifiants à la fin.

BeforeAll { . (Join-Path $PSScriptRoot 'DepotCommun.ps1') }
AfterAll { if ($location) { [RelicBox.Credentials]::Delete((InModuleScope RelicBox -Parameters @{ Loc = $location } { Get-RBCredentialName $Loc })) } }

Describe 'Sauvegarde automatique' {
    It 'ne recommence pas dans l''heure' { Invoke-RBAutomatic (Get-Data 'alice') @{ Context = $a; Module = $modules } | Should -BeNullOrEmpty }
    It 'rend compte d''un échec sans planter' {
        $r = Invoke-RBAutomatic (Get-Data 'personne') @{ Context = $a; Module = $modules }
        $r.Failure | Should -BeTrue
        (Get-RBState (Get-Data 'personne')).lastError | Should -Not -BeNullOrEmpty
    }
    It 'prépare une tâche sans élévation, sans l''enregistrer' {
        $d = InModuleScope RelicBox { New-RBScheduleDefinition -Time '12:00' -AtLogOn }
        $d.Trigger | Should -HaveCount 2
        "$($d.Principal.RunLevel)" | Should -Be 'Limited'
        $d.Action.Arguments | Should -BeLike '*relicbox.ps1" automatique'
    }
}

Describe 'Modules ajoutés' {
    It 'crée un module valide depuis le modèle, l''installe et le retire' {
        $new = New-RBModuleFromTemplate -Id 'mon-appli' -Name 'Mon "appli"' -Path "$TestDrive\atelier"
        $preview = Get-RBModulePreview $new
        $preview.Code | Should -Match 'function Detect'
        Install-RBModule $new $preview.Hash "$TestDrive\installes" | Should -Be 'mon-appli'
        $m = Get-RBModule -Path "$TestDrive\installes"
        $m.IsValid | Should -BeTrue
        $m.IsBuiltIn | Should -BeFalse
        (Invoke-RBDetect $m $a).Status | Should -Be 'ok'
        Uninstall-RBModule 'mon-appli' "$TestDrive\installes"
        Get-RBModule -Path "$TestDrive\installes" | Should -BeNullOrEmpty
    }
    It 'refuse un module modifié après affichage' {
        $new = New-RBModuleFromTemplate -Id 'change' -Name 'x' -Path "$TestDrive\atelier"
        $hash = (Get-RBModulePreview $new).Hash
        Add-Content "$new\module.ps1" '# ajout'
        { Install-RBModule $new $hash "$TestDrive\installes" } | Should -Throw '*a changé*'
    }
    It 'refuse un téléchargement dont l''empreinte est fausse' {
        Set-Content "$TestDrive\m.zip" 'x'
        { InModuleScope RelicBox -Parameters @{ Zip = "$TestDrive\m.zip"; Folder = "$TestDrive\dl" } { Expand-RBCatalogModule $Zip ('0' * 64) $Folder } } | Should -Throw '*empreinte*'
    }
    It 'a un catalogue valide' { Get-Content "$repo/catalog/catalog.json" -Raw | Test-Json -SchemaFile "$repo/schemas/catalog.schema.json" | Should -BeTrue }
}
