#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5' }
# Être compté : rien ne part sans accord, seuls les champs annoncés partent, et le retrait efface l'installation.

BeforeAll {
    $repo = Split-Path (Split-Path $PSScriptRoot)
    Import-Module (Join-Path $repo 'src/core/RelicBox.psd1') -Force -Global
    # Faux service : garde les corps reçus et répond ce qu'on lui dit.
    $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start(); $port = $probe.LocalEndpoint.Port; $probe.Stop()
    $central = [hashtable]::Synchronized(@{ Received = [Collections.ArrayList]::Synchronized([Collections.ArrayList]::new()); Answer = 200; Listener = [Net.HttpListener]::new() })
    $central.Listener.Prefixes.Add("http://127.0.0.1:$port/"); $central.Listener.Start()
    $server = [powershell]::Create()
    $null = $server.AddScript({
            param($Central)
            while ($Central.Listener.IsListening) {
                try { $c = $Central.Listener.GetContext() } catch { return }
                $null = $Central.Received.Add([IO.StreamReader]::new($c.Request.InputStream).ReadToEnd())
                $bytes = [Text.Encoding]::UTF8.GetBytes($(if ($Central.Answer -eq 200) { '{"ok":true}' } else { '{}' }))
                $c.Response.StatusCode = $Central.Answer; $c.Response.ContentType = 'application/json'
                $c.Response.OutputStream.Write($bytes); $c.Response.Close()
            }
        }).AddArgument($central)
    $null = $server.BeginInvoke()
    $env:RELICBOX_PING_URL = "http://127.0.0.1:$port/"
    function Get-Received { , @($central.Received | ForEach-Object { $_ | ConvertFrom-Json -AsHashtable }) }
}
AfterAll {
    Remove-Item Env:RELICBOX_PING_URL -ErrorAction Ignore
    $central.Listener.Close(); $server.Dispose()
}

