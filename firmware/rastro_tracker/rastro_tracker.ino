/*
 * Rastro - adaptador GNSS para LILYGO T-SIM7670G-S3 ORIGINAL (H707).
 * JSON por Serial y transporte LTE HTTPS opt-in con CA y TLS comprobados.
 * Requiere el fork TinyGSM incluido en LilyGo-Modem-Series, no mainline.
 * Fuentes y configuracion: ../README.md.
 */
#include <Arduino.h>
#include <math.h>
#include <Preferences.h>
#include "report_policy.h"
#include "config.h"

#define TINY_GSM_MODEM_SIM7670G
#define TINY_GSM_RX_BUFFER 1024
#include <TinyGsmClient.h>

#ifndef TINY_GSM_FORK_LIBRARY
#error "Instala el fork TinyGSM incluido en LilyGo-Modem-Series; consulta firmware/README.md"
#endif
#include "cellular_transport.h"
#include "verified_lte.h"

// GPIO del ESP32, perfil original. No son los pines de la variante Standard.
constexpr int MODEM_RX_PIN = 10;
constexpr int MODEM_TX_PIN = 11;
constexpr int MODEM_PWRKEY_PIN = 18;
constexpr int MODEM_RESET_PIN = 17;
constexpr int MODEM_DTR_PIN = 9;
// On-board blue LED, active-low on this original board; not a modem/charge LED.
constexpr int BOARD_BLUE_LED = 12;
constexpr int BATTERY_ADC_PIN = 4;
void setBlueLed(bool on) { digitalWrite(BOARD_BLUE_LED, on ? LOW : HIGH); }
// GPIO interno del MODEM: controla alimentacion de la antena GNSS activa.
constexpr int MODEM_GNSS_ANTENNA_GPIO = 4;
constexpr int MODEM_GNSS_ANTENNA_LEVEL = 1;

TinyGsm modem(Serial1);
RastroCellularTransport cellular(modem);
VerifiedLte verifiedLte(modem);
bool gnssReady = false;
unsigned long lastSampleAt = 0;
RastroReportPolicy report;
Preferences reportNvs;
bool reportStoreReady = false;
bool probeFinished = false;

void reportState() {
  Serial.print(F("# RASTRO_RATE: "));
  Serial.println(report.intervalSeconds);
}

bool saveProfile(uint16_t seconds, uint8_t modes) {
  if (!rastroRateValid(seconds) || modes > RASTRO_MODE_MAX) return false;
  if (seconds == report.intervalSeconds && modes == report.modes) return true;
  const uint16_t packed = seconds * 16U + modes;
  if (!reportStoreReady || reportNvs.putUShort("profile-v3", packed) != sizeof(packed)) return false;
  report.intervalSeconds = seconds;
  report.modes = modes;
  setBlueLed((modes & RASTRO_LED) != 0);
  return true;
}

constexpr int USB_ADC_CUTOFF_MV = 200;
bool usbPower = true;
uint32_t lastPowerSample = 0;
uint8_t powerVotes = 0;
constexpr uint8_t NO_BATTERY_ESTIMATE = 255;
uint8_t lastBattery = NO_BATTERY_ESTIMATE, savedBattery = NO_BATTERY_ESTIMATE;
uint32_t lastBatterySample = 0, batterySavedAt = 0;
int sampleBatteryPercent();

void checkpointBattery(bool force = false) {
  if (!reportStoreReady || lastBattery > 100 || lastBattery == savedBattery) return;
  const uint32_t now = millis();
  if (!force && savedBattery <= 100 && uint32_t(now - batterySavedAt) < 120000UL) return;
  batterySavedAt = now;
  if (reportNvs.putUChar("battery-last", lastBattery) == sizeof(lastBattery)) savedBattery = lastBattery;
}

void rememberBattery() {
  if (usbPower || uint32_t(millis() - lastBatterySample) < 5000UL) return;
  lastBatterySample = millis();
  const int estimated = sampleBatteryPercent();
  if (estimated >= 0 && estimated <= 100) {
    lastBattery = estimated;
    checkpointBattery();
  }
}

struct TrafficTally { uint64_t bytes, requests; };
TrafficTally trafficCheckpoint{0,0};
uint32_t trafficAttemptAt = 0;
bool persistedTrafficV4 = false;
void checkpointTraffic(bool force = false) {
  const TrafficTally tally{verifiedLte.trafficBytes(),verifiedLte.trafficRequests()};
  if (!reportStoreReady ||
      (!force && (tally.bytes - trafficCheckpoint.bytes < 65536ULL ||
                  uint32_t(millis() - trafficAttemptAt) < 30000UL))) return;
  if (persistedTrafficV4 && tally.bytes == trafficCheckpoint.bytes && tally.requests == trafficCheckpoint.requests) return;
  trafficAttemptAt = millis();
  if (reportNvs.putBytes("lte-tally", &tally, sizeof(tally)) == sizeof(tally)) {
    trafficCheckpoint = tally;
    persistedTrafficV4 = true;
  }
}

