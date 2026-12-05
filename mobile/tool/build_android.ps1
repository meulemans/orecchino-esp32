#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('apk', 'appbundle')]
    [string] $Format = 'apk'
)

$ErrorActionPreference = 'Stop'
$mobileRoot = Split-Path -Parent $PSScriptRoot
$signingFile = Join-Path $mobileRoot 'android/key.properties'

if (-not (Test-Path -LiteralPath $signingFile -PathType Leaf)) {
    throw "Signing configuration missing at '$signingFile'. Restore your original key.properties and the keystore it refers to before building a release."
}

$flutter = Get-Command flutter -CommandType Application -ErrorAction SilentlyContinue
if (-not $flutter) {
    throw 'Flutter was not found on PATH. Install Flutter and run flutter doctor -v to check your Android toolchain.'
}

$originalPubCache = $env:PUB_CACHE
Push-Location -LiteralPath $mobileRoot
try {
    $pubCache = $originalPubCache
    if (-not $pubCache) {
        $pubCache = Join-Path $env:LOCALAPPDATA 'Pub/Cache'
    }
    if ([IO.Path]::GetPathRoot([IO.Path]::GetFullPath($pubCache)) -ne [IO.Path]::GetPathRoot($mobileRoot)) {
        # Kotlin needs the plugin sources and Android build on the same drive.
        $env:PUB_CACHE = Join-Path $mobileRoot '.pub-cache'
    }

    # Gradle validates the configured keystore using the same Java Properties
    # parser as signing, including relative paths and escaped Windows paths.
    & $flutter.Source build $Format --release
    if ($LASTEXITCODE -ne 0) {
        throw "Flutter $Format release build failed with exit code $LASTEXITCODE. See the build output above."
    }
}
finally {
    $env:PUB_CACHE = $originalPubCache
    Pop-Location
}
