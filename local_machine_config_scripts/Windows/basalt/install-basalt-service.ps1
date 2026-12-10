# Basalt server service installer (run in an administrator PowerShell)
#
# Each run converges to the latest published basalt release:
#   - asks github.com/jesdga95/basalt for its latest release
#   - fully overwrites C:\basalt with that version: the old folder is
#     deleted and nothing is migrated or carried over
#   - creates the venv in the release root, where basalt serve looks for it,
#     and installs the requirements
#   - (re)registers the BasaltServer service, starts it, and sets it to
#     start at every boot
#
# Your own files are never touched:
#   - config: "$env:appdata\basalt\basalt.json"
#   - models: C:\LLMs
# Service logs are written next to the config (service-out.log and
# service-err.log) so they survive a reinstall.
# Re-run any time to pick up a new release; when you are already on the
# latest with the service running, it does nothing. To force a clean
# reinstall of the current version, delete C:\basalt and re-run.


$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$svc = 'BasaltServer'
$root = 'C:\basalt'
$config = "$env:appdata\basalt\basalt.json"
$nssm = 'C:\ProgramData\nssm\nssm.exe'

function Invoke-Nssm {
    param([string[]]$NssmArgs)
    & $nssm @NssmArgs
    if ($LASTEXITCODE -ne 0) { throw "nssm $($NssmArgs -join ' ') failed with exit code $LASTEXITCODE" }
}

# 0. NSSM (service wrapper) if not already present
if (-not (Test-Path $nssm)) {
    $zip = Join-Path $env:TEMP 'nssm.zip'
    Invoke-WebRequest 'https://www.nssm.cc/ci/nssm-2.24-101-g897c7ad.zip' -OutFile $zip
    Expand-Archive $zip (Join-Path $env:TEMP 'nssm') -Force
    New-Item -ItemType Directory -Force (Split-Path $nssm) | Out-Null
    Copy-Item (Join-Path $env:TEMP 'nssm\nssm-2.24-101-g897c7ad\win64\nssm.exe') $nssm
}

# 1. Your config must be in place; the script reads it but never moves it
if (-not (Test-Path $config)) {
    throw "Config not found at $config - put your basalt.json there and re-run"
}
$logDir = Split-Path $config

# 2. Latest release and its windows-x64 archive
$rel = Invoke-RestMethod 'https://api.github.com/repos/jesdga95/basalt/releases/latest' -UserAgent 'basalt-service-script'
$tag = $rel.tag_name
$asset = $rel.assets | Where-Object { $_.name -eq "basalt-$tag-windows-x64.zip" }
if (-not $asset) { throw "Release $tag has no windows-x64 archive" }
$ver = Join-Path $root "basalt-$tag-windows-x64"
$bin = Join-Path $ver 'bin'
$exe = Join-Path $bin 'basalt.exe'
Write-Host "Latest release: $tag"

# 3. Nothing to do when this exact version is already installed and serving
$svcNow = Get-Service $svc -ErrorAction SilentlyContinue
$already = $false
if ($svcNow -and $svcNow.Status -eq 'Running' -and (Test-Path $exe)) {
    $svcParams = "HKLM:\SYSTEM\CurrentControlSet\Services\$svc\Parameters"
    $curBin = (Get-ItemProperty $svcParams -Name AppDirectory -ErrorAction SilentlyContinue).AppDirectory
    if ($curBin -eq $bin) { $already = $true }
}

if ($already) {
    Write-Host "Already on $tag with the service running. Nothing to do."
} else {
    # 4. Tear down any existing service so its files can be replaced and so
    #    the service can be re-registered at the end
    if ($svcNow) {
        if ($svcNow.Status -eq 'Running') { Stop-Service $svc }
        Invoke-Nssm @('remove', $svc, 'confirm')
    }

    # 5. Full overwrite: delete C:\basalt and extract the new release into it
    if (-not (Test-Path $exe)) {
        if (Test-Path $root) { Remove-Item $root -Recurse -Force }
        $zip = Join-Path $env:TEMP $asset.name
        Write-Host "Downloading $($asset.name)..."
        Invoke-WebRequest $asset.browser_download_url -OutFile $zip
        Write-Host 'Extracting...'
        Expand-Archive $zip $root -Force
        Remove-Item $zip
    }

    # 6. venv and requirements. basalt serve runs the Python server and finds
    #    the interpreter at .venv in the release root (the directory above
    #    bin), so the venv goes there. setup.cmd puts it in bin, where
    #    basalt never looks, and then falls back to a PATH python.
    $py = Join-Path $ver '.venv\Scripts\python.exe'
    if (-not (Test-Path $py)) {
        Write-Host 'Creating the Python environment...'
        & py -3.12 -m venv (Join-Path $ver '.venv')
        if ($LASTEXITCODE -ne 0) { throw 'venv creation failed (is Python 3.12 installed?)' }
    }
    Write-Host 'Installing Python requirements...'
    & $py -m pip install -r (Join-Path $ver 'requirements.txt')
    if ($LASTEXITCODE -ne 0) { throw 'pip install failed' }

    # 7. Register the service against the config in AppData and start it
    Invoke-Nssm @('install', $svc, $exe)
    Invoke-Nssm @('set', $svc, 'AppDirectory', $bin)
    Invoke-Nssm @('set', $svc, 'AppParameters', "serve --config $config")
    Invoke-Nssm @('set', $svc, 'AppStdout', (Join-Path $logDir 'service-out.log'))
    Invoke-Nssm @('set', $svc, 'AppStderr', (Join-Path $logDir 'service-err.log'))
    Invoke-Nssm @('set', $svc, 'Start', 'SERVICE_AUTO_START')
    Start-Service $svc
}

# 8. Show status
Get-Service $svc | Format-List Name, Status, StartType