void reportPower() {
  Serial.println(usbPower ? "# RASTRO_POWER: USB" : "# RASTRO_POWER: BATTERY");
  if (usbPower && lastBattery <= 100) Serial.printf("# RASTRO_BATTERY: %u\n", unsigned(lastBattery));
}

void scanPower() {
  const uint32_t now = millis();
  if (uint32_t(now - lastPowerSample) < 450UL) return;
  lastPowerSample = now;
  // Original H707 physically disconnects the divider under USB-C, resulting
  // in near-zero ADC voltage. Treat absent ADC as pause rather than waste SIM
  // data on a charger or an unverified source. Firmware never calls this an SOC.
  const bool sensedUsb = analogReadMilliVolts(BATTERY_ADC_PIN) < USB_ADC_CUTOFF_MV;
  if (sensedUsb == usbPower) { powerVotes = 0; return; }
  // Pause on the first evidence of USB; debounce only when resuming.
  if (!sensedUsb && ++powerVotes < 3) return;
  powerVotes = 0;
  usbPower = sensedUsb;
  if (usbPower) {
    checkpointTraffic(true);
    checkpointBattery(true);
  } else {
    verifiedLte.resumeAfterUsb();
    report.resumeAfterUsb();
    lastSampleAt = now - RASTRO_GPS_SAMPLE_MS;
    lastBatterySample = now - 5000UL;
  }
  reportPower();
}

time_t settingsTime = 0;
int64_t settingsClockUs = 0;
void syncReportingSettings() {
  if (!settingsTime) return;
  const int64_t elapsed = (esp_timer_get_time() - settingsClockUs) / 1000000LL;
  if (elapsed < 0 || elapsed > 86400LL) return;
  uint16_t desired = 0;
  uint8_t modes = 99;
  if (verifiedLte.pollSettings(settingsTime + elapsed, report.intervalSeconds, report.modes, desired, modes) &&
      (desired != report.intervalSeconds || modes != report.modes) && saveProfile(desired, modes)) {
    reportState();
  }
}

void applySerialPreference(const char* message) {
  const char* qaPrefix="RASTRO QA ";
  if (RASTRO_TLS_PROBE_ONLY && strncmp(message,qaPrefix,strlen(qaPrefix))==0) {
    const char* raw=message+strlen(qaPrefix);
    char* end=nullptr;
    const unsigned long epoch=strtoul(raw,&end,10);
    if (strlen(raw)==10 && end && !*end && epoch>=1704067200UL && epoch<=2100000000UL) {
      probeFinished=true;
      verifiedLte.probe(time_t(epoch),true);
    }
    return;
  }
  if (!strcmp(message, "RASTRO POWER?")) {
    reportPower();
    return;
  }
  if (!strcmp(message, "RASTRO TRAFFIC?")) {
    Serial.printf("# RASTRO_TRAFFIC: %llu %llu\n",
        static_cast<unsigned long long>(verifiedLte.trafficBytes()),
        static_cast<unsigned long long>(verifiedLte.trafficRequests()));
    return;
  }
  if (!strcmp(message, "RASTRO RATE?")) {
    reportState();
    return;
  }
  const char* prefix = "RASTRO RATE ";
  if (strncmp(message, prefix, strlen(prefix)) != 0) return;
  const char* value = message + strlen(prefix);
  uint16_t desired = !strcmp(value, "30") ? 30 : !strcmp(value, "60") ? 60 :
                     !strcmp(value, "120") ? 120 : !strcmp(value, "300") ? 300 : 0;
  if (desired == 0) return;
  if (!saveProfile(desired, report.modes)) {
    Serial.println(F("# RASTRO_RATE_ERROR"));
    return;
  }
  reportState();
}

void readSerialPreferences() {
  static char line[25];
  static uint8_t size = 0;
  static bool overflow = false;
  // Bound work per loop, reject rather than truncate oversize input.
  for (int i = 0; i < 64 && Serial.available(); ++i) {
    const char c = char(Serial.read());
    if (c == '\n') {
      if (!overflow) {
        line[size] = 0;
        applySerialPreference(line);
      }
      size = 0;
      overflow = false;
    } else if (c != '\r' && !overflow) {
      if (size < sizeof(line) - 1 && c >= 32 && c <= 126) line[size++] = c;
      else overflow = true;
    }
  }
}

