[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [int]$LoopExitCode = -1,

    [int]$MaxRetries = 4,

    [int]$RetryDelaySeconds = 15,

    [string]$ToolsRoot = '',

    [string]$ProjectRoot = '',

    [string]$LogPath = ''
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# --- Path Resolution & Safety Guards ---

if ([string]::IsNullOrWhiteSpace($ProjectRoot)) {
    $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
    if ((Split-Path -Leaf $scriptDir) -ieq 'tool') {
        $ProjectRoot = Split-Path -Parent $scriptDir
    } else {
        $ProjectRoot = (Get-Location).Path
    }
}
$ProjectRoot = [System.IO.Path]::GetFullPath($ProjectRoot).TrimEnd('\')

if ([string]::IsNullOrWhiteSpace($ToolsRoot)) {
    $ToolsRoot = Join-Path $env:TEMP 'wnacg-tools'
}
$ToolsRoot = [System.IO.Path]::GetFullPath($ToolsRoot).TrimEnd('\')

$BuildCopyRoot   = Join-Path $ToolsRoot 'android-build'
$FlutterBin      = Join-Path $ToolsRoot 'flutter\bin'
$FlutterBat      = Join-Path $FlutterBin 'flutter.bat'
$JavaHomeTarget  = Join-Path $env:USERPROFILE '.jdks\corretto-21.0.3'
$JdkBin          = Join-Path $JavaHomeTarget 'bin'
$AndroidSdk      = Join-Path $ToolsRoot 'android-sdk'
$GradleUserHome  = Join-Path $ToolsRoot 'gradle-home'
$BuildTools35    = Join-Path $AndroidSdk 'build-tools\35.0.0'
$Platform35      = Join-Path $AndroidSdk 'platforms\android-35'
$DeliveryLogsDir = Join-Path $ToolsRoot 'delivery-logs'
$ProjectBuildDir = Join-Path $ProjectRoot 'build'
$JtmpDir         = Join-Path $ProjectBuildDir 'jtmp'
$PreviewApkPath  = Join-Path $ProjectBuildDir 'wnacg-lite-arm64-preview.apk'
$ReportPath      = Join-Path $ProjectBuildDir 'android-acceptance.md'

function Assert-PathWithin {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$AllowedRoot
    )
    $fullPath = [System.IO.Path]::GetFullPath($Path)
    $fullRoot = [System.IO.Path]::GetFullPath($AllowedRoot).TrimEnd('\') + '\'
    if (-not $fullPath.StartsWith($fullRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Safety guard blocked path outside allowed root: $fullPath"
    }
}

function Ensure-Directory {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$AllowedRoot
    )
    Assert-PathWithin -Path $Path -AllowedRoot $AllowedRoot
    if (-not (Test-Path -LiteralPath $Path)) {
        [void](New-Item -ItemType Directory -Path $Path -Force)
    }
}

# --- Environment Helpers (Process-Scoped Only) ---

function Get-ProxyFromEnv {
    $raw = $env:HTTPS_PROXY
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    $candidate = $raw.Trim()
    if ($candidate -notmatch '^[a-zA-Z][a-zA-Z0-9+\-.]*://') {
        $candidate = "http://$candidate"
    }
    $uri = $null
    if ([System.Uri]::TryCreate($candidate, [System.UriKind]::Absolute, [ref]$uri)) {
        if (-not [string]::IsNullOrWhiteSpace($uri.Host) -and $uri.Port -gt 0) {
            return [pscustomobject]@{
                Host = $uri.Host
                Port = $uri.Port
            }
        }
    }
    return $null
}

function Merge-JvmOptions {
    param(
        [string]$Existing,
        [string[]]$Required
    )
    $keys = @{}
    foreach ($opt in $Required) {
        if ($opt -match '^-D([^=]+)=') {
            $keys[$Matches[1]] = $true
        }
    }

    $kept = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($Existing)) {
        foreach ($token in ($Existing -split '\s+')) {
            if ([string]::IsNullOrWhiteSpace($token)) { continue }
            if ($token -match '^-D([^=]+)=' -and $keys.ContainsKey($Matches[1])) {
                continue
            }
            [void]$kept.Add($token)
        }
    }
    foreach ($opt in $Required) {
        [void]$kept.Add($opt)
    }
    return ($kept -join ' ')
}

function Prepend-PathEntries {
    param(
        [string]$CurrentPath,
        [string[]]$Entries
    )
    $existingParts = @()
    if (-not [string]::IsNullOrWhiteSpace($CurrentPath)) {
        $existingParts = @($CurrentPath -split ';' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    }
    $result = New-Object System.Collections.Generic.List[string]
    $seen = @{}
    foreach ($e in ($Entries + $existingParts)) {
        $norm = $e.TrimEnd('\').ToLowerInvariant()
        if (-not $seen.ContainsKey($norm)) {
            $seen[$norm] = $true
            [void]$result.Add($e)
        }
    }
    return ($result -join ';')
}

function Invoke-NativeCommand {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$Arguments = @(),
        [string]$WorkingDirectory = '',
        [string]$CaptureLogPath = '',
        [switch]$StreamOutput
    )
    $lines = New-Object System.Collections.Generic.List[string]
    $writer = $null
    $pushed = $false
    $prevEap = $ErrorActionPreference

    try {
        if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) {
            Push-Location -LiteralPath $WorkingDirectory
            $pushed = $true
        }
        if (-not [string]::IsNullOrWhiteSpace($CaptureLogPath)) {
            $writer = New-Object System.IO.StreamWriter($CaptureLogPath, $false, (New-Object System.Text.UTF8Encoding($false)))
        }

        $ErrorActionPreference = 'Continue'
        $global:LASTEXITCODE = 0
        & $FilePath @Arguments 2>&1 | ForEach-Object {
            $text = $_.ToString()
            [void]$lines.Add($text)
            if ($null -ne $writer) { $writer.WriteLine($text) }
            if ($StreamOutput) { Write-Host $text }
        }
        $code = $LASTEXITCODE
        return [pscustomobject]@{
            ExitCode = $code
            Lines    = @($lines.ToArray())
        }
    } finally {
        $ErrorActionPreference = $prevEap
        if ($null -ne $writer) {
            $writer.Flush()
            $writer.Dispose()
        }
        if ($pushed) {
            Pop-Location
        }
    }
}

# --- Source Parity & Safe Sync ---

function Get-TrackedFileInventory {
    param([Parameter(Mandatory = $true)][string]$RootDir)

    $rootFull = [System.IO.Path]::GetFullPath($RootDir).TrimEnd('\')
    $map = @{}

    $trackedDirs = @('lib', 'android\app\src')
    if (Test-Path -LiteralPath (Join-Path $ProjectRoot 'third_party')) {
        $trackedDirs += 'third_party'
    }

    $trackedSingleFiles = @(
        'pubspec.yaml',
        'pubspec.lock',
        'android\build.gradle.kts',
        'android\build.gradle',
        'android\settings.gradle.kts',
        'android\settings.gradle',
        'android\gradle.properties',
        'android\app\build.gradle.kts',
        'android\app\build.gradle',
        'android\app\proguard-rules.pro',
        'android\gradle\wrapper\gradle-wrapper.properties',
        'android\gradle\wrapper\gradle-wrapper.jar'
    )

    foreach ($relDir in $trackedDirs) {
        $absDir = Join-Path $rootFull $relDir
        if (-not (Test-Path -LiteralPath $absDir)) { continue }
        $files = @(Get-ChildItem -LiteralPath $absDir -Recurse -File -ErrorAction SilentlyContinue)
        foreach ($f in $files) {
            $rel = $f.FullName.Substring($rootFull.Length).TrimStart('\', '/').Replace('\', '/')
            if ($rel -match '(?i)(^|/)GeneratedPluginRegistrant\.(java|kt)$') { continue }
            if ($rel -match '(?i)(^|/)\.dart_tool(/|$)') { continue }
            if ($rel -match '(?i)(^|/)build(/|$)') { continue }
            if ($rel -ieq 'android/local.properties') { continue }
            $hash = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash
            $map[$rel] = $hash
        }
    }

    foreach ($relFile in $trackedSingleFiles) {
        $absFile = Join-Path $rootFull $relFile
        if (-not (Test-Path -LiteralPath $absFile)) { continue }
        $rel = $relFile.Replace('\', '/')
        $hash = (Get-FileHash -LiteralPath $absFile -Algorithm SHA256).Hash
        $map[$rel] = $hash
    }

    return $map
}

function Compare-SourceParity {
    param(
        [Parameter(Mandatory = $true)][string]$SrcRoot,
        [Parameter(Mandatory = $true)][string]$DstRoot
    )

    $srcInv = Get-TrackedFileInventory -RootDir $SrcRoot
    $dstInv = Get-TrackedFileInventory -RootDir $DstRoot

    $missingInCopy = New-Object System.Collections.Generic.List[string]
    $hashMismatch  = New-Object System.Collections.Generic.List[string]
    $extraInCopy   = New-Object System.Collections.Generic.List[string]

    foreach ($k in ($srcInv.Keys | Sort-Object)) {
        if (-not $dstInv.ContainsKey($k)) {
            [void]$missingInCopy.Add($k)
        } elseif ($srcInv[$k] -ne $dstInv[$k]) {
            [void]$hashMismatch.Add($k)
        }
    }
    foreach ($k in ($dstInv.Keys | Sort-Object)) {
        if (-not $srcInv.ContainsKey($k)) {
            [void]$extraInCopy.Add($k)
        }
    }

    $pubspecLockChanged = ($missingInCopy -contains 'pubspec.lock') -or ($hashMismatch -contains 'pubspec.lock')
    $isConsistent = ($missingInCopy.Count -eq 0) -and ($hashMismatch.Count -eq 0) -and ($extraInCopy.Count -eq 0)

    return [pscustomobject]@{
        SourceFileCount    = $srcInv.Count
        CopyFileCount      = $dstInv.Count
        MissingInCopy      = @($missingInCopy.ToArray())
        HashMismatch       = @($hashMismatch.ToArray())
        ExtraInCopy        = @($extraInCopy.ToArray())
        PubspecLockChanged = $pubspecLockChanged
        IsConsistent       = $isConsistent
    }
}

function Sync-NecessaryProjectFiles {
    param(
        [Parameter(Mandatory = $true)][string]$SrcRoot,
        [Parameter(Mandatory = $true)][string]$DstRoot,
        [Parameter(Mandatory = $true)][string[]]$RelativePaths
    )

    $synced = New-Object System.Collections.Generic.List[string]
    foreach ($rel in $RelativePaths) {
        $norm = $rel.Replace('\', '/')
        if ($norm -ieq 'android/local.properties') {
            throw "Refusing to overwrite isolated copy android/local.properties"
        }
        if ($norm -match '(?i)(^|/)GeneratedPluginRegistrant\.(java|kt)$') {
            continue
        }

        $srcFile = Join-Path $SrcRoot ($norm.Replace('/', '\'))
        $dstFile = Join-Path $DstRoot ($norm.Replace('/', '\'))
        Assert-PathWithin -Path $srcFile -AllowedRoot $SrcRoot
        Assert-PathWithin -Path $dstFile -AllowedRoot $DstRoot

        $dstParent = Split-Path -Parent $dstFile
        if (-not (Test-Path -LiteralPath $dstParent)) {
            Ensure-Directory -Path $dstParent -AllowedRoot $DstRoot
        }
        Copy-Item -LiteralPath $srcFile -Destination $dstFile -Force
        [void]$synced.Add($norm)
    }
    return @($synced.ToArray())
}

# --- Log Discovery & Diagnosis ---

function Find-LatestApkLog {
    param([string]$ExplicitPath)

    if (-not [string]::IsNullOrWhiteSpace($ExplicitPath)) {
        if (Test-Path -LiteralPath $ExplicitPath) {
            return (Get-Item -LiteralPath $ExplicitPath)
        }
        return $null
    }

    $searchDirs = @(
        $ProjectRoot,
        $ProjectBuildDir,
        (Join-Path $ProjectBuildDir 'logs'),
        $ToolsRoot,
        $BuildCopyRoot,
        (Join-Path $BuildCopyRoot 'build'),
        (Join-Path $ToolsRoot 'logs'),
        $DeliveryLogsDir
    )

    $found = @{}
    foreach ($d in $searchDirs) {
        if (-not (Test-Path -LiteralPath $d)) { continue }
        $items = @(Get-ChildItem -LiteralPath $d -Filter 'apk21-*.log' -File -ErrorAction SilentlyContinue)
        foreach ($item in $items) {
            $found[$item.FullName] = $item
        }
    }

    if ($found.Count -eq 0) { return $null }
    return @($found.Values | Sort-Object LastWriteTimeUtc -Descending)[0]
}

function Get-LogErrorSnippet {
    param(
        [string[]]$Lines,
        [int]$MaxLines = 45
    )
    if ($null -eq $Lines -or $Lines.Count -eq 0) { return @('(log is empty)') }

    $startIdx = -1
    for ($i = $Lines.Count - 1; $i -ge 0; $i--) {
        if ($Lines[$i] -match 'FAILURE:\s+Build failed with an exception|\*\s+What went wrong:|Target kernel_snapshot_program failed|AAPT:\s+error:|Android resource linking failed|Manifest merger failed') {
            $startIdx = [Math]::Max(0, $i - 2)
            break
        }
    }
    if ($startIdx -lt 0) {
        $startIdx = [Math]::Max(0, $Lines.Count - $MaxLines)
    }

    $endIdx = [Math]::Min($Lines.Count - 1, $startIdx + $MaxLines - 1)
    return @($Lines[$startIdx..$endIdx])
}

function Diagnose-BuildLog {
    param(
        [Parameter(Mandatory = $true)][string]$PathToLog
    )

    $rawLines = Get-Content -LiteralPath $PathToLog -ErrorAction SilentlyContinue
    $lines = if ($null -eq $rawLines) { @() } else { @($rawLines) }
    $fullText = ($lines -join "`n")
    $snippet = Get-LogErrorSnippet -Lines $lines

    $sdk35PlatformReady = Test-Path -LiteralPath $Platform35
    $sdk35ToolsReady    = (Test-Path -LiteralPath (Join-Path $BuildTools35 'apksigner.bat')) -and
                          (Test-Path -LiteralPath (Join-Path $BuildTools35 'aapt.exe'))

    $hardNonNetworkPatterns = @(
        @{ Name = 'TLS certificate trust error (PKIX)'; Pattern = 'PKIX path building failed|unable to find valid certification path' },
        @{ Name = 'Insufficient disk space'; Pattern = 'No space left on device|There is not enough space on the disk' },
        @{ Name = 'Unaccepted Android SDK license'; Pattern = 'License for package .+ not accepted|You have not accepted the license agreements' },
        @{ Name = 'Dart / Flutter compilation error'; Pattern = 'Target kernel_snapshot_program failed|lib[\\/].+\.dart:\d+:\d+:\s*Error:' },
        @{ Name = 'Kotlin / Java compilation error'; Pattern = 'e:\s+file://|\.kt:\d+:\d+:\s*error:|\.java:\d+:\s*error:|Unresolved reference:|Compilation error\. See log' },
        @{ Name = 'Android resource / manifest / R8 error'; Pattern = 'AAPT:\s*error:|Android resource linking failed|Manifest merger failed|Missing classes detected while running R8|Duplicate class\s+' },
        @{ Name = 'Gradle / JDK / SDK configuration error'; Pattern = 'Unsupported class file major version|Minimum supported Gradle version|SDK location not found|Keystore file .+ not found|Failed to read key' }
    )

    foreach ($rule in $hardNonNetworkPatterns) {
        if ($fullText -match $rule.Pattern) {
            return [pscustomobject]@{
                Category  = 'NonNetwork'
                Retryable = $false
                Reason    = $rule.Name
                LogFile   = $PathToLog
                Snippet   = $snippet
            }
        }
    }

    if ($fullText -match "Failed to find target with hash string 'android-35'|platforms;android-35|Failed to find Build Tools revision 35\.0\.0|build-tools;35\.0\.0") {
        if ($sdk35PlatformReady -and $sdk35ToolsReady) {
            return [pscustomobject]@{
                Category  = 'Sdk35NowReady'
                Retryable = $true
                Reason    = 'Prior failure referenced SDK 35, which is now installed'
                LogFile   = $PathToLog
                Snippet   = $snippet
            }
        }
        return [pscustomobject]@{
            Category  = 'NonNetwork'
            Retryable = $false
            Reason    = "SDK 35 is still incomplete (platform35=$sdk35PlatformReady, buildTools35=$sdk35ToolsReady)"
            LogFile   = $PathToLog
            Snippet   = $snippet
        }
    }

    $networkPattern = @(
        'SSLHandshakeException',
        'javax\.net\.ssl\.SSLException',
        'Remote host terminated the handshake',
        'handshake_failure',
        'Connection reset',
        'SocketException',
        'SocketTimeoutException',
        'ConnectTimeoutException',
        'Read timed out',
        'Connection timed out',
        'UnknownHostException',
        'NoRouteToHostException',
        'Premature end of Content-Length',
        'TruncatedChunkException',
        'java\.io\.EOFException',
        'unexpected end of file from server',
        "Could not GET 'https://(dl\.google\.com|repo\.maven\.apache\.org|plugins\.gradle\.org|services\.gradle\.org|storage\.googleapis\.com)",
        "Could not HEAD 'https://(dl\.google\.com|repo\.maven\.apache\.org|plugins\.gradle\.org|services\.gradle\.org|storage\.googleapis\.com)",
        'Could not download .+\.(aar|jar|pom|module)',
        'Received status code 50[234] from server',
        '502 Bad Gateway',
        '503 Service Unavailable',
        '504 Gateway Timeout'
    ) -join '|'

    if ($fullText -match $networkPattern) {
        return [pscustomobject]@{
            Category  = 'TransientNetwork'
            Retryable = $true
            Reason    = 'Transient TLS handshake / Maven download / network failure detected'
            LogFile   = $PathToLog
            Snippet   = $snippet
        }
    }

    return [pscustomobject]@{
        Category  = 'NonNetwork'
        Retryable = $false
        Reason    = 'Unrecognized non-network build failure'
        LogFile   = $PathToLog
        Snippet   = $snippet
    }
}

# --- APK Verification & Acceptance ---

function Get-ExpectedApplicationId {
    $kts = Join-Path $ProjectRoot 'android\app\build.gradle.kts'
    $grv = Join-Path $ProjectRoot 'android\app\build.gradle'
    $target = if (Test-Path -LiteralPath $kts) { $kts } elseif (Test-Path -LiteralPath $grv) { $grv } else { $null }
    if ($null -eq $target) {
        throw 'Cannot locate android/app/build.gradle(.kts) to read expected applicationId'
    }
    $content = Get-Content -LiteralPath $target -Raw
    if ($content -match 'applicationId\s*=?\s*["'']([^"'']+)["'']') {
        return $Matches[1]
    }
    throw "Cannot parse applicationId from $target"
}

function Verify-ReleaseApk {
    param(
        [Parameter(Mandatory = $true)][string]$ApkPath,
        [Parameter(Mandatory = $true)][string]$ExpectedAppId
    )

    $aaptExe      = Join-Path $BuildTools35 'aapt.exe'
    $apksignerBat = Join-Path $BuildTools35 'apksigner.bat'
    if (-not (Test-Path -LiteralPath $aaptExe)) {
        throw "Missing build-tools 35.0.0 aapt.exe at $aaptExe"
    }
    if (-not (Test-Path -LiteralPath $apksignerBat)) {
        throw "Missing build-tools 35.0.0 apksigner.bat at $apksignerBat"
    }
    if (-not (Test-Path -LiteralPath $ApkPath)) {
        throw "APK file not found: $ApkPath"
    }

    # 1. aapt dump badging
    $badging = Invoke-NativeCommand -FilePath $aaptExe -Arguments @('dump', 'badging', $ApkPath)
    if ($badging.ExitCode -ne 0) {
        throw ("aapt dump badging failed (exit $($badging.ExitCode)): " + ($badging.Lines -join "`n"))
    }
    $badgingText = $badging.Lines -join "`n"

    $pkgLine = @($badging.Lines | Where-Object { $_ -match '^package:\s+' } | Select-Object -First 1) -join ''
    $pkgName = if ($pkgLine -match "name='([^']+)'") { $Matches[1] } else { '' }
    $verCode = if ($pkgLine -match "versionCode='([^']*)'") { $Matches[1] } else { '' }
    $verName = if ($pkgLine -match "versionName='([^']*)'") { $Matches[1] } else { '' }
    if ($pkgName -ne $ExpectedAppId) {
        throw "APK package ID mismatch: expected '$ExpectedAppId', got '$pkgName'"
    }

    $minSdk    = if ($badgingText -match "(?m)^sdkVersion:'([^']+)'") { $Matches[1] } else { 'unknown' }
    $targetSdk = if ($badgingText -match "(?m)^targetSdkVersion:'([^']+)'") { $Matches[1] } else { 'unknown' }
    $appLabel  = if ($badgingText -match "(?m)^application-label:'([^']+)'") { $Matches[1] } else { 'unknown' }
    $nativeCodeLine = @($badging.Lines | Where-Object { $_ -match '^native-code:' }) -join ' '

    $isDebuggable = ($badgingText -match '(?m)^application-debuggable\b')

    # Double-check AndroidManifest.xml debuggable flag via aapt dump xmltree
    $xmlTree = Invoke-NativeCommand -FilePath $aaptExe -Arguments @('dump', 'xmltree', $ApkPath, 'AndroidManifest.xml')
    if ($xmlTree.ExitCode -eq 0) {
        if (($xmlTree.Lines -join "`n") -match 'android:debuggable\([^)]*\)=\(type 0x12\)0xffffffff') {
            $isDebuggable = $true
        }
    }
    if ($isDebuggable) {
        throw 'APK is marked android:debuggable=true; expected a release APK'
    }

    # 2. aapt dump permissions
    $permRes = Invoke-NativeCommand -FilePath $aaptExe -Arguments @('dump', 'permissions', $ApkPath)
    if ($permRes.ExitCode -ne 0) {
        throw ("aapt dump permissions failed (exit $($permRes.ExitCode)): " + ($permRes.Lines -join "`n"))
    }
    $permSet = New-Object System.Collections.Generic.List[string]
    foreach ($line in ($permRes.Lines + $badging.Lines)) {
        if ($line -match "uses-permission(?:-sdk-23)?:\s*name='([^']+)'") {
            $p = $Matches[1]
            if (-not $permSet.Contains($p)) {
                [void]$permSet.Add($p)
            }
        }
    }

    # 3. ZIP content inspection (ARM64-only & Flutter AOT release proof)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [System.IO.Compression.ZipFile]::OpenRead($ApkPath)
    $abiMap = @{}
    $hasLibFlutter = $false
    $hasLibApp     = $false
    $hasKernelBlob = $false
    $hasManifest   = $false
    $hasClassesDex = $false
    $entryCount    = 0
    try {
        $entryCount = $zip.Entries.Count
        foreach ($entry in $zip.Entries) {
            $n = $entry.FullName
            if ($n -eq 'AndroidManifest.xml') { $hasManifest = $true }
            if ($n -match '^classes\d*\.dex$') { $hasClassesDex = $true }
            if ($n -eq 'lib/arm64-v8a/libflutter.so') { $hasLibFlutter = $true }
            if ($n -eq 'lib/arm64-v8a/libapp.so') { $hasLibApp = $true }
            if ($n -match '(?i)kernel_blob\.bin$') { $hasKernelBlob = $true }
            if ($n -match '^lib/([^/]+)/.+') {
                $abiMap[$Matches[1]] = $true
            }
        }
    } finally {
        $zip.Dispose()
    }

    $abis = @($abiMap.Keys | Sort-Object)
    if ($abis.Count -ne 1 -or $abis[0] -ne 'arm64-v8a') {
        throw ("APK native ABIs must be strictly arm64-v8a only; found: " + ($abis -join ', '))
    }
    if (-not ($hasManifest -and $hasClassesDex -and $hasLibFlutter -and $hasLibApp)) {
        throw "APK missing required Flutter ARM64 release entries (manifest=$hasManifest, dex=$hasClassesDex, libflutter=$hasLibFlutter, libapp=$hasLibApp)"
    }
    if ($hasKernelBlob) {
        throw 'APK contains kernel_blob.bin (debug/JIT artifact), not a pure release AOT build'
    }
    if (-not [string]::IsNullOrWhiteSpace($nativeCodeLine)) {
        if ($nativeCodeLine -notmatch "'arm64-v8a'" -or $nativeCodeLine -match "'(armeabi-v7a|x86|x86_64)'") {
            throw "aapt native-code check failed: $nativeCodeLine"
        }
    }

    # 4. apksigner signature verification
    $sigRes = Invoke-NativeCommand -FilePath $apksignerBat -Arguments @('verify', '--verbose', '--print-certs', $ApkPath)
    $sigText = $sigRes.Lines -join "`n"
    if ($sigRes.ExitCode -ne 0 -or $sigText -notmatch '(?m)^Verifies\b') {
        throw ("apksigner verify failed (exit $($sigRes.ExitCode)):`n$sigText")
    }

    $schemes = New-Object System.Collections.Generic.List[string]
    foreach ($line in $sigRes.Lines) {
        if ($line -match 'Verified using (v[\d\.]+) scheme.*:\s*true') {
            [void]$schemes.Add($Matches[1])
        }
    }
    $signerDn   = if ($sigText -match 'Signer #1 certificate DN:\s*(.+)') { $Matches[1].Trim() } else { 'unknown' }
    $certSha256 = if ($sigText -match 'Signer #1 certificate SHA-256 digest:\s*([0-9a-fA-F]+)') { $Matches[1].Trim().ToLowerInvariant() } else { 'unknown' }
    $isTestSign = ($signerDn -match 'CN=Android Debug')

    $fileInfo = Get-Item -LiteralPath $ApkPath
    $sha256   = (Get-FileHash -LiteralPath $ApkPath -Algorithm SHA256).Hash.ToLowerInvariant()

    return [pscustomobject]@{
        PackageId       = $pkgName
        VersionName     = $verName
        VersionCode     = $verCode
        AppLabel        = $appLabel
        MinSdk          = $minSdk
        TargetSdk       = $targetSdk
        Abis            = $abis
        ZipEntryCount   = $entryCount
        HasLibAppAot    = $hasLibApp
        HasLibFlutter   = $hasLibFlutter
        IsDebuggable    = $isDebuggable
        Permissions     = @($permSet.ToArray())
        SignVerified    = $true
        SignSchemes     = @($schemes.ToArray())
        SignerDn        = $signerDn
        CertSha256      = $certSha256
        IsTestSignature = $isTestSign
        SizeBytes       = $fileInfo.Length
        Sha256          = $sha256
    }
}

function Sanitize-NoUserInfo {
    param([string]$Text)
    $out = $Text
    $sensitive = @(
        $env:USERPROFILE,
        $env:TEMP,
        $env:TMP,
        $env:HOMEPATH,
        $env:USERNAME,
        $env:COMPUTERNAME
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and $_.Length -ge 2 } | Sort-Object Length -Descending

    foreach ($s in $sensitive) {
        $escaped = [System.Text.RegularExpressions.Regex]::Escape($s)
        $out = [System.Text.RegularExpressions.Regex]::Replace($out, $escaped, '<redacted>', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    }
    return $out
}

function Write-AcceptanceReport {
    param(
        [Parameter(Mandatory = $true)]$VerifyInfo,
        [Parameter(Mandatory = $true)]$ParityInfo,
        [Parameter(Mandatory = $true)][int]$InitialLoopExitCode,
        [Parameter(Mandatory = $true)][int]$RetryAttemptsUsed,
        [Parameter(Mandatory = $true)][bool]$ReusedExistingBuild,
        [Parameter(Mandatory = $true)][int]$SyncedFileCount
    )

    Assert-PathWithin -Path $ReportPath -AllowedRoot $ProjectBuildDir
    $sizeMb = [Math]::Round($VerifyInfo.SizeBytes / 1MB, 2)
    $utcNow = (Get-Date).ToUniversalTime().ToString('yyyy-MM-dd HH:mm:ss') + ' UTC'
    $signLabel = if ($VerifyInfo.IsTestSignature) {
        'Debug / Test key (signingConfigs.debug - preview/testing only, NOT for store release)'
    } else {
        'Custom signing certificate (verify keystore provenance before public release)'
    }
    $schemesText = if ($VerifyInfo.SignSchemes.Count -gt 0) { $VerifyInfo.SignSchemes -join ', ' } else { 'unknown' }
    $permLines = if ($VerifyInfo.Permissions.Count -gt 0) {
        ($VerifyInfo.Permissions | ForEach-Object { "- ``$_``" }) -join "`n"
    } else {
        '- (none declared)'
    }
    $parityStatus = if ($ParityInfo.IsConsistent) {
        "MATCH ($($ParityInfo.SourceFileCount) tracked files; generated plugin registrant & isolated local.properties excluded)"
    } else {
        "MISMATCH"
    }

    $md = @"
# Android ARM64 Preview Acceptance Report

- Generated: $utcNow
- Delivery Artifact: ``build/wnacg-lite-arm64-preview.apk``
- Build Mode: ``flutter build apk --release --no-pub --target-platform android-arm64 --split-debug-info=build/android-symbols``
- Source Parity: $parityStatus
- Build Execution: initial loop exit code = ``$InitialLoopExitCode``, reused existing build = ``$ReusedExistingBuild``, synced files = ``$SyncedFileCount``, retry attempts used = ``$RetryAttemptsUsed``

## Artifact Summary

| Field | Value |
| --- | --- |
| Package ID | ``$($VerifyInfo.PackageId)`` |
| App Label | ``$($VerifyInfo.AppLabel)`` |
| Version | ``$($VerifyInfo.VersionName)`` (versionCode ``$($VerifyInfo.VersionCode)``) |
| Build Type | Release AOT (``debuggable=false``, ``lib/arm64-v8a/libapp.so`` present, ``kernel_blob.bin`` absent) |
| Target ABI | ``$($VerifyInfo.Abis -join ', ')`` only (verified by ``aapt`` and ZIP entries) |
| Min / Target SDK | ``$($VerifyInfo.MinSdk)`` / ``$($VerifyInfo.TargetSdk)`` |
| File Size | $($VerifyInfo.SizeBytes) bytes ($sizeMb MB) |
| SHA256 | ``$($VerifyInfo.Sha256)`` (source & copied artifact hash verified identical) |
| ZIP Entries | $($VerifyInfo.ZipEntryCount) |

## Test Signing Verification

- ``apksigner verify`` (build-tools ``35.0.0``): **PASS**
- Enabled Signature Schemes: ``$schemesText``
- Signature Classification: $signLabel
- Signer #1 Certificate DN: ``$($VerifyInfo.SignerDn)``
- Signer #1 Certificate SHA-256: ``$($VerifyInfo.CertSha256)``

## Declared Permissions (Unchanged)

$permLines

## Unverified Items

- Not installed on any physical Android device or emulator (installation prohibited by delivery constraints).
- No runtime launch, UI rendering, navigation, reader, WebView, SQLite, or foreground download-service smoke tests executed.
- No runtime Android permission grant/denial flows verified (storage, notifications, foreground service).
- Not signed with a production release keystore; current artifact uses test/debug signing only.
- Non-ARM64 ABIs (``armeabi-v7a``, ``x86``, ``x86_64``) are intentionally excluded and unverified.
"@

    $sanitized = Sanitize-NoUserInfo -Text $md
    [System.IO.File]::WriteAllText($ReportPath, $sanitized, (New-Object System.Text.UTF8Encoding($false)))
}

# --- Main Execution ---

$savedEnv = @{
    PATH              = $env:PATH
    JAVA_HOME         = $env:JAVA_HOME
    ANDROID_HOME      = $env:ANDROID_HOME
    ANDROID_SDK_ROOT  = $env:ANDROID_SDK_ROOT
    GRADLE_USER_HOME  = $env:GRADLE_USER_HOME
    JAVA_TOOL_OPTIONS = $env:JAVA_TOOL_OPTIONS
    GRADLE_OPTS       = $env:GRADLE_OPTS
}

try {
    Write-Host '=== Android Delivery & Acceptance ==='
    Write-Host "LoopExitCode : $LoopExitCode"

    # Basic prerequisite checks
    if (-not (Test-Path -LiteralPath (Join-Path $ProjectRoot 'pubspec.yaml'))) {
        throw "Invalid ProjectRoot (pubspec.yaml not found): $ProjectRoot"
    }
    if (-not (Test-Path -LiteralPath $BuildCopyRoot)) {
        throw "Isolated build copy not found: $BuildCopyRoot"
    }
    if (-not (Test-Path -LiteralPath $FlutterBat)) {
        throw "Flutter binary not found: $FlutterBat"
    }
    if (-not (Test-Path -LiteralPath $JavaHomeTarget)) {
        throw "JDK not found: $JavaHomeTarget"
    }
    if (-not (Test-Path -LiteralPath $AndroidSdk)) {
        throw "Android SDK not found: $AndroidSdk"
    }

    Ensure-Directory -Path $ProjectBuildDir -AllowedRoot $ProjectRoot
    Ensure-Directory -Path $JtmpDir -AllowedRoot $ProjectBuildDir
    Ensure-Directory -Path $DeliveryLogsDir -AllowedRoot $ToolsRoot

    # Configure process-local build environment (never alters system proxy or disables TLS)
    $proxy = Get-ProxyFromEnv
    $proxyFlags = @()
    if ($null -ne $proxy) {
        $proxyFlags = @(
            "-Dhttp.proxyHost=$($proxy.Host)",
            "-Dhttp.proxyPort=$($proxy.Port)",
            "-Dhttps.proxyHost=$($proxy.Host)",
            "-Dhttps.proxyPort=$($proxy.Port)"
        )
        Write-Host "Proxy        : detected from HTTPS_PROXY ($($proxy.Host):$($proxy.Port))"
    } else {
        Write-Host 'Proxy        : HTTPS_PROXY not set (using direct network)'
    }

    $jtmpOpt = if ($JtmpDir -match '\s') { "-Djdk.net.unixdomain.tmpdir=`"$JtmpDir`"" } else { "-Djdk.net.unixdomain.tmpdir=$JtmpDir" }
    $javaToolRequired = @($jtmpOpt, '-Djava.net.preferIPv4Stack=true') + $proxyFlags
    $gradleRequired   = @('-Dorg.gradle.workers.max=2') + $proxyFlags

    $env:PATH              = Prepend-PathEntries -CurrentPath $env:PATH -Entries @($FlutterBin, $JdkBin)
    $env:JAVA_HOME         = $JavaHomeTarget
    $env:ANDROID_HOME      = $AndroidSdk
    $env:ANDROID_SDK_ROOT  = $AndroidSdk
    $env:GRADLE_USER_HOME  = $GradleUserHome
    $env:JAVA_TOOL_OPTIONS = Merge-JvmOptions -Existing $env:JAVA_TOOL_OPTIONS -Required $javaToolRequired
    $env:GRADLE_OPTS       = Merge-JvmOptions -Existing $env:GRADLE_OPTS -Required $gradleRequired

    # 1. Source & build-file parity check
    Write-Host '[1/4] Checking source & build-file parity (SHA256)...'
    $parity = Compare-SourceParity -SrcRoot $ProjectRoot -DstRoot $BuildCopyRoot
    Write-Host ("      Tracked files: project=$($parity.SourceFileCount), copy=$($parity.CopyFileCount), missing=$($parity.MissingInCopy.Count), mismatch=$($parity.HashMismatch.Count), extra=$($parity.ExtraInCopy.Count)")

    $apkCandidate = Join-Path $BuildCopyRoot 'build\app\outputs\flutter-apk\app-release.apk'
    $apkExists    = Test-Path -LiteralPath $apkCandidate
    $reusedBuild  = $false
    $retryCount   = 0
    $syncedCount  = 0

    # 2. Decision: Fast-path acceptance OR diagnose & bounded retry
    if ($LoopExitCode -eq 0 -and $parity.IsConsistent -and $apkExists) {
        Write-Host '[2/4] Prior loop succeeded, source parity matches, and APK exists -> fast-path acceptance.'
        $reusedBuild = $true
    } else {
        Write-Host '[2/4] Evaluating rebuild / retry decision...'

        if ($LoopExitCode -ne 0 -or -not $apkExists) {
            $latestLog = Find-LatestApkLog -ExplicitPath $LogPath
            if ($null -eq $latestLog) {
                Write-Host 'ERROR: No apk21-*.log found to diagnose prior failure. Pass -LogPath if located elsewhere.'
                exit 2
            }
            Write-Host "      Diagnosing latest log: $($latestLog.Name)"
            $diag = Diagnose-BuildLog -PathToLog $latestLog.FullName
            Write-Host "      Diagnosis: category=$($diag.Category), retryable=$($diag.Retryable), reason=$($diag.Reason)"

            if (-not $diag.Retryable) {
                Write-Host ''
                Write-Host '=== NON-NETWORK BUILD ERROR (ACTIONABLE SNIPPET) ==='
                Write-Host "Log: $($diag.LogFile)"
                Write-Host "Reason: $($diag.Reason)"
                foreach ($line in $diag.Snippet) { Write-Host $line }
                Write-Host '===================================================='
                exit 2
            }
        } else {
            Write-Host '      Prior loop exited 0, but isolated copy source differs from project; syncing necessary files and rebuilding.'
        }

        if (-not $parity.IsConsistent) {
            if ($parity.PubspecLockChanged) {
                Write-Host 'ERROR: pubspec.lock differs between project and isolated copy. Re-run pub get in isolated copy before --no-pub build.'
                exit 2
            }
            if ($parity.ExtraInCopy.Count -gt 0) {
                Write-Host 'ERROR: Isolated copy contains extra tracked files not present in project (script does not delete files):'
                foreach ($f in $parity.ExtraInCopy) { Write-Host "  - $f" }
                exit 2
            }
            $toSync = @($parity.MissingInCopy + $parity.HashMismatch)
            Write-Host "      Syncing $($toSync.Count) changed/missing project file(s) to isolated copy (preserving local.properties)..."
            $synced = Sync-NecessaryProjectFiles -SrcRoot $ProjectRoot -DstRoot $BuildCopyRoot -RelativePaths $toSync
            $syncedCount = $synced.Count
            $parity = Compare-SourceParity -SrcRoot $ProjectRoot -DstRoot $BuildCopyRoot
            if (-not $parity.IsConsistent) {
                throw 'Source parity still mismatched after syncing necessary project files.'
            }
            Write-Host '      Post-sync source parity verified: MATCH.'
        }

        $buildArgs = @(
            'build', 'apk',
            '--release',
            '--no-pub',
            '--target-platform', 'android-arm64',
            '--split-debug-info=build/android-symbols'
        )

        $buildSucceeded = $false
        $lastDiag = $null
        for ($attempt = 1; $attempt -le $MaxRetries; $attempt++) {
            $retryCount = $attempt
            $ts = Get-Date -Format 'yyyyMMdd-HHmmss'
            $attemptLog = Join-Path $DeliveryLogsDir "apk21-delivery-$ts-try$attempt.log"
            Write-Host "      Build attempt $attempt/$MaxRetries -> log: $attemptLog"

            $res = Invoke-NativeCommand -FilePath $FlutterBat -Arguments $buildArgs -WorkingDirectory $BuildCopyRoot -CaptureLogPath $attemptLog -StreamOutput
            if ($res.ExitCode -eq 0 -and (Test-Path -LiteralPath $apkCandidate)) {
                $buildSucceeded = $true
                break
            }

            $lastDiag = Diagnose-BuildLog -PathToLog $attemptLog
            Write-Host "      Attempt $attempt failed (exit $($res.ExitCode)): category=$($lastDiag.Category), retryable=$($lastDiag.Retryable), reason=$($lastDiag.Reason)"

            if (-not $lastDiag.Retryable) {
                Write-Host ''
                Write-Host '=== NON-NETWORK BUILD ERROR (ACTIONABLE SNIPPET) ==='
                Write-Host "Log: $($lastDiag.LogFile)"
                Write-Host "Reason: $($lastDiag.Reason)"
                foreach ($line in $lastDiag.Snippet) { Write-Host $line }
                Write-Host '===================================================='
                exit 2
            }

            if ($attempt -lt $MaxRetries) {
                $waitSec = $RetryDelaySeconds * $attempt
                Write-Host "      Transient network failure; waiting ${waitSec}s before next retry..."
                Start-Sleep -Seconds $waitSec
            }
        }

        if (-not $buildSucceeded) {
            Write-Host ''
            Write-Host "=== RETRIES EXHAUSTED ($MaxRetries/$MaxRetries) ==="
            if ($null -ne $lastDiag) {
                Write-Host "Last log: $($lastDiag.LogFile)"
                Write-Host "Reason: $($lastDiag.Reason)"
                foreach ($line in $lastDiag.Snippet) { Write-Host $line }
            }
            Write-Host '============================================'
            exit 3
        }
    }

    # 3. APK verification (build-tools 35.0.0 aapt, apksigner, ZIP inspection)
    Write-Host '[3/4] Verifying APK (package ID, ARM64 release, ZIP contents, apksigner)...'
    $expectedAppId = Get-ExpectedApplicationId
    $verify = Verify-ReleaseApk -ApkPath $apkCandidate -ExpectedAppId $expectedAppId

    # Copy to project preview output and verify SHA256
    Assert-PathWithin -Path $PreviewApkPath -AllowedRoot $ProjectBuildDir
    Copy-Item -LiteralPath $apkCandidate -Destination $PreviewApkPath -Force
    $copiedHash = (Get-FileHash -LiteralPath $PreviewApkPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($copiedHash -ne $verify.Sha256) {
        throw "Copied preview APK SHA256 mismatch: source=$($verify.Sha256), dest=$copiedHash"
    }
    Write-Host "      Verified: $($verify.PackageId) v$($verify.VersionName)+$($verify.VersionCode) | ABI=$($verify.Abis -join ',') | SHA256=$($verify.Sha256)"

    # 4. Write acceptance report (sanitized, no user info)
    Write-Host '[4/4] Writing build/android-acceptance.md...'
    Write-AcceptanceReport `
        -VerifyInfo $verify `
        -ParityInfo $parity `
        -InitialLoopExitCode $LoopExitCode `
        -RetryAttemptsUsed $retryCount `
        -ReusedExistingBuild $reusedBuild `
        -SyncedFileCount $syncedCount

    Write-Host '=== Acceptance Complete ==='
    Write-Host "Preview APK : $PreviewApkPath"
    Write-Host "Report      : $ReportPath"
    exit 0
} finally {
    # Restore caller shell environment variables
    foreach ($k in $savedEnv.Keys) {
        $v = $savedEnv[$k]
        if ($null -eq $v) {
            Remove-Item -Path ("Env:" + $k) -ErrorAction SilentlyContinue
        } else {
            Set-Item -Path ("Env:" + $k) -Value $v
        }
    }
}
