[CmdletBinding()]
param(
    [string]$Commit = 'HEAD',
    [string]$OutputRoot = 'build/public-release'
)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Set-Location $repo

$resolvedCommit = (& git rev-parse --verify "$Commit^{commit}").Trim()
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($resolvedCommit)) {
    throw "Cannot resolve commit"
}

$required = @('README.md', 'CONTRIBUTING.md', 'SECURITY.md', 'PROVENANCE.md', 'THIRD_PARTY_NOTICES.md', 'pubspec.yaml', 'pubspec.lock', 'lib', 'android', 'test')
$denyPrefixes = @(
    'AGENTS.md', 'STATE.md', 'TASK_STATE.md', 'GOAL.md', 'PRODUCT.md', 'SITE_COMPAT.md',
    'docs/handoff/', 'build/', '.codex/', '.github/workflows/Release.yml', 'scripts/github_release.sh'
)

$tracked = @(& git ls-tree -r --name-only $resolvedCommit)
if ($LASTEXITCODE -ne 0 -or $tracked.Count -eq 0) { throw 'Commit has no tracked files' }
$deniedTracked = @($tracked | Where-Object {
        $path = $_
        $denyPrefixes | Where-Object { $path -eq $_ -or $path.StartsWith($_) }
    })

$out = Join-Path $repo $OutputRoot
if (Test-Path $out) { Remove-Item -LiteralPath $out -Recurse -Force }
New-Item -ItemType Directory -Path $out | Out-Null
$archive = Join-Path $out ("wnacg-source-{0}.zip" -f $resolvedCommit.Substring(0, 12))

$archiveArgs = @('archive', '--format=zip', "--output=$archive", $resolvedCommit, '--', '.')
foreach ($prefix in $denyPrefixes) { $archiveArgs += ":(exclude)$prefix" }
& git @archiveArgs
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $archive)) { throw 'git archive failed' }

$extract = Join-Path $out '_check'
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::ExtractToDirectory($archive, $extract)
$root = Get-Item -LiteralPath $extract

foreach ($item in $required) {
    if (-not (Test-Path (Join-Path $root.FullName $item))) { throw "Required public entry is missing: $item" }
}
$archiveEntries = Get-ChildItem -LiteralPath $root.FullName -Recurse -File | ForEach-Object { $_.FullName.Substring($root.FullName.Length + 1).Replace('\', '/') }
$leaks = @($archiveEntries | Where-Object {
        $entry = $_
        $denyPrefixes | Where-Object { $entry -eq $_ -or $entry.StartsWith($_) }
    })
if ($leaks.Count -gt 0) { throw "Archive contains denied paths: $($leaks.Count)" }

$missingLinks = [System.Collections.Generic.List[string]]::new()
$markdownFiles = @(Get-ChildItem -LiteralPath $root.FullName -Recurse -File -Filter '*.md')
foreach ($markdown in $markdownFiles) {
    $source = $markdown.FullName
    $text = Get-Content -LiteralPath $source -Raw
    foreach ($match in [regex]::Matches($text, '\[[^\]]+\]\(([^)]+)\)')) {
        $link = $match.Groups[1].Value.Trim()
        if ([string]::IsNullOrWhiteSpace($link) -or $link -match '^(https?:|mailto:|#)') { continue }
        $target = (($link -split '#', 2)[0] -split '\?', 2)[0]
        if ([string]::IsNullOrWhiteSpace($target)) { continue }
        if (-not (Test-Path -LiteralPath (Join-Path $markdown.DirectoryName $target))) {
            $missingLinks.Add("$($markdown.Name):$link")
        }
    }
}
if ($missingLinks.Count -gt 0) { throw "Missing relative Markdown links: $($missingLinks.Count)" }

Remove-Item -LiteralPath $extract -Recurse -Force
$hash = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash
$files = @($tracked | Where-Object {
        $path = $_
        -not ($denyPrefixes | Where-Object { $path -eq $_ -or $path.StartsWith($_) })
    })
[ordered]@{
    commit = $resolvedCommit
    archive = (Split-Path $archive -Leaf)
    sha256 = $hash
    fileCount = $files.Count
    excludedTrackedCount = $deniedTracked.Count
    generatedAtUtc = [DateTime]::UtcNow.ToString('o')
    exclusions = $denyPrefixes
} | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $out 'manifest.json') -Encoding UTF8
"PUBLIC_SOURCE_READY $archive files=$($files.Count) sha256=$hash"
