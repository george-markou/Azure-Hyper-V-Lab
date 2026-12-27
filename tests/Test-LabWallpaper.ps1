$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$source = Get-Content -Raw (Join-Path $repo 'scenarios/Set-LabWallpaper.ps1')
$tokens = $null; $errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw $errors }
foreach ($name in @('Test-LabDefaultWallpaper', 'Set-LabDefaultWallpaper')) {
    $item = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name
    }, $true)
    if (-not $item) { throw "Missing $name." }
    . ([scriptblock]::Create($item.Extent.Text))
}

$windows = [IO.Path]::Combine($PSScriptRoot, 'mock-windows')
$stock = [IO.Path]::Combine($windows, 'Web', 'Wallpaper', 'Windows', 'img0.jpg')
$custom = [IO.Path]::Combine($PSScriptRoot, 'custom.jpg')
if (-not (Test-LabDefaultWallpaper -Current '' -WindowsDirectory $windows) -or
    -not (Test-LabDefaultWallpaper -Current $stock -WindowsDirectory $windows) -or
    (Test-LabDefaultWallpaper -Current $custom -WindowsDirectory $windows) -or
    (Test-LabDefaultWallpaper -Current "$windows/Web/WallpaperElsewhere/custom.jpg" -WindowsDirectory $windows)) {
    throw 'Wallpaper classification did not preserve custom backgrounds.'
}

Add-Type -TypeDefinition @'
namespace LabStudio {
    public static class DesktopWallpaper {
        public static int Calls;
        public static bool Result = true;
        public static bool Set(uint action, uint parameter, string wallpaper, uint flags) {
            Calls++;
            return Result;
        }
    }
}
'@
function Test-Path {
    param($LiteralPath, $PathType)
    if ($LiteralPath -like '*LabWallpaper.bmp') { return -not $script:missing }
    return $script:policy
}
function Get-ItemProperty {
    param($LiteralPath)
    if ($LiteralPath -like '*Policies*') { return [pscustomobject]@{ Wallpaper = 'managed.bmp' } }
    return [pscustomobject]@{ Wallpaper = $script:current }
}
function Set-ItemProperty {
    param($LiteralPath, $Name, $Value)
    $script:writes += "$Name=$Value"
}
$script:current = $custom; $script:policy = $false; $script:missing = $false; $script:writes = @()
Set-LabDefaultWallpaper -ImagePath '/assets/LabWallpaper.bmp' -WindowsDirectory $windows
if ([LabStudio.DesktopWallpaper]::Calls -ne 0 -or $script:writes.Count -ne 0) { throw 'Custom wallpaper was changed.' }
$script:current = ''; $script:policy = $true
Set-LabDefaultWallpaper -ImagePath '/assets/LabWallpaper.bmp' -WindowsDirectory $windows
if ([LabStudio.DesktopWallpaper]::Calls -ne 0 -or $script:writes.Count -ne 0) { throw 'Policy wallpaper was changed.' }
$script:policy = $false; $script:current = $stock
Set-LabDefaultWallpaper -ImagePath '/assets/LabWallpaper.bmp' -WindowsDirectory $windows
if ([LabStudio.DesktopWallpaper]::Calls -ne 1 -or ($script:writes -join ',') -ne 'WallpaperStyle=10,TileWallpaper=0') {
    throw 'Default wallpaper was not applied with fill styling.'
}
$script:missing = $true
try { Set-LabDefaultWallpaper -ImagePath '/assets/LabWallpaper.bmp' -WindowsDirectory $windows; throw 'Missing image was accepted.' }
catch { if ($_.Exception.Message -notlike '*wallpaper is missing*') { throw } }
$script:missing = $false
[LabStudio.DesktopWallpaper]::Result = $false
try { Set-LabDefaultWallpaper -ImagePath '/assets/LabWallpaper.bmp' -WindowsDirectory $windows; throw 'Native failure was accepted.' }
catch { if ($_.Exception -isnot [System.ComponentModel.Win32Exception]) { throw } }

$reader = [IO.BinaryReader]::new([IO.File]::OpenRead((Join-Path $repo 'scenarios/LabWallpaper.bmp')))
try {
    if ($reader.ReadUInt16() -ne 0x4d42) { throw 'Wallpaper is not a bitmap.' }
    $reader.BaseStream.Position = 18
    $width = $reader.ReadInt32(); $height = [Math]::Abs($reader.ReadInt32())
    if ($width -lt 1280 -or $height -lt 720 -or [Math]::Abs(($width / $height) - (16 / 9)) -gt 0.01) {
        throw "Unexpected wallpaper size: $width x $height"
    }
}
finally { $reader.Dispose() }
Write-Host 'PASS: wallpaper preserves custom and policy settings, surfaces errors, and uses a widescreen bitmap'
