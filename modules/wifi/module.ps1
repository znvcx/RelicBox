function Detect {
    param($Context)
    $lines = @(netsh wlan show profiles)
    # Code non nul : pas de carte Wi-Fi, service arrêté ou accès refusé.
    if ($LASTEXITCODE -ne 0) {
        Write-Warning (Get-RBLocalized @{ fr = 'Profils Wi-Fi illisibles : pas de carte Wi-Fi, ou service WLAN arrêté.'; en = 'Wi-Fi profiles unreadable: no adapter, or WLAN service stopped.' })
        return
    }
    # Indépendant de la langue : seules les lignes de profil sont en retrait et contiennent « : ».
    foreach ($line in $lines) {
        if ($line -match '^\s{2,}\S[^:]*:\s(.+?)\s*$') {
            New-RBItem -Key $Matches[1] -Name $Matches[1] -Sensitive -NeedsAdmin
        }
    }
}
