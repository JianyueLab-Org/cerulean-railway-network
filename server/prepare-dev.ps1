$ErrorActionPreference = 'Stop'
$private = Join-Path $PSScriptRoot '.local'
if (!(Test-Path -LiteralPath $private)) {
    $directory = New-Item -ItemType Directory -Path $private
    $access = Get-Acl -LiteralPath $directory.FullName
    $access.SetAccessRuleProtection($true, $false)
    $owner = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $access.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($owner,'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
    Set-Acl -LiteralPath $directory.FullName -AclObject $access
}
$random = [Security.Cryptography.RandomNumberGenerator]::Create()
foreach ($name in 'db-user','db-root','invite') {
    $target = Join-Path $private $name
    if (!(Test-Path -LiteralPath $target)) {
        $bytes = New-Object byte[] 24
        $random.GetBytes($bytes)
        [IO.File]::WriteAllText($target, [Convert]::ToBase64String($bytes).Replace('+','-').Replace('/','_'))
    }
}
$random.Dispose()
$pfx = Join-Path $private 'dev.pfx'
$public = Join-Path $private 'server.cer'
if (!(Test-Path -LiteralPath $pfx) -and !(Test-Path -LiteralPath $public)) {
    $rsa = [Security.Cryptography.RSACng]::new(3072)
    $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=CRN development', $rsa,
        [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $san = [Security.Cryptography.X509Certificates.SubjectAlternativeNameBuilder]::new()
    $san.AddDnsName('localhost')
    $san.AddIpAddress([Net.IPAddress]::Loopback)
    $request.CertificateExtensions.Add($san.Build())
    $cert = $request.CreateSelfSigned([DateTimeOffset]::UtcNow.AddMinutes(-5), [DateTimeOffset]::UtcNow.AddDays(90))
    [IO.File]::WriteAllBytes($pfx, $cert.Export([Security.Cryptography.X509Certificates.X509ContentType]::Pfx,''))
    [IO.File]::WriteAllBytes($public, $cert.RawData)
    $cert.Dispose()
    $rsa.Dispose()
}
if (!(Test-Path $pfx) -or !(Test-Path $public)) { throw 'Incomplete CRN certificate pair' }
Write-Host 'CRN private development files ready (local only).'