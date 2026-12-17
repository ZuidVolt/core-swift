// Firmware/esp32c6/main/core_esp_net_shim.c
//
// Thin C11 shim implementing CoreESP's EspWiFi hooks (esp_wifi + esp_netif)
// and Core's IO.Backend Net hooks (lwIP BSD sockets) on ESP-IDF v5.5
// (Seeed Studio XIAO ESP32-C6).
//
// Kept in its own translation unit so --gc-sections strips Wi-Fi and lwIP
// completely when a firmware target does not reference networking.

#include <errno.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "esp_err.h"
#include "esp_event.h"
#include "esp_netif.h"
#include "esp_wifi.h"
#include "lwip/sockets.h"
#include "nvs_flash.h"

// ---------------------------------------------------------------------------
// Wi-Fi Station State (esp_wifi + esp_netif)
// ---------------------------------------------------------------------------

static esp_netif_t* s_sta_netif = NULL;
static volatile int32_t s_wifi_state = 0; // 0=disconnected, 1=connecting, 2=connected
static volatile uint32_t s_sta_ipv4_host = 0;
static bool s_wifi_initialized = false;

static void core_esp_wifi_event_handler(void* arg, esp_event_base_t event_base, int32_t event_id,
                                        void* event_data) {
    (void)arg;
    if (event_base == WIFI_EVENT) {
        if (event_id == WIFI_EVENT_STA_START) {
            s_wifi_state = 1;
        } else if (event_id == WIFI_EVENT_STA_DISCONNECTED) {
            s_wifi_state = 0;
            s_sta_ipv4_host = 0;
        }
    } else if (event_base == IP_EVENT && event_id == IP_EVENT_STA_GOT_IP) {
        const ip_event_got_ip_t* event = (const ip_event_got_ip_t*)event_data;
        if (event != NULL) {
            // Convert network-order IPv4 to host-order UInt32 for Net.IP.v4(UInt32).
            s_sta_ipv4_host = ntohl(event->ip_info.ip.addr);
            s_wifi_state = 2;
        }
    }
}

int32_t core_esp_wifi_init(void* ctx) {
    (void)ctx;
    if (s_wifi_initialized) {
        return 0;
    }

    esp_err_t err = nvs_flash_init();
    if (err == ESP_ERR_NVS_NO_FREE_PAGES || err == ESP_ERR_NVS_NEW_VERSION_FOUND) {
        err = nvs_flash_erase();
        if (err != ESP_OK)
            return (int32_t)err;
        err = nvs_flash_init();
    }
    if (err != ESP_OK)
        return (int32_t)err;

    err = esp_netif_init();
    if (err != ESP_OK && err != ESP_ERR_INVALID_STATE)
        return (int32_t)err;

    err = esp_event_loop_create_default();
    if (err != ESP_OK && err != ESP_ERR_INVALID_STATE)
        return (int32_t)err;

    if (s_sta_netif == NULL) {
        s_sta_netif = esp_netif_create_default_wifi_sta();
        if (s_sta_netif == NULL)
            return -1;
    }

    wifi_init_config_t cfg = WIFI_INIT_CONFIG_DEFAULT();
    err = esp_wifi_init(&cfg);
    if (err != ESP_OK)
        return (int32_t)err;

    err = esp_event_handler_register(WIFI_EVENT, ESP_EVENT_ANY_ID, &core_esp_wifi_event_handler,
                                     NULL);
    if (err != ESP_OK)
        return (int32_t)err;

    err = esp_event_handler_register(IP_EVENT, IP_EVENT_STA_GOT_IP, &core_esp_wifi_event_handler,
                                     NULL);
    if (err != ESP_OK)
        return (int32_t)err;

    err = esp_wifi_set_mode(WIFI_MODE_STA);
    if (err != ESP_OK)
        return (int32_t)err;

    s_wifi_initialized = true;
    return 0;
}

int32_t core_esp_wifi_connect(void* ctx, const uint8_t* ssid, intptr_t ssid_len,
                              const uint8_t* password, intptr_t password_len) {
    (void)ctx;
    if (!s_wifi_initialized)
        return -1;
    if (!ssid || ssid_len <= 0 || ssid_len > 32)
        return -1;
    if (password_len < 0 || password_len > 64)
        return -1;

    wifi_config_t wifi_cfg;
    memset(&wifi_cfg, 0, sizeof(wifi_cfg));
    memcpy(wifi_cfg.sta.ssid, ssid, (size_t)ssid_len);
    if (password && password_len > 0) {
        memcpy(wifi_cfg.sta.password, password, (size_t)password_len);
    }

    esp_err_t err = esp_wifi_set_config(WIFI_IF_STA, &wifi_cfg);
    if (err != ESP_OK)
        return (int32_t)err;

    err = esp_wifi_start();
    if (err != ESP_OK && err != ESP_ERR_WIFI_STATE)
        return (int32_t)err;

    s_wifi_state = 1;
    err = esp_wifi_connect();
    return (int32_t)err;
}

