// Sources/CoreESPShims/core_esp_periph_shim.c
//
// Thin C11 ESP-IDF v5.5 shims for CoreESP I2C master and one-shot ADC.
// Kept in its own translation unit so --gc-sections strips I2C/ADC drivers
// completely when unused.

#include <stddef.h>
#include <stdint.h>

#include "driver/i2c_master.h"
#include "esp_adc/adc_oneshot.h"
#include "esp_err.h"

// ---------------------------------------------------------------------------
// I2C Master (ESP-IDF v5.5 driver/i2c_master.h)
// ---------------------------------------------------------------------------

static i2c_master_bus_handle_t s_i2c_bus = NULL;
static uint32_t s_i2c_hz = 400000U;

int32_t core_esp_i2c_configure(void *ctx, uint8_t port, uint32_t sda, uint32_t scl, uint32_t hz) {
    (void)ctx;
    i2c_master_bus_config_t cfg = {
        .i2c_port = (i2c_port_num_t)port,
        .sda_io_num = (gpio_num_t)sda,
        .scl_io_num = (gpio_num_t)scl,
        .clk_source = I2C_CLK_SRC_DEFAULT,
        .glitch_ignore_cnt = 7,
        .flags.enable_internal_pullup = true,
    };
    esp_err_t err = i2c_new_master_bus(&cfg, &s_i2c_bus);
    if (err != ESP_OK) {
        return -2;
    }
    s_i2c_hz = hz > 0U ? hz : 400000U;
    return 0;
}

int32_t core_esp_i2c_probe(void *ctx, uint8_t port, uint8_t addr) {
    (void)ctx;
    (void)port;
    if (s_i2c_bus == NULL) {
        return -1;
    }
    return i2c_master_probe(s_i2c_bus, addr, 50) == ESP_OK ? 0 : -3;
}

// ---------------------------------------------------------------------------
// One-Shot ADC (ESP-IDF v5.5 esp_adc/adc_oneshot.h)
// ---------------------------------------------------------------------------

static adc_oneshot_unit_handle_t s_adc_handle = NULL;

int32_t core_esp_adc_configure(void *ctx, uint8_t unit, uint8_t channel, uint8_t atten) {
    (void)ctx;
    if (s_adc_handle == NULL) {
        adc_oneshot_unit_init_cfg_t init_cfg = {
            .unit_id = (adc_unit_t)unit,
        };
        if (adc_oneshot_new_unit(&init_cfg, &s_adc_handle) != ESP_OK) {
            return -2;
        }
    }
    adc_oneshot_chan_cfg_t ch_cfg = {
        .atten = (adc_atten_t)atten,
        .bitwidth = ADC_BITWIDTH_DEFAULT,
    };
    return adc_oneshot_config_channel(s_adc_handle, (adc_channel_t)channel, &ch_cfg) == ESP_OK ? 0 : -2;
}

int32_t core_esp_adc_read_raw(void *ctx, uint8_t unit, uint8_t channel, int32_t *out_val) {
    (void)ctx;
    (void)unit;
    if (s_adc_handle == NULL || out_val == NULL) {
        return -1;
    }
    int raw = 0;
    if (adc_oneshot_read(s_adc_handle, (adc_channel_t)channel, &raw) != ESP_OK) {
        return -3;
    }
    *out_val = (int32_t)raw;
    return 0;
}