void haltWithMessage(const __FlashStringHelper* message) {
  Serial.println(message);
  while (true) {
    delay(1000);
  }
}

bool waitForModem(unsigned long timeoutMs) {
  const unsigned long start = millis();
  while (millis() - start < timeoutMs) {
    if (modem.testAT(1000)) return true;
    delay(200);
  }
  return false;
}

bool startModem() {
  Serial1.begin(115200, SERIAL_8N1, MODEM_RX_PIN, MODEM_TX_PIN);
  Serial1.setTimeout(2000UL);
  pinMode(MODEM_DTR_PIN, OUTPUT);
  digitalWrite(MODEM_DTR_PIN, LOW);

  // Evita pulsar PWRKEY si el modem ya responde.
  if (waitForModem(2000)) return true;

  // Secuencia de reset y encendido usada en los ejemplos oficiales originales.
  pinMode(MODEM_RESET_PIN, OUTPUT);
  digitalWrite(MODEM_RESET_PIN, HIGH);
  delay(100);
  digitalWrite(MODEM_RESET_PIN, LOW);
  delay(2600);
  digitalWrite(MODEM_RESET_PIN, HIGH);

  pinMode(MODEM_PWRKEY_PIN, OUTPUT);
  digitalWrite(MODEM_PWRKEY_PIN, LOW);
  delay(100);
  digitalWrite(MODEM_PWRKEY_PIN, HIGH);
  delay(100);
  digitalWrite(MODEM_PWRKEY_PIN, LOW);
  return waitForModem(30000);
}

bool validUtc(const GPSInfo& info) {
  if (info.year < 2020 || info.year > 2099 || info.month < 1 ||
      info.month > 12 || info.day < 1 || info.hour > 23 ||
      info.minute > 59 || info.second > 59) return false;
  const uint8_t monthDays[] = {31, 28, 31, 30, 31, 30,
                              31, 31, 30, 31, 30, 31};
  uint8_t maxDay = monthDays[info.month - 1];
  const bool leap = info.year % 4 == 0 &&
                    (info.year % 100 != 0 || info.year % 400 == 0);
  if (info.month == 2 && leap) maxDay = 29;
  return info.day <= maxDay;
}

// H707: ESP32 GPIO4 (one half of VBAT). Modem GPIO4 is unrelated.
constexpr int BATTERY_UNAVAILABLE = -1;
constexpr int SIGNAL_UNAVAILABLE = 0;
constexpr uint32_t SIGNAL_SAMPLE_MS = 30000;

constexpr int lerpPercent(int mv, int lower, int upper, int low, int high) {
  return low + ((mv - lower) * (high - low) + (upper - lower) / 2) / (upper - lower);
}
constexpr int batteryPercent(int mv) {
  // Approximation for a single 4.2 V Li-ion/LiPo cell, not a fuel gauge.
  return mv < 2700 || mv > 4275 ? BATTERY_UNAVAILABLE :
      mv <= 3300 ? 0 :
      mv <= 3600 ? lerpPercent(mv, 3300, 3600, 0, 10) :
      mv <= 3750 ? lerpPercent(mv, 3600, 3750, 10, 40) :
      mv <= 3850 ? lerpPercent(mv, 3750, 3850, 40, 65) :
      mv <= 4000 ? lerpPercent(mv, 3850, 4000, 65, 85) :
      mv < 4200 ? lerpPercent(mv, 4000, 4200, 85, 100) : 100;
}
constexpr int signalDbm(int csq) {
  return csq >= 0 && csq <= 31 ? -113 + 2 * csq : SIGNAL_UNAVAILABLE;
}
static_assert(batteryPercent(0) == BATTERY_UNAVAILABLE, "USB ADC unavailable");
static_assert(batteryPercent(3300) == 0 && batteryPercent(3800) == 53 &&
              batteryPercent(4200) == 100 && batteryPercent(4500) == BATTERY_UNAVAILABLE, "VBAT bounds");
static_assert(signalDbm(0) == -113 && signalDbm(31) == -51 &&
              signalDbm(99) == SIGNAL_UNAVAILABLE && signalDbm(-1) == SIGNAL_UNAVAILABLE, "CSQ bounds");

int sampleBatteryPercent() {
  int mv[9];
  for (size_t i = 0; i < 9; ++i) {
    const int sample = analogReadMilliVolts(BATTERY_ADC_PIN);
    size_t j = i;
    while (j && mv[j - 1] > sample) { mv[j] = mv[j - 1]; --j; }
    mv[j] = sample;
  }
  return batteryPercent(2 * mv[4]);
}

