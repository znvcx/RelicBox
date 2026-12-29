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
