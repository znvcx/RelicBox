function Read-Json([string]$Path) {
    try { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable } catch { @{} }
}

function Get-ExtensionName([string]$Folder, $Manifest) {
    # Un nom « __MSG_cle__ » est traduit dans _locales.
    if ($Manifest['name'] -notmatch '^__MSG_(.+)__$') { return $Manifest['name'] }
    $key = $Matches[1]
    foreach ($locale in 'fr', $Manifest['default_locale'], 'en', 'en_US') {
        if (-not $locale) { continue }
        $file = Join-Path $Folder "_locales\$locale\messages.json"
        if (-not (Test-Path -LiteralPath $file)) { continue }
        $messages = Read-Json $file
        $match = $messages.Keys | Where-Object { $_ -eq $key } | Select-Object -First 1
        if ($match) { return $messages[$match].message }
    }
}

function Get-ChromiumExtensions([string]$ProfilePath) {
    $root = Join-Path $ProfilePath 'Extensions'
    if (-not (Test-Path -LiteralPath $root)) { return }
    foreach ($folder in Get-ChildItem -LiteralPath $root -Directory | Where-Object Name -Match '^[a-p]{32}$' | Sort-Object Name) {
        $version = Get-ChildItem -LiteralPath $folder.FullName -Directory | Sort-Object LastWriteTime | Select-Object -Last 1
        if (-not $version) { continue }
        $manifest = Read-Json (Join-Path $version.FullName 'manifest.json')
        $name = Get-ExtensionName $version.FullName $manifest
        [ordered]@{ id = $folder.Name; name = $(if ($name) { $name } else { $folder.Name }); version = "$($manifest['version'])" }
    }
}

