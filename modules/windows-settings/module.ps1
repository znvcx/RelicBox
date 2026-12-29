function Detect {
    param($Context)
    $settings = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'settings.json') -Raw | ConvertFrom-Json -AsHashtable
    foreach ($setting in $settings) {
        $found = [ordered]@{}
        foreach ($source in $setting.registry) {
            $values = Get-RBRegistryValues (Join-Path $Context.Hkcu $source.key) -Name $source.values
            foreach ($name in $values.Keys) { $found["$($source.key)\$name"] = $values[$name] }
        }
        if ($found.Count) {
            New-RBItem -Key $setting.key -Name (Get-RBLocalized $setting.name) -Details ([ordered]@{ valueCount = $found.Count }) `
                -FingerprintText ($found | ConvertTo-Json -Depth 5 -Compress)
        }
    }

    # Associations choisies par l'utilisateur. Windows empêche de les réécrire : elles servent de liste à refaire.
    $root = Join-Path $Context.Hkcu 'Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts'
    $associations = [ordered]@{}
    if (Test-Path -LiteralPath $root) {
        # Accès .NET direct : le fournisseur PowerShell met plusieurs secondes sur ces centaines de clés.
        $rootKey = Get-Item -LiteralPath $root
        foreach ($extension in $rootKey.GetSubKeyNames() | Sort-Object) {
            # Certaines clés ont des droits restreints : on passe à la suivante.
            try { $key = $rootKey.OpenSubKey("$extension\UserChoice") } catch { continue }
            if (-not $key) { continue }
            $progId = $key.GetValue('ProgId')
            $key.Dispose()
            if ($progId) { $associations[$extension] = $progId }
        }
    }
    if ($associations.Count) {
        New-RBItem -Key 'file-associations' -Name (Get-RBLocalized @{ fr = 'Associations de fichiers'; en = 'File associations' }) `
            -Description (Get-RBLocalized @{ fr = 'Liste seulement : à refaire à la main.'; en = 'List only: to be redone by hand.' }) -Details $associations
    }
}

function Collect {
    param($Context, $Items)
    $settings = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'settings.json') -Raw | ConvertFrom-Json -AsHashtable
    foreach ($item in $Items) {
        if ($item.Key -eq 'file-associations') { New-RBCollected $item.Key @(New-RBDataEntry $item.Details); continue }
        $setting = $settings | Where-Object key -EQ $item.Key
        New-RBCollected $item.Key @(foreach ($source in $setting.registry) { New-RBRegistryEntry $Context $source.key -Name $source.values })
    }
}

function Restore {
    param($Context, $Phase, $Items, $Operation)
    foreach ($item in $Items) {
        Get-RBStandardOperations $Context $item
        foreach ($entry in $item.entries | Where-Object type -EQ 'data') {
            # AppX… : applications livrées avec Windows, déjà choisies par défaut sur un compte neuf.
            $chosen = @($entry.value.Keys | Where-Object { $entry.value[$_] -notlike 'AppX*' } | Sort-Object)
            if (-not $chosen) { continue }
            $list = ($chosen | ForEach-Object { "$_ → $($entry.value[$_])" }) -join ', '
            New-RBOperation manual $item ((Get-RBLocalized @{ fr = 'Choisir les applications par défaut dans Paramètres : {0}'; en = 'Choose default apps in Settings: {0}' }) -f $list)
        }
    }
}

function Verify {
    param($Context, $Items)
    Restore -Context $Context -Phase Plan -Items $Items | ConvertTo-RBVerification
}
