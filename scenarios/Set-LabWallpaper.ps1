[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

function Test-LabDefaultWallpaper {
    param([AllowEmptyString()][string]$Current, [Parameter(Mandatory)][string]$WindowsDirectory)
    if ([string]::IsNullOrWhiteSpace($Current)) { return $true }
    $currentPath = [System.IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($Current))
    $windowsWallpapers = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($WindowsDirectory, 'Web', 'Wallpaper'))
    $windowsWallpapers = $windowsWallpapers.TrimEnd([char[]]@([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)) + [IO.Path]::DirectorySeparatorChar
    return $currentPath.StartsWith($windowsWallpapers, [StringComparison]::OrdinalIgnoreCase)
}

function Set-LabDefaultWallpaper {
    param([Parameter(Mandatory)][string]$ImagePath, [Parameter(Mandatory)][string]$WindowsDirectory)
    if (-not (Test-Path -LiteralPath $ImagePath -PathType Leaf)) {
        throw "Lab wallpaper is missing: $ImagePath"
    }

    foreach ($policyPath in @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Policies\System',
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Policies\System'
    )) {
        if ((Test-Path -LiteralPath $policyPath) -and (Get-ItemProperty -LiteralPath $policyPath).Wallpaper) {
            Write-Host 'Wallpaper is managed by policy; leaving it unchanged.'
            return
        }
    }

    $desktop = 'HKCU:\Control Panel\Desktop'
    $current = [string](Get-ItemProperty -LiteralPath $desktop).Wallpaper
    if (-not (Test-LabDefaultWallpaper -Current $current -WindowsDirectory $WindowsDirectory)) {
        Write-Host 'A custom wallpaper is already set; leaving it unchanged.'
        return
    }

    if (-not ('LabStudio.DesktopWallpaper' -as [type])) {
        Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
namespace LabStudio {
    public static class DesktopWallpaper {
        [DllImport("user32.dll", EntryPoint = "SystemParametersInfoW", CharSet = CharSet.Unicode, SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        public static extern bool Set(uint action, uint parameter, string wallpaper, uint flags);
    }
}
'@
    }
    Set-ItemProperty -LiteralPath $desktop -Name WallpaperStyle -Value '10'
    Set-ItemProperty -LiteralPath $desktop -Name TileWallpaper -Value '0'
    if (-not [LabStudio.DesktopWallpaper]::Set(20, 0, $ImagePath, 3)) {
        throw [System.ComponentModel.Win32Exception]::new([Runtime.InteropServices.Marshal]::GetLastWin32Error())
    }
    Write-Host 'Lab wallpaper applied. You can change it in Windows settings.'
}

try {
    Set-LabDefaultWallpaper -ImagePath (Join-Path $PSScriptRoot 'LabWallpaper.bmp') -WindowsDirectory $env:SystemRoot
}
catch {
    $message = "Could not apply the lab wallpaper: $($_.Exception.Message)"
    try {
        $logDirectory = Join-Path $env:LOCALAPPDATA 'AzureHyperVLab'
        New-Item -Path $logDirectory -ItemType Directory -Force | Out-Null
        Add-Content -LiteralPath (Join-Path $logDirectory 'wallpaper.log') -Value "$(Get-Date -Format o) $message" -Encoding UTF8
    }
    catch { Write-Warning "Could not write the wallpaper error log: $($_.Exception.Message)" }
    Write-Error $message -ErrorAction Continue
    exit 1
}
