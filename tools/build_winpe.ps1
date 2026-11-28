<#
Builds a custom WinPE amd64 ISO using the official Windows ADK + WinPE add-on
(Microsoft "Create a bootable Windows PE drive" / "copype" docs). Adds the
optional components needed for PowerShell, basic storage, and networking.

EXPERIMENTAL addition (Phase 3b): a full .NET Framework runtime, fixing .NET
apps like the real HDD Low Level Format Tool exe, which WinPE-NetFx's partial
v4.0.30319 folder can't run. Not an official, Microsoft-supported WinPE
configuration - see the comments at that section.

An auto-login Explorer desktop shell (replacing the bare cmd.exe prompt) was
also tried and abandoned: six full boot-tests, across different ownership
handling, CRLF-fixed winpeshl.ini, and section ordering, all found
winpeshl.ini/explorer.exe confirmed present right after writing them but
absent from the booted ISO every time. Two plain canary text files written
directly into Windows\ and Windows\System32\ (no feature code at all) were
ALSO dropped the same way - confirming any direct write to those two folders'
roots doesn't survive this DISM image's /Unmount-Image /commit, regardless of
content. Since winpeshl.ini must live exactly at
%SYSTEMROOT%\System32\winpeshl.ini (hardcoded by winpeshl.exe, no workaround),
this rules out the Explorer shell entirely with this build approach - not
pursued further.

Must run on Windows with the ADK + WinPE add-on already installed (silent,
Deployment Tools + WinPE features only). Run from an elevated PowerShell.

Output: $OutIso (default .\WinPE_amd64.iso)
#>
param(
    [string]$WorkDir = "$env:RUNNER_TEMP\WinPE_amd64",
    [string]$OutIso = ".\WinPE_amd64.iso",
    [string]$AdkRoot = "${env:ProgramFiles(x86)}\Windows Kits\10",
    [string]$ToolsSrcDir = (Join-Path (Split-Path $PSScriptRoot -Parent) "winpe-tools"),
    [switch]$SkipSafetyScanner
)
$ErrorActionPreference = "Stop"

Write-Host "Using ADK root: $AdkRoot"
$OCs = Join-Path $AdkRoot "Assessment and Deployment Kit\Windows Preinstallation Environment\amd64\WinPE_OCs"
$OCsEn = Join-Path $OCs "en-us"

if (Test-Path $WorkDir) { Remove-Item $WorkDir -Recurse -Force }

# copype lives in the ADK's WinPE add-on folder, not in Deployment Tools
$CopypeCmd = Join-Path $AdkRoot "Assessment and Deployment Kit\Windows Preinstallation Environment\copype.cmd"
if (-not (Test-Path $CopypeCmd)) { throw "copype.cmd not found under $AdkRoot - is the WinPE add-on installed?" }
if (-not (Test-Path $OCs)) { throw "WinPE_OCs folder not found: $OCs" }

# copype reads several env vars (WinPERoot, OSCDImgRoot, ...) that only the ADK's own
# "Deployment and Imaging Tools Environment" sets up (Microsoft docs: run copype from
# there). DandISetEnv.bat must run in the SAME cmd session as copype.cmd.
$DandISetEnv = Join-Path $AdkRoot "Assessment and Deployment Kit\Deployment Tools\DandISetEnv.bat"
if (-not (Test-Path $DandISetEnv)) { throw "DandISetEnv.bat not found: $DandISetEnv" }

Write-Host "1/4  copype amd64 $WorkDir"
& cmd /c """$DandISetEnv"" && ""$CopypeCmd"" amd64 ""$WorkDir"""
if ($LASTEXITCODE -ne 0) { throw "copype failed ($LASTEXITCODE)" }

$Mount = Join-Path $WorkDir "mount"
$Boot = Join-Path $WorkDir "media\sources\boot.wim"

Write-Host "2/4  Mounting boot.wim and adding optional components"
Dism /Mount-Image /ImageFile:"$Boot" /index:1 /MountDir:"$Mount"
if ($LASTEXITCODE -ne 0) { throw "Mount-Image failed" }

