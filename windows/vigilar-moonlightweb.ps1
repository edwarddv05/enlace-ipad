# Mantiene abierto el servidor de MoonlightWeb (puerto 443), que es a donde
# llega enlace.yuleisiyelder.com por el tunel. Se queda esperando a que
# MoonlightWeb se cierre y lo vuelve a abrir en unos segundos. Lo ejecuta la
# tarea "Enlace - vigilar MoonlightWeb" al iniciar sesion; la tarea tambien
# mira cada 2 minutos que el propio vigilante siga vivo. Cada reapertura queda
# anotada en %LOCALAPPDATA%\Enlace\vigilante.log.
#
# Para cerrar MoonlightWeb a proposito, quita antes la tarea (si no, vuelve a
# abrirse).
#
# Instalar (sin administrador, para el usuario actual):
#   powershell -ExecutionPolicy Bypass -File windows\vigilar-moonlightweb.ps1 -Instalar
# Quitar:
#   powershell -ExecutionPolicy Bypass -File windows\vigilar-moonlightweb.ps1 -Quitar
param([switch]$Instalar, [switch]$Quitar)

$dir = Join-Path $env:LOCALAPPDATA 'Enlace'
$task = 'Enlace - vigilar MoonlightWeb'
$exe = 'C:\Program Files\MoonlightWeb\MoonlightWeb.exe'
$log = Join-Path $dir 'vigilante.log'

if ($Quitar -or $Instalar) {
    Stop-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $task -Confirm:$false -ErrorAction SilentlyContinue
    if ($Quitar) { Write-Output 'Tarea quitada.'; return }

    New-Item -ItemType Directory -Force $dir | Out-Null
    $copia = Join-Path $dir 'vigilar-moonlightweb.ps1'
    Copy-Item $PSCommandPath $copia -Force
    # conhost --headless: sin ventana.
    $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" `
        -Argument "--headless powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$copia`""
    # Al iniciar sesion, y cada 2 minutos por si el vigilante se cayera: si
    # ya esta corriendo, la tarea no abre otro (IgnoreNew).
    $logon = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
    $logon.Delay = 'PT30S'
    $cada = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 2)
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -StartWhenAvailable
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
    Register-ScheduledTask -TaskName $task -Action $action -Trigger @($logon, $cada) -Settings $settings -Principal $principal `
        -Description 'Reabre MoonlightWeb en cuanto se cierra, para que funcione enlace.yuleisiyelder.com.' | Out-Null
    Start-ScheduledTask -TaskName $task
    Write-Output "Tarea instalada: $task"
    return
}

function Write-Nota($s) {
    New-Item -ItemType Directory -Force $dir | Out-Null
    "$(Get-Date -Format s) $s" | Add-Content $log
}

$sesion = (Get-Process -Id $PID).SessionId

# El servidor: MoonlightWeb.exe en esta sesion que no sea un proceso auxiliar
# (stream worker, actualizacion, pantalla virtual, servicio).
function Get-Servidor {
    Get-CimInstance Win32_Process -Filter "Name='MoonlightWeb.exe' AND SessionId=$sesion" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine -notmatch '--(stream-worker|worker-service|update-apply|vdisplay-apply)' } |
        ForEach-Object { Get-Process -Id $_.ProcessId -ErrorAction SilentlyContinue } |
        Select-Object -First 1
}

function Test-Actualizando {
    (Get-ScheduledTask -TaskName 'MoonlightWeb Update' -ErrorAction SilentlyContinue).State -eq 'Running'
}

while ($true) {
    $p = Get-Servidor
    if ($p) {
        $p.WaitForExit()
        Write-Nota "MoonlightWeb (PID $($p.Id)) se cerro."
        Start-Sleep -Seconds 2
        continue
    }
    # Una actualizacion cierra MoonlightWeb y lo vuelve a abrir ella misma.
    if (Test-Actualizando) { Start-Sleep -Seconds 5; continue }
    Start-Process $exe -ArgumentList '--autostart'
    Write-Nota 'MoonlightWeb abierto de nuevo.'
    # Si no arrancara (por ejemplo, el exe en plena actualizacion), no insistir
    # en bucle.
    Start-Sleep -Seconds 10
}