int sampleSignalDbm() {
  static bool sampled = false;
  static uint32_t lastAt = 0;
  static int dbm = SIGNAL_UNAVAILABLE;
  if (!sampled || millis() - lastAt >= SIGNAL_SAMPLE_MS) {
    sampled = true;
    dbm = signalDbm(modem.getSignalQuality());
    lastAt = millis();
  }
  return dbm;
}

bool positionJson(const GPSInfo& info, char* output, size_t capacity) {
  if ((info.isFix != 2 && info.isFix != 3) || !validUtc(info) ||
      !isfinite(info.latitude) || !isfinite(info.longitude) ||
      info.latitude < -90.0 || info.latitude > 90.0 ||
      info.longitude < -180.0 || info.longitude > 180.0 ||
      !isfinite(info.speed) || info.speed < 0 ||
      !isfinite(info.altitude) || info.altitude < -1000.0 ||
      info.altitude > 20000.0) return false;

  // TinyGSM expresa speed en nudos; el contrato del backend usa km/h.
  const double speedKmh = info.speed * 1.852;
  const unsigned int satellites =
      static_cast<unsigned int>(info.gps_satellite_num) +
      info.beidou_satellite_num + info.glonass_satellite_num +
      info.galileo_satellite_num;
  if (satellites > 255) return false;

  // Missing telemetry is represented as JSON null, never zero.
  char battery[8] = "null", signal[8] = "null";
  const int batteryReading = sampleBatteryPercent();
  const int radioReading = sampleSignalDbm();
  if (batteryReading != BATTERY_UNAVAILABLE) snprintf(battery, sizeof(battery), "%d", batteryReading);
  if (radioReading != SIGNAL_UNAVAILABLE) snprintf(signal, sizeof(signal), "%d", radioReading);
  const int count = snprintf(
      output, capacity,
      "{\"latitude\":%.7f,\"longitude\":%.7f,"
      "\"recorded_at\":\"%04u-%02u-%02uT%02u:%02u:%02uZ\","
      "\"speed_kmh\":%.2f,\"altitude_m\":%.2f,"
      "\"satellites\":%u,\"battery_percent\":%s,\"signal_dbm\":%s}",
      info.latitude, info.longitude,
      static_cast<unsigned int>(info.year),
      static_cast<unsigned int>(info.month),
      static_cast<unsigned int>(info.day),
      static_cast<unsigned int>(info.hour),
      static_cast<unsigned int>(info.minute),
      static_cast<unsigned int>(info.second),
      speedKmh, static_cast<double>(info.altitude), satellites, battery, signal);
  return count > 0 && static_cast<size_t>(count) < capacity;
}

