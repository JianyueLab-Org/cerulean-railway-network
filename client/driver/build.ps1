param([switch]$Test, [string]$Endpoint = 'wss://127.0.0.1:28443/crn', [switch]$Package)
$ErrorActionPreference = 'Stop'
$framework = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319'
$out = Join-Path $PSScriptRoot 'bin'
if ($Package) { $out = Join-Path $out 'package' }
else { $local = (Resolve-Path (Join-Path $PSScriptRoot '..\..\server\.local')).Path }
[IO.Directory]::CreateDirectory($out) | Out-Null
$files = @(Get-ChildItem -LiteralPath $PSScriptRoot -File -Filter '*.cs' | ForEach-Object { $_.FullName })
$options = @('/nologo','/optimize+','/platform:x64','/codepage:65001','/r:System.Web.Extensions.dll')
$options += @('/r:System.Xaml.dll','/r:System.Windows.Forms.dll',"/lib:$framework\WPF",
    '/r:WindowsBase.dll','/r:PresentationCore.dll','/r:PresentationFramework.dll',
    "/resource:$PSScriptRoot\Window.xaml,Window.xaml")
if ($Test) {
    $exe = Join-Path $out 'Smoke.exe'
    $options += '/main:Crn.Driver.Smoke'
    $files += Join-Path $PSScriptRoot 'tests\Smoke.cs'
} else {
    $exe = Join-Path $out 'CRNDriver.exe'
    $options += '/target:winexe'
}
& (Join-Path $framework 'csc.exe') @options "/out:$exe" @files
if ($LASTEXITCODE) { throw 'Driver build failed' }
if ($Test) {
    Push-Location (Join-Path $PSScriptRoot '..\..')
    try {
        $frame = texlua luas/tests/live.lua --frame | Where-Object { $_ -match '^(CRN1|END|[-0-9])' }
        if ($LASTEXITCODE) { throw 'Lua test failed' }
        $frame | & $exe $local $Endpoint
    } finally { Pop-Location }
    if ($LASTEXITCODE) { throw 'Driver test failed' }
} else {
    if (!$Package) { Copy-Item -LiteralPath (Join-Path $local 'server.cer') -Destination $out }
    Write-Host $exe
}