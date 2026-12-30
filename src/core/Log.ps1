# Journal JSON Lines : identifiants et résultats, jamais de valeurs.

$script:LogPath = $null

function Set-RBLogPath {
    <# Active le journal dans ce dossier et supprime les fichiers de plus de 30 jours. #>
    param([Parameter(Mandatory)][string]$Path)
    $null = New-Item -ItemType Directory -Path $Path -Force
    $script:LogPath = $Path
    Get-ChildItem -LiteralPath $Path -Filter 'relicbox-*.jsonl' | Where-Object LastWriteTime -LT ([DateTime]::Now.AddDays(-30)) | Remove-Item
}

function Write-RBLog {
    param([Parameter(Mandatory)][string]$Event, [System.Collections.IDictionary]$Data = @{})
    if (-not $script:LogPath) { return }
    $line = [ordered]@{ time = [DateTime]::UtcNow.ToString('o'); event = $Event }
    foreach ($key in $Data.Keys) { $line[$key] = if ($Data[$key] -is [string]) { Protect-RBText $Data[$key] } else { $Data[$key] } }
    $file = Join-Path $script:LogPath "relicbox-$([DateTime]::Now.ToString('yyyy-MM-dd')).jsonl"
    $json = $line | ConvertTo-Json -Depth 5 -Compress
    try { Add-Content -LiteralPath $file -Value $json -Encoding utf8NoBOM -ErrorAction Stop }
    catch { Write-Verbose (Get-RBText 'log.writeFailed') }
}
