function Detect {
    param($Context)
    foreach ($printer in Get-Printer | Sort-Object Name) {
        # Imprimantes virtuelles fournies par Windows.
        if ($printer.PortName -in 'PORTPROMPT:', 'SHRFAX:', 'nul:' -or $printer.DriverName -like 'Microsoft *') { continue }
        New-RBItem -Key $printer.Name -Name $printer.Name -NeedsAdmin -Details ([ordered]@{
                driver = $printer.DriverName; port = $printer.PortName; type = "$($printer.Type)" })
    }
}
