# One-time: generates the self-signed code-signing certificate used to sign
# ViStream's app + installer, exports it to PFX/CER, and trusts it on THIS
# machine (imports the public cert into CurrentUser\Root so the signature
# validates locally without a warning).
#
# For a public release you do NOT run this — you use a CA-issued certificate
# instead (see README.md). This is dev-only.

$ErrorActionPreference = "Stop"
$here    = Split-Path -Parent $MyInvocation.MyCommand.Path
$pfxPath = Join-Path $here "vistream-selfsign.pfx"
$cerPath = Join-Path $here "vistream-selfsign.cer"
$pfxPass = "vistream-dev"

$secure = ConvertTo-SecureString -String $pfxPass -Force -AsPlainText

$cert = New-SelfSignedCertificate `
    -Type CodeSigningCert `
    -Subject "CN=ViStream, O=ViStream, C=IN" `
    -KeyUsage DigitalSignature `
    -FriendlyName "ViStream Self-Signed (DEV)" `
    -CertStoreLocation "Cert:\CurrentUser\My" `
    -HashAlgorithm SHA256 `
    -NotAfter (Get-Date).AddYears(5)

Export-PfxCertificate -Cert "Cert:\CurrentUser\My\$($cert.Thumbprint)" -FilePath $pfxPath -Password $secure | Out-Null
Export-Certificate  -Cert "Cert:\CurrentUser\My\$($cert.Thumbprint)" -FilePath $cerPath | Out-Null

# Trust it locally (bypasses the confirmation dialog via the X509Store API).
$pub = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 $cerPath
foreach ($storeName in @("Root", "TrustedPublisher")) {
    $store = New-Object System.Security.Cryptography.X509Certificates.X509Store($storeName, "CurrentUser")
    $store.Open("ReadWrite")
    $store.Add($pub)
    $store.Close()
}

Write-Host "Created + trusted self-signed cert:"
Write-Host "  Thumbprint: $($cert.Thumbprint)"
Write-Host "  PFX: $pfxPath"
Write-Host "  CER: $cerPath"
