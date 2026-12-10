# Basalt service remover (run in an administrator PowerShell)
# Stops and removes the BasaltServer service. Your config and logs in
# AppData\Roaming\basalt, the models in C:\LLMs, C:\basalt itself and
# nssm.exe are left untouched.
#
# For a full cleanup, also delete those folders and C:\ProgramData\nssm.
# Note: for a version upgrade you do not need this script; the installer
# replaces an existing BasaltServer service on re-run.

$nssm = 'C:\ProgramData\nssm\nssm.exe'

$svc = Get-Service -Name BasaltServer -ErrorAction SilentlyContinue
if ($svc) {
    if ($svc.Status -ne 'Stopped') {
        Stop-Service BasaltServer
    }
    & $nssm remove BasaltServer confirm
    if ($LASTEXITCODE -ne 0) { throw "nssm remove failed with exit code $LASTEXITCODE" }
    Write-Host 'BasaltServer service removed.'
} else {
    Write-Host 'No BasaltServer service is registered. Nothing to do.'
}