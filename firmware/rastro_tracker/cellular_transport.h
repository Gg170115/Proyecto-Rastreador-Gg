#pragma once

// SIM767XX AT Command Manual V1.06: CCLK 3.2.7, CGAUTH 5.2.11,
// HTTP 14.2, CSSLCFG/CCERTDOWN/CCERTLIST 17.2.1-17.2.3.
// Codigo preparado sobre APIs oficiales; falta validacion con hardware real.
// No define debug AT, nunca registra comandos con credenciales.

#ifdef TINY_GSM_DEBUG
#error "Deshabilita TINY_GSM_DEBUG: el log AT puede exponer credenciales."
#endif

class RastroCellularTransport {
 public:
  explicit RastroCellularTransport(TinyGsm& modem) : modem_(modem) {}

  bool begin() {
    if (!RASTRO_REQUEST_CELLULAR_UPLOAD && !RASTRO_TLS_PROBE_ONLY &&
        !RASTRO_PROVISION_CA_ON_BOOT) return true;
    if (!command("E0")) return fail("no se pudo desactivar eco AT");
    if (RASTRO_PROVISION_CA_ON_BOOT && !provisionCa()) return false;
    if (!RASTRO_REQUEST_CELLULAR_UPLOAD && !RASTRO_TLS_PROBE_ONLY) return true;
    if (!validConfiguration()) return fail("configuracion celular/TLS incompleta");
    if (!RASTRO_TLS_PROBE_ONLY && !RASTRO_TLS_NEGATIVE_TESTS_PASSED) {
      return fail("faltan pruebas TLS negativas; usa primero modo probe sin token");
    }
    enabled_ = true;
    return true;
  }

  bool send(const char* json, const GPSInfo& clockFix,
            unsigned long acquiredAtMs) {
    if (!enabled_ || credentialRejected_) return false;
    const unsigned long now = millis();
    if (attempted_ && now - lastAttemptMs_ < retryDelayMs_) return false;
    attempted_ = true;
    lastAttemptMs_ = now;
    bool httpStarted = false;
    int status = -1;

    // Sin eco incluso si el modem se reinicio entre dos intentos.
    if (!command("E0") || !prepareNetwork() ||
        !syncAndCheckUtc(clockFix, acquiredAtMs) || !configureAndCheckTls()) {
      return scheduleRetry();
    }
    // HTTPINIT activa el PDP context 1; no se requiere TCP/NETOPEN aparte.
    if (!command("+HTTPINIT", 120000UL)) {
      // Recupera una sesion residual de un reinicio del ESP32 sin adivinar
      // que HTTPTERM funciono: exige su confirmacion y un HTTPINIT nuevo.
      if (!command("+HTTPTERM", 120000UL) ||
          !command("+HTTPINIT", 120000UL)) return scheduleRetry();
    }
    httpStarted = true;
    const String quotedUrl = String("+HTTPPARA=\"URL\",\"") +
                             RASTRO_INGEST_URL + "\"";
    bool configured = command("+HTTPPARA=\"SSLCFG\",0") &&
                      command(quotedUrl) &&
                      command("+HTTPPARA=\"CONNECTTO\",60") &&
                      command("+HTTPPARA=\"RECVTO\",30") &&
                      command("+HTTPPARA=\"CONTENT\",\"application/json\"");
    if (configured && RASTRO_TLS_PROBE_ONLY) {
      // HEAD sin USERDATA/Authorization ni JSON. 4xx tambien demuestra que
      // HTTP llego al servidor; esta prueba NO marca los tests como aprobados.
      status = httpAction(2);
      Serial.print(F("# TLS_PROBE sin token: HTTP/estado modem "));
      Serial.println(status);
    } else if (configured) {
      // USERDATA admite 256 bytes. Un solo header evita sobrescribirlo.
      const String auth = String("+HTTPPARA=\"USERDATA\",\"Authorization: Bearer ") +
                          RASTRO_INGEST_TOKEN + "\"";
      if (command(auth) && uploadBody(json)) status = httpAction(1);
    }

    const bool cleaned = !httpStarted || command("+HTTPTERM", 120000UL);
    if (!cleaned) {
      // No reutilizar una sesion HTTP cuyo cierre no pudo confirmarse.
      enabled_ = false;
      return fail("HTTPTERM no confirmado; reinicia antes de reanudar LTE");
    }
    if (RASTRO_TLS_PROBE_ONLY) {
      enabled_ = false;  // Una prueba terminada por arranque, sin bucle de consumo.
      lastAttemptMs_ = millis();
      retryDelayMs_ = 0;
      Serial.println(F("# TLS_PROBE terminada. Reinicia para otra prueba; no se aprobo automaticamente."));
      return status >= 100 && status <= 599;
    }
    if (status == 200 || status == 201) {
      lastAttemptMs_ = millis();
      retryDelayMs_ = 0;
      failures_ = 0;
      Serial.println(F("# LTE: posicion aceptada por el backend."));
      return true;
    }
    Serial.print(F("# LTE: envio no aceptado; HTTP/estado modem "));
    Serial.println(status);
    if (status == 401 || status == 403) {
      credentialRejected_ = true;
      return fail("credencial rechazada; corrige config.h y reinicia");
    }
    // Nunca se sigue ni se considera exitoso un 3xx desde la aplicacion.
    return scheduleRetry();
  }

