function Detect {
    param($Context)
    $values = Get-RBRegistryValues (Join-Path $Context.Hkcu 'Environment')
    foreach ($name in $values.Keys) {
        # Recréées par Windows, OneDrive ou Chocolatey pour chaque compte.
        if (-not $name -or $name -in 'TEMP', 'TMP', 'OneDrive', 'OneDriveConsumer', 'OneDriveCommercial', 'ChocolateyLastPathUpdate') { continue }
        $value = "$($values[$name])"
        $sensitive = (Test-RBSecretName $name) -or (Test-RBSecretText $value)
        # La valeur n'est jamais écrite dans l'inventaire, seulement sa longueur et, hors secret, son empreinte.
        New-RBItem -Key $name -Name $name -Sensitive:$sensitive -Details ([ordered]@{ length = $value.Length }) -FingerprintText $value
    }
}

function Collect {
    param($Context, $Items)
    $key = Get-Item -LiteralPath (Join-Path $Context.Hkcu 'Environment')
    foreach ($item in $Items) {
        New-RBCollected $item.Key @([ordered]@{
                type = 'env'; name = $item.Key; value = "$($key.GetValue($item.Key, '', 'DoNotExpandEnvironmentNames'))"
                expand = "$($key.GetValueKind($item.Key))" -eq 'ExpandString' })
    }
}

function Merge-Path([string]$Current, [string]$Saved) {
    # Le PATH du nouveau compte est complété, jamais remplacé.
    $known = @($Current -split ';' | Where-Object { $_ } | ForEach-Object { [Environment]::ExpandEnvironmentVariables($_).TrimEnd('\') })
    $missing = @($Saved -split ';' | Where-Object { $_ -and [Environment]::ExpandEnvironmentVariables($_).TrimEnd('\') -notin $known })
    if (-not $missing) { return $Current }
    (@($Current.TrimEnd(';')) + $missing | Where-Object { $_ }) -join ';'
}

function Restore {
    param($Context, $Phase, $Items, $Operation)
    $current = Get-RBRegistryValues (Join-Path $Context.Hkcu 'Environment') -Name 'Path'
    foreach ($item in $Items) {
        if ($item.entries[0].name -eq 'Path' -and $current.Count) {
            $entry = $item.entries[0].Clone()
            $entry.value = Merge-Path "$($current['Path'])" (Convert-RBAccountPath $entry.value $Context)
            $entry.expand = $entry.expand -or "$($current['Path'])".Contains('%')
            $item = @{ id = $item.id; name = $item.name; entries = @($entry) }
        }
        Get-RBStandardOperations $Context $item
    }
}

function Verify {
    param($Context, $Items)
    Restore -Context $Context -Phase Plan -Items $Items | ConvertTo-RBVerification
}
