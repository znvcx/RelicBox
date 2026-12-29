function Detect {
    param($Context)
    # Get-WindowsOptionalFeature exige les droits administrateur, cette classe CIM non.
    foreach ($feature in Get-CimInstance Win32_OptionalFeature -Filter 'InstallState=1' | Sort-Object Name) {
        New-RBItem -Key $feature.Name -Name ($feature.Caption ? $feature.Caption : $feature.Name) -NeedsAdmin -Details ([ordered]@{ feature = $feature.Name })
    }
}
