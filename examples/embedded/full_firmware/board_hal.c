/* Example C-HAL companion library demonstrating extern_symbols + --gc-sections dead stripping */
#include <stdint.h>

/* Called from KiranaLang firmware: kept in final .bin/.hex */
uint8_t hal_crc8(uint8_t seed, uint8_t data) {
    uint8_t crc = (uint8_t)(seed ^ data);
    for (int i = 0; i < 8; i++) {
        crc = (crc & 0x80u) ? (uint8_t)((crc << 1) ^ 0x07u) : (uint8_t)(crc << 1);
    }
    return crc;
}

/* Called from KiranaLang firmware: kept in final .bin/.hex */
void hal_watchdog_kick(uint32_t key) {
    volatile uint32_t *iwdg_kr = (volatile uint32_t *)0x40003000u;
    *iwdg_kr = key;
}

/* NEVER called by firmware.krn: stripped to 0 bytes by -ffunction-sections + --gc-sections */
uint32_t unused_heavy_protocol_stub(uint32_t n) {
    static const uint32_t lut[64] = {
        0x11111111u, 0x22222222u, 0x33333333u, 0x44444444u,
        0x55555555u, 0x66666666u, 0x77777777u, 0x88888888u,
        0x99999999u, 0xAAAAAAAAu, 0xBBBBBBBBu, 0xCCCCCCCCu,
        0xDDDDDDDDu, 0xEEEEEEEEu, 0xFFFFFFFFu, 0x12345678u,
        0x23456789u, 0x3456789Au, 0x456789ABu, 0x56789ABCu,
        0x6789ABCDu, 0x789ABCDEu, 0x89ABCDEFu, 0x9ABCDEF0u,
        0xABCDEF01u, 0xBCDEF012u, 0xCDEF0123u, 0xDEF01234u,
        0xEF012345u, 0xF0123456u, 0x01234567u, 0x13579BDFu,
        0x2468ACE0u, 0x3579BDF1u, 0x468ACE02u, 0x579BDF13u,
        0x68ACE024u, 0x79BDF135u, 0x8ACE0246u, 0x9BDF1357u,
        0xACE02468u, 0xBDF13579u, 0xCE02468Au, 0xDF13579Bu,
        0xE02468ACu, 0xF13579BDu, 0x02468ACEu, 0x13579BDFu,
        0xCAFEBABEu, 0xDEADBEEFu, 0xFEEDFACEu, 0xBAADF00Du,
        0x0D15EA5Eu, 0xB16B00B5u, 0xC001D00Du, 0xD15EA5EDu,
        0x10203040u, 0x50607080u, 0x90A0B0C0u, 0xD0E0F000u,
        0x0F1E2D3Cu, 0x4B5A6978u, 0x8796A5B4u, 0xC3D2E1F0u
    };
    uint32_t acc = 0;
    for (uint32_t i = 0; i < n; i++) {
        acc ^= lut[i & 63u] + (i * 2654435761u);
    }
    return acc;
}