int32_t core_esp_wifi_disconnect(void* ctx) {
    (void)ctx;
    if (!s_wifi_initialized)
        return -1;
    s_wifi_state = 0;
    s_sta_ipv4_host = 0;
    return (int32_t)esp_wifi_disconnect();
}

int32_t core_esp_wifi_status(void* ctx, uint32_t* out_ipv4, int8_t* out_rssi) {
    (void)ctx;
    int32_t state = s_wifi_state;
    if (out_ipv4 != NULL) {
        *out_ipv4 = (state == 2) ? s_sta_ipv4_host : 0U;
    }
    if (out_rssi != NULL) {
        if (state == 2) {
            wifi_ap_record_t ap_info;
            memset(&ap_info, 0, sizeof(ap_info));
            if (esp_wifi_sta_get_ap_info(&ap_info) == ESP_OK) {
                *out_rssi = ap_info.rssi;
            } else {
                *out_rssi = 0;
            }
        } else {
            *out_rssi = 0;
        }
    }
    return state;
}

// ---------------------------------------------------------------------------
// lwIP BSD Socket Hooks for Core IO.Backend (#if Net)
// ---------------------------------------------------------------------------

int32_t core_esp_net_socket(int32_t domain, int32_t type, int32_t proto) {
    return (int32_t)lwip_socket(domain, type, proto);
}

int32_t core_esp_net_bind(int32_t fd, const void* addr, uint32_t addrlen) {
    return (int32_t)lwip_bind(fd, (const struct sockaddr*)addr, (socklen_t)addrlen);
}

int32_t core_esp_net_listen(int32_t fd, int32_t backlog) {
    return (int32_t)lwip_listen(fd, backlog);
}

int32_t core_esp_net_accept(int32_t fd, void* addr, uint32_t* addrlen) {
    socklen_t len = addrlen ? (socklen_t)(*addrlen) : 0;
    int rc = lwip_accept(fd, (struct sockaddr*)addr, addrlen ? &len : NULL);
    if (addrlen)
        *addrlen = (uint32_t)len;
    return (int32_t)rc;
}

int32_t core_esp_net_connect(int32_t fd, const void* addr, uint32_t addrlen) {
    return (int32_t)lwip_connect(fd, (const struct sockaddr*)addr, (socklen_t)addrlen);
}

intptr_t core_esp_net_sendto(int32_t fd, const void* buf, intptr_t len, int32_t flags,
                             const void* dest_addr, uint32_t addrlen) {
    if (!buf || len < 0)
        return -1;
    return (intptr_t)lwip_sendto(fd, buf, (size_t)len, flags, (const struct sockaddr*)dest_addr,
                                 (socklen_t)addrlen);
}

intptr_t core_esp_net_recvfrom(int32_t fd, void* buf, intptr_t len, int32_t flags, void* src_addr,
                               uint32_t* addrlen) {
    if (!buf || len < 0)
        return -1;
    socklen_t slen = addrlen ? (socklen_t)(*addrlen) : 0;
    ssize_t rc = lwip_recvfrom(fd, buf, (size_t)len, flags, (struct sockaddr*)src_addr,
                               addrlen ? &slen : NULL);
    if (addrlen)
        *addrlen = (uint32_t)slen;
    return (intptr_t)rc;
}

int32_t core_esp_net_setsockopt(int32_t fd, int32_t level, int32_t optname, const void* optval,
                                uint32_t optlen) {
    return (int32_t)lwip_setsockopt(fd, level, optname, optval, (socklen_t)optlen);
}

int32_t core_esp_net_getsockopt(int32_t fd, int32_t level, int32_t optname, void* optval,
                                uint32_t* optlen) {
    socklen_t len = optlen ? (socklen_t)(*optlen) : 0;
    int rc = lwip_getsockopt(fd, level, optname, optval, optlen ? &len : NULL);
    if (optlen)
        *optlen = (uint32_t)len;
    return (int32_t)rc;
}

int32_t core_esp_net_shutdown(int32_t fd, int32_t how) {
    return (int32_t)lwip_shutdown(fd, how);
}

int32_t core_esp_net_getpeername(int32_t fd, void* addr, uint32_t* addrlen) {
    socklen_t len = addrlen ? (socklen_t)(*addrlen) : 0;
    int rc = lwip_getpeername(fd, (struct sockaddr*)addr, addrlen ? &len : NULL);
    if (addrlen)
        *addrlen = (uint32_t)len;
    return (int32_t)rc;
}

int32_t core_esp_net_getsockname(int32_t fd, void* addr, uint32_t* addrlen) {
    socklen_t len = addrlen ? (socklen_t)(*addrlen) : 0;
    int rc = lwip_getsockname(fd, (struct sockaddr*)addr, addrlen ? &len : NULL);
    if (addrlen)
        *addrlen = (uint32_t)len;
    return (int32_t)rc;
}

int32_t core_esp_net_errno(void) {
    return (int32_t)errno;
}
