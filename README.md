# Rastreador Gg

Proyecto integrador de Desarrollo de Aplicaciones Móviles. Incluye una práctica de GPS en vivo con el teléfono y la app Android que consulta un rastreador LILYGO.

| Carpeta | Contenido |
| --- | --- |
| gps_demo | Flutter: permisos de ubicación y actualizaciones GPS en vivo. |
| rastreador_gg | Flutter: mapa, historial, batería y vinculación del rastreador. |
| firmware/rastro_tracker | ESP32-S3: lectura GNSS y envío HTTPS por LTE. |
| deploy/cloudflare | Worker, esquema D1 y pruebas del servidor. |

## Ejecutar en Android

Con Flutter, Android SDK y un equipo o emulador Android ya configurados, entra a gps_demo o rastreador_gg:

~~~sh
flutter pub get
flutter test
flutter run
~~~

La práctica GPS usa la ubicación del teléfono. En un emulador puedes introducir una ubicación de prueba. Si deniegas el permiso, no recibe coordenadas.

La app del rastreador usa el servidor en una configuración propia. Para conectarla al backend que administres:

~~~sh
flutter run --dart-define=RASTRO_API_URL=https://tu-servidor.example --dart-define=RASTRO_LOGIN=true
~~~

Android fue el objetivo de la entrega. El código base de Flutter para iOS no sustituye una configuración y prueba real de permisos en iPhone.

## Placa y nube

Configura una copia local de firmware/rastro_tracker/config.example.h como config.h para la LILYGO T-SIM7670G-S3 original. Ese archivo no se publica. El envío celular permanece apagado en la configuración de ejemplo.

El Worker recibe y valida las lecturas; D1 guarda el historial y la app consulta a través del Worker. Para las pruebas del código del Worker, entra a deploy/cloudflare y ejecuta npm ci y npm test. Para desplegarlo hace falta enlazar tu propia base D1 y configurar los secretos en Cloudflare. Este paquete no incluye la configuración de producción, datos del rastreador ni el informe personal.
