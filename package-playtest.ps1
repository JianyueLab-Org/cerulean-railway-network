$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
Push-Location $PSScriptRoot
try {
    & .\client\driver\build.ps1 -Package
    node server/src/seed.ts --export
    if ($LASTEXITCODE) { throw 'Cannot create the device catalogue' }
    $server = @{}
    foreach ($file in 'Dockerfile','.dockerignore','package.json','package-lock.json','tsconfig.json','compose.host.yaml','deploy.sh','dev-grants.sql','PLAYTEST.md','release/scene.json','release/playtest-v2.tsv') {
        $server[$file] = "server/$file"
    }
    foreach ($file in Get-ChildItem -File -Path 'server/src/*.ts','server/sql/*.sql') {
        $server[($file.Directory.Name + '/' + $file.Name)] = $file.FullName
    }
    $driver = @{
        'CRNDriver.exe' = 'client/driver/bin/package/CRNDriver.exe'
        'README.md' = 'client/driver/README.md'
        'CRNCollector/Scripts/playtest-v2.tsv' = 'protocols/playtest-v2.tsv'
        'CRNCollector/crn-br406-preview-v1.tsv' = 'datas/crn-br406-preview-v1.tsv'
    }
    foreach ($file in Get-ChildItem -File -Path 'luas/CRNCollector/Scripts/*.lua') {
        $driver[('CRNCollector/Scripts/' + $file.Name)] = $file.FullName
    }
    function Publish([string]$name, [hashtable]$files) {
        $path = Join-Path $PSScriptRoot "datas/crn-$name-playtest.zip"
        $tmp = $path + '.' + [Guid]::NewGuid().ToString('N')
        $zip = [IO.Compression.ZipFile]::Open($tmp, [IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($key in ($files.Keys | Sort-Object)) {
                $source = (Resolve-Path -LiteralPath $files[$key]).Path
                if ($key -eq 'deploy.sh' -and [IO.File]::ReadAllText($source).Contains("`r")) { throw 'deploy.sh must use LF' }
                [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $source, $key) | Out-Null
            }
        } finally { $zip.Dispose() }
        Move-Item -LiteralPath $tmp -Destination $path -Force
        Write-Host $path
    }
    Publish 'server' $server
    Publish 'driver' $driver
} finally { Pop-Location }