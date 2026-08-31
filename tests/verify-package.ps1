param([string]$Version = '')

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
if ([string]::IsNullOrWhiteSpace($Version)) {
    $Version = (Get-Content -Raw -LiteralPath (Join-Path $Root 'VERSION')).Trim()
}
if ($Version -notmatch '^\d+\.\d+\.\d+-\d+$') {
    throw "Invalid package version: $Version"
}

$Tar = 'C:\Windows\System32\tar.exe'
$Dist = Join-Path $Root 'dist'
$IpkName = "nfqws2-watchdog_${Version}_all.ipk"
$KitName = "nfqws2-recovery-kit-${Version}.tar.gz"
$Ipk = Join-Path $Dist $IpkName
$Kit = Join-Path $Dist $KitName
$HashFile = Join-Path $Dist 'SHA256SUMS.txt'
$VerifyRoot = Join-Path $Root 'build\verify-package'
$RootFull = [IO.Path]::GetFullPath($Root).TrimEnd('\')
$VerifyFull = [IO.Path]::GetFullPath($VerifyRoot)
if (-not $VerifyFull.StartsWith("$RootFull\", [StringComparison]::OrdinalIgnoreCase) -or
    (Split-Path -Leaf $VerifyFull) -ne 'verify-package') {
    throw "Unsafe verification path: $VerifyFull"
}

function Get-Sha256([string]$Path) {
    return (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash.ToLowerInvariant()
}

function Get-ByteArraySha256([byte[]]$Bytes) {
    $Hasher = [Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($Hasher.ComputeHash($Bytes))).Replace('-', '').ToLowerInvariant()
    }
    finally {
        $Hasher.Dispose()
    }
}

function Get-StagedTextHash([string]$Source, [switch]$ExpandVersion) {
    $Text = [IO.File]::ReadAllText($Source).Replace("`r`n", "`n")
    if ($ExpandVersion) {
        $Text = $Text.Replace('@VERSION@', $Version)
    }
    $Bytes = [Text.UTF8Encoding]::new($false).GetBytes($Text)
    return Get-ByteArraySha256 $Bytes
}

function Assert-FileHash([string]$Actual, [string]$ExpectedHash, [string]$Label) {
    if (-not (Test-Path -LiteralPath $Actual -PathType Leaf)) {
        throw "$Label is missing: $Actual"
    }
    $ActualHash = Get-Sha256 $Actual
    if ($ActualHash -cne $ExpectedHash) {
        throw "$Label does not match the current source; rebuild the same-version artifacts."
    }
}

function Assert-DirectFileParity([string]$Actual, [string]$Source, [string]$Label) {
    Assert-FileHash $Actual (Get-Sha256 $Source) $Label
}

function Assert-StagedTextParity(
    [string]$Actual,
    [string]$Source,
    [string]$Label,
    [switch]$ExpandVersion
) {
    Assert-FileHash $Actual (Get-StagedTextHash $Source -ExpandVersion:$ExpandVersion) $Label
}

function Normalize-TarMemberName([string]$Name, [string]$Label) {
    if ([string]::IsNullOrEmpty($Name)) {
        throw "$Label contains an empty member name."
    }
    $Normalized = $Name.Replace('\', '/')
    while ($Normalized.StartsWith('./', [StringComparison]::Ordinal)) {
        $Normalized = $Normalized.Substring(2)
    }
    $Normalized = $Normalized.TrimEnd('/')
    if ([string]::IsNullOrEmpty($Normalized)) {
        return '.'
    }
    if ($Normalized.StartsWith('/', [StringComparison]::Ordinal) -or
        $Normalized -match '^[A-Za-z]:' -or
        @($Normalized.Split('/') | Where-Object { $_ -eq '..' }).Count -ne 0) {
        throw "$Label contains an unsafe member name: $Name"
    }
    return $Normalized
}

function Get-TarInventory([string]$Archive, [string]$Label) {
    $Names = @(& $Tar -tzf $Archive)
    if ($LASTEXITCODE -ne 0 -or $Names.Count -eq 0) {
        throw "Cannot list $Label."
    }
    $Verbose = @(& $Tar -tvzf $Archive)
    if ($LASTEXITCODE -ne 0 -or $Verbose.Count -ne $Names.Count) {
        throw "Cannot obtain a consistent typed listing for $Label."
    }

    $Seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $Inventory = @()
    for ($Index = 0; $Index -lt $Names.Count; $Index++) {
        $Name = Normalize-TarMemberName $Names[$Index] $Label
        if (-not $Seen.Add($Name)) {
            throw "$Label contains a duplicate member: $Name"
        }

        $Line = $Verbose[$Index]
        if ($Line -notmatch '^\S+\s+\d+\s+0\s+0\s+') {
            throw "$Label contains a non-root owner/group: $Line"
        }
        $Mode = ($Line -split '\s+', 2)[0]
        $Inventory += [pscustomobject]@{
            Name = $Name
            Mode = $Mode
        }
    }
    return $Inventory
}

function Assert-ArchiveInventory([object[]]$Inventory, [hashtable]$Expected, [string]$Label) {
    if ($Inventory.Count -ne $Expected.Count) {
        throw "$Label member count is $($Inventory.Count), expected $($Expected.Count)."
    }
    $Actual = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach ($Entry in $Inventory) {
        $Actual.Add($Entry.Name, $Entry.Mode)
    }
    foreach ($Name in $Expected.Keys) {
        if (-not $Actual.ContainsKey($Name)) {
            throw "$Label is missing member: $Name"
        }
        if ($Actual[$Name] -cne $Expected[$Name]) {
            throw "$Label mode/type mismatch for ${Name}: $($Actual[$Name]), expected $($Expected[$Name])."
        }
    }
    foreach ($Name in $Actual.Keys) {
        if (-not $Expected.ContainsKey($Name)) {
            throw "$Label contains an unexpected member: $Name"
        }
    }
}

function Expand-TarGzip([string]$Archive, [string]$Destination, [string]$Label) {
    New-Item -ItemType Directory -Path $Destination -Force | Out-Null
    & $Tar -xzf $Archive -C $Destination
    if ($LASTEXITCODE -ne 0) {
        throw "Cannot extract $Label after its inventory passed validation."
    }
}

function Add-KitSourceTree(
    [string]$SourceDirectory,
    [string]$KitRelativeDirectory,
    [hashtable]$ExpectedInventory,
    [hashtable]$ParitySources
) {
    $ExpectedInventory[$KitRelativeDirectory] = 'drwxr-xr-x'
    foreach ($Item in Get-ChildItem -Force -Recurse -LiteralPath $SourceDirectory) {
        if (($Item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "Unsupported reparse point in kit source: $($Item.FullName)"
        }
        $Relative = $Item.FullName.Substring($SourceDirectory.Length).TrimStart([char[]]@('\', '/')).Replace('\', '/')
        $KitRelative = "$KitRelativeDirectory/$Relative"
        if ($Item.PSIsContainer) {
            $ExpectedInventory[$KitRelative] = 'drwxr-xr-x'
        }
        else {
            $ExpectedInventory[$KitRelative] = '-rw-r--r--'
            $ParitySources[$KitRelative] = $Item.FullName
        }
    }
}

foreach ($Required in $Tar, $Ipk, $Kit, $HashFile) {
    if (-not (Test-Path -LiteralPath $Required -PathType Leaf)) {
        throw "Missing build artifact: $Required"
    }
}

$DistItem = Get-Item -Force -LiteralPath $Dist
if (($DistItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
    throw "Refusing to verify artifacts through a dist reparse point: $Dist"
}
$ExpectedDistNames = @($IpkName, $KitName, 'SHA256SUMS.txt')
$DistItems = @(Get-ChildItem -Force -LiteralPath $Dist)
if ($DistItems.Count -ne $ExpectedDistNames.Count) {
    throw "dist must contain exactly the current release set: $($ExpectedDistNames -join ', ')"
}
foreach ($Item in $DistItems) {
    if ($Item.PSIsContainer -or $ExpectedDistNames -cnotcontains $Item.Name) {
        throw "Unexpected dist item: $($Item.Name)"
    }
}

$VerifyParent = Split-Path -Parent $VerifyRoot
if (Test-Path -LiteralPath $VerifyParent) {
    $VerifyParentItem = Get-Item -Force -LiteralPath $VerifyParent
    if (($VerifyParentItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "Refusing to write through a build reparse point: $VerifyParent"
    }
}
if (Test-Path -LiteralPath $VerifyRoot) {
    $ExistingVerify = Get-Item -Force -LiteralPath $VerifyRoot
    if (($ExistingVerify.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw "Refusing to remove verification reparse point: $VerifyRoot"
    }
    Remove-Item -LiteralPath $VerifyRoot -Recurse -Force
}
New-Item -ItemType Directory -Path $VerifyRoot | Out-Null

try {
    $IpkBytes = [IO.File]::ReadAllBytes($Ipk)
    if ($IpkBytes.Length -lt 2 -or $IpkBytes[0] -ne 0x1f -or $IpkBytes[1] -ne 0x8b) {
        throw 'The ipk outer container is not gzip-compressed.'
    }

    $ExpectedOuter = @{
        'debian-binary' = '-rw-r--r--'
        'control.tar.gz' = '-rw-r--r--'
        'data.tar.gz' = '-rw-r--r--'
    }
    $OuterInventory = @(Get-TarInventory $Ipk 'ipk outer archive')
    Assert-ArchiveInventory $OuterInventory $ExpectedOuter 'ipk outer archive'

    $IpkExtract = Join-Path $VerifyRoot 'ipk'
    Expand-TarGzip $Ipk $IpkExtract 'ipk outer archive'
    $DebianBytes = [IO.File]::ReadAllBytes((Join-Path $IpkExtract 'debian-binary'))
    $ExpectedDebianBytes = [Text.UTF8Encoding]::new($false).GetBytes("2.0`n")
    if ((Get-ByteArraySha256 $DebianBytes) -cne (Get-ByteArraySha256 $ExpectedDebianBytes)) {
        throw 'debian-binary is not exactly "2.0\n".'
    }

    $ControlArchive = Join-Path $IpkExtract 'control.tar.gz'
    $DataArchive = Join-Path $IpkExtract 'data.tar.gz'
    $ExpectedControl = @{
        '.' = 'drwxr-xr-x'
        'postinst' = '-rwxr-xr-x'
        'prerm' = '-rwxr-xr-x'
        'control' = '-rw-r--r--'
        'conffiles' = '-rw-r--r--'
    }
    $ExpectedData = @{
        '.' = 'drwxr-xr-x'
        'opt' = 'drwxr-xr-x'
        'opt/sbin' = 'drwxr-xr-x'
        'opt/etc' = 'drwxr-xr-x'
        'opt/etc/init.d' = 'drwxr-xr-x'
        'opt/share' = 'drwxr-xr-x'
        'opt/share/man' = 'drwxr-xr-x'
        'opt/share/man/man8' = 'drwxr-xr-x'
        'opt/sbin/nfqws2-watchdog' = '-rwxr-xr-x'
        'opt/sbin/nfqws2-recovery' = '-rwxr-xr-x'
        'opt/sbin/nfqws2-doctor' = '-rwxr-xr-x'
        'opt/etc/init.d/S52nfqws2-watchdog' = '-rwxr-xr-x'
        'opt/etc/nfqws2-watchdog.conf' = '-rw-------'
        'opt/share/man/man8/nfqws2-watchdog.8' = '-rw-r--r--'
    }
    Assert-ArchiveInventory @(Get-TarInventory $ControlArchive 'control.tar.gz') $ExpectedControl 'control.tar.gz'
    Assert-ArchiveInventory @(Get-TarInventory $DataArchive 'data.tar.gz') $ExpectedData 'data.tar.gz'

    $ControlExtract = Join-Path $VerifyRoot 'control'
    $DataExtract = Join-Path $VerifyRoot 'data'
    Expand-TarGzip $ControlArchive $ControlExtract 'control.tar.gz'
    Expand-TarGzip $DataArchive $DataExtract 'data.tar.gz'

    Assert-StagedTextParity (Join-Path $ControlExtract 'control') (Join-Path $Root 'package\CONTROL\control') 'package control metadata' -ExpandVersion
    foreach ($Relative in 'conffiles', 'postinst', 'prerm') {
        Assert-StagedTextParity (Join-Path $ControlExtract $Relative) (Join-Path $Root "package\CONTROL\$Relative") "package control/$Relative"
    }
    $ControlText = Get-Content -Raw -LiteralPath (Join-Path $ControlExtract 'control')
    if ($ControlText -notmatch "(?m)^Version: $([regex]::Escape($Version))$") {
        throw 'Internal package version does not match the artifact name.'
    }
    if ($ControlText.Contains('@VERSION@')) {
        throw 'Unexpanded @VERSION@ remains in package control metadata.'
    }

    $DataSourceMap = @{
        'opt/sbin/nfqws2-watchdog' = 'src\opt\sbin\nfqws2-watchdog'
        'opt/sbin/nfqws2-recovery' = 'src\opt\sbin\nfqws2-recovery'
        'opt/sbin/nfqws2-doctor' = 'src\opt\sbin\nfqws2-doctor'
        'opt/etc/init.d/S52nfqws2-watchdog' = 'src\opt\etc\init.d\S52nfqws2-watchdog'
        'opt/etc/nfqws2-watchdog.conf' = 'src\opt\etc\nfqws2-watchdog.conf'
        'opt/share/man/man8/nfqws2-watchdog.8' = 'src\opt\share\man\man8\nfqws2-watchdog.8'
    }
    foreach ($Relative in $DataSourceMap.Keys) {
        Assert-StagedTextParity (Join-Path $DataExtract ($Relative.Replace('/', '\'))) (Join-Path $Root $DataSourceMap[$Relative]) "package payload/$Relative"
    }

    $KitDirectoryName = "nfqws2-recovery-kit-$Version"
    $ExpectedKit = @{
        $KitDirectoryName = 'drwxr-xr-x'
        "$KitDirectoryName/packages" = 'drwxr-xr-x'
        "$KitDirectoryName/install.sh" = '-rwxr-xr-x'
        "$KitDirectoryName/uninstall.sh" = '-rwxr-xr-x'
        "$KitDirectoryName/doctor.sh" = '-rwxr-xr-x'
        "$KitDirectoryName/recovery.sh" = '-rwxr-xr-x'
        "$KitDirectoryName/ROUTER-POLICY.md" = '-rw-r--r--'
        "$KitDirectoryName/README.md" = '-rw-r--r--'
        "$KitDirectoryName/LICENSE" = '-rw-r--r--'
        "$KitDirectoryName/CHANGELOG.md" = '-rw-r--r--'
        "$KitDirectoryName/SECURITY.md" = '-rw-r--r--'
        "$KitDirectoryName/COMMUNITY.md" = '-rw-r--r--'
        "$KitDirectoryName/packages/$IpkName" = '-rw-r--r--'
    }
    $KitParitySources = @{
        'ROUTER-POLICY.md' = (Join-Path $Root 'kit\ROUTER-POLICY.md')
        'README.md' = (Join-Path $Root 'README.md')
        'LICENSE' = (Join-Path $Root 'LICENSE')
        'CHANGELOG.md' = (Join-Path $Root 'CHANGELOG.md')
        'SECURITY.md' = (Join-Path $Root 'SECURITY.md')
        'COMMUNITY.md' = (Join-Path $Root 'COMMUNITY.md')
    }
    $TreeInventory = @{}
    $TreeParity = @{}
    Add-KitSourceTree (Join-Path $Root 'docs') "$KitDirectoryName/docs" $TreeInventory $TreeParity
    $TreeInventory["$KitDirectoryName/assets"] = 'drwxr-xr-x'
    foreach ($AssetName in 'dpilamain-cover-final.png', 'NOTICE.md') {
        $ArchiveAsset = "$KitDirectoryName/assets/$AssetName"
        $TreeInventory[$ArchiveAsset] = '-rw-r--r--'
        $TreeParity[$ArchiveAsset] = Join-Path $Root "assets\$AssetName"
    }
    foreach ($Name in $TreeInventory.Keys) {
        $ExpectedKit[$Name] = $TreeInventory[$Name]
    }

    $KitInventory = @(Get-TarInventory $Kit 'recovery kit')
    Assert-ArchiveInventory $KitInventory $ExpectedKit 'recovery kit'
    $KitExtract = Join-Path $VerifyRoot 'kit'
    Expand-TarGzip $Kit $KitExtract 'recovery kit'
    $KitRoot = Join-Path $KitExtract $KitDirectoryName

    Assert-StagedTextParity (Join-Path $KitRoot 'install.sh') (Join-Path $Root 'kit\install.sh') 'recovery kit/install.sh' -ExpandVersion
    Assert-StagedTextParity (Join-Path $KitRoot 'uninstall.sh') (Join-Path $Root 'kit\uninstall.sh') 'recovery kit/uninstall.sh'
    Assert-StagedTextParity (Join-Path $KitRoot 'doctor.sh') (Join-Path $Root 'src\opt\sbin\nfqws2-doctor') 'recovery kit/doctor.sh'
    Assert-StagedTextParity (Join-Path $KitRoot 'recovery.sh') (Join-Path $Root 'src\opt\sbin\nfqws2-recovery') 'recovery kit/recovery.sh'
    foreach ($Relative in $KitParitySources.Keys) {
        Assert-DirectFileParity (Join-Path $KitRoot $Relative) $KitParitySources[$Relative] "recovery kit/$Relative"
    }
    foreach ($ArchiveRelative in $TreeParity.Keys) {
        $RelativeWithinKit = $ArchiveRelative.Substring($KitDirectoryName.Length + 1)
        Assert-DirectFileParity (Join-Path $KitRoot ($RelativeWithinKit.Replace('/', '\'))) $TreeParity[$ArchiveRelative] "recovery kit/$RelativeWithinKit"
    }

    $EmbeddedIpk = Join-Path $KitRoot "packages\$IpkName"
    Assert-DirectFileParity $EmbeddedIpk $Ipk 'embedded recovery-kit ipk'

    $IpkHash = Get-Sha256 $Ipk
    $KitHash = Get-Sha256 $Kit
    $ExpectedHashText = "$IpkHash  $IpkName`n$KitHash  $KitName`n"
    $ExpectedHashBytes = [Text.UTF8Encoding]::new($false).GetBytes($ExpectedHashText)
    $ActualHashBytes = [IO.File]::ReadAllBytes($HashFile)
    if ((Get-ByteArraySha256 $ActualHashBytes) -cne (Get-ByteArraySha256 $ExpectedHashBytes)) {
        throw 'SHA256SUMS.txt is not the exact two-artifact LF-only hash manifest for dist.'
    }

    Write-Output 'PACKAGE VERIFICATION PASSED'
}
finally {
    if (Test-Path -LiteralPath $VerifyRoot) {
        $ResolvedVerify = [IO.Path]::GetFullPath($VerifyRoot)
        $VerifyItem = Get-Item -Force -LiteralPath $ResolvedVerify
        if ($ResolvedVerify.StartsWith("$RootFull\", [StringComparison]::OrdinalIgnoreCase) -and
            (Split-Path -Leaf $ResolvedVerify) -eq 'verify-package' -and
            ($VerifyItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) {
            Remove-Item -LiteralPath $ResolvedVerify -Recurse -Force
        }
    }
}
