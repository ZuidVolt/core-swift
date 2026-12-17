// Firmware/esp32c6/main/core_esp_shim.c
//
// Thin C11 shim implementing CoreESP's EspPlatform.Hooks on ESP-IDF v5.5
// (Seeed Studio XIAO ESP32-C6). Keeps ESP-IDF headers completely out of Swift.

#include "driver/gpio.h"
#include "esp_random.h"
#include "esp_rom_sys.h"
#include "esp_system.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

extern void core_esp_firmware_main(void);

int32_t core_esp_gpio_config(void* ctx, uint32_t pin, uint8_t direction, uint8_t pull) {
    (void)ctx;
    gpio_config_t cfg = {0};
    cfg.pin_bit_mask = (1ULL << pin);
    switch (direction) {
    case 0:
        cfg.mode = GPIO_MODE_INPUT;
        break;
    case 1:
        cfg.mode = GPIO_MODE_OUTPUT;
        break;
    case 2:
        cfg.mode = GPIO_MODE_INPUT_OUTPUT;
        break;
    default:
        return -1;
    }
    cfg.pull_up_en = (pull == 1) ? GPIO_PULLUP_ENABLE : GPIO_PULLUP_DISABLE;
    cfg.pull_down_en = (pull == 2) ? GPIO_PULLDOWN_ENABLE : GPIO_PULLDOWN_DISABLE;
    cfg.intr_type = GPIO_INTR_DISABLE;
    return (int32_t)gpio_config(&cfg);
}

int32_t core_esp_gpio_read(void* ctx, uint32_t pin) {
    (void)ctx;
    return (int32_t)gpio_get_level((gpio_num_t)pin);
}

int32_t core_esp_gpio_write(void* ctx, uint32_t pin, uint8_t level) {
    (void)ctx;
    return (int32_t)gpio_set_level((gpio_num_t)pin, level ? 1U : 0U);
}

uint64_t core_esp_clock_micros(void* ctx) {
    (void)ctx;
    int64_t t = esp_timer_get_time();
    return t > 0 ? (uint64_t)t : 0ULL;
}

void core_esp_delay_micros(void* ctx, uint64_t us) {
    (void)ctx;
    if (us >= 10000ULL) {
        vTaskDelay(pdMS_TO_TICKS((uint32_t)(us / 1000ULL)));
    } else if (us > 0ULL) {
        esp_rom_delay_us((uint32_t)us);
    }
}

int32_t core_esp_fill_random(void* ctx, void* buf, intptr_t len) {
    (void)ctx;
    if (!buf || len < 0)
        return -1;
    if (len > 0) {
        esp_fill_random(buf, (size_t)len);
    }
    return 0;
}

uint32_t core_esp_free_heap(void* ctx) {
    (void)ctx;
    return (uint32_t)esp_get_free_heap_size();
}

intptr_t core_esp_console_write(void* ctx, const void* buf, intptr_t count) {
    (void)ctx;
    if (!buf || count < 0)
        return -1;
    if (count == 0)
        return 0;
    size_t written = fwrite(buf, 1, (size_t)count, stdout);
    fflush(stdout);
    return (intptr_t)written;
}

intptr_t core_esp_console_read(void* ctx, void* buf, intptr_t count) {
    (void)ctx;
    if (!buf || count < 0)
        return -1;
    if (count == 0)
        return 0;
    size_t n = fread(buf, 1, (size_t)count, stdin);
    return (intptr_t)n;
}

void app_main(void) {
    vTaskDelay(pdMS_TO_TICKS(1000));
    core_esp_firmware_main();
}
