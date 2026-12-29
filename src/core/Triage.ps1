# Tri automatique : que garder et que laisser de côté. Lecture seule, rien ne quitte le PC.

# Au-delà, un dossier inconnu contient surtout des caches ou des données retéléchargeables.
$script:LooseLimit = 100MB

function ConvertTo-RBMatchName {
    <# « HWiNFO® 64 (x64) 8.48 » -> « hwinfo64 » : pour rapprocher un logiciel, son dossier et son raccourci. #>
    param([AllowEmptyString()][string]$Name)
    $text = $Name -replace '\(.*?\)' -replace '\b(version|v)?\s*\d+(\.\d+)+.*$'
    ($text.Normalize('FormD') -replace '\p{M}').ToLowerInvariant() -replace '[^a-z0-9]'
}

function Get-RBLastUse {
    <#
    .SYNOPSIS
    Dernière ouverture des logiciels, d'après l'historique que Windows tient pour le menu Démarrer. Nom simplifié -> date.
    .DESCRIPTION
    Un logiciel absent n'est pas forcément inutilisé : l'absence ne doit jamais servir de preuve.
    #>
    param([Parameter(Mandatory)]$Context)
    $result = @{}
    $root = Join-Path $Context.Hkcu 'Software\Microsoft\Windows\CurrentVersion\Explorer\UserAssist'
    foreach ($guid in '{CEBFF5CD-ACE2-4F4F-9178-9926F41749EA}', '{F4E57C4B-2036-45F0-A9AB-443BCFE33D9F}') {
        if (-not (Test-Path -LiteralPath "$root\$guid\Count")) { continue }
        $key = Get-Item -LiteralPath "$root\$guid\Count"
        foreach ($name in $key.GetValueNames()) {
            $data = $key.GetValue($name)
            if ($data -isnot [byte[]] -or $data.Length -lt 68) { continue }
            # Windows décale les noms de 13 lettres.
            $clear = [regex]::Replace($name, '[A-Za-z]', { param($m) $c = [int][char]$m.Value; $base = if ($c -ge 97) { 97 } else { 65 }; [string][char](($c - $base + 13) % 26 + $base) })
            if ($clear -notmatch '([^\\]+)\.(lnk|exe)$') { continue }
            $short = ConvertTo-RBMatchName $Matches[1]
            $ticks = [BitConverter]::ToInt64($data, 60)
            if (-not $short -or $ticks -le 0) { continue }
            try { $date = [datetime]::FromFileTime($ticks) } catch { continue }
            # Une date impossible est ignorée.
            if ($date.Year -lt 2015 -or $date -gt [datetime]::Now.AddDays(1)) { continue }
            if (-not $result.ContainsKey($short) -or $result[$short] -lt $date) { $result[$short] = $date }
        }
    }
    $result
}

