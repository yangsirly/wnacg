[CmdletBinding()]
param(
    [string]$Commit = 'HEAD',
    [string]$OutputRoot
)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
Set-Location $repo

$resolvedCommit = ([string](& git rev-parse --verify "$Commit^{commit}")).Trim()
if ($LASTEXITCODE -ne 0 -or $resolvedCommit -notmatch '\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z') {
    throw "Cannot resolve commit"
}
$resolvedTree = ([string](& git rev-parse --verify "$resolvedCommit^{tree}")).Trim()
if ($LASTEXITCODE -ne 0 -or $resolvedTree -notmatch '\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z') {
    throw 'Cannot resolve commit tree'
}
$commitMtime = ([string](& git show -s --format=%cI $resolvedCommit)).Trim()
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($commitMtime)) {
    throw 'Cannot resolve commit timestamp'
}

$required = @('README.md', 'CONTRIBUTING.md', 'SECURITY.md', 'PROVENANCE.md', 'THIRD_PARTY_NOTICES.md', 'pubspec.yaml', 'pubspec.lock', 'lib', 'android', 'test')
$denyPrefixes = @(
    'AGENTS.md', 'CLAUDE.md', 'GEMINI.md', 'STATE.md', 'TASK_STATE.md', 'GOAL.md', 'PRODUCT.md', 'SITE_COMPAT.md',
    'docs/handoff/', 'build/', '.codex/', '.claude/', '.agents/', '.gemini/', '.agent/', '.orca/', 'graphify-out/',
    '.github/workflows/Release.yml', 'scripts/github_release.sh', 'test/github_release_test.py'
)

$tracked = @(& git ls-tree -r --name-only $resolvedCommit)
if ($LASTEXITCODE -ne 0 -or $tracked.Count -eq 0) { throw 'Commit has no tracked files' }
$deniedTracked = @($tracked | Where-Object {
        $path = $_
        $denyPrefixes | Where-Object { $path -eq $_ -or $path.StartsWith($_) }
    })

$buildRoot = [System.IO.Path]::GetFullPath((Join-Path $repo 'build'))
if (Test-Path -LiteralPath $buildRoot) {
    $buildItem = Get-Item -LiteralPath $buildRoot -Force
    if (-not $buildItem.PSIsContainer -or
        ($buildItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'Repository build path must be an ordinary directory, not a file or reparse point'
    }
} else {
    New-Item -ItemType Directory -Path $buildRoot | Out-Null
    $buildItem = Get-Item -LiteralPath $buildRoot -Force
    if (-not $buildItem.PSIsContainer -or
        ($buildItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'Created repository build path is not an ordinary directory'
    }
}

if ([string]::IsNullOrWhiteSpace($OutputRoot)) {
    $runId = [guid]::NewGuid().ToString('N').Substring(0, 8)
    $OutputRoot = "build/public-release-$($resolvedCommit.Substring(0, 12))-$runId"
} else {
    if ([System.IO.Path]::IsPathRooted($OutputRoot)) { throw 'OutputRoot must be a relative path under build/' }
    $segments = @($OutputRoot -split '[\\/]')
    if ($segments.Count -lt 2 -or $segments[0] -cne 'build' -or
        @($segments | Where-Object { $_ -eq '' -or $_ -eq '.' -or $_ -eq '..' }).Count -gt 0) {
        throw 'OutputRoot must be a new strict subdirectory of build/'
    }
}

$out = [System.IO.Path]::GetFullPath((Join-Path $repo $OutputRoot))
$buildPrefix = $buildRoot.TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar) + [System.IO.Path]::DirectorySeparatorChar
if (-not $out.StartsWith($buildPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'OutputRoot must resolve to a strict subdirectory of repository build/'
}
if (Test-Path -LiteralPath $out) { throw 'OutputRoot already exists; refusing to overwrite existing data' }

# Check every existing ancestor below build/ before creating anything. This blocks
# junctions and symlinks from redirecting output outside the repository.
$relativeToBuild = $out.Substring($buildPrefix.Length)
$parentSegments = @($relativeToBuild -split '[\\/]')
$current = $buildRoot
for ($i = 0; $i -lt ($parentSegments.Count - 1); $i++) {
    $current = Join-Path $current $parentSegments[$i]
    if (Test-Path -LiteralPath $current) {
        $item = Get-Item -LiteralPath $current -Force
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or -not $item.PSIsContainer) {
            throw 'OutputRoot parent contains a reparse point or non-directory'
        }
    }
}

$parent = Split-Path -Parent $out
if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
    New-Item -ItemType Directory -Path $parent | Out-Null
}
# Re-check after parent creation, then exclusively create the fresh run directory.
$current = $buildRoot
for ($i = 0; $i -lt ($parentSegments.Count - 1); $i++) {
    $current = Join-Path $current $parentSegments[$i]
    $item = Get-Item -LiteralPath $current -Force
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or -not $item.PSIsContainer) {
        throw 'OutputRoot parent contains a reparse point or non-directory'
    }
}
New-Item -ItemType Directory -Path $out | Out-Null
$outItem = Get-Item -LiteralPath $out -Force
if (($outItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or
    -not $outItem.FullName.StartsWith($buildPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw 'Created OutputRoot is redirected or outside repository build/'
}
$out = $outItem.FullName
$archive = Join-Path $out ("wnacg-source-{0}.zip" -f $resolvedCommit.Substring(0, 12))

# Archive the tree to omit the private commit comment; retain commit timestamps.
$archiveArgs = @('archive', '--format=zip', "--mtime=$commitMtime", "--output=$archive", $resolvedTree, '--', '.')
foreach ($prefix in $denyPrefixes) { $archiveArgs += ":(exclude)$prefix" }
& git @archiveArgs
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $archive -PathType Leaf)) { throw 'git archive failed' }

$extract = Join-Path $out '_check'
$checkCreated = $false
try {
    if (Test-Path -LiteralPath $extract) { throw 'Transient _check path already exists; refusing to overwrite' }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    New-Item -ItemType Directory -Path $extract | Out-Null
    $checkCreated = $true
    [System.IO.Compression.ZipFile]::ExtractToDirectory($archive, $extract)
    $root = Get-Item -LiteralPath $extract

    foreach ($item in $required) {
        if (-not (Test-Path -LiteralPath (Join-Path $root.FullName $item))) { throw "Required public entry is missing: $item" }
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
} finally {
    if ($checkCreated) {
        $checkItem = Get-Item -LiteralPath $extract -Force -ErrorAction SilentlyContinue
        if ($null -ne $checkItem -and
            $checkItem.FullName.StartsWith(($out.TrimEnd([char[]]@('\', '/')) + [System.IO.Path]::DirectorySeparatorChar), [System.StringComparison]::OrdinalIgnoreCase) -and
            ($checkItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) {
            Remove-Item -LiteralPath $extract -Recurse -Force
        }
    }
}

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
