# Pegar archivos del iPad en el PC

Esta función usa la conexión WebRTC de la transmisión de Enlace, en un canal propio (id 6) para que un envío grande no retrase el mouse ni el teclado. MoonlightWeb solo la anuncia a las sesiones con permiso para usar el portapapeles de este PC; si una sesión sin permiso lo intenta, el PC lo rechaza al momento. Con un MoonlightWeb parcheado antes de este cambio, Enlace usa el canal de entrada como antes. El PIN y la dirección de la sesión son los de MoonlightWeb.

Se necesita Enlace con la función y MoonlightWeb 0.5.0 con el parche `moonlightweb-enlace.patch`. El flujo de trabajo `moonlightweb-archivos.yml` compila la versión para Windows x64 a partir del código fuente de [MoonlightWeb 0.5.0](https://github.com/linckosz/moonlight-web/tree/v0.5.0).

Desde Archivos en el iPad, copia los archivos. En Enlace, abre la carpeta de destino del Explorador de Windows y pulsa **⌘V**, **Ctrl+V** o **Pegar del iPad**. Se pueden enviar hasta 32 archivos y 256 MB por pegado. MoonlightWeb guarda una copia temporal y Enlace emite Ctrl+V después de que Windows confirme que está lista.

Los archivos temporales de más de siete días se eliminan al preparar un nuevo envío. El Explorador conserva las copias pegadas en la carpeta de destino.

# La cámara del iPad como cámara del PC

El mismo parche añade otro canal (id 7) por el que Enlace envía la cámara del iPad: cuadros JPEG de 1280×720 a 30 fps, sin orden y descartando los que llegan tarde. MoonlightWeb los escribe en la cámara virtual de OBS Studio, que tiene que estar instalado en el PC (no hace falta abrirlo). En Discord, Zoom o Teams se elige **OBS Virtual Camera**.

Se abre desde el menú de la transmisión, con **Cámara**. Solo se ofrece cuando el PC transmitido es el mismo que ejecuta MoonlightWeb y la sesión no tiene restricciones. Si OBS está usando su propia cámara virtual, el PC lo avisa y no la toca. Cuando la cámara del iPad se cierra, o pasan tres segundos sin cuadros (por ejemplo, con Enlace en segundo plano), las apps vuelven a ver la imagen de espera de OBS.

# El iPad como dispositivo de confianza

El PIN solo hace falta para emparejar. En ese momento la app pide al PC que
guarde el iPad como dispositivo de confianza (`"trusted_device": true` en
`/api/auth/validate`), y MoonlightWeb apunta la clave pública del iPad en
`%APPDATA%\MoonlightWeb\MoonlightWeb\enlace-devices.json`. Esa clave vive en el
llavero del iPad, no sale de él ni entra en las copias de seguridad.

Cuando la sesión ya no vale (90 días sin usarla, revocada, cookie perdida), la
app entra sola: pide un nonce (`/api/auth/device/start`), lo firma con su
clave y recibe una sesión nueva (`/api/auth/device/finish`). Comprueba además
que la clave del PC es la misma que guardó al emparejar.

Para dejar de confiar en un iPad: «Olvidar este PC» en la app (firma
`/api/auth/device/forget`), o borrar su entrada, o el archivo entero, en el
PC. Después hace falta el PIN otra vez.
