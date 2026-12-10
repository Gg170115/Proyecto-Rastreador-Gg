#pragma once
#include <mbedtls/ssl.h>
#include <mbedtls/ctr_drbg.h>
#include <mbedtls/entropy.h>
#include <mbedtls/net_sockets.h>
#include <mbedtls/x509_crt.h>
#include <bootloader_random.h>
#include <sys/time.h>
#include <time.h>

// Cellular modem is TCP only. Chain, calendar and DNS identity are verified on
// ESP32; neither modem HTTPS nor plaintext HTTP is a fallback.
class VerifiedLte {
 public:
  explicit VerifiedLte(TinyGsm& modem) : modem_(modem), tcp_(modem) {}

  bool publish(const char* payload, const GPSInfo& fix, unsigned long acquired) {
    const uint32_t now = millis();
    if (!RASTRO_REQUEST_CELLULAR_UPLOAD || !RASTRO_TLS_NEGATIVE_TESTS_PASSED ||
        authBlocked_ || (attempted_ && now - attemptAt_ < backoff_)) return false;
    attempted_ = true;
    attemptAt_ = now;
    const time_t epoch = fromGps(fix) + (millis() - acquired) / 1000UL;
    uint32_t flags = 0;
    const String path = String("/v1/devices/") + RASTRO_DEVICE_ID + "/positions";
    if (String(RASTRO_INGEST_URL) != String("https://") + RASTRO_SERVER_HOST + path ||
        !tokenSafe(RASTRO_INGEST_TOKEN)) {
      authBlocked_ = true;
      Serial.println(F("# LTE bloqueado: configuracion de envio invalida"));
      return false;
    }
    const int status = network() ? request(RASTRO_SERVER_HOST, path.c_str(),
        RASTRO_ROOT_CA_PEM, epoch, payload, flags) : -100;
    if (status == 200 || status == 201) {
      failures_ = 0;
      backoff_ = 0;
      Serial.println(F("# LTE: posicion aceptada por el backend."));
      return true;
    }
    if (status == 401 || status == 403) authBlocked_ = true;
    attemptAt_ = millis();
    failures_ = min(static_cast<unsigned>(failures_ + 1), 5U);
    backoff_ = min(300000UL, 15000UL << failures_);
    Serial.printf("# LTE: envio no aceptado, estado %d, TLS 0x%lx\n",
        status, static_cast<unsigned long>(flags));
    return false;
  }

  static constexpr uint64_t MAX_TRAFFIC = 9007199254740991ULL;
  void resumeAfterUsb() {
    attempted_ = settingsAttempted_ = false;
    failures_ = settingsFailures_ = 0;
    backoff_ = 0;
  }
  uint64_t trafficBytes() const { return traffic_; }
  uint64_t trafficRequests() const { return trafficRequests_; }
  void restoreTraffic(uint64_t bytes, uint64_t requests) {
    traffic_ = bytes <= MAX_TRAFFIC ? bytes : 0;
    trafficRequests_ = requests <= MAX_TRAFFIC ? requests : 0;
  }

  bool pollSettings(time_t epoch, uint16_t applied, uint8_t modes,
                    uint16_t& desired, uint8_t& desiredModes) {
    const uint32_t now = millis();
    if (!RASTRO_REQUEST_CELLULAR_UPLOAD || !RASTRO_TLS_NEGATIVE_TESTS_PASSED || !epoch ||
        authBlocked_ || !tokenSafe(RASTRO_INGEST_TOKEN) ||
        (settingsAttempted_ && uint32_t(now - settingsAt_) < settingsWait_)) return false;
    const String prefix = String("/v1/devices/") + RASTRO_DEVICE_ID;
    if (String(RASTRO_INGEST_URL) != String("https://") + RASTRO_SERVER_HOST + prefix + "/positions") return false;
    settingsAttempted_ = true;
    uint32_t flags = 0;
    const int status = network() ? request(RASTRO_SERVER_HOST, (prefix + "/reporting").c_str(),
        RASTRO_ROOT_CA_PEM, epoch, nullptr, flags, applied, modes, &desired, &desiredModes) : -100;
    settingsAt_ = millis();
    if (status == 200 && rastroRateValid(desired) && desiredModes <= RASTRO_MODE_MAX) {
      settingsFailures_ = 0;
      settingsWait_ = (desired != applied || desiredModes != modes) ? 3500UL : 20000UL;
      return true;
    }
    settingsFailures_ = min(static_cast<unsigned>(settingsFailures_ + 1), 4U);
    settingsWait_ = min(300000UL, 30000UL << settingsFailures_);
    Serial.printf("# LTE: ajustes sin respuesta, estado %d\n", status);
    return false;
  }

