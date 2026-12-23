# Carga en GitHub los secrets que usan los workflows "Play release" y "Play manage".
# Los valores van directo de tu disco a GitHub (gh secret set por stdin): no se
# imprimen ni quedan en el historial.
#
# Uso (desde la raíz del repo):
#   .\scripts\play-secrets.ps1 -ServiceAccountJson "$HOME\Downloads\triplesapp-xxxx.json"
#   .\scripts\play-secrets.ps1 -Keystore "C:\ruta\upload-keystore.jks"
# Se pueden pasar los dos juntos. Con -Keystore pide alias y contraseñas.
# Sin parámetros solo sube dart_defines.json.

param(
    [string]$ServiceAccountJson,
    [string]$Keystore,
    [switch]$BorrarJson
)

$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot

function Set-RepoSecret([string]$Name, [string]$Value) {
    if ([string]::IsNullOrEmpty($Value)) { throw "Valor vacío para $Name" }
    $Value | gh secret set $Name --repo BuschFranco/1of1
    if ($LASTEXITCODE -ne 0) { throw "No se pudo cargar $Name" }
    Write-Host "  $Name cargado"
}

function Read-Plain([string]$Prompt) {
    $sec = Read-Host -Prompt $Prompt -AsSecureString
    $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
    try { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
}

# dart_defines.json (Maps key + URL del backend)
$defines = Join-Path $repoRoot 'app\dart_defines.json'
if (Test-Path $defines) {
    Set-RepoSecret 'DART_DEFINES_JSON' (Get-Content $defines -Raw)
} else {
    Write-Warning "No encontré $defines; DART_DEFINES_JSON no se cargó"
}

# Cuenta de servicio de Google Play
if ($ServiceAccountJson) {
    $json = Get-Content $ServiceAccountJson -Raw
    if ($json -notmatch '"client_email"\s*:\s*"play-publisher@') {
        throw 'Ese JSON no parece la clave de play-publisher'
    }
    Set-RepoSecret 'PLAY_SERVICE_ACCOUNT_JSON' $json
    if ($BorrarJson) {
        Remove-Item $ServiceAccountJson -Confirm:$false
        Write-Host "  Borré $ServiceAccountJson"
    }
}

# Upload keystore
if ($Keystore) {
    $b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Resolve-Path $Keystore)))
    Set-RepoSecret 'UPLOAD_KEYSTORE_BASE64' $b64
    $alias = Read-Host -Prompt 'Alias de la clave (keyAlias)'
    Set-RepoSecret 'UPLOAD_KEY_ALIAS' $alias
    Set-RepoSecret 'UPLOAD_KEYSTORE_PASSWORD' (Read-Plain 'Contraseña del keystore (storePassword)')
    Set-RepoSecret 'UPLOAD_KEY_PASSWORD' (Read-Plain 'Contraseña de la clave (keyPassword)')
}

Write-Host 'Listo.'
