# Pegar archivos del iPad en el PC

Esta función usa la conexión WebRTC de la transmisión de Enlace, en un canal propio (id 6) para que un envío grande no retrase el mouse ni el teclado. MoonlightWeb solo la anuncia a las sesiones con permiso para usar el portapapeles de este PC; si una sesión sin permiso lo intenta, el PC lo rechaza al momento. Con un MoonlightWeb parcheado antes de este cambio, Enlace usa el canal de entrada como antes. El PIN y la dirección de la sesión son los de MoonlightWeb.

Se necesita Enlace con la función y MoonlightWeb 0.5.0 con el parche `moonlightweb-file-clipboard.patch`. El flujo de trabajo `moonlightweb-archivos.yml` compila la versión para Windows x64 a partir del código fuente de [MoonlightWeb 0.5.0](https://github.com/linckosz/moonlight-web/tree/v0.5.0).

Desde Archivos en el iPad, copia los archivos. En Enlace, abre la carpeta de destino del Explorador de Windows y pulsa **⌘V**, **Ctrl+V** o **Pegar del iPad**. Se pueden enviar hasta 32 archivos y 256 MB por pegado. MoonlightWeb guarda una copia temporal y Enlace emite Ctrl+V después de que Windows confirme que está lista.

Los archivos temporales de más de siete días se eliminan al preparar un nuevo envío. El Explorador conserva las copias pegadas en la carpeta de destino.
