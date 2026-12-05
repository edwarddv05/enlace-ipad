# Mantiene abierto el servidor de MoonlightWeb (puerto 443), que es a donde
# llega enlace.yuleisiyelder.com por el tunel. Si nadie escucha en el 443, lo
# abre. Lo ejecuta la tarea "Enlace - vigilar MoonlightWeb" al iniciar sesion
# y cada 2 minutos. Cada vez que lo tiene que abrir lo anota en vigilante.log.
#
# Instalar (sin administrador, para el usuario actual):
#   powershell -ExecutionPolicy Bypass -File windows\vigilar-moonlightweb.ps1 -Instalar
# Quitar:
#   powershell -ExecutionPolicy Bypass -File windows\vigilar-moonlightweb.ps1 -Quitar
param([switch]$Instalar, [switch]$Quitar)

$dir = Join-Path $env:LOCALAPPDATA 'Enlace'
$task = 'Enlace - vigilar MoonlightWeb'
$exe = 'C:\Program Files\MoonlightWeb\MoonlightWeb.exe'

if ($Quitar) {
    Unregister-ScheduledTask -TaskName $task -Confirm:$false -ErrorAction SilentlyContinue
    Write-Output 'Tarea quitada.'
    return
}

if ($Instalar) {
    New-Item -ItemType Directory -Force $dir | Out-Null
    $copia = Join-Path $dir 'vigilar-moonlightweb.ps1'
    Copy-Item $PSCommandPath $copia -Force
    # conhost --headless: sin ventana que aparezca cada 2 minutos.
    $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" `
        -Argument "--headless powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$copia`""
    # Al iniciar sesion, y cada 2 minutos desde ahora y para siempre (solo
    # corre con la sesion abierta).
    $logon = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
    $logon.Delay = 'PT30S'
    $cada = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 2)
    $trigger = @($logon, $cada)
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew -StartWhenAvailable
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
    Register-ScheduledTask -TaskName $task -Action $action -Trigger $trigger -Settings $settings -Principal $principal `
        -Description 'Abre MoonlightWeb si su servidor (puerto 443) no responde, para que funcione enlace.yuleisiyelder.com.' -Force | Out-Null
    Start-ScheduledTask -TaskName $task
    Write-Output "Tarea instalada: $task"
    return
}

$escucha = Get-NetTCPConnection -LocalPort 443 -State Listen -ErrorAction SilentlyContinue |
    Where-Object { (Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue).Name -eq 'MoonlightWeb' }
if ($escucha) { return }

# Recien abierto tarda unos segundos en escuchar: no abrir un segundo.
$recien = Get-Process MoonlightWeb -ErrorAction SilentlyContinue |
    Where-Object { $_.SessionId -eq (Get-Process -Id $PID).SessionId -and $_.StartTime -gt (Get-Date).AddSeconds(-60) }
if ($recien) { return }

Start-Process $exe -ArgumentList '--autostart'
New-Item -ItemType Directory -Force $dir | Out-Null
"$(Get-Date -Format s) MoonlightWeb no escuchaba en el 443; abierto de nuevo." |
    Add-Content (Join-Path $dir 'vigilante.log')