void setup() {
  Serial.begin(115200);
  delay(1500);
  Serial.println(F("# Rastro GNSS / T-SIM7670G-S3 ORIGINAL / JSON por Serial"));

  if (!RASTRO_ORIGINAL_BOARD_CONFIRMED) {
    haltWithMessage(F("# Comprueba la serigrafia y confirma el perfil ORIGINAL en config.h."));
  }
  pinMode(BOARD_BLUE_LED, OUTPUT);
  setBlueLed(false);
  analogSetPinAttenuation(BATTERY_ADC_PIN, ADC_11db);
  reportStoreReady = reportNvs.begin("rastro-rate", false);
  if (reportStoreReady) {
    const auto saved = reportNvs.getUShort("rate", RASTRO_DEFAULT_RATE_S);
    if (rastroRateValid(saved)) report.intervalSeconds = saved;
    const auto packed = reportNvs.getUShort("profile", 0);
    if (rastroRateValid(packed / 4U)) {
      report.intervalSeconds = packed / 4U;
      report.modes = packed % 4U;
    }
    const auto profile = reportNvs.getUShort("profile-v3", 0);
    if (rastroRateValid(profile / 16U)) {
      report.intervalSeconds = profile / 16U;
      report.modes = profile % 16U;
    }
    TrafficTally tally{reportNvs.getULong64("lte-bytes", 0), 0};
    if (reportNvs.getBytesLength("lte-tally") == sizeof(tally)) {
      persistedTrafficV4 = reportNvs.getBytes("lte-tally", &tally, sizeof(tally)) == sizeof(tally);
    }
    verifiedLte.restoreTraffic(tally.bytes, tally.requests);
    trafficCheckpoint = {verifiedLte.trafficBytes(),verifiedLte.trafficRequests()};
    lastBattery = savedBattery = reportNvs.getUChar("battery-last", NO_BATTERY_ESTIMATE);
  }
  setBlueLed((report.modes & RASTRO_LED) != 0);
  reportState();
  reportPower();
  if (!startModem()) {
    haltWithMessage(F("# El modem no responde. Comprueba alimentacion y perfil de placa."));
  }

  // Resynchronize the AT stream after a modem session has been interrupted.
  // An OK or an echoed AT is not proof of the modem's model.
  String model;
  for (int attempt=0; attempt<4; ++attempt) {
    while (Serial1.available()) Serial1.read();
    modem.sendAT("E0");
    modem.waitResponse(2000UL);
    modem.sendAT("+CGMM");
    String reply;
    if (modem.waitResponse(3500UL,reply)==1) {
      reply.toUpperCase();
      int start=reply.indexOf("SIM7670");
      if (start<0) start=reply.indexOf("SIM7672");
      if (start>=0) {
        int end=reply.indexOf('\n',start);
        model=reply.substring(start,end<0?reply.length():end);
        model.trim();
        break;
      }
    }
    delay(250);
  }
  if (model.isEmpty()) haltWithMessage(F("# No se pudo identificar el modem SIM7670/SIM7672."));
  Serial.print(F("# Modelo informado: "));
  Serial.println(model);
  // La configuracion incompleta bloquea LTE y permite seguir viendo GNSS.
  if (RASTRO_PROVISION_CA_ON_BOOT) cellular.begin();

  // enableGPS(4,1) configura GPIO4 DEL MODEM para la antena activa y
  // enciende GNSS con +CGNSSPWR, segun la implementacion oficial del fork.
  if (!modem.enableGPS(MODEM_GNSS_ANTENNA_GPIO,
                       MODEM_GNSS_ANTENNA_LEVEL)) {
    haltWithMessage(F("# No se pudo habilitar GNSS/antena."));
  }
  if (!modem.setGPSMode(GNSS_MODE_GPS_GLONASS_GALILEO_BDS)) {
    haltWithMessage(F("# No se pudo configurar el modo GNSS."));
  }
  gnssReady = true;
  Serial.println(F("# Esperando fix GNSS al aire libre. Las lineas { son JSON."));
  Serial.println(F("# LTE requiere opt-in, CA y pruebas TLS; sin cola persistente."));
  lastSampleAt = millis() - RASTRO_GPS_SAMPLE_MS;
}

void loop() {
  scanPower();
  readSerialPreferences();
  rememberBattery();
  if (RASTRO_REQUEST_CELLULAR_UPLOAD && usbPower) {
    delay(20);
    return;
  }
  if (RASTRO_REQUEST_CELLULAR_UPLOAD && gnssReady) {
    syncReportingSettings();
    checkpointTraffic();
  }
  if (!gnssReady || millis() - lastSampleAt < RASTRO_GPS_SAMPLE_MS) {
    delay(20);
    return;
  }
  lastSampleAt = millis();
  GPSInfo info{};
  if (!modem.getGPS_Ex(info)) {
    Serial.println(F("# SIN_FIX: todavia no hay una posicion GNSS valida."));
    return;
  }
  const unsigned long acquiredAtMs = millis();
  char payload[384];
  if (!positionJson(info, payload, sizeof(payload))) {
    Serial.println(F("# POSICION_DESCARTADA: fecha, campos o coordenadas no validos."));
    return;
  }
  if (RASTRO_REQUEST_CELLULAR_UPLOAD) {
    settingsTime = VerifiedLte::fromGps(info);
    settingsClockUs = esp_timer_get_time();
  }
  // The report provenance is local to USB, not part of the cloud payload.
  const size_t closing = strlen(payload) - 1;
  payload[closing] = 0;
  Serial.print(payload);
  Serial.println(RASTRO_REQUEST_CELLULAR_UPLOAD ?
    F(",\"lte_autonomous\":true}") : F("}"));
  payload[closing] = '}';
  if (RASTRO_TLS_PROBE_ONLY && !probeFinished) {
    probeFinished=true;
    verifiedLte.probe(VerifiedLte::fromGps(info),false);
  } else if (RASTRO_REQUEST_CELLULAR_UPLOAD && !usbPower) {
    const uint64_t fixId = uint64_t(info.year) * 10000000000ULL
                         + uint64_t(info.month) * 100000000ULL + uint64_t(info.day) * 1000000ULL
                         + info.hour * 10000UL + info.minute * 100UL + info.second;
    if (report.due(acquiredAtMs, info.latitude, info.longitude, fixId) &&
        verifiedLte.publish(payload, info, acquiredAtMs)) {
      report.accepted(millis(), info.latitude, info.longitude, fixId);
    }
  }
}
