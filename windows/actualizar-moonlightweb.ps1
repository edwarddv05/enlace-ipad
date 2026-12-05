# Cambia el MoonlightWeb.exe instalado por uno compilado con el parche de Enlace
# (flujo moonlightweb-archivos). Solo el .exe: la carpeta frontend instalada
# tiene ajustes propios del visor y no se toca. Guarda una copia del anterior.
# Necesita administrador. Deja el resultado en actualizar-moonlightweb.log,
# junto a este script.
#   powershell -ExecutionPolicy Bypass -File windows\actualizar-moonlightweb.ps1 -Origen <carpeta descargada>
param([Parameter(Mandatory)] [string]$Origen)
$ErrorActionPreference = 'Stop'
$log = Join-Path $PSScriptRoot 'actualizar-moonlightweb.log'
function Say($s) { "$(Get-Date -Format s) $s" | Tee-Object -FilePath $log -Append }
Remove-Item $log -ErrorAction SilentlyContinue

try {
    $dir = 'C:\Program Files\MoonlightWeb'
    $nuevo = Join-Path $Origen 'MoonlightWeb.exe'
    $actual = Join-Path $dir 'MoonlightWeb.exe'
    if (-not (Test-Path $nuevo)) { throw "No esta $nuevo" }

    # El vigilante (vigilar-moonlightweb.ps1) lo reabriria a mitad de la copia.
    $vigilante = Get-ScheduledTask -TaskName 'Enlace - vigilar MoonlightWeb' -ErrorAction SilentlyContinue
    if ($vigilante) {
        Disable-ScheduledTask -InputObject $vigilante | Out-Null
        Stop-ScheduledTask -InputObject $vigilante
        Say 'Vigilante en pausa'
    }

    Say 'Parando MoonlightWeb'
    Stop-Service 'MoonlightWeb Worker' -Force
    Get-Process MoonlightWeb -ErrorAction SilentlyContinue | Stop-Process -Force
    for ($i = 0; $i -lt 30 -and (Get-Process MoonlightWeb -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Milliseconds 500 }
    if (Get-Process MoonlightWeb -ErrorAction SilentlyContinue) { throw 'MoonlightWeb no se cerro' }

    $copia = "$actual.antes-$(Get-Date -Format yyyyMMdd-HHmmss)"
    Copy-Item $actual $copia
    Say "Copia del anterior: $copia"
    try {
        Copy-Item $nuevo $actual -Force
    } catch {
        Copy-Item $copia $actual -Force
        throw "No se pudo copiar el nuevo; se dejo el anterior. $_"
    }
    Say "Instalado: $((Get-FileHash $actual).Hash)"

    Start-Service 'MoonlightWeb Worker'
    Say "Servicio: $((Get-Service 'MoonlightWeb Worker').Status)"
    Say 'LISTO'
} catch {
    Say "ERROR: $_"
    try { Start-Service 'MoonlightWeb Worker' -ErrorAction SilentlyContinue } catch {}
} finally {
    # El vigilante vuelve y abre el servidor en la sesion del usuario.
    if ($vigilante) {
        Enable-ScheduledTask -InputObject $vigilante | Out-Null
        Start-ScheduledTask -InputObject $vigilante
        Say 'Vigilante de nuevo en marcha'
    }
}
