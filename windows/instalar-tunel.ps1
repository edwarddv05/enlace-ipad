# Instala el tunel de Cloudflare de Enlace como servicio de Windows: arranca
# con el PC, sin sesion abierta, y se reinicia solo si se cae. La
# configuracion (config.yml) deja pasar solo las rutas de la app; el visor
# web responde 404. Necesita administrador. Resultado en instalar-tunel.log.
#   powershell -ExecutionPolicy Bypass -File windows\instalar-tunel.ps1 -Config <config.yml> -Credenciales <id>.json
param(
    [Parameter(Mandatory)] [string]$Config,
    [Parameter(Mandatory)] [string]$Credenciales
)
$ErrorActionPreference = 'Stop'
$log = Join-Path $PSScriptRoot 'instalar-tunel.log'
function Say($s) { "$(Get-Date -Format s) $s" | Tee-Object -FilePath $log -Append }
Remove-Item $log -ErrorAction SilentlyContinue

try {
    $dir = 'C:\ProgramData\EnlaceTunel'
    $exe = 'C:\Program Files (x86)\cloudflared\cloudflared.exe'
    $name = 'EnlaceTunel'
    if (-not (Test-Path $exe)) { throw "No esta $exe" }

    New-Item -ItemType Directory -Force $dir | Out-Null
    # Las credenciales del tunel son secretas: solo SYSTEM y administradores.
    icacls $dir /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'No se pudieron proteger los permisos de la carpeta.' }
    Copy-Item $Config (Join-Path $dir 'config.yml') -Force
    Copy-Item $Credenciales $dir -Force
    Say "Configuracion en $dir"

    $svc = Get-Service $name -ErrorAction SilentlyContinue
    if ($svc) {
        Stop-Service $name -Force -ErrorAction SilentlyContinue
        sc.exe delete $name | Out-Null
        Start-Sleep -Seconds 2
    }
    $bin = "`"$exe`" --config `"$dir\config.yml`" tunnel run"
    New-Service -Name $name -BinaryPathName $bin -DisplayName 'Enlace: tunel de Cloudflare' `
        -Description 'enlace.yuleisiyelder.com hacia MoonlightWeb, solo para la app Enlace.' -StartupType Automatic | Out-Null
    sc.exe failure $name reset= 86400 actions= restart/5000/restart/15000/restart/60000 | Out-Null
    Start-Service $name
    Start-Sleep -Seconds 5
    Say "Servicio: $((Get-Service $name).Status)"
    Say 'LISTO'
} catch {
    Say "ERROR: $_"
}