function Get-RBTriage {
    <#
    .SYNOPSIS
    Classe chaque élément d'un inventaire dans un groupe parlant, avec une proposition et sa raison.
    .DESCRIPTION
    Dans le doute, un élément est gardé. Seul un élément sensible attend l'accord de l'utilisateur.
    Groupes gardés : software, settings, browsers, windows. Question : private. Laissés de côté : skipped.
    .OUTPUTS
    Table : identifiant -> Group, Keep, Reason.
    #>
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Items, [Parameter(Mandatory)]$Context, [int]$UnusedDays = 180, [int]$RecentDays = 90)
    $rules = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'data/triage.json') -Raw | ConvertFrom-Json -AsHashtable
    $matchesAny = { param($Text, $Patterns) foreach ($p in $Patterns) { if ($Text -like $p) { return $true } }; $false }
    $lastUse = Get-RBLastUse $Context
    # Lancé avec Windows : l'historique d'ouverture ne le voit pas, il ne peut donc pas passer pour inutilisé.
    $startup = @($Items | Where-Object { $_.module -eq 'startup' } | ForEach-Object { ConvertTo-RBMatchName $_.name } | Where-Object { $_.Length -ge 4 })
    $culture = [cultureinfo]::GetCultureInfo($script:Language)
    $result = @{}
    $add = { param($Item, $Group, $Keep, $Reason) $result[$Item.id] = [pscustomobject]@{ Group = $Group; Keep = [bool]$Keep; Reason = $Reason } }
    # Logiciels gardés : servent à reconnaître les dossiers « À classer ».
    $names = [Collections.Generic.HashSet[string]]::new()
    $publishers = [Collections.Generic.HashSet[string]]::new()

    foreach ($i in $Items | Where-Object { $_.module -in 'winget', 'msstore' }) {
        $key = $i.id.Substring($i.id.IndexOf(':') + 1)
        $isManual = $key -like 'manual/*'
        if (-not $i.defaultSelected -or ($isManual -and $i.name -match $rules.components)) { & $add $i 'skipped' $false (Get-RBText 'triage.component'); continue }
        if ($key -like 'manual/*/Steam App *') { & $add $i 'skipped' $false (Get-RBText 'triage.steam'); continue }
        if (($i.module -eq 'winget' -and (& $matchesAny $key $rules.windowsPackages)) -or ($i.module -eq 'msstore' -and (& $matchesAny $key $rules.windowsStoreApps))) {
            & $add $i 'skipped' $false (Get-RBText 'triage.windows'); continue
        }
        $short = ConvertTo-RBMatchName $i.name
        $candidates = @($short; if ($i.module -eq 'winget' -and -not $isManual) { ConvertTo-RBMatchName ($key -split '\.')[-1] }) | Where-Object { $_.Length -ge 3 } | Select-Object -Unique
        foreach ($c in $candidates) { if ($c.Length -ge 4) { $null = $names.Add($c) } }
        if ($i['details'] -and $i.details['publisher']) { $null = $publishers.Add((ConvertTo-RBMatchName $i.details.publisher)) }
        $dates = @($candidates | Where-Object { $lastUse.ContainsKey($_) } | ForEach-Object { $lastUse[$_] } | Sort-Object)
        $starts = @($startup | Where-Object { $s = $_; $candidates | Where-Object { $_.Length -ge 4 -and ($s.Contains($_) -or $_.Contains($s)) } })
        if ($dates -and -not $starts -and ([datetime]::Now - $dates[-1]).TotalDays -gt $UnusedDays) {
            # Signalé, mais gardé : Windows ne voit pas un logiciel lancé en ouvrant un fichier, et l'élément ne pèse rien.
            & $add $i 'software' $true (Get-RBText 'triage.lastUse' $dates[-1].ToString('MMMM yyyy', $culture)); continue
        }
        & $add $i 'software' $true $(if ($isManual) { Get-RBText 'triage.manual' })
    }

    foreach ($i in $Items | Where-Object { -not $result.ContainsKey($_.id) }) {
        $key = $i.id.Substring($i.id.IndexOf(':') + 1)
        if (-not $i.module) {
            $folder = ConvertTo-RBMatchName $i.name
            $known = $folder.Length -ge 4 -and (@($names | Where-Object { $folder.Contains($_) -or $_.StartsWith($folder) }) -or @($publishers | Where-Object { $folder.Length -ge 6 -and $_.StartsWith($folder) }))
            # Un dossier modifié récemment sert encore, même si son logiciel n'est pas reconnu : outil portable, projet personnel.
            $recent = $i['details'] -and $i.details['modified'] -and ([datetime]::Now - [datetime]::ParseExact($i.details.modified, 'yyyy-MM-dd', [cultureinfo]::InvariantCulture)).TotalDays -le $RecentDays
            if (($i['sizeBytes'] ?? 0) -gt $script:LooseLimit) { & $add $i 'skipped' $false (Get-RBText 'triage.large') }
            elseif (-not $known -and -not $recent) { & $add $i 'skipped' $false (Get-RBText 'triage.orphan') }
            elseif ($i.sensitive) { & $add $i 'private' $false $null }
            else { & $add $i 'settings' $true (Get-RBText $(if ($known) { 'triage.unknown' } else { 'triage.recent' })) }
            continue
        }
        if ($i.sensitive) { & $add $i 'private' $false $null; continue }
        if ($i.module -eq 'scheduled-tasks') { & $add $i 'skipped' $false (Get-RBText 'triage.task'); continue }
        if ($i.module -eq 'startup' -and $i.name -match $rules.selfCreatedStartup) { & $add $i 'skipped' $false (Get-RBText 'triage.selfCreated'); continue }
        if ($i.module -eq 'windows-features' -and (& $matchesAny $key $rules.windowsFeatures)) { & $add $i 'skipped' $false (Get-RBText 'triage.windows'); continue }
        $group = switch ($i.category) { { $_ -in 'appdata', 'config' } { 'settings' } 'browsers' { 'browsers' } default { 'windows' } }
        & $add $i $group $i.defaultSelected $null
    }
    $result
}

function Resolve-RBSelection {
    <#
    .SYNOPSIS
    Analyse le compte, le trie, et renvoie la configuration avec un choix explicite pour chaque élément.
    .DESCRIPTION
    Les choix de l'utilisateur l'emportent sur le tri. Rien n'est enregistré.
    #>
    param([Parameter(Mandatory)][hashtable]$Config, [Parameter(Mandatory)][object[]]$Module, [Parameter(Mandatory)][string]$ProfileId, [Parameter(Mandatory)]$Context)
    $items = (New-RBInventory -Module $Module -ProfileId $ProfileId -Context $Context).items
    $triage = Get-RBTriage $items $Context
    $chosen = @{
        $true  = [Collections.Generic.List[string]]::new([string[]]@($Config['include'] | Where-Object { $_ }))
        $false = [Collections.Generic.List[string]]::new([string[]]@($Config['exclude'] | Where-Object { $_ }))
    }
    foreach ($i in $items) {
        $t = $triage[$i.id]
        $chosen[(Test-RBSelected $i.id ($t.Keep -or ($t.Group -eq 'private' -and $Config['private'])) $Config)].Add($i.id)
    }
    $result = $Config.Clone()
    $result.include = @($chosen[$true] | Select-Object -Unique); $result.exclude = @($chosen[$false] | Select-Object -Unique)
    $result
}
