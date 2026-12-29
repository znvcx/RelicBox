function ConvertFrom-WingetTable([string[]]$Lines) {
    # winget n'a pas de sortie JSON pour « list ». Les colonnes se repèrent à la position de leur titre, quelle que soit la langue.
    $rule = [Array]::FindIndex($Lines, [Predicate[string]] { param($l) $l -match '^-{10,}\s*$' })
    if ($rule -lt 1) { return }
    # La barre de progression peut précéder l'en-tête sur la même ligne.
    $header = ($Lines[$rule - 1] -split "`r")[-1]
    $starts = @([regex]::Matches($header, '\S+') | ForEach-Object Index)
    if ($starts.Count -lt 4) { return }
    foreach ($line in $Lines[($rule + 1)..($Lines.Count - 1)]) {
        if ($line.Length -le $starts[-1]) { $line = $line.PadRight($starts[-1] + 1) }
        $cells = for ($i = 0; $i -lt $starts.Count; $i++) {
            $end = if ($i + 1 -lt $starts.Count) { $starts[$i + 1] } else { $line.Length }
            $line.Substring($starts[$i], $end - $starts[$i]).Trim()
        }
        if ($cells[1] -and $cells[1] -notmatch '\s{2,}') {
            [pscustomobject]@{ Name = $cells[0]; Id = $cells[1]; Version = $cells[2]; Source = $cells[-1] }
        }
    }
}

function Detect {
    param($Context)
    $lines = @(winget list --accept-source-agreements --disable-interactivity)
    $packages = @(ConvertFrom-WingetTable $lines)
    if (-not $packages) { throw "winget list n'a renvoyé aucun logiciel (code $LASTEXITCODE)." }

    foreach ($p in $packages | Where-Object Source -EQ 'winget') {
        # Les composants partagés sont installés par les logiciels qui en ont besoin.
        $isRuntime = $p.Id -match '^Microsoft\.(VCRedist|VCLibs|DotNet\.(Native|Runtime|DesktopRuntime|AspNetCore)|UI\.Xaml|WindowsAppRuntime)'
        New-RBItem -Key $p.Id -Name $p.Name -DefaultSelected (-not $isRuntime) -Details ([ordered]@{ source = 'winget'; packageId = $p.Id; version = $p.Version })
    }

    # Logiciels que winget ne sait pas réinstaller : ARP\Machine\X64\<clé Uninstall>.
    foreach ($p in $packages | Where-Object Id -Match '^ARP\\') {
        $scope, $arch, $key = ($p.Id -split '\\', 4)[1..3]
        $details = [ordered]@{ source = 'manual'; scope = $scope; version = $p.Version }
        $path = switch ("$scope\$arch") {
            'Machine\X86' { 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall' }
            { $_ -like 'Machine\*' } { 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall' }
            default { Join-Path $Context.Hkcu 'Software\Microsoft\Windows\CurrentVersion\Uninstall' }
        }
        $values = Get-RBRegistryValues "$path\$key" -Name 'Publisher', 'URLInfoAbout'
        if ($values['Publisher']) { $details.publisher = $values['Publisher'] }
        if ($values['URLInfoAbout'] -match '^https?://') { $details.website = $values['URLInfoAbout'] }
        New-RBItem -Key "manual/$scope/$key" -Name $p.Name -Details $details -Description (Get-RBLocalized @{
                fr = 'Absent de winget : à réinstaller à la main.'; en = 'Not in winget: reinstall by hand.' })
    }
}
