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

function Initialize-Wlan {
    if ('RelicBox.Wlan' -as [type]) { return }
    # netsh écrirait la clé en clair dans un fichier. L'API Windows garde tout en mémoire.
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

namespace RelicBox {
    public static class Wlan {
        [DllImport("wlanapi.dll")] static extern int WlanOpenHandle(uint version, IntPtr reserved, out uint negotiated, out IntPtr handle);
        [DllImport("wlanapi.dll")] static extern int WlanCloseHandle(IntPtr handle, IntPtr reserved);
        [DllImport("wlanapi.dll")] static extern int WlanEnumInterfaces(IntPtr handle, IntPtr reserved, out IntPtr list);
        [DllImport("wlanapi.dll")] static extern void WlanFreeMemory(IntPtr memory);
        [DllImport("wlanapi.dll", CharSet = CharSet.Unicode)] static extern int WlanGetProfile(IntPtr handle, ref Guid id, string name, IntPtr reserved, out IntPtr xml, ref uint flags, out uint access);
        [DllImport("wlanapi.dll", CharSet = CharSet.Unicode)] static extern int WlanSetProfile(IntPtr handle, ref Guid id, uint flags, string xml, string security, bool overwrite, IntPtr reserved, out uint reason);

        static void Check(int code) { if (code != 0) throw new Win32Exception(code); }

        static T WithInterface<T>(Func<IntPtr, Guid, T> action) {
            Check(WlanOpenHandle(2, IntPtr.Zero, out _, out var handle));
            try {
                Check(WlanEnumInterfaces(handle, IntPtr.Zero, out var list));
                Guid id;
                try {
                    if (Marshal.ReadInt32(list) == 0) throw new InvalidOperationException("Aucune carte Wi-Fi.");
                    id = Marshal.PtrToStructure<Guid>(list + 8);
                } finally { WlanFreeMemory(list); }
                return action(handle, id);
            } finally { WlanCloseHandle(handle, IntPtr.Zero); }
        }

        public static string Get(string name) {
            return WithInterface((handle, id) => {
                uint flags = 4; // WLAN_PROFILE_GET_PLAINTEXT_KEY
                Check(WlanGetProfile(handle, ref id, name, IntPtr.Zero, out var xml, ref flags, out _));
                try { return Marshal.PtrToStringUni(xml); } finally { WlanFreeMemory(xml); }
            });
        }

        public static void Set(string xml) {
            WithInterface((handle, id) => { Check(WlanSetProfile(handle, ref id, 0, xml, null, false, IntPtr.Zero, out _)); return 0; });
        }
    }
}
'@
}

function Collect {
    param($Context, $Items)
    Initialize-Wlan
    foreach ($item in $Items) {
        $xml = [RelicBox.Wlan]::Get($item.Key)
        # Sans les droits suffisants, Windows renvoie la clé chiffrée pour ce PC, inutilisable ailleurs.
        if ($xml -match '<protected>true</protected>') {
            Write-Warning ((Get-RBLocalized @{ fr = 'Clé Wi-Fi de « {0} » illisible sans droits administrateur.'; en = 'Wi-Fi key of "{0}" unreadable without administrator rights.' }) -f $item.Key)
            continue
        }
        New-RBCollected $item.Key @(New-RBDataEntry ([ordered]@{ xml = $xml }))
    }
}

function Restore {
    param($Context, $Phase, $Items, $Operation)
    if ($Phase -eq 'Apply') { Initialize-Wlan; [RelicBox.Wlan]::Set($Operation.Data.xml); return }
    $known = @(Detect -Context $Context 3>$null | ForEach-Object Key)
    foreach ($item in $Items) {
        New-RBOperation module.action $item ((Get-RBLocalized @{ fr = 'Ajouter le réseau Wi-Fi {0}'; en = 'Add Wi-Fi network {0}' }) -f $item.name) `
            -Data @{ xml = $item.entries[0].value.xml } -State $(if ($item.name -in $known) { 'same' } else { 'create' })
    }
}

function Verify {
    param($Context, $Items)
    Restore -Context $Context -Phase Plan -Items $Items | ConvertTo-RBVerification
}
