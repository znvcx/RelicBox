param([string]$DataPath)
# Point d'entrée de la fenêtre : toute erreur de démarrage est montrée, car il n'y a pas de console.
$options = @{}
if ($DataPath) { $options.DataPath = $DataPath }
try { & (Join-Path $PSScriptRoot 'App.ps1') @options }
catch {
    Add-Type -AssemblyName PresentationFramework
    $null = [Windows.MessageBox]::Show("RelicBox n'a pas pu démarrer.`n`n$($_.Exception.Message)`n$($_.ScriptStackTrace)", 'RelicBox', 'OK', 'Error')
    exit 1
}
