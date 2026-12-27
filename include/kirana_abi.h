/*
 * KiranaLang Native Extension C-ABI (kirana_abi.h)
 *
 * Stable C99 ABI for writing external native packages (database drivers,
 * compression/crypto codecs, GGML/GPU tensor kernels, UI bindings) loaded
 * dynamically via `kirana.ffi` without recompiling KiranaLang.
 */
#ifndef KIRANA_ABI_H
#define KIRANA_ABI_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum KiranaDType {
    KIRANA_DTYPE_U8  = 0,
    KIRANA_DTYPE_I32 = 1,
    KIRANA_DTYPE_I64 = 2,
    KIRANA_DTYPE_F32 = 3,
    KIRANA_DTYPE_F64 = 4
} KiranaDType;

typedef struct KiranaBufferView {
    uint8_t *data;
    size_t len;
    size_t byte_len;
    uint8_t dtype;
} KiranaBufferView;

/* Standard C-ABI symbol signatures supported directly by kirana.ffi */
typedef int64_t (*KiranaFnI64_1)(int64_t a);
typedef int64_t (*KiranaFnI64_2)(int64_t a, int64_t b);
typedef double  (*KiranaFnF64_2)(double a, double b);
typedef int64_t (*KiranaFnCStrI64)(const char *text);
typedef int64_t (*KiranaFnBufI64)(uint8_t *data, size_t len, uint8_t dtype);
typedef double  (*KiranaFnBufF64)(uint8_t *data, size_t len, uint8_t dtype);
typedef int64_t (*KiranaFnBuf2I64)(uint8_t *a_data, size_t a_len, uint8_t *b_data, size_t b_len, uint8_t dtype);

#ifdef __cplusplus
}
#endif

#endif /* KIRANA_ABI_H */
