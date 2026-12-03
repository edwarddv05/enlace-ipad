# Portapapeles de archivos

El receptor se ejecuta en la cuenta de Windows que controla Enlace. Para instalar la dependencia y arrancarlo por Tailscale, abre PowerShell en la carpeta del proyecto.

```powershell
python -m pip install cryptography
$direccionEnlace = (tailscale ip -4).Trim()
python scripts/clipboard_receiver.py --listen $direccionEnlace
```

En otra consola, genera la invitación. En una red local también puedes usar la IPv4 de Windows al arrancar el receptor y al generar la invitación.

```powershell
python scripts/clipboard_receiver.py --invite (tailscale ip -4).Trim()
```

En Enlace, abre los ajustes del PC emparejado, pega la invitación y toca **Vincular portapapeles de archivos**. La invitación da acceso de escritura al portapapeles de Windows. Compártela solo con el dispositivo que quieras vincular.

En el iPad, copia uno o varios archivos desde Archivos. Abre el Explorador de Windows en Enlace, entra en la carpeta de destino y usa **⌘V**, **Ctrl+V** o **Pegar del iPad**. Si Windows bloquea la recepción en la red, el receptor necesita acceso de entrada TCP al puerto 47996 en la interfaz elegida.

El receptor admite hasta 32 archivos y 256 MB por pegado. Windows conserva las copias que el Explorador crea en la carpeta de destino. Los archivos intermedios se guardan en `%LOCALAPPDATA%\Enlace\FileClipboard\received` y el receptor elimina los lotes de más de siete días al arrancar.