Describe 'Participation' {
    BeforeEach { $central.Received.Clear(); $central.Answer = 200; $data = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')) }

    It 'n''envoie rien avant la réponse, ni après un non' {
        (Get-RBTelemetry $data).Ask | Should -BeTrue
        Send-RBTelemetry $data
        Test-Path $data | Should -BeFalse
        Set-RBTelemetry $data $false
        Send-RBTelemetry $data
        (Get-RBTelemetry $data).Ask | Should -BeFalse
        $central.Received.Count | Should -Be 0
    }
    It 'après un oui, envoie les seuls champs annoncés, une fois par semaine' {
        Set-RBTelemetry $data $true
        Send-RBTelemetry $data; Send-RBTelemetry $data
        $central.Received.Count | Should -Be 1
        $sent = (Get-Received)[0]
        $sent.Keys | Sort-Object | Should -Be 'app', 'instance', 'version'
        $sent.app | Should -Be 'relicbox'
        $sent.version | Should -Be (Import-PowerShellDataFile "$repo/src/core/RelicBox.psd1").ModuleVersion
        $sent.instance | Should -Match '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
        $file = Join-Path $data 'participation.json'
        $state = Get-Content $file -Raw | ConvertFrom-Json -AsHashtable -DateKind String
        $state.lastSentAt = [DateTime]::UtcNow.AddDays(-8).ToString('o'); $state | ConvertTo-Json | Set-Content $file
        Send-RBTelemetry $data
        $central.Received.Count | Should -Be 2
    }
    It 'à l''arrêt, demande le retrait, puis change de numéro' {
        Set-RBTelemetry $data $true; Send-RBTelemetry $data
        Set-RBTelemetry $data $false; Send-RBTelemetry $data; Send-RBTelemetry $data
        Set-RBTelemetry $data $true; Send-RBTelemetry $data
        $all = Get-Received
        $all.Count | Should -Be 3
        $all[1].retirer | Should -BeTrue
        $all[1].instance | Should -Be $all[0].instance
        $all[2].instance | Should -Not -Be $all[0].instance
    }
    It 'garde le choix et redemande le retrait si le service est en panne' {
        Set-RBTelemetry $data $true; Send-RBTelemetry $data
        $central.Answer = 500
        Set-RBTelemetry $data $false; Send-RBTelemetry $data
        (Get-RBTelemetry $data).Enabled | Should -BeFalse
        $central.Answer = 200
        Send-RBTelemetry $data
        $central.Received.Count | Should -Be 3
        (Get-Received)[2].retirer | Should -BeTrue
    }
    It 'ne propose rien si la participation est coupée' {
        $url = $env:RELICBOX_PING_URL; $env:RELICBOX_PING_URL = 'non'
        try { $t = Get-RBTelemetry $data; $t.Available | Should -BeFalse; $t.Ask | Should -BeFalse; Set-RBTelemetry $data $true; Send-RBTelemetry $data }
        finally { $env:RELICBOX_PING_URL = $url }
        $central.Received.Count | Should -Be 0
    }
}

Describe 'Question du premier lancement' {
    It 'est seule à l''écran, puis laisse la place à l''accueil' {
        $data = Join-Path $TestDrive 'fenetre'; $central.Received.Clear()
        Set-Content "$TestDrive\vide.ps1" ''
        . "$repo\src\ui\App.ps1" -DataPath $data -TestSetup "$TestDrive\vide.ps1"
        try {
            $app.Notify = { param($Text) throw $Text }
            $app.GetSchedule = { [pscustomobject]@{ Active = $false; Time = $null; AtLogOn = $false; NextRun = $null } }; $app.Schedule = $null
            function Save-Page([string]$Name) {
                if (-not $env:RELICBOX_CAPTURES) { return }
                $content = $ui.Window.Content; $rect = [Windows.Rect]::new(0, 0, 1120, 760)
                $content.Measure($rect.Size); $content.Arrange($rect); $content.UpdateLayout()
                $frame = [Windows.Threading.DispatcherFrame]::new()
                $null = [Windows.Threading.Dispatcher]::CurrentDispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::ApplicationIdle, [Action] { $frame.Continue = $false }.GetNewClosure())
                [Windows.Threading.Dispatcher]::PushFrame($frame)
                $visual = [Windows.Media.DrawingVisual]::new(); $dc = $visual.RenderOpen()
                $dc.DrawRectangle($ui.Window.Background, $null, $rect); $brush = [Windows.Media.VisualBrush]::new($content); $brush.ViewboxUnits = 'Absolute'; $brush.Viewbox = $rect
                $dc.DrawRectangle($brush, $null, $rect); $dc.Close()
                $bitmap = [Windows.Media.Imaging.RenderTargetBitmap]::new(1120, 760, 96, 96, [Windows.Media.PixelFormats]::Pbgra32); $bitmap.Render($visual)
                $png = [Windows.Media.Imaging.PngBitmapEncoder]::new(); $png.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
                $stream = [IO.File]::Create("$env:RELICBOX_CAPTURES\$Name.png"); try { $png.Save($stream) } finally { $stream.Dispose() }
            }
            $click = { param($Button) $Button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent)) }
            $ui.PageAsk.Visibility | Should -Be 'Visible'
            $ui.PageHome.Visibility | Should -Be 'Collapsed'
            $ui.Side.Visibility | Should -Be 'Collapsed'
            Save-Page 'participation-question'
            $central.Received.Count | Should -Be 0

            & $click $ui.AskYes
            $ui.PageAsk.Visibility | Should -Be 'Collapsed'
            $ui.PageHome.Visibility | Should -Be 'Visible'
            $ui.Side.Visibility | Should -Be 'Visible'
            $app.Telemetry.Handle.AsyncWaitHandle.WaitOne(20000) | Should -BeTrue
            (Get-Received)[0].app | Should -Be 'relicbox'
            Save-Page 'participation-accueil'

            Show-Page 'PageSettings'
            $ui.TelemetryText.Text | Should -BeLike 'Vous êtes compté*Dernier envoi le*'
            $ui.PageSettings.ScrollToEnd()
            Save-Page 'participation-reglages'
            & $click $ui.TelemetryButton
            $ui.TelemetryText.Text | Should -BeLike 'Vous n''êtes pas compté*'
            $app.Telemetry.Handle.AsyncWaitHandle.WaitOne(20000) | Should -BeTrue
            (Get-Received)[1].retirer | Should -BeTrue
        }
        finally { $timer.Stop(); $runspace.Dispose() }
    }
}
