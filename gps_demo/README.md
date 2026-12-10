# GPS en vivo

Demostración de Flutter para la Unidad 4 de Desarrollo de Aplicaciones Móviles. Muestra latitud, longitud, precisión horizontal estimada y hora de la lectura. Usa `geolocator` y no guarda ni comparte las coordenadas. Solo solicita ubicación mientras se usa la app.

## Ejecutar en Android

1. Abre la carpeta del proyecto en Android Studio o VS Code.
2. Inicia un emulador Android o conecta un teléfono con depuración USB.
3. Ejecuta `flutter pub get` y `flutter run`. Pulsa **Iniciar ubicación** y concede el permiso **Mientras se usa la app**.
4. En el emulador, envía dos posiciones desde **Extended controls → Location**. En un dispositivo físico, prueba al aire libre si tarda en recibir la primera lectura.
5. Pulsa **Detener seguimiento** para cancelar el flujo. También se detiene al pasar a segundo plano.

En Android 12 y posteriores se puede conceder ubicación aproximada. La app muestra la precisión que reporta el sistema. Si rechazas el permiso puedes volver a intentar; si queda bloqueado, usa **Abrir ajustes**. Si la ubicación del dispositivo está apagada, el estado indicará cómo encenderla.

## Ejecutar en iOS

Requiere macOS y Xcode. Desde esta carpeta ejecuta `flutter pub get` y `BYPASS_PERMISSION_LOCATION_ALWAYS=1 flutter run` si usas Swift Package Manager. Con CocoaPods, `ios/Podfile` aplica la misma bandera al plugin `geolocator_apple`. La justificación del permiso está en `ios/Runner/Info.plist`. No se solicita ubicación permanente.

## Código y comprobaciones

- `lib/main.dart`: interfaz Flutter y suspensión del seguimiento en segundo plano.
- `lib/location_controller.dart`: solicita permisos y administra el flujo de coordenadas.
- `test/`: pruebas de permisos, sensor desactivado, actualización de coordenadas y pantalla inicial.
- `flutter analyze` y `flutter test`: verifican el código desde la raíz del proyecto.

Las ubicaciones enviadas desde un emulador son simuladas; no son mediciones del GPS de un teléfono.