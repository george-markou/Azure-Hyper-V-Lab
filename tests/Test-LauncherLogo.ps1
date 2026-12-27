$ErrorActionPreference = 'Stop'
$directory = Join-Path $PSScriptRoot '../launcher'
[xml]$window = Get-Content -LiteralPath (Join-Path $directory 'MainWindow.xaml') -Raw
[xml]$project = Get-Content -LiteralPath (Join-Path $directory 'LabStudio.csproj') -Raw
$logo = $window.SelectSingleNode("//*[local-name()='Image' and @Source='/LabStudio.png']")
if (-not $logo -or -not ($project.Project.ItemGroup.Resource | Where-Object Include -eq 'LabStudio.png')) {
    throw 'The launcher header must use the embedded high-resolution logo.'
}

$icon = [System.IO.File]::ReadAllBytes((Join-Path $directory 'LabStudio.ico'))
$png = [System.IO.File]::ReadAllBytes((Join-Path $directory 'LabStudio.png'))
$count = [BitConverter]::ToUInt16($icon, 4)
$matched = $false
for ($i = 0; $i -lt $count; $i++) {
    $entry = 6 + 16 * $i
    if ($icon[$entry] -eq 0 -and $icon[$entry + 1] -eq 0) {
        $size = [BitConverter]::ToInt32($icon, $entry + 8)
        $offset = [BitConverter]::ToInt32($icon, $entry + 12)
        $frame = [byte[]]::new($size)
        [Array]::Copy($icon, $offset, $frame, 0, $size)
        $matched = [Convert]::ToBase64String($frame) -ceq [Convert]::ToBase64String($png)
        break
    }
}
if (-not $matched) { throw 'Header logo must match the 256x256 application icon frame.' }
Write-Host 'PASS: header uses the high-resolution application icon'