# Order matters (Microsoft "WinPE: Add packages"):
#   WinPE-WMI -> WinPE-NetFX -> WinPE-Scripting -> WinPE-PowerShell -> WinPE-StorageWMI
# Each *-neutral cab needs its en-us language cab added right after it.
$Components = @(
    "WinPE-WMI",
    "WinPE-NetFX",
    "WinPE-Scripting",
    "WinPE-PowerShell",
    "WinPE-StorageWMI",
    "WinPE-DismCmdlets",
    "WinPE-SecureBootCmdlets",
    "WinPE-SecureStartup",
    "WinPE-EnhancedStorage"
)
try {
    foreach ($c in $Components) {
        $cab = Join-Path $OCs "$c.cab"
        if (-not (Test-Path $cab)) { throw "Missing optional component: $cab" }
        Write-Host "    + $c"
        Dism /Image:"$Mount" /Add-Package /PackagePath:"$cab"
        if ($LASTEXITCODE -ne 0) { throw "Add-Package failed for $c" }
        $cabEn = Join-Path $OCsEn "$c`_en-us.cab"
        if (Test-Path $cabEn) {
            Dism /Image:"$Mount" /Add-Package /PackagePath:"$cabEn"
            if ($LASTEXITCODE -ne 0) { throw "Add-Package failed for $c en-us" }
        }
    }

    # Best-effort: newer/older ADK releases sometimes ship extra .NET-related OCs under
    # these or similar names (current ADKs only have WinPE-NetFX, already added above -
    # it provides .NET's own WMI/PowerShell needs but not a full CLR for arbitrary .NET
    # apps, which the manual CLR copy below actually fixes). Add them if present; skip
    # quietly if this ADK doesn't have them so the build never fails over an optional cab.
    foreach ($c in @("WinPE-NetFx4", "WinPE-NetFX45")) {
        $cab = Join-Path $OCs "$c.cab"
        if (-not (Test-Path $cab)) {
            Write-Host "    (optional component $c.cab not present in this ADK - skipping)"
            continue
        }
        Write-Host "    + $c (optional)"
        Dism /Image:"$Mount" /Add-Package /PackagePath:"$cab"
        if ($LASTEXITCODE -ne 0) { throw "Add-Package failed for $c" }
        $cabEn = Join-Path $OCsEn "$c`_en-us.cab"
        if (Test-Path $cabEn) {
            Dism /Image:"$Mount" /Add-Package /PackagePath:"$cabEn"
            if ($LASTEXITCODE -ne 0) { throw "Add-Package failed for $c en-us" }
        }
    }

    Write-Host "3/4  Writing startnet.cmd (wpeinit, then the Tools GUI launcher, then a cmd.exe fallback)"
    # Launches winpe-tools\Launcher.ps1 straight from startnet.cmd instead of a custom
    # winpeshl.ini - the Explorer-shell experiment proved any *new* file written directly
    # into Windows\ or Windows\System32\ root doesn't survive this image's
    # /Unmount-Image /commit (see the header comment above), but startnet.cmd already
    # exists there and copype itself writes it, so overwriting its *content* is a normal
    # file write, not a new root-level file - it survives commit like the rest of copype's
    # own files do.
    $StartNet = Join-Path $Mount "Windows\System32\startnet.cmd"
    $StartNetLines = @(
        "wpeinit",
        "",
        "for %%D in (C D E F G H I J K L M N O P Q R S T U V W Y Z) do if exist %%D:\Tools\Launcher.ps1 set MEDIA_DRIVE=%%D& goto :runtool",
        "goto :fallback",
        "",
        ":runtool",
        "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"%MEDIA_DRIVE%:\Tools\Launcher.ps1`"",
        "",
        ":fallback",
        "cmd.exe"
    )
    $StartNetContent = ($StartNetLines -join "`r`n") + "`r`n"
    [System.IO.File]::WriteAllText($StartNet, $StartNetContent, [System.Text.Encoding]::ASCII)

    # Fix: themed GUI apps (TeraCopy, CrystalDiskInfo, HWiNFO, ...) fail in bare WinPE with
    # "the application has failed to start because its side-by-side configuration is
    # incorrect" - WinPE's boot.wim doesn't carry the Microsoft.Windows.Common-Controls v6
    # (comctl32 v6, themed controls) assembly that their manifests ask for. The build
    # machine's own Windows install always has it; copy it (the real DLL assembly plus its
    # publisher-policy redirect assembly) into the WinPE image's WinSxS store.
    Write-Host "    Adding Common Controls v6 to WinSxS (fixes themed GUI tools in WinPE)"
    # Most of the bundled 32-bit tools' manifests ask for processorArchitecture="X86" even
    # though WinPE is amd64 - that's the x86_* WinSxS entry (used via WOW64), not amd64_*.
    # Checked each tool's embedded manifest directly (strings winpe-tools\*.exe): confirmed
    # most request X86, a couple (built 64-bit) request amd64 - so both must be copied.
    $ccDirs = Get-ChildItem "$env:WINDIR\WinSxS" -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^(amd64|x86)_.*common-controls_6595b64144ccf1df' }
    if (-not $ccDirs) { throw "Common Controls v6 assembly not found under $env:WINDIR\WinSxS - can't fix the SxS error" }
    # WinSxS itself (and its WinSxS\Manifests subfolder) is TrustedInstaller-owned even in a
    # DISM-mounted image - Administrators can't create new entries under it without this.
    foreach ($p in @("Windows\WinSxS", "Windows\WinSxS\Manifests")) {
        $full = Join-Path $Mount $p
        takeown /f $full | Out-Null
        icacls $full /grant "*S-1-5-32-544:(OI)(CI)F" | Out-Null
    }
    foreach ($dir in $ccDirs) {
        $dst = Join-Path $Mount "Windows\WinSxS\$($dir.Name)"
        if (Test-Path $dst) {
            # WinPE may already ship an older copy, owned by TrustedInstaller - take it over first
            takeown /f $dst /r /d Y | Out-Null
            icacls $dst /grant "*S-1-5-32-544:(OI)(CI)F" /t /c | Out-Null
            Remove-Item $dst -Recurse -Force
        }
        Copy-Item $dir.FullName $dst -Recurse -Force
        $manifest = Join-Path "$env:WINDIR\WinSxS\Manifests" "$($dir.Name).manifest"
        if (Test-Path $manifest) {
            $dstManifest = Join-Path $Mount "Windows\WinSxS\Manifests\$($dir.Name).manifest"
            if (Test-Path $dstManifest) {
                takeown /f $dstManifest | Out-Null
                icacls $dstManifest /grant "*S-1-5-32-544:F" | Out-Null
            }
            Copy-Item $manifest $dstManifest -Force
        }
        Write-Host "    + $($dir.Name)"
    }

    # EXPERIMENT (Phase 3b): full .NET Framework runtime (CLR), not just WinPE-NetFx's
    # partial one. Boot-testing found WinPE-NetFx's v4.0.30319 folder has only a few
    # sbscmp*/SharedReg dlls and no clr.dll - any real .NET app (e.g. the HDD Low Level
    # Format Tool's actual LLFTOOL.exe) launches and exits instantly with no window and
    # no error. Copy the build machine's own full Framework/Framework64 v4.0.30319
    # folders over WinPE's partial ones, same "take it from the host OS" approach as the
    # Common Controls fix above.
    Write-Host "    Adding full .NET Framework runtime (fixes .NET apps silently failing)"
    $netDirs = @(
        "Microsoft.NET\Framework64\v4.0.30319",
        "Microsoft.NET\Framework\v4.0.30319"
    )
    $netRoot = Join-Path $Mount "Windows\Microsoft.NET"
    if (Test-Path $netRoot) {
        takeown /f $netRoot /r /d Y | Out-Null
        icacls $netRoot /grant "*S-1-5-32-544:(OI)(CI)F" /t /c | Out-Null
    }
    foreach ($rel in $netDirs) {
        $src = Join-Path $env:WINDIR $rel
        if (-not (Test-Path $src)) {
            Write-Host "    ! $src not found on the build machine - skipping ($rel)"
            continue
        }
        $dst = Join-Path $Mount "Windows\$rel"
        New-Item -ItemType Directory -Force (Split-Path $dst -Parent) | Out-Null
        if (Test-Path $dst) {
            # Deleting WinPE-NetFx's existing (partial) folder outright hit "Access is
            # denied" on individual files even after takeown/icacls (CI run 46078760099) -
            # clearing attributes and overwriting file-by-file instead is more forgiving.
            Get-ChildItem $dst -Recurse -Force -ErrorAction SilentlyContinue | ForEach-Object {
                try { $_.Attributes = "Normal" } catch {}
            }
        }
        Copy-Item $src $dst -Recurse -Force
        Write-Host ("    + {0} ({1:N0} MB)" -f $rel, ((Get-ChildItem $dst -Recurse -File | Measure-Object Length -Sum).Sum / 1MB))
    }

    # EXPERIMENT (Phase 3): Microsoft Safety Scanner (msert.exe) - official, free, but
    # Microsoft documents it only for a running Windows install, not WinPE. Downloaded
    # fresh on every build (it expires 10 days after download) so it's always current.
    # Whether it actually runs here at all is what this experiment is testing.
    if (-not $SkipSafetyScanner) {
        Write-Host "    Downloading Microsoft Safety Scanner (64-bit, official link)"
        $ToolsDir = Join-Path $Mount "Windows\System32\Tools"
        New-Item -ItemType Directory -Force $ToolsDir | Out-Null
        Invoke-WebRequest "https://go.microsoft.com/fwlink/?LinkId=212732" -OutFile (Join-Path $ToolsDir "msert.exe")
        Write-Host ("    msert.exe: {0:N0} MB" -f ((Get-Item (Join-Path $ToolsDir "msert.exe")).Length / 1MB))
    }

} finally {
    Write-Host "    Unmounting (commit)"
    Dism /Unmount-Image /MountDir:"$Mount" /commit
}

if (Test-Path $ToolsSrcDir) {
    Write-Host "    Copying portable tools onto the media (not into boot.wim - keeps RAM use low)"
    # A forced-failure debug run (commit 17123dd) confirmed HDDLowLevelFormatTool_x64.exe
    # DOES reach the checkout and the media copy correctly (116,472,244 bytes, proper "MZ" PE
    # header, both before and after Copy-Item) once `lfs: true` is on the checkout step - two
    # earlier boot-tests that found the old 41,959,413-byte file were most likely a one-off
    # flaky LFS fetch in actions/checkout, not a real bug here. Kept a real (OR, not AND) size
    # guard so a future flake fails loud instead of silently shipping the wrong exe.
    $llfSrc = Join-Path $ToolsSrcDir "x64\HDDLowLevelFormatTool_x64.exe"
    if (Test-Path $llfSrc) {
        Write-Host ("    HDDLowLevelFormatTool_x64.exe at checkout: {0:N0} bytes" -f (Get-Item $llfSrc).Length)
    }
    # TEMP DIAGNOSTIC (remove once Launcher.ps1 is confirmed landing on the media): two boot-
    # tests in a row found Launcher.ps1 missing from the ISO's Tools folder while every other
    # file in the same source folder (all 14 .exe tools, x64\, x86\) made it - first theory was
    # Windows Defender on the runner, a Defender exclusion step didn't fix it either. Pinpoint
    # exactly where it's lost: at checkout, or between the copy and the ISO.
    $launcherSrc = Join-Path $ToolsSrcDir "Launcher.ps1"
    Write-Host ("    [DIAG] Launcher.ps1 at checkout: " + $(if (Test-Path $launcherSrc) { "{0:N0} bytes" -f (Get-Item $launcherSrc).Length } else { "MISSING" }))
    $MediaTools = Join-Path $WorkDir "media\Tools"
    New-Item -ItemType Directory -Force $MediaTools | Out-Null
    Copy-Item (Join-Path $ToolsSrcDir "*") $MediaTools -Recurse -Force
    Write-Host ("    {0:N0} MB of tools added" -f ((Get-ChildItem $MediaTools -Recurse -File | Measure-Object Length -Sum).Sum / 1MB))
    $launcherMedia = Join-Path $MediaTools "Launcher.ps1"
    $launcherOnMediaNow = Test-Path $launcherMedia
    Write-Host ("    [DIAG] Launcher.ps1 on media right after Copy-Item: " + $(if ($launcherOnMediaNow) { "{0:N0} bytes" -f (Get-Item $launcherMedia).Length } else { "MISSING" }))
    $llfMedia = Join-Path $MediaTools "x64\HDDLowLevelFormatTool_x64.exe"
    if (-not (Test-Path $llfMedia) -or (Get-Item $llfMedia).Length -lt 50MB) {
        $actual = if (Test-Path $llfMedia) { "{0:N0} bytes" -f (Get-Item $llfMedia).Length } else { "missing" }
        throw "HDDLowLevelFormatTool_x64.exe on the media is wrong ($actual) - expected ~116MB (real exe via git-lfs). The checkout likely didn't fetch real LFS content this time (lfs: true can be flaky) - rerun the job."
    }
    if (-not (Test-Path (Join-Path $ToolsSrcDir "Launcher.ps1"))) {
        throw "[DIAG] Launcher.ps1 is already gone from `$ToolsSrcDir ($ToolsSrcDir) right after checkout - lost before the copy even runs."
    }
    if (-not $launcherOnMediaNow) {
        throw "[DIAG] Launcher.ps1 was present at checkout but is missing from `$MediaTools immediately after Copy-Item - lost during/by the copy itself, not later."
    }
    # Wait a bit (an async Defender on-access scan could act after our immediate check above),
    # then check again, so this is a separate checkpoint from the one right after Copy-Item.
    Start-Sleep -Seconds 15
    Write-Host ("    [DIAG] Launcher.ps1 on media after a 15s wait: " + $(if (Test-Path $launcherMedia) { "{0:N0} bytes" -f (Get-Item $launcherMedia).Length } else { "MISSING" }))
} else {
    Write-Host "    (no bin\tools folder found - skipping portable tools)"
}

