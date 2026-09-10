#pragma once
#include "core_freestanding.hpp"
#include "core_string_simd.hpp"

#ifdef __cplusplus
extern "C" {
#endif

// ============================================================================
// JSON Value Types
// ============================================================================

typedef enum core_json_type : u8 {
    CR_JSON_TYPE_INVALID = 0,
    CR_JSON_TYPE_OBJECT = 1,
    CR_JSON_TYPE_ARRAY = 2,
    CR_JSON_TYPE_STRING = 3,
    CR_JSON_TYPE_NUMBER = 4,
    CR_JSON_TYPE_BOOLEAN = 5,
    CR_JSON_TYPE_NULL = 6,
} core_json_type;

// ============================================================================
// JSON Reader State (Zero Allocation)
// ============================================================================

typedef struct core_json_reader {
    const char* _Nullable data;
    usize len;
    usize pos;
    usize depth;
} core_json_reader;

/// Initializes a reader with non-owning buffer memory.
void core_json_reader_init(core_json_reader* _Nonnull reader, const char* _Nullable data,
                           usize len) noexcept;

/// Resets reader position and depth back to start.
void core_json_reader_reset(core_json_reader* _Nonnull reader) noexcept;

/// Scans sequentially from current position for the given key in an object.
/// If found, populates `out_value` with the raw JSON value slice and returns true.
CR_NODISCARD bool core_json_find(core_json_reader* _Nonnull reader, const char* _Nonnull key,
                                 usize key_len, core_string_view* _Nonnull out_value) noexcept;

/// Yields the next key-value pair from the current JSON object.
/// Populates `out_key` and `out_value` and advances the cursor.
CR_NODISCARD bool core_json_next_field(core_json_reader* _Nonnull reader,
                                       core_string_view* _Nonnull out_key,
                                       core_string_view* _Nonnull out_value) noexcept;

/// Advances past the current value (skips nested objects, arrays, strings, primitives).
CR_NODISCARD bool core_json_skip_value(core_json_reader* _Nonnull reader) noexcept;

/// Reads the next string literal (without quotes) and populates `out_str`.
CR_NODISCARD bool core_json_read_string(core_json_reader* _Nonnull reader,
                                        core_string_view* _Nonnull out_str) noexcept;

/// Peeks at the next non-whitespace character to classify its JSON type.
CR_NODISCARD i32 core_json_peek_type(const char* _Nullable data, usize len) noexcept;

/// Parses a 64-bit signed integer with overflow checking.
CR_NODISCARD bool core_json_parse_i64(const char* _Nullable raw, usize len,
                                      i64* _Nonnull out_val) noexcept;

/// Parses a 64-bit unsigned integer with overflow checking.
CR_NODISCARD bool core_json_parse_u64(const char* _Nullable raw, usize len,
                                      u64* _Nonnull out_val) noexcept;

/// Parses a double-precision floating point number.
CR_NODISCARD bool core_json_parse_double(const char* _Nullable raw, usize len,
                                         double* _Nonnull out_val) noexcept;

/// Direct one-shot search for a key in a JSON object buffer.
CR_NODISCARD bool core_json_find_direct(const char* _Nullable json, usize json_len,
                                        const char* _Nonnull key, usize key_len,
                                        core_string_view* _Nonnull out_value) noexcept;

#ifdef __cplusplus
}
#endif
