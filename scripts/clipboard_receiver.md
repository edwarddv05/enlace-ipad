# Portapapeles de archivos por Internet

El PC de Windows debe estar encendido con el receptor y su túnel HTTPS activos. El iPad puede estar en cualquier red con Internet.

En Windows, ejecuta el receptor dentro de la cuenta que usa Enlace.

```powershell
python -m pip install cryptography
python scripts/clipboard_receiver.py --internet
```

Publica el receptor usando un túnel de Cloudflare hacia `http://127.0.0.1:47996`. Un dominio propio en un túnel configurado conserva la dirección. Para iniciar un túnel temporal, ejecuta esto en otra consola.

```powershell
cloudflared tunnel --url http://127.0.0.1:47996
```

Genera la invitación con la URL HTTPS del túnel. La invitación contiene la clave de cifrado y da acceso de escritura al portapapeles de Windows. Compártela únicamente con el iPad que quieras vincular.

```powershell
python scripts/clipboard_receiver.py --internet-invite https://tu-receptor.trycloudflare.com
```

En Enlace, abre los ajustes del PC emparejado, pega la invitación y toca **Vincular portapapeles de archivos**. Copia uno o varios archivos desde Archivos en el iPad. Abre en la transmisión la carpeta de destino del Explorador de Windows y usa **⌘V**, **Ctrl+V** o **Pegar del iPad**.

El receptor admite hasta 32 archivos y 90 MB en total por pegado a través del túnel. Enlace cifra los nombres y datos antes de enviarlos. Los archivos intermedios se guardan en `%LOCALAPPDATA%\Enlace\FileClipboard\received` y se eliminan al reiniciar el receptor si tienen más de siete días.

Los túneles temporales cambian de URL al reiniciarse. Si esto sucede, genera una invitación con la nueva URL y vuelve a vincular el iPad.