Write-Host "4/4  Building the ISO"
# MakeWinPEMedia.cmd lives directly under the WinPE add-on root. DandISetEnv.bat (and/or
# MakeWinPEMedia.cmd itself) can change the current directory, so resolve the output path
# to an absolute one first - a relative $OutIso would otherwise land somewhere else.
$MakeWinPEMedia = Join-Path $AdkRoot "Assessment and Deployment Kit\Windows Preinstallation Environment\MakeWinPEMedia.cmd"
if (-not (Test-Path $MakeWinPEMedia)) { throw "MakeWinPEMedia.cmd not found" }
$launcherOnDiskNow = Join-Path $WorkDir "media\Tools\Launcher.ps1"
Write-Host ("    [DIAG] Launcher.ps1 on media right before MakeWinPEMedia/oscdimg runs: " + $(if (Test-Path $launcherOnDiskNow) { "{0:N0} bytes" -f (Get-Item $launcherOnDiskNow).Length } else { "MISSING" }))
$OutIsoAbs = if ([System.IO.Path]::IsPathRooted($OutIso)) { $OutIso } else { Join-Path (Get-Location) $OutIso }
& cmd /c """$DandISetEnv"" && ""$MakeWinPEMedia"" /ISO ""$WorkDir"" ""$OutIsoAbs"""
if ($LASTEXITCODE -ne 0) { throw "MakeWinPEMedia failed ($LASTEXITCODE)" }