 private:
  TinyGsm& modem_;
  bool enabled_ = false;
  bool credentialRejected_ = false;
  bool attempted_ = false;
  unsigned long lastAttemptMs_ = 0;
  unsigned long retryDelayMs_ = 0;
  uint8_t failures_ = 0;

  bool fail(const char* stage) {
    Serial.print(F("# LTE bloqueado: "));
    Serial.println(stage);  // Solo etiquetas; nunca comandos/respuestas AT.
    return false;
  }

  bool command(const String& suffix, unsigned long timeoutMs = 10000UL,
               String* output = nullptr) {
    modem_.sendAT(suffix);
    String response;
    const bool ok = modem_.waitResponse(timeoutMs, response) == 1;
    if (output) *output = response;
    return ok;
  }

  static bool safeAtom(const char* text, size_t minLen, size_t maxLen,
                       const char* extra) {
    const size_t length = strlen(text);
    if (length < minLen || length > maxLen) return false;
    for (size_t i = 0; i < length; ++i) {
      const char c = text[i];
      const bool alnum = (c >= 'a' && c <= 'z') ||
                         (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9');
      if (!alnum && !strchr(extra, c)) return false;
    }
    return true;
  }

  bool validConfiguration() {
    if (!safeAtom(RASTRO_APN, 1, 100, ".-_") || RASTRO_APN_AUTH_MODE > 2 ||
        !safeAtom(RASTRO_CA_FILENAME, 5, 55, ".-_") ||
        !String(RASTRO_CA_FILENAME).endsWith(".pem") ||
        !safeAtom(RASTRO_SERVER_HOST, 3, 180, ".-") ||
        !strchr(RASTRO_SERVER_HOST, '.') ||
        !safeAtom(RASTRO_DEVICE_ID, 1, 64, "-_") ||
        !safeAtom(RASTRO_APN_USER, 0, 64, ".-_@") ||
        !safeAtom(RASTRO_APN_PASSWORD, 0, 64, ".-_@+~!#$%&()*:;=?/")) return false;
    const String expectedUrl = String("https://") + RASTRO_SERVER_HOST +
        "/v1/devices/" + RASTRO_DEVICE_ID + "/positions";
    if (expectedUrl != RASTRO_INGEST_URL) return false;
    if (RASTRO_APN_AUTH_MODE != 0 &&
        (!strlen(RASTRO_APN_USER) || !strlen(RASTRO_APN_PASSWORD))) return false;
    if (!RASTRO_TLS_PROBE_ONLY &&
        (!safeAtom(RASTRO_INGEST_TOKEN, 16, 180, ".-_/+=~") ||
         strstr(RASTRO_INGEST_TOKEN, "CONFIGURAR"))) return false;
    return true;
  }

  bool certificateExists(bool* queryOk = nullptr) {
    String list;
    const bool ok = command("+CCERTLIST", 120000UL, &list);
    if (queryOk) *queryOk = ok;
    if (!ok) return false;
    int start = 0;
    while ((start = list.indexOf("+CCERTLIST:", start)) >= 0) {
      start += strlen("+CCERTLIST:");
      int end = list.indexOf('\n', start);
      if (end < 0) end = list.length();
      String name = list.substring(start, end);
      name.trim();
      name.replace("\"", "");
      if (name == RASTRO_CA_FILENAME) return true;
      start = end;
    }
    return false;
  }

  bool provisionCa() {
    const size_t length = strlen(RASTRO_ROOT_CA_PEM);
    if (!safeAtom(RASTRO_CA_FILENAME, 5, 55, ".-_") || length < 64 ||
        length > 10240 || !strstr(RASTRO_ROOT_CA_PEM, "-----BEGIN CERTIFICATE-----") ||
        !strstr(RASTRO_ROOT_CA_PEM, "-----END CERTIFICATE-----")) {
      return fail("PEM/nombre de CA no configurado para provision");
    }
    // No sustituye certificados existentes silenciosamente.
    bool listOk = false;
    const bool exists = certificateExists(&listOk);
    if (!listOk) return fail("no se pudo consultar el almacen de CA");
    if (exists) {
      return fail("la CA ya existe; desactiva provision o usa otro nombre");
    }
    modem_.sendAT("+CCERTDOWN=\"", RASTRO_CA_FILENAME, "\",", length);
    if (modem_.waitResponse(120000UL, ">") != 1) return fail("CCERTDOWN sin prompt");
    for (size_t offset = 0; offset < length;) {
      const size_t chunk = min(static_cast<size_t>(1024), length - offset);
      if (Serial1.write(reinterpret_cast<const uint8_t*>(RASTRO_ROOT_CA_PEM + offset),
                        chunk) != chunk) return fail("escritura parcial del PEM");
      Serial1.flush();
      offset += chunk;
      delay(20);  // Paquetes menores de 3072 bytes, segun manual.
    }
    if (modem_.waitResponse(120000UL) != 1 || !certificateExists()) {
      return fail("no se pudo confirmar la CA provisionada");
    }
    Serial.println(F("# CA guardada en modem. Desactiva provision en config.h."));
    return true;
  }

  bool prepareNetwork() {
    if (modem_.getSimStatus(5000UL) != SIM_READY) return fail("SIM ausente o bloqueada");
    // Contexto 1 IPv4. CGAUTH usa CONTRASENA antes de USUARIO (manual V1.06).
    if (!command(String("+CGDCONT=1,\"IP\",\"") + RASTRO_APN + "\"")) {
      return fail("no se pudo configurar APN");
    }
    String auth = String("+CGAUTH=1,") + RASTRO_APN_AUTH_MODE;
    if (RASTRO_APN_AUTH_MODE != 0) {
      auth += String(",\"") + RASTRO_APN_PASSWORD + "\",\"" + RASTRO_APN_USER + "\"";
    }
    if (!command(auth)) return fail("no se pudo configurar autenticacion APN");
    const unsigned long started = millis();
    do {
      const RegStatus state = modem_.getRegistrationStatus();
      if (state == REG_OK_HOME || state == REG_OK_ROAMING) return true;
      if (state == REG_DENIED) return fail("registro LTE rechazado");
      delay(500);
    } while (millis() - started < 30000UL);
    return fail("sin registro LTE dentro del plazo");
  }

  static bool leap(unsigned int year) {
    return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
  }
  static unsigned int daysInMonth(unsigned int year, unsigned int month) {
    static const uint8_t days[] = {31,28,31,30,31,30,31,31,30,31,30,31};
    return days[month - 1] + (month == 2 && leap(year) ? 1 : 0);
  }
  static uint64_t utcSeconds(unsigned int year, unsigned int month,
      unsigned int day, unsigned int hour, unsigned int minute, unsigned int second) {
    uint64_t days = 0;
    for (unsigned int y = 2020; y < year; ++y) days += leap(y) ? 366 : 365;
    for (unsigned int m = 1; m < month; ++m) days += daysInMonth(year, m);
    return ((days + day - 1) * 24 + hour) * 3600 + minute * 60 + second;
  }

  bool syncAndCheckUtc(const GPSInfo& fix, unsigned long acquiredAtMs) {
    const uint64_t base = utcSeconds(fix.year, fix.month, fix.day,
                                     fix.hour, fix.minute, fix.second);
    const unsigned long syncAt = millis();
    const uint64_t current = base + (syncAt - acquiredAtMs) / 1000UL;
    uint64_t days = current / 86400ULL;
    unsigned int year = 2020, month = 1;
    while (days >= (leap(year) ? 366U : 365U)) days -= leap(year++) ? 366U : 365U;
    while (days >= daysInMonth(year, month)) days -= daysInMonth(year, month++);
    const unsigned int second = current % 60, minute = current / 60 % 60,
                       hour = current / 3600 % 24;
    char setClock[48];
    snprintf(setClock, sizeof(setClock), "+CCLK=\"%02u/%02u/%02u,%02u:%02u:%02u+00\"",
             year % 100, month, static_cast<unsigned int>(days + 1), hour, minute, second);
    // CTZU=0 evita que la red vuelva a cambiar fecha/zona despues del fix.
    String readback;
    if (!command("+CTZU=0") || !command(setClock) ||
        !command("+CCLK?", 5000UL, &readback)) return fail("RTC no configurado");
    const int prefix = readback.indexOf("+CCLK:");
    if (prefix < 0) return fail("RTC sin respuesta CCLK");
    int y,m,d,h,n,s,tz; char sign;
    if (sscanf(readback.c_str() + prefix, "+CCLK: \"%2d/%2d/%2d,%2d:%2d:%2d%c%2d\"",
               &y,&m,&d,&h,&n,&s,&sign,&tz) != 8 || sign != '+' || tz != 0 ||
        y < 20 || y > 99 || m < 1 || m > 12 || d < 1 ||
        static_cast<unsigned int>(d) > daysInMonth(2000+y,m) ||
        h < 0 || h > 23 || n < 0 || n > 59 || s < 0 || s > 59) return fail("RTC invalido");
    const uint64_t actual = utcSeconds(2000+y,m,d,h,n,s);
    const uint64_t expected = current + (millis() - syncAt) / 1000UL;
    if (actual + 5 < expected || actual > expected + 5) return fail("RTC no coincide con GNSS");
    return true;
  }

  static int splitCsv(const String& line, String* fields, int capacity) {
    bool quoted = false;
    int count = 0;
    String value;
    for (unsigned int i = 0; i <= line.length(); ++i) {
      const char c = i == line.length() ? ',' : line[i];
      if (c == '"') quoted = !quoted;
      else if (c == ',' && !quoted) {
        if (count >= capacity) return -1;
        value.trim(); fields[count++] = value; value = "";
      } else value += c;
    }
    return quoted ? -1 : count;
  }

  bool configureAndCheckTls() {
    if (!certificateExists()) return fail("CA ausente en almacen del modem");
    // Perfil TLS clasico SIM767XX: 3=TLS1.2. Un firmware con otra numeracion
    // debe revisarse antes de adaptar esta constante; no se degrada a TLS viejo.
    if (!command("+CSSLCFG=\"sslversion\",0,3") ||
        !command("+CSSLCFG=\"authmode\",0,1") ||
        !command("+CSSLCFG=\"ignorelocaltime\",0,0") ||
        !command("+CSSLCFG=\"enableSNI\",0,1") ||
        !command("+CSSLCFG=\"ignorecertCN\",0,0") ||
        !command(String("+CSSLCFG=\"cacert\",0,\"") + RASTRO_CA_FILENAME + "\"")) {
      return fail("el modem rechazo un parametro TLS obligatorio");
    }
    String response;
    if (!command("+CSSLCFG=0", 10000UL, &response)) return fail("TLS sin readback");
    int start = response.indexOf("+CSSLCFG:");
    if (start < 0) return fail("TLS contexto no informado");
    start += strlen("+CSSLCFG:");
    int end = response.indexOf('\n', start);
    if (end < 0) end = response.length();
    String fields[14];
    const int count = splitCsv(response.substring(start, end), fields, 14);
    if (count < 11 || fields[0] != "0" || fields[1] != "3" ||
        fields[2] != "1" || fields[3] != "0" ||
        fields[5] != RASTRO_CA_FILENAME || fields[6] != "" || fields[7] != "" ||
        fields[8] != "" || fields[9] != "1" || fields[10] != "0") {
      return fail("readback TLS no confirma CA/auth/fecha/SNI/nombre");
    }
    return true;
  }

  bool uploadBody(const char* json) {
    const size_t length = strlen(json);
    if (!length || length > 1024) return false;
    modem_.sendAT("+HTTPDATA=", length, ",10000");
    if (modem_.waitResponse(15000UL, "DOWNLOAD") != 1) return false;
    if (Serial1.write(reinterpret_cast<const uint8_t*>(json), length) != length) return false;
    Serial1.flush();
    return modem_.waitResponse(15000UL) == 1;
  }

  int httpAction(unsigned int method) {
    modem_.sendAT("+HTTPACTION=", method);
    if (modem_.waitResponse(10000UL) != 1 ||
        modem_.waitResponse(125000UL, "+HTTPACTION:") != 1) return -1;
    const String result = Serial1.readStringUntil('\n');
    unsigned int returnedMethod, status; unsigned long length;
    if (sscanf(result.c_str(), " %u,%u,%lu", &returnedMethod, &status, &length) != 3 ||
        returnedMethod != method) return -1;
    return static_cast<int>(status);
  }

  bool scheduleRetry() {
    lastAttemptMs_ = millis();
    if (failures_ < 5) ++failures_;
    retryDelayMs_ = 15000UL << failures_;
    if (retryDelayMs_ > 300000UL) retryDelayMs_ = 300000UL;
    Serial.print(F("# LTE: nuevo intento en al menos "));
    Serial.print(retryDelayMs_ / 1000UL);
    Serial.println(F(" s; se conserva la salida JSON por Serial."));
    return false;
  }
};