  // Test-only operation. The build tool never embeds the token in probe mode.
  void probe(time_t epoch, bool suite) {
    if (!RASTRO_TLS_PROBE_ONLY || RASTRO_REQUEST_CELLULAR_UPLOAD || !network()) return;
    uint32_t flags = 0;
    const int pos = request(RASTRO_SERVER_HOST, "/health", RASTRO_ROOT_CA_PEM,
                             epoch, nullptr, flags);
    result("servidor", pos, flags);
    if (!suite || pos < 100 || pos > 599 || flags) return;
    const int good = request("badssl.com", "/", RASTRO_ROOT_CA_PEM, epoch, nullptr, flags);
    result("dominio-control", good, flags);
    if (good < 100 || good > 599 || flags) return;
    const int wrong = request("wrong.host.badssl.com", "/", RASTRO_ROOT_CA_PEM,
                              epoch, nullptr, flags);
    result("dominio-incorrecto", wrong, flags);
    const int expired = request(RASTRO_SERVER_HOST, "/health", RASTRO_ROOT_CA_PEM,
                                epoch + 400UL*86400UL, nullptr, flags);
    result("certificado-vencido", expired, flags);
    const int ca = request(RASTRO_SERVER_HOST, "/health", RASTRO_TEST_CA_PEM,
                           epoch, nullptr, flags);
    result("ca-ajena", ca, flags);
    const int again = request(RASTRO_SERVER_HOST, "/health", RASTRO_ROOT_CA_PEM,
                              epoch, nullptr, flags);
    result("servidor-restaurado", again, flags);
  }

  static time_t fromGps(const GPSInfo& fix) {
    // UTC and Gregorian dates (the caller validates fields before this call).
    const auto leap = [](unsigned y) { return y % 4 == 0 && (y % 100 != 0 || y % 400 == 0); };
    if (fix.year < 2024 || fix.year > 2037 || fix.month < 1 || fix.month > 12 ||
        fix.day < 1 || fix.day > 31) return 0;
    uint32_t days = 0;
    for (unsigned y=1970; y<fix.year; ++y) days += leap(y) ? 366 : 365;
    constexpr uint8_t mday[] = {31,28,31,30,31,30,31,31,30,31,30,31};
    for (unsigned m=1; m<fix.month; ++m) days += mday[m-1] + (m==2 && leap(fix.year));
    return (days + fix.day - 1) * 86400UL +
           fix.hour * 3600UL + fix.minute * 60UL + fix.second;
  }

 private:
  TinyGsm& modem_;
  TinyGsmClient tcp_;
  bool attempted_ = false, authBlocked_ = false, tcpReady_ = false;
  uint32_t attemptAt_ = 0, backoff_ = 0;
  unsigned failures_ = 0;
  bool settingsAttempted_ = false;
  uint32_t settingsAt_ = 0, settingsWait_ = 20000;
  unsigned settingsFailures_ = 0;
  uint64_t traffic_ = 0, trafficRequests_ = 0;
  void countTraffic(unsigned int bytes) {
    if (RASTRO_REQUEST_CELLULAR_UPLOAD) traffic_ = traffic_ <= MAX_TRAFFIC - bytes ? traffic_ + bytes : MAX_TRAFFIC;
  }

