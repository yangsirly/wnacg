<#
.SYNOPSIS
    Idempotently copies OpenCC ver.1.1.9 dictionary files and license into lib/assets/.

.DESCRIPTION
    Copies STCharacters.txt, TSCharacters.txt, STPhrases.txt, TSPhrases.txt, and
    LICENSE (as OpenCC-LICENSE.txt, with source attribution and license notice)
    from a local staging directory (default: $env:TEMP\wnacg-tools) into the
    project's lib/assets/ root directory.

    Offline-only: makes no network requests and does not modify pubspec.yaml.

.NOTES
    Upstream project : OpenCC (Open Chinese Convert)
    Upstream version : ver.1.1.9
    Upstream URL     : https://github.com/BYVoid/OpenCC
    License          : Apache License, Version 2.0
#>
[CmdletBinding()]
param(
    [string]$SourceDir = (Join-Path $env:TEMP 'wnacg-tools'),
    [string]$TargetDir = (Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'lib') 'assets')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$SourceDir = [System.IO.Path]::GetFullPath($SourceDir)
$TargetDir = [System.IO.Path]::GetFullPath($TargetDir)

if (-not (Test-Path -LiteralPath $SourceDir -PathType Container)) {
    throw "OpenCC source directory not found: $SourceDir"
}

$dictFiles = @(
    'STCharacters.txt',
    'TSCharacters.txt',
    'STPhrases.txt',
    'TSPhrases.txt'
)

# Validate all 5 required source files exist and are non-empty before writing anything.
$requiredFiles = $dictFiles + @('LICENSE')
foreach ($fileName in $requiredFiles) {
    $srcPath = Join-Path $SourceDir $fileName
    if (-not (Test-Path -LiteralPath $srcPath -PathType Leaf)) {
        throw "Required OpenCC file missing: $srcPath"
    }
    $item = Get-Item -LiteralPath $srcPath
    if ($item.Length -le 0) {
        throw "Required OpenCC file is empty: $srcPath"
    }
}

if (-not (Test-Path -LiteralPath $TargetDir -PathType Container)) {
    New-Item -ItemType Directory -Path $TargetDir -Force | Out-Null
}

function Test-BytesEqual {
    param(
        [byte[]]$Left,
        [byte[]]$Right
    )
    if ($null -eq $Left -or $null -eq $Right -or $Left.Length -ne $Right.Length) {
        return $false
    }
    for ($i = 0; $i -lt $Left.Length; $i++) {
        if ($Left[$i] -ne $Right[$i]) {
            return $false
        }
    }
    return $true
}

$copiedCount = 0
$unchangedCount = 0

foreach ($fileName in $dictFiles) {
    $srcPath = Join-Path $SourceDir $fileName
    $dstPath = Join-Path $TargetDir $fileName

    $needsCopy = $true
    if (Test-Path -LiteralPath $dstPath -PathType Leaf) {
        $srcHash = (Get-FileHash -LiteralPath $srcPath -Algorithm SHA256).Hash
        $dstHash = (Get-FileHash -LiteralPath $dstPath -Algorithm SHA256).Hash
        if ($srcHash -eq $dstHash) {
            $needsCopy = $false
        }
    }

    if ($needsCopy) {
        Copy-Item -LiteralPath $srcPath -Destination $dstPath -Force
        Write-Host "[COPIED]    $fileName -> $dstPath"
        $copiedCount++
    } else {
        Write-Host "[UNCHANGED] $fileName"
        $unchangedCount++
    }
}

# Build OpenCC-LICENSE.txt with source attribution and license notice + full upstream LICENSE.
$srcLicensePath = Join-Path $SourceDir 'LICENSE'
$dstLicensePath = Join-Path $TargetDir 'OpenCC-LICENSE.txt'

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$upstreamLicense = [System.IO.File]::ReadAllText($srcLicensePath, [System.Text.Encoding]::UTF8)
$upstreamLicense = $upstreamLicense -replace "`r`n", "`n" -replace "`r", "`n"
$upstreamLicense = $upstreamLicense.TrimStart([char]0xFEFF)

$attributionHeader = @(
    'OpenCC Dictionary Attribution and License Notice'
    '================================================'
    'Project : OpenCC (Open Chinese Convert)'
    'Version : ver.1.1.9'
    'Source  : https://github.com/BYVoid/OpenCC'
    'License : Apache License, Version 2.0'
    'Files   : STCharacters.txt, TSCharacters.txt, STPhrases.txt, TSPhrases.txt'
    ''
    'The dictionary files listed above are redistributed from OpenCC ver.1.1.9'
    'under the terms of the Apache License, Version 2.0 reproduced below.'
    ''
    '------------------------------------------------------------------------'
    ''
) -join "`n"

$licenseContent = $attributionHeader + $upstreamLicense
if (-not $licenseContent.EndsWith("`n")) {
    $licenseContent += "`n"
}
$expectedLicenseBytes = $utf8NoBom.GetBytes($licenseContent)

$licenseNeedsWrite = $true
if (Test-Path -LiteralPath $dstLicensePath -PathType Leaf) {
    $existingLicenseBytes = [System.IO.File]::ReadAllBytes($dstLicensePath)
    if (Test-BytesEqual -Left $existingLicenseBytes -Right $expectedLicenseBytes) {
        $licenseNeedsWrite = $false
    }
}

if ($licenseNeedsWrite) {
    [System.IO.File]::WriteAllBytes($dstLicensePath, $expectedLicenseBytes)
    Write-Host "[COPIED]    OpenCC-LICENSE.txt -> $dstLicensePath"
    $copiedCount++
} else {
    Write-Host "[UNCHANGED] OpenCC-LICENSE.txt"
    $unchangedCount++
}

Write-Host "Done. Copied/Updated: $copiedCount, Unchanged: $unchangedCount (Target: $TargetDir)"
