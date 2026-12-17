idf_component_register(
    SRCS "core_esp_shim.c" "core_esp_net_shim.c" "core_esp_periph_shim.c"
    INCLUDE_DIRS "."
    REQUIRES driver esp_timer esp_hw_support esp_adc esp_wifi esp_netif esp_event nvs_flash lwip
)