  static void result(const char* label, int status, uint32_t flags) {
    Serial.printf("# TLS_QA %s HTTP=%d flags=0x%lx\n", label, status,
                  static_cast<unsigned long>(flags));
  }
  static bool tokenSafe(const char* token) {
    const size_t n=strlen(token);
    if (n<24 || n>180) return false;
    for (size_t i=0;i<n;++i) {
      const char c=token[i];
      if (!(c>='a'&&c<='z') && !(c>='A'&&c<='Z') && !(c>='0'&&c<='9') &&
          !strchr("-._~+/=",c)) return false;
    }
    return true;
  }
  bool at(const String& cmd, unsigned long timeout=4000) {
    modem_.sendAT(cmd);
    return modem_.waitResponse(timeout)==1;
  }
  static bool netError(const char* stage) {
    Serial.printf("# LTE bloqueado: fase %s\n",stage);
    return false;
  }
  bool network() {
    if (!at("E0") || modem_.getSimStatus(5000UL) != SIM_READY ||
        !modem_.waitForNetwork(15000L)) {
      Serial.println(F("# LTE bloqueado: SIM o registro"));
      return false;
    }
    if (tcpReady_ && modem_.isGprsConnected()) return true;
    tcpReady_=false;
    // An ESP-only reset can leave the modem TCP service running. CIPMODE
    // cannot be configured until NETCLOSE finishes.
    modem_.sendAT("+NETCLOSE");
    modem_.waitResponse(13000UL,"\r\n+NETCLOSE: 0","\r\nERROR\r\n");
    if (!at("+CIPMODE=0")) return netError("CIPMODE");
    if (!at("+CIPSENDMODE=0")) return netError("CIPSENDMODE");
    if (!at("+CIPCCFG=10,0,0,0,1,0,75000")) return netError("CIPCCFG");
    if (!at("+CIPTIMEOUT=15000,15000,10000")) return netError("CIPTIMEOUT");
    if (!at(String("+CGDCONT=1,\"IP\",\"") + RASTRO_APN + "\"")) return netError("APN");
    String auth = String("+CGAUTH=1,") + RASTRO_APN_AUTH_MODE;
    if (RASTRO_APN_AUTH_MODE) auth += String(",\"")+RASTRO_APN_PASSWORD+"\",\""+RASTRO_APN_USER+"\"";
    if (!at(auth)) return netError("autenticacion APN");
    modem_.sendAT("+NETOPEN");
    if (modem_.waitResponse(18000UL,"\r\n+NETOPEN: 0")!=1) return netError("NETOPEN");
    tcpReady_=true;
    return true;
  }