function New-ExtensionItem([string]$Prefix, [string]$Label, [object[]]$Extensions) {
    if ($Extensions) {
        New-RBItem -Key "$Prefix/extensions" -Name "$Label : extensions ($($Extensions.Count))" -Details ([ordered]@{ extensions = $Extensions }) `
            -Description (Get-RBLocalized @{ fr = 'Liste seulement.'; en = 'List only.' })
    }
}

function New-FileItem([string]$Key, [string]$Name, [string]$Path, [switch]$Sensitive) {
    if (Test-Path -LiteralPath $Path) { New-RBItem -Key $Key -Name $Name -Path $Path -Sensitive:$Sensitive }
}

function Detect {
    param($Context)
    $catalog = ConvertFrom-Json -InputObject (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'browsers.json') -Raw) -AsHashtable
    $bookmarks = Get-RBLocalized @{ fr = 'favoris'; en = 'bookmarks' }
    $account = Get-RBLocalized @{ fr = 'compte'; en = 'account' }
    $preferences = Get-RBLocalized @{ fr = 'préférences'; en = 'preferences' }

    foreach ($browser in $catalog.chromium) {
        $data = Join-Path $Context.Roots[$browser.root] $browser.path.Replace('/', '\')
        if (-not (Test-Path -LiteralPath $data)) { continue }
        New-RBClaim -Path $data
        $localStatePath = Join-Path $data 'Local State'
        $state = @{}
        if (Test-Path -LiteralPath $localStatePath) {
            try {
                $parsed = Get-Content -LiteralPath $localStatePath -Raw -ErrorAction Stop | ConvertFrom-Json -AsHashtable -ErrorAction Stop
                if ($parsed -isnot [System.Collections.IDictionary]) { throw 'Format JSON inattendu.' }
                $state = $parsed
            }
            catch {
                Write-Warning ((Get-RBLocalized @{ fr = '{0} : impossible de lire Local State ({1}).'; en = '{0}: could not read Local State ({1}).' }) -f $browser.name, $_.Exception.Message)
            }
        }
        $profiles = if ($state['profile'] -is [System.Collections.IDictionary]) { $state.profile['info_cache'] }
        if ($profiles -isnot [System.Collections.IDictionary] -or -not $profiles.Count) { $profiles = @{ Default = @{ name = 'Default' } } }
        foreach ($id in $profiles.Keys | Sort-Object) {
            $path = Join-Path $data $id
            if (-not (Test-Path -LiteralPath $path)) { continue }
            $prefix = "$($browser.id)/$id"
            $label = "$($browser.name) ($($profiles[$id]['name']))"
            New-FileItem "$prefix/bookmarks" "$label : $bookmarks" (Join-Path $path 'Bookmarks')
            # Favoris du compte Google, que Chrome range à part.
            New-FileItem "$prefix/account-bookmarks" "$label : $bookmarks ($account)" (Join-Path $path 'AccountBookmarks')
            # Preferences peut contenir l'adresse du compte et des jetons : sensible.
            New-FileItem "$prefix/preferences" "$label : $preferences" (Join-Path $path 'Preferences') -Sensitive
            New-ExtensionItem $prefix $label @(Get-ChromiumExtensions $path)
        }
    }

    foreach ($browser in $catalog.firefox) {
        $data = Join-Path $Context.Roots[$browser.root] $browser.path.Replace('/', '\')
        $profilesRoot = Join-Path $data 'Profiles'
        if (-not (Test-Path -LiteralPath $profilesRoot)) { continue }
        New-RBClaim -Path $data
        foreach ($folder in Get-ChildItem -LiteralPath $profilesRoot -Directory) {
            $prefix = "$($browser.id)/$($folder.Name)"
            $label = "$($browser.name) ($($folder.Name))"
            # places.sqlite contient aussi l'historique.
            New-FileItem "$prefix/bookmarks" "$label : $bookmarks" (Join-Path $folder.FullName 'places.sqlite') -Sensitive
            New-FileItem "$prefix/preferences" "$label : $preferences" (Join-Path $folder.FullName 'prefs.js') -Sensitive
            $addons = (Read-Json (Join-Path $folder.FullName 'extensions.json'))['addons']
            New-ExtensionItem $prefix $label @($addons | Where-Object { $_ -and $_['location'] -eq 'app-profile' -and $_['type'] -eq 'extension' } | ForEach-Object {
                    [ordered]@{ id = $_.id; name = "$($_['defaultLocale']?['name'])"; version = "$($_['version'])" } })
        }
    }

    foreach ($folder in $catalog.ignored) {
        $path = Join-Path $Context.Roots[$folder.root] $folder.path
        if (Test-Path -LiteralPath $path) { New-RBClaim -Path $path }
    }
}

function Collect {
    param($Context, $Items)
    foreach ($item in $Items) {
        $entry = if ($item.Path) { New-RBPathEntry $Context $item.Path } else { New-RBDataEntry $item.Details }
        New-RBCollected $item.Key @($entry)
    }
}

function Restore {
    param($Context, $Phase, $Items, $Operation)
    $catalog = ConvertFrom-Json -InputObject (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'browsers.json') -Raw) -AsHashtable
    foreach ($item in $Items) {
        $browserId, $profileId, $part = ($item.id -replace '^browsers:') -split '/', 3
        $entry = $item.entries[0]
        if ($entry.type -eq 'data') {
            $store = ($catalog.chromium | Where-Object id -EQ $browserId)?['store']
            $names = $entry.value.extensions | ForEach-Object { if ($store) { "$($_.name) ($store$($_.id))" } else { $_.name } }
            New-RBOperation manual $item ((Get-RBLocalized @{ fr = '{0} — à réinstaller : {1}'; en = '{0} — reinstall: {1}' }) -f $item.name, ($names -join ', '))
        }
        elseif ($part -eq 'bookmarks' -and $browserId -ne 'firefox') { Get-RBStandardOperations $Context $item }
        else {
            # Écraser ces fichiers dans un profil neuf l'abîmerait : ils sont déposés à part.
            $name = ConvertTo-RBArchiveName $entry.path
            if (-not $Context.ArchiveFiles.ContainsKey($name)) { continue }
            $target = "{LocalAppData}/RelicBox/a-importer/$browserId/$profileId/$(Split-Path $entry.path -Leaf)"
            New-RBFileOperation $Context $item $name $target
            New-RBOperation manual $item ((Get-RBLocalized @{ fr = '{0} : fichier à reprendre à la main dans {1}'; en = '{0}: file to import by hand from {1}' }) -f $item.name, $target)
        }
    }
}

function Verify {
    param($Context, $Items)
    Restore -Context $Context -Phase Plan -Items $Items | ConvertTo-RBVerification
}
