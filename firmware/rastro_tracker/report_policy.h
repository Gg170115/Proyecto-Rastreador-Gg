#pragma once
#include <math.h>
#include <stdint.h>

constexpr uint16_t RASTRO_DEFAULT_RATE_S = 120;
constexpr uint32_t RASTRO_IDLE_MS = 600000UL;
constexpr double RASTRO_MOVEMENT_METRES = 35.0;
constexpr uint8_t RASTRO_PERFORMANCE = 4;
constexpr uint8_t RASTRO_LED = 8;
constexpr uint8_t RASTRO_MODE_MAX = 15;

inline bool rastroRateValid(unsigned int n) {
  return n == 30 || n == 60 || n == 120 || n == 300;
}

inline bool rastroMoved(double lat, double lon, double oldLat, double oldLon, double metres = RASTRO_MOVEMENT_METRES) {
  constexpr double rad = 0.017453292519943295;
  const double a = sin((lat - oldLat) * rad / 2.0);
  const double b = sin((lon - oldLon) * rad / 2.0);
  const double chord = a * a + cos(lat * rad) * cos(oldLat * rad) * b * b;
  // Haversine comparison, including the antimeridian.
  const double threshold = sin(metres / (2.0 * 6371000.0));
  return chord >= threshold * threshold;
}

struct RastroReportPolicy {
  uint16_t intervalSeconds = RASTRO_DEFAULT_RATE_S;
  uint8_t modes = 0;  // 1: periodic; 2: position change; 4: all new fixes; 8: blue LED.

  bool due(uint32_t now, double lat, double lon, uint64_t fixId) const {
    if (!sent_) return true;
    const uint32_t elapsed = now - lastMs_;
    if (fixId <= lastFix_) return false;
    if (sendFresh_) return true;
    if (modes & RASTRO_PERFORMANCE) return true;
    if ((modes & 2) && elapsed >= 10000UL && rastroMoved(lat, lon, lat_, lon_, 10.0)) return true;
    if (elapsed < uint32_t(intervalSeconds) * 1000U) return false;
    if (modes & 1) return true;
    return elapsed >= RASTRO_IDLE_MS || ((modes & 3U) == 0 && rastroMoved(lat, lon, lat_, lon_));
  }

  void resumeAfterUsb() { sendFresh_ = true; }

  void accepted(uint32_t now, double lat, double lon, uint64_t fixId) {
    sent_ = true;
    sendFresh_ = false;
    lastMs_ = now;
    lastFix_ = fixId;
    lat_ = lat;
    lon_ = lon;
  }

 private:
  bool sent_ = false;
  bool sendFresh_ = false;
  uint32_t lastMs_ = 0;
  uint64_t lastFix_ = 0;
  double lat_ = 0;
  double lon_ = 0;
};
