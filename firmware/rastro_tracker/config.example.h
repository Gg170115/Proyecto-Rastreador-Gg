#pragma once

// Copia este archivo como config.h. config.h queda excluido de Git.
// Perfil EXCLUSIVO: LILYGO T-SIM7670G-S3 original, como la variante H707
// de la imagen. NO usar con T-SIM7670G-S3-Standard ni otras placas.
// Comprueba la serigrafia de tu placa antes de poner true.
constexpr bool RASTRO_ORIGINAL_BOARD_CONFIRMED = false;

constexpr char RASTRO_DEVICE_ID[] = "esp32-001";
constexpr unsigned long RASTRO_GPS_SAMPLE_MS = 10000UL;

// Referencia oficial Telcel: guia Huawei GX8 de telcel.com (2016).
// Confirma estos valores para TU SIM/plan; APN empresarial/M2M puede diferir.
constexpr char RASTRO_APN[] = "internet.itelcel.com";
constexpr uint8_t RASTRO_APN_AUTH_MODE = 1;  // 0=sin auth, 1=PAP, 2=CHAP.
constexpr char RASTRO_APN_USER[] = "webgprs";
constexpr char RASTRO_APN_PASSWORD[] = "webgprs2002";
constexpr char RASTRO_SERVER_HOST[] = "tu-host";
constexpr char RASTRO_INGEST_URL[] =
    "https://tu-host/v1/devices/esp32-001/positions";
constexpr char RASTRO_INGEST_TOKEN[] = "CONFIGURAR_FUERA_DE_GIT";

// Por defecto solo JSON por Serial. Nunca se usa authmode=0 para TLS.
// El transporte real exige CA presente y parametros TLS comprobados por AT.
constexpr bool RASTRO_REQUEST_CELLULAR_UPLOAD = false;
// Permite probar TLS mediante HEAD SIN TOKEN ni posicion. No sube datos.
// Utiliza esta opcion para comprobar certificados invalidos antes de aprobarlos.
constexpr bool RASTRO_TLS_PROBE_ONLY = false;
// Solo true DESPUES de verificar en hardware CA, nombre y certificado vencido.
constexpr bool RASTRO_TLS_NEGATIVE_TESTS_PASSED = false;

constexpr char RASTRO_CA_FILENAME[] = "rastro-ca.pem";
// Primera provision: pega la CA publica del emisor de tu host en este literal,
// habilita provision y manten el upload deshabilitado. Luego vuelve a false.
constexpr bool RASTRO_PROVISION_CA_ON_BOOT = false;
constexpr char RASTRO_ROOT_CA_PEM[] = R"PEM(
)PEM";
constexpr char RASTRO_TEST_CA_PEM[] = R"TESTCA(
)TESTCA";