if (-not (Test-Path $OutIsoAbs)) { throw "ISO was not created: $OutIsoAbs" }
$OutIso = $OutIsoAbs
$size = (Get-Item $OutIso).Length
Write-Host ("[OK] {0} ({1:N0} MB)" -f $OutIso, ($size / 1MB))
if ($size -lt 200MB) { throw "ISO looks too small ($([math]::Round($size/1MB)) MB) - something is missing" }

# TEMP DIAGNOSTIC (remove with the other [DIAG] lines): mount the finished ISO itself and
# check whether Launcher.ps1 made it in, the final and most definitive checkpoint.
Write-Host "    [DIAG] Mounting the finished ISO to check for Launcher.ps1"
$diskImage = Mount-DiskImage -ImagePath $OutIsoAbs -PassThru
$isoDriveLetter = ($diskImage | Get-Volume).DriveLetter
$launcherOnIso = "${isoDriveLetter}:\Tools\Launcher.ps1"
$launcherOnIsoPresent = Test-Path $launcherOnIso
Write-Host ("    [DIAG] Launcher.ps1 on the finished, mounted ISO: " + $(if ($launcherOnIsoPresent) { "{0:N0} bytes" -f (Get-Item $launcherOnIso).Length } else { "MISSING" }))
Write-Host ("    [DIAG] Full Tools folder listing on the finished ISO:")
Get-ChildItem "${isoDriveLetter}:\Tools" -Force | ForEach-Object { Write-Host "      $($_.Name)" }
Dismount-DiskImage -ImagePath $OutIsoAbs | Out-Null
throw "[DIAG] Forcing a failure on purpose so this log (with all four Launcher.ps1 checkpoints) gets published."