  struct Tls {
    mbedtls_ssl_context ssl;
    mbedtls_ssl_config cfg;
    mbedtls_entropy_context entropy;
    mbedtls_ctr_drbg_context rng;
    mbedtls_x509_crt roots;
    Tls() {
      mbedtls_ssl_init(&ssl); mbedtls_ssl_config_init(&cfg);
      mbedtls_entropy_init(&entropy); mbedtls_ctr_drbg_init(&rng);
      mbedtls_x509_crt_init(&roots);
    }
    ~Tls() {
      mbedtls_ssl_free(&ssl); mbedtls_ssl_config_free(&cfg);
      mbedtls_ctr_drbg_free(&rng); mbedtls_entropy_free(&entropy);
      mbedtls_x509_crt_free(&roots);
    }
    static uint64_t certStamp(const mbedtls_x509_time& t) {
      return uint64_t(t.year)*10000000000ULL + uint64_t(t.mon)*100000000ULL +
             uint64_t(t.day)*1000000ULL + t.hour*10000UL + t.min*100UL + t.sec;
    }
    static int verifyDates(void* context, mbedtls_x509_crt* cert, int, uint32_t* flags) {
      const auto now=*static_cast<const uint64_t*>(context);
      if (now < certStamp(cert->valid_from)) *flags |= MBEDTLS_X509_BADCERT_FUTURE;
      if (now > certStamp(cert->valid_to)) *flags |= MBEDTLS_X509_BADCERT_EXPIRED;
      return 0;  // preserve all verification flags, including hostname and CA.
    }
    uint64_t verifiedTime=0;
    bool configure(const char* host, const char* ca, time_t epoch) {
      tm utc{};
      if (!gmtime_r(&epoch,&utc)) return false;
      const mbedtls_x509_time current={utc.tm_year+1900,utc.tm_mon+1,
        utc.tm_mday,utc.tm_hour,utc.tm_min,utc.tm_sec};
      verifiedTime=certStamp(current);
      constexpr unsigned char label[]="Rastreador Gg LTE";
      // With Wi-Fi/BT off, explicitly enable the ESP32 entropy source for seeding.
      bootloader_random_enable();
      const int seeded=mbedtls_ctr_drbg_seed(&rng,mbedtls_entropy_func,&entropy,label,sizeof(label)-1);
      bootloader_random_disable();
      if (seeded!=0 || mbedtls_x509_crt_parse(&roots,
             reinterpret_cast<const unsigned char*>(ca),strlen(ca)+1)!=0 ||
          mbedtls_ssl_config_defaults(&cfg,MBEDTLS_SSL_IS_CLIENT,
              MBEDTLS_SSL_TRANSPORT_STREAM,MBEDTLS_SSL_PRESET_DEFAULT)!=0) return false;
      mbedtls_ssl_conf_authmode(&cfg,MBEDTLS_SSL_VERIFY_REQUIRED);
      mbedtls_ssl_conf_ca_chain(&cfg,&roots,nullptr);
      mbedtls_ssl_conf_verify(&cfg,verifyDates,&verifiedTime);
      mbedtls_ssl_conf_min_version(&cfg,MBEDTLS_SSL_MAJOR_VERSION_3,MBEDTLS_SSL_MINOR_VERSION_3);
      mbedtls_ssl_conf_renegotiation(&cfg,MBEDTLS_SSL_RENEGOTIATION_DISABLED);
      mbedtls_ssl_conf_rng(&cfg,mbedtls_ctr_drbg_random,&rng);
      return mbedtls_ssl_setup(&ssl,&cfg)==0 && mbedtls_ssl_set_hostname(&ssl,host)==0;
    }
  };
  static int bioSend(void* ctx,const unsigned char* data,size_t n) {
    auto* link=static_cast<VerifiedLte*>(ctx);
    auto* tcp=&link->tcp_;
    n=min(n,static_cast<size_t>(1024));
    const int sent=tcp->write(data,n);
    if (sent>0) link->countTraffic(sent);
    return sent>0 ? sent : MBEDTLS_ERR_NET_SEND_FAILED;
  }
  static int nibble(int c) {
    if (c>='0' && c<='9') return c-'0';
    if (c>='A' && c<='F') return c-'A'+10;
    if (c>='a' && c<='f') return c-'a'+10;
    return -1;
  }
  static int bioRecv(void* ctx,unsigned char* data,size_t n) {
    auto* link=static_cast<VerifiedLte*>(ctx);
    auto& modem=link->modem_;
    const unsigned limit=min(static_cast<unsigned>(n),512U);
    modem.sendAT("+CIPRXGET=3,0,",limit);
    int actual=0;
    bool gotResponse=false;
    // The modem may emit +CIPRXGET: 1,0 (data ready) before replying to
    // our request. It is not the read response; do not drain the reply.
    for (int i=0;i<4;++i) {
      String prefix;
      if (modem.waitResponse(1500UL,prefix,"+CIPRXGET:","\r\nERROR\r\n")!=1) break;
      String head=Serial1.readStringUntil('\n');
      int mode=0,mux=-1,left=0;
      const int fields=sscanf(head.c_str()," %d,%d,%d,%d",&mode,&mux,&actual,&left);
      if (fields>=2 && mode==1) continue;
      if (fields==4 && mode==3 && mux==0 && actual>=0 && unsigned(actual)<=limit) gotResponse=true;
      break;
    }
    if (!gotResponse) {
      return MBEDTLS_ERR_SSL_WANT_READ;
    }
    link->countTraffic(actual);
    for(int i=0;i<actual;++i) {
      char octet[2];
      if (Serial1.readBytes(octet,2)!=2) return MBEDTLS_ERR_NET_RECV_FAILED;
      const int a=nibble(octet[0]),b=nibble(octet[1]);
      if (a<0 || b<0) return MBEDTLS_ERR_NET_RECV_FAILED;
      data[i]=static_cast<unsigned char>((a<<4)|b);
    }
    modem.waitResponse(1200UL);
    if (actual>0) {
      if (RASTRO_TLS_PROBE_ONLY && link->rawRx_==0 && actual>=5)
        Serial.printf("# TLS_QA inicio RX=%02x%02x%02x%02x%02x\n",data[0],data[1],data[2],data[3],data[4]);
      link->rawRx_+=actual;
      return actual;
    }
    delay(55);
    return MBEDTLS_ERR_SSL_WANT_READ;
  }
  size_t rawRx_=0;
  static bool again(int ret) {
    return ret==MBEDTLS_ERR_SSL_WANT_READ || ret==MBEDTLS_ERR_SSL_WANT_WRITE;
  }
  int request(const char* host,const char* path,const char* ca,time_t epoch,
              const char* payload,uint32_t& flags, uint16_t applied = 0, uint8_t modes = 0,
              uint16_t* desired = nullptr, uint8_t* desiredModes = nullptr) {
    flags=0;
    // verifyDates checks the full chain even on SDKs without HAVE_TIME_DATE.
    if (epoch<1704067200L || epoch>2145916799L) return -105;
    timeval utc{epoch,0};
    if (settimeofday(&utc,nullptr)!=0) return -106;
    Tls tls;
    if (!tls.configure(host,ca,epoch)) return -107;
    if (!tcp_.connect(host,443,14)) return -108;
    struct Close { TinyGsmClient& tcp; ~Close(){tcp.stop(1000);} } close{tcp_};
    rawRx_=0;
    mbedtls_ssl_set_bio(&tls.ssl,this,bioSend,bioRecv,nullptr);
    int ret;
    const unsigned long start=millis();
    do { ret=mbedtls_ssl_handshake(&tls.ssl); }
    while(again(ret) && millis()-start<23000UL);
    flags=mbedtls_ssl_get_verify_result(&tls.ssl);
    if (ret!=0 || flags!=0 || !mbedtls_ssl_get_peer_cert(&tls.ssl)) {
      if (RASTRO_TLS_PROBE_ONLY)
        Serial.printf("# TLS_QA estado=%d tiempo=%lu RX=%u\n",tls.ssl.state,millis()-start,static_cast<unsigned>(rawRx_));
      return ret!=0?ret:-109;
    }
    // Authorization and the location are materialized only after verification.
    String query=String(payload?"POST ":desired?"GET ":"HEAD ")+path+" HTTP/1.1\r\nHost: "+host+
        "\r\nConnection: close\r\nUser-Agent: RastreadorGg/1.0\r\n";
    if (payload) query+=String("Authorization: Bearer ")+RASTRO_INGEST_TOKEN+
      "\r\nContent-Type: application/json\r\nContent-Length: "+strlen(payload)+"\r\n";
    if (desired && !payload) {
      char traffic[24], requests[24];
      snprintf(traffic, sizeof(traffic), "%llu", static_cast<unsigned long long>(traffic_));
      snprintf(requests, sizeof(requests), "%llu", static_cast<unsigned long long>(trafficRequests_));
      query+=String("Authorization: Bearer ")+RASTRO_INGEST_TOKEN+
        "\r\nX-Rastro-Applied: "+applied+"\r\nX-Rastro-Modes: "+unsigned(modes)+
        "\r\nX-Rastro-Bytes: "+traffic+"\r\nX-Rastro-Requests: "+requests+"\r\n";
    }
    query+="\r\n";
    if (payload) query+=payload;
    size_t sent=0;
    const unsigned long ioStart=millis();
    while(sent<query.length() && millis()-ioStart<18000UL) {
      ret=mbedtls_ssl_write(&tls.ssl,reinterpret_cast<const unsigned char*>(query.c_str()+sent),query.length()-sent);
      if (ret>0) sent+=ret;
      else if (!again(ret)) return -110;
    }
    if (sent!=query.length()) return -111;
    if (RASTRO_REQUEST_CELLULAR_UPLOAD && (payload || desired) && trafficRequests_ < MAX_TRAFFIC) ++trafficRequests_;
    char line[128]; unsigned n=0;
    while(millis()-ioStart<20000UL && n<sizeof(line)-1) {
      unsigned char c;
      ret=mbedtls_ssl_read(&tls.ssl,&c,1);
      if (ret<=0) { if(again(ret)) continue; return -112; }
      if (c=='\n') {
        line[n]=0;
        unsigned status=0;
        if (sscanf(line,"HTTP/1.%*1[01] %3u",&status)!=1 || status<100 || status>599) return -113;
        if (desired && (status == 200 || status == 201)) {
          // Read just the bounded HTTPS response headers; no location is sent in GET.
          const auto end = millis();
          unsigned length = 0, bytes = 0;
          unsigned requested = 0, requestedModes = 99;
          bool duplicate = false, overflow = false;
          constexpr char header[] = "X-Rastro-Rate:";
          constexpr char modesHeader[] = "X-Rastro-Modes:";
          while (millis()-end < 3000UL && bytes < 4096) {
            ret=mbedtls_ssl_read(&tls.ssl,&c,1);
            if (ret<=0) { if(again(ret)) continue; break; }
            ++bytes;
            if (c=='\n') {
              line[length]=0;
              if (!overflow && length==1 && line[0]=='\r') {
                if (!duplicate && rastroRateValid(requested) && requestedModes<=RASTRO_MODE_MAX) {
                  *desired=requested;
                  *desiredModes=requestedModes;
                }
                break;
              }
              if (!overflow && strncasecmp(line,header,sizeof(header)-1)==0) {
                if (requested!=0) duplicate=true;
                const char* v=line+sizeof(header)-1;
                while (*v==' ' || *v=='\t') ++v;
                unsigned rate=0;
                unsigned digits=0;
                while (*v>='0' && *v<='9' && digits<3) {
                  rate=rate*10+(*v++-'0');
                  ++digits;
                }
                if (!digits || strcmp(v,"\r")!=0 || !rastroRateValid(rate)) duplicate=true;
                else requested=rate;
              } else if (!overflow && strncasecmp(line,modesHeader,sizeof(modesHeader)-1)==0) {
                const char* v=line+sizeof(modesHeader)-1;
                while (*v==' ' || *v=='\t') ++v;
                unsigned mode=0, digits=0;
                while (*v>='0' && *v<='9' && digits<2) {
                  mode=mode*10+(*v++-'0');
                  ++digits;
                }
                if (requestedModes!=99 || !digits || mode>RASTRO_MODE_MAX || strcmp(v,"\r")!=0) duplicate=true;
                else requestedModes=mode;
              }
              length=0;
              overflow=false;
            } else if (length<sizeof(line)-1) line[length++]=c;
            else overflow=true;
          }
        }
        return static_cast<int>(status);  // No redirects, no second request.
      }
      line[n++]=c;
    }
    return -114;
  }
};
