param([string]$Version = '')

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
if ([string]::IsNullOrWhiteSpace($Version)) {
    $Version = (Get-Content -Raw -LiteralPath (Join-Path $Root 'VERSION')).Trim()
}
if ($Version -notmatch '^\d+\.\d+\.\d+-\d+$') {
    throw "Invalid package version: $Version"
}
$Source = Join-Path $Root 'src'
$Control = Join-Path $Root 'package\CONTROL'
$Build = Join-Path $Root 'build'
$Dist = Join-Path $Root 'dist'
$GitBash = 'C:\Program Files\Git\bin\bash.exe'
$RootFull = [IO.Path]::GetFullPath($Root).TrimEnd('\')
$BuildFull = [IO.Path]::GetFullPath($Build)
$DistFull = [IO.Path]::GetFullPath($Dist)
if (-not $BuildFull.StartsWith("$RootFull\", [StringComparison]::OrdinalIgnoreCase)) {
    throw "Unsafe build directory: $BuildFull"
}
if (-not $DistFull.StartsWith("$RootFull\", [StringComparison]::OrdinalIgnoreCase)) {
    throw "Unsafe dist directory: $DistFull"
}

function ConvertTo-MsysPath([string]$Path) {
    $FullPath = [IO.Path]::GetFullPath($Path)
    if ($FullPath -notmatch '^([A-Za-z]):\\(.*)$') {
        throw "Cannot convert path to an MSYS path: $FullPath"
    }
    $Drive = $Matches[1].ToLowerInvariant()
    $Tail = $Matches[2].Replace('\', '/')
    return "/$Drive/$Tail"
}

function ConvertTo-BashSingleQuotedLiteral([string]$Value) {
    # A Bash single-quoted string can contain an apostrophe only by closing the
    # quote, emitting a backslash-escaped apostrophe, and opening the quote
    # again:  ' becomes '\'' . This form also survives Windows PowerShell's
    # legacy native-argument quoting on the way to bash.exe.
    $QuoteEscape = "'" + '\' + "'" + "'"
    return "'" + $Value.Replace("'", $QuoteEscape) + "'"
}

if (-not (Test-Path -LiteralPath $GitBash)) {
    throw 'Git Bash was not found.'
}

foreach ($ManagedDirectory in $Build, $Dist) {
    if (Test-Path -LiteralPath $ManagedDirectory) {
        $ManagedItem = Get-Item -Force -LiteralPath $ManagedDirectory
        if (($ManagedItem.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "Refusing to manage a reparse-point directory: $ManagedDirectory"
        }
    }
}
if (Test-Path -LiteralPath $Build) {
    Remove-Item -LiteralPath $Build -Recurse -Force
}
New-Item -ItemType Directory -Path $Build, $Dist -Force | Out-Null

$Ipk = Join-Path $Dist "nfqws2-watchdog_${Version}_all.ipk"
$KitArchive = Join-Path $Dist "nfqws2-recovery-kit-${Version}.tar.gz"
$HashFile = Join-Path $Dist 'SHA256SUMS.txt'
$ExpectedDistNames = @(
    (Split-Path -Leaf $Ipk),
    (Split-Path -Leaf $KitArchive),
    (Split-Path -Leaf $HashFile)
)
$UnexpectedDistItems = @(
    Get-ChildItem -Force -LiteralPath $Dist | Where-Object {
        $_.PSIsContainer -or $ExpectedDistNames -cnotcontains $_.Name
    }
)
if ($UnexpectedDistItems.Count -ne 0) {
    throw "dist must contain only the current release set; remove: $($UnexpectedDistItems.Name -join ', ')"
}
# Remove the current-version outputs before doing any packaging. A failed build
# must not leave apparently current, but stale, artifacts behind.
foreach ($Artifact in $Ipk, $KitArchive, $HashFile) {
    if (Test-Path -LiteralPath $Artifact) {
        Remove-Item -LiteralPath $Artifact -Force
    }
}

$BuildSucceeded = $false
try {
$ControlStage = Join-Path $Build 'control'
$DataStage = Join-Path $Build 'data'
Copy-Item -LiteralPath $Control -Destination $ControlStage -Recurse
Copy-Item -LiteralPath $Source -Destination $DataStage -Recurse

$LfFiles = @(
    (Join-Path $DataStage 'opt\sbin\nfqws2-watchdog'),
    (Join-Path $DataStage 'opt\sbin\nfqws2-recovery'),
    (Join-Path $DataStage 'opt\sbin\nfqws2-doctor'),
    (Join-Path $DataStage 'opt\etc\init.d\S52nfqws2-watchdog'),
    (Join-Path $DataStage 'opt\etc\nfqws2-watchdog.conf'),
    (Join-Path $DataStage 'opt\share\man\man8\nfqws2-watchdog.8'),
    (Join-Path $ControlStage 'control'),
    (Join-Path $ControlStage 'conffiles'),
    (Join-Path $ControlStage 'postinst'),
    (Join-Path $ControlStage 'prerm')
)
foreach ($File in $LfFiles) {
    $Text = [IO.File]::ReadAllText($File).Replace("`r`n", "`n")
    [IO.File]::WriteAllText($File, $Text, [Text.UTF8Encoding]::new($false))
}

$StagedControlFile = Join-Path $ControlStage 'control'
$StagedControlText = [IO.File]::ReadAllText($StagedControlFile).Replace('@VERSION@', $Version)
[IO.File]::WriteAllText($StagedControlFile, $StagedControlText, [Text.UTF8Encoding]::new($false))

$ControlTar = Join-Path $Build 'control.tar.gz'
$DataTar = Join-Path $Build 'data.tar.gz'
$BuildPosix = ConvertTo-MsysPath $Build
$BuildBash = ConvertTo-BashSingleQuotedLiteral $BuildPosix
$TarCommand = @"
set -eu
cd $BuildBash
rm -f control.tar control.tar.gz data.tar data.tar.gz

tar --format=gnu --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --mode=0755 \
  --no-recursion -cf control.tar -C control .
tar --format=gnu --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --mode=0755 \
  -rf control.tar -C control ./postinst ./prerm
tar --format=gnu --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --mode=0644 \
  -rf control.tar -C control ./control ./conffiles
gzip -n control.tar

tar --format=gnu --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --mode=0755 \
  --no-recursion -cf data.tar -C data \
  . ./opt ./opt/sbin ./opt/etc ./opt/etc/init.d \
  ./opt/share ./opt/share/man ./opt/share/man/man8
tar --format=gnu --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --mode=0755 \
  -rf data.tar -C data \
  ./opt/sbin/nfqws2-watchdog \
  ./opt/sbin/nfqws2-recovery \
  ./opt/sbin/nfqws2-doctor \
  ./opt/etc/init.d/S52nfqws2-watchdog
tar --format=gnu --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --mode=0600 \
  -rf data.tar -C data ./opt/etc/nfqws2-watchdog.conf
tar --format=gnu --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --mode=0644 \
  -rf data.tar -C data ./opt/share/man/man8/nfqws2-watchdog.8
gzip -n data.tar
"@
& $GitBash -lc $TarCommand
if ($LASTEXITCODE -ne 0) { throw 'Failed to build package tar archives.' }

$DebianBinary = Join-Path $Build 'debian-binary'
[IO.File]::WriteAllText($DebianBinary, "2.0`n", [Text.UTF8Encoding]::new($false))
$IpkPosix = ConvertTo-MsysPath $Ipk
$IpkBash = ConvertTo-BashSingleQuotedLiteral $IpkPosix
& $GitBash -lc "set -eu; cd $BuildBash; tar --format=gnu --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --mode=0644 -cf package.tar ./debian-binary ./control.tar.gz ./data.tar.gz; gzip -n -c package.tar > $IpkBash; rm -f package.tar"
if ($LASTEXITCODE -ne 0) { throw 'Failed to build the Entware outer tar.gz package.' }

$KitDirectoryName = "nfqws2-recovery-kit-$Version"
$KitStage = Join-Path $Build $KitDirectoryName
New-Item -ItemType Directory -Path (Join-Path $KitStage 'packages') -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $Root 'kit\install.sh') -Destination $KitStage
Copy-Item -LiteralPath (Join-Path $Root 'kit\uninstall.sh') -Destination $KitStage
Copy-Item -LiteralPath (Join-Path $Root 'kit\ROUTER-POLICY.md') -Destination $KitStage
Copy-Item -LiteralPath (Join-Path $Root 'src\opt\sbin\nfqws2-doctor') -Destination (Join-Path $KitStage 'doctor.sh')
Copy-Item -LiteralPath (Join-Path $Root 'src\opt\sbin\nfqws2-recovery') -Destination (Join-Path $KitStage 'recovery.sh')
Copy-Item -LiteralPath (Join-Path $Root 'README.md') -Destination $KitStage
Copy-Item -LiteralPath (Join-Path $Root 'LICENSE') -Destination $KitStage
Copy-Item -LiteralPath (Join-Path $Root 'CHANGELOG.md') -Destination $KitStage
Copy-Item -LiteralPath (Join-Path $Root 'SECURITY.md') -Destination $KitStage
Copy-Item -LiteralPath (Join-Path $Root 'COMMUNITY.md') -Destination $KitStage
Copy-Item -LiteralPath (Join-Path $Root 'docs') -Destination $KitStage -Recurse
$KitAssets = Join-Path $KitStage 'assets'
New-Item -ItemType Directory -Path $KitAssets -Force | Out-Null
foreach ($AssetName in 'dpilamain-cover-final.png', 'NOTICE.md') {
    Copy-Item -LiteralPath (Join-Path $Root "assets\$AssetName") -Destination $KitAssets
}
Copy-Item -LiteralPath $Ipk -Destination (Join-Path $KitStage 'packages')

foreach ($File in @((Join-Path $KitStage 'install.sh'), (Join-Path $KitStage 'uninstall.sh'), (Join-Path $KitStage 'doctor.sh'), (Join-Path $KitStage 'recovery.sh'))) {
    $Text = [IO.File]::ReadAllText($File).Replace("`r`n", "`n")
    [IO.File]::WriteAllText($File, $Text, [Text.UTF8Encoding]::new($false))
}
$StagedInstaller = Join-Path $KitStage 'install.sh'
$StagedInstallerText = [IO.File]::ReadAllText($StagedInstaller).Replace('@VERSION@', $Version)
[IO.File]::WriteAllText($StagedInstaller, $StagedInstallerText, [Text.UTF8Encoding]::new($false))

$KitStagePosix = ConvertTo-MsysPath $KitStage
$KitArchivePosix = ConvertTo-MsysPath $KitArchive
$KitInstallBash = ConvertTo-BashSingleQuotedLiteral "$KitStagePosix/install.sh"
$KitUninstallBash = ConvertTo-BashSingleQuotedLiteral "$KitStagePosix/uninstall.sh"
$KitDoctorBash = ConvertTo-BashSingleQuotedLiteral "$KitStagePosix/doctor.sh"
$KitRecoveryBash = ConvertTo-BashSingleQuotedLiteral "$KitStagePosix/recovery.sh"
$KitArchiveBash = ConvertTo-BashSingleQuotedLiteral $KitArchivePosix
$KitDirectoryBash = ConvertTo-BashSingleQuotedLiteral $KitDirectoryName
& $GitBash -lc "set -eu; chmod 755 $KitInstallBash $KitUninstallBash $KitDoctorBash $KitRecoveryBash; tar --format=gnu --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -czf $KitArchiveBash -C $BuildBash $KitDirectoryBash"
if ($LASTEXITCODE -ne 0) { throw 'Failed to build the recovery kit.' }

$Hashes = Get-FileHash -Algorithm SHA256 -LiteralPath $Ipk, $KitArchive
$HashLines = foreach ($Hash in $Hashes) {
    '{0}  {1}' -f $Hash.Hash.ToLowerInvariant(), (Split-Path -Leaf $Hash.Path)
}
[IO.File]::WriteAllText(
    $HashFile,
    (($HashLines -join "`n") + "`n"),
    [Text.UTF8Encoding]::new($false)
)

$BuildSucceeded = $true
Write-Output $Ipk
Write-Output $KitArchive
Write-Output $HashFile
}
finally {
    if (-not $BuildSucceeded) {
        # Never leave a current-version partial set that could be mistaken for
        # a completed release after a later packaging step failed.
        foreach ($Artifact in $Ipk, $KitArchive, $HashFile) {
            if (Test-Path -LiteralPath $Artifact) {
                Remove-Item -LiteralPath $Artifact -Force
            }
        }
    }
}
