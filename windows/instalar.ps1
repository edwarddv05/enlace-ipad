# Instala EnlacePC en este usuario: compila EnlacePC.cs y EnlaceVentanas.cs, lo inicia con la sesion
# y retira los tres programas que hacia por separado (EscalaPantalla, Latido60 y
# MoverVentanas). No necesita administrador. Se puede ejecutar otra vez para
# actualizarlo.
#   powershell -ExecutionPolicy Bypass -File windows\instalar.ps1
$ErrorActionPreference = 'Stop'
$base = Join-Path $env:LOCALAPPDATA 'PantallaEnlace'
$dest = Join-Path $base 'EnlacePC'
$exe = Join-Path $dest 'EnlacePC.exe'
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$run = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'

New-Item -ItemType Directory -Force $dest | Out-Null

# Lo que ya corre: el propio EnlacePC (para actualizarlo) y los tres anteriores.
Get-Process EnlacePC, EscalaPantalla, Latido60 -ErrorAction SilentlyContinue | Stop-Process -Force
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -like '*PantallaEnlace\Ventanas\MoverVentanas.ps1*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
Start-Sleep -Milliseconds 500

$tmp = Join-Path $dest 'EnlacePC.nuevo.exe'
& $csc -nologo -target:winexe -optimize+ "-out:$tmp" -r:System.Windows.Forms.dll -r:System.Drawing.dll -r:System.Core.dll -r:System.Web.Extensions.dll (Join-Path $PSScriptRoot 'EnlacePC.cs') (Join-Path $PSScriptRoot 'EnlaceVentanas.cs')
if ($LASTEXITCODE -ne 0) { throw 'No se pudo compilar EnlacePC.cs.' }
Move-Item -Force $tmp $exe

# La escala elegida y el orden de los iconos siguen donde estaban.
foreach ($f in 'escala.txt', 'iconos_pc.txt') {
    $old = Join-Path $base "Escala\$f"
    if ((Test-Path $old) -and -not (Test-Path (Join-Path $dest $f))) { Copy-Item $old $dest }
}

# Un solo inicio con la sesion.
Remove-ItemProperty -Path $run -Name 'PantallaEnlaceVentanas' -ErrorAction SilentlyContinue
Set-ItemProperty -Path $run -Name 'EnlacePC' -Value "`"$exe`""

# Los anteriores quedan guardados, no borrados.
$archive = Join-Path $base 'anteriores'
foreach ($d in 'Escala', 'Latido', 'Ventanas') {
    $p = Join-Path $base $d
    if (Test-Path $p) {
        New-Item -ItemType Directory -Force $archive | Out-Null
        Move-Item $p (Join-Path $archive $d) -Force
    }
}

Start-Process $exe
"EnlacePC instalado en $exe y en marcha. Registro: $(Join-Path $dest 'enlace-pc.log')"
