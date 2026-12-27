# PoE2 Overlay: install or update with one command.
#   irm https://raw.githubusercontent.com/<repo>/main/install.ps1 | iex
# Works in Windows PowerShell 5.1. ASCII only, so the encoding never matters.
# For testing: POE2_OVERLAY_ROOT, POE2_OVERLAY_SOURCE (folder with the zips), POE2_OVERLAY_NOSTART.
& {
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
Add-Type -AssemblyName System.IO.Compression.FileSystem
Add-Type -Namespace PoeOverlayInstall -Name Win -MemberDefinition '[DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr h, int n);'
$repo = 'haavis/poe2-overlay'
$pobRepo = 'PathOfBuildingCommunity/PathOfBuilding-PoE2'
$root = if ($env:POE2_OVERLAY_ROOT) { $env:POE2_OVERLAY_ROOT } else { Join-Path $env:LOCALAPPDATA 'PoE2Overlay' }
$pob = Join-Path $root 'PoB2'
$work = Join-Path $root ('download-' + [guid]::NewGuid().ToString('N'))

function Say($text) { Write-Host "  $text" -ForegroundColor Cyan }
function Get-Asset($repository, $name) {
    if ($env:POE2_OVERLAY_SOURCE) {
        $file = Join-Path $env:POE2_OVERLAY_SOURCE $name
        return @{ Version = (Get-Content "$file.version" -Raw).Trim(); Url = $null; File = $file; Hash = (Get-FileHash $file).Hash }
    }
    $release = Invoke-RestMethod "https://api.github.com/repos/$repository/releases/latest" -Headers @{ 'User-Agent' = 'poe2-overlay-installer' }
    $asset = $release.assets | Where-Object name -eq $name
    if (!$asset -or $asset.digest -notlike 'sha256:*') { throw "$name was not found in the latest release of $repository." }
    @{ Version = $release.tag_name.TrimStart('v'); Url = $asset.browser_download_url; Hash = $asset.digest.Substring(7) }
}
function Save-Asset($asset, $name) {
    if ($asset.File) { return $asset.File }
    $file = Join-Path $work $name
    & curl.exe --location --fail --retry 3 --progress-bar --output $file $asset.Url
    if ($LASTEXITCODE) { throw "Downloading $name failed. Check your connection and run the command again." }
    if ((Get-FileHash $file).Hash -ne $asset.Hash) { throw "$name was damaged during download. Run the command again." }
    $file
}
function Get-Running($folder) {
    Get-Process | Where-Object { try { $_.Path -and $_.Path.StartsWith($folder, 'OrdinalIgnoreCase') } catch { $false } }
}

try {
    New-Item -ItemType Directory -Force $root, $work | Out-Null
    Write-Host "`nPoE2 Overlay" -ForegroundColor Yellow

    # 1. Download everything first, so the old version keeps working if this fails.
    $app = Get-Asset $repo 'PoE2-Overlay-app.zip'
    Say "Downloading overlay $($app.Version) ..."
    $appZip = Save-Asset $app 'app.zip'
    $have = $null
    $manifest = Join-Path $pob 'manifest.xml'
    if ((Test-Path $manifest) -and (Get-Content $manifest -Raw) -match '<Version[^>]*number="([\d.]+)"') { $have = [version]$Matches[1] }
    $latest = Get-Asset $pobRepo 'PathOfBuildingCommunity-PoE2-Portable.zip'
    $pobZip = $null
    if (!$have -or $have -lt [version]$latest.Version) {
        Say "Downloading Path of Building 2 $($latest.Version) (about 500 MB, this takes a while) ..."
        $pobZip = Save-Asset $latest 'pob.zip'
    } else { Say "Path of Building 2 $have is up to date." }

    # 2. Unpack beside the old version.
    $new = Join-Path $root ('app-' + [guid]::NewGuid().ToString('N'))
    [IO.Compression.ZipFile]::ExtractToDirectory($appZip, $new)
    $exe = Join-Path $new 'poe-overlay-cs.exe'
    if (!(Test-Path $exe)) { throw 'The package is missing the program file.' }

    # 3. Stop the old overlay. Only processes from this folder are touched.
    Get-Running (Join-Path $root 'app-') | ForEach-Object { Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue }

    # 4. Update PoB2. Login (Settings.xml) and saved builds are not in the zip, so they stay.
    if ($pobZip) {
        foreach ($p in @(Get-Running ($pob + '\'))) {
            [void][PoeOverlayInstall.Win]::ShowWindowAsync($p.MainWindowHandle, 9)
            [void]$p.CloseMainWindow()
            while (!$p.WaitForExit(10000)) { Read-Host '  Close Path of Building 2 (save if it asks), then press Enter' | Out-Null }
        }
        Say 'Updating Path of Building 2 ...'
        $stage = Join-Path $work 'pob'
        [IO.Compression.ZipFile]::ExtractToDirectory($pobZip, $stage)
        & robocopy.exe $stage $pob /E /MOVE /R:5 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
        if ($LASTEXITCODE -ge 8) { throw 'Could not update Path of Building 2. Close it and run the command again.' }
        # The overlay makes a new copy of the original file when it adds its sync extension.
        Remove-Item (Join-Path $pob 'Modules\Main.lua.overlay-original') -Force -ErrorAction SilentlyContinue
    }

    # 5. Remove older versions.
    Get-ChildItem $root -Directory -Filter 'app-*' | Where-Object FullName -ne $new | ForEach-Object {
        for ($i = 0; $i -lt 10 -and (Test-Path $_.FullName); $i++) {
            try { Remove-Item -LiteralPath $_.FullName -Recurse -Force -Confirm:$false } catch { Start-Sleep -Milliseconds 500 }
        }
    }

    # 6. Shortcuts, then start. A saved character starts by itself.
    if (!$env:POE2_OVERLAY_NOSTART) {
        $shell = New-Object -ComObject WScript.Shell
        $menu = [Environment]::GetFolderPath('Programs')
        # Name used by version 1.1.0.
        Remove-Item (Join-Path $menu 'PoE2 Overlay - bytt karakter.lnk') -Force -ErrorAction SilentlyContinue
        foreach ($s in @(
            @([Environment]::GetFolderPath('Desktop'), 'PoE2 Overlay', '--installed --auto'),
            @($menu, 'PoE2 Overlay', '--installed --auto'),
            @($menu, 'PoE2 Overlay - change character', '--installed'))) {
            $link = $shell.CreateShortcut((Join-Path $s[0] ($s[1] + '.lnk')))
            $link.TargetPath = $exe; $link.Arguments = $s[2]; $link.WorkingDirectory = $new
            $link.Save()
        }
        Start-Process $exe -ArgumentList '--installed', '--auto' -WorkingDirectory $new
    }
    Write-Host "`n  Done! Overlay $($app.Version) is installed.`n" -ForegroundColor Green
}
catch { Write-Host "`n  Something went wrong: $($_.Exception.Message)`n" -ForegroundColor Red }
finally { if (Test-Path $work) { Remove-Item -LiteralPath $work -Recurse -Force -Confirm:$false -ErrorAction SilentlyContinue } }
}
