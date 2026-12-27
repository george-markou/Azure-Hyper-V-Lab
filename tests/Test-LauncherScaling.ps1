$ErrorActionPreference = 'Stop'
$scaleType = Add-Type -Path (Join-Path $PSScriptRoot '../launcher/ViewportScale.cs') -PassThru |
    Where-Object FullName -eq 'LabStudio.ViewportScale'
$method = $scaleType.GetMethod('ForSize', [System.Reflection.BindingFlags]'Static, NonPublic')

foreach ($test in @(
    @{ Width = 720.0; Height = 600.0; Expected = 1.0 }
    @{ Width = 1280.0; Height = 900.0; Expected = 1.0 }
    @{ Width = 1920.0; Height = 1080.0; Expected = 1.2 }
    @{ Width = 2560.0; Height = 1440.0; Expected = 1.6 }
    @{ Width = 2560.0; Height = 720.0; Expected = 1.0 }
    @{ Width = 1920.0; Height = 2160.0; Expected = 1903.0 / 1280.0 }
    @{ Width = 3840.0; Height = 2160.0; Expected = 2.0 }
)) {
    $actual = $method.Invoke($null, @($test.Width, $test.Height, 17.0))
    if ([Math]::Abs($actual - $test.Expected) -gt 0.000001) {
        throw "Unexpected scale for width $($test.Width): $actual"
    }
}
Write-Host 'PASS: viewport scaling respects width, height, scrollbar space and the size cap'
