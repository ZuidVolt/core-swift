#include "core_json.hpp"

// ============================================================================
// SIMD 16-byte Matchers (u8x16 Clang Vector Extension)
// ============================================================================

static CR_INLINE usize match_non_whitespace_16(const char* _Nullable src) noexcept {
    if (src == nullptr) {
        return 0;
    }
    u8x16 chunk;
    __builtin_memcpy(&chunk, src, 16);
    // clang-format off
    u8x16 sp = (chunk == (u8x16){' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' '});
    u8x16 tb = (chunk == (u8x16){'\t', '\t', '\t', '\t', '\t', '\t', '\t', '\t', '\t', '\t', '\t', '\t', '\t', '\t', '\t', '\t'});
    u8x16 nl = (chunk == (u8x16){'\n', '\n', '\n', '\n', '\n', '\n', '\n', '\n', '\n', '\n', '\n', '\n', '\n', '\n', '\n', '\n'});
    u8x16 cr = (chunk == (u8x16){'\r', '\r', '\r', '\r', '\r', '\r', '\r', '\r', '\r', '\r', '\r', '\r', '\r', '\r', '\r', '\r'});
    // clang-format on
    u8x16 is_ws = sp | tb | nl | cr;
    u8x16 non_ws = ~is_ws;

    u64 lanes[2];
    __builtin_memcpy(lanes, &non_ws, 16);
    if (lanes[0] != 0ULL) {
        return static_cast<usize>(__builtin_ctzll(lanes[0])) / 8U;
    }
    if (lanes[1] != 0ULL) {
        return 8U + (static_cast<usize>(__builtin_ctzll(lanes[1])) / 8U);
    }
    return 16;
}

static CR_INLINE usize match_quote_or_escape_16(const char* _Nullable src) noexcept {
    if (src == nullptr) {
        return 0;
    }
    u8x16 chunk;
    __builtin_memcpy(&chunk, src, 16);
    // clang-format off
    u8x16 q = (chunk == (u8x16){'"', '"', '"', '"', '"', '"', '"', '"', '"', '"', '"', '"', '"', '"', '"', '"'});
    u8x16 b = (chunk == (u8x16){'\\', '\\', '\\', '\\', '\\', '\\', '\\', '\\', '\\', '\\', '\\', '\\', '\\', '\\', '\\', '\\'});
    // clang-format on
    u8x16 hit = q | b;

    u64 lanes[2];
    __builtin_memcpy(lanes, &hit, 16);
    if (lanes[0] != 0ULL) {
        return static_cast<usize>(__builtin_ctzll(lanes[0])) / 8U;
    }
    if (lanes[1] != 0ULL) {
        return 8U + (static_cast<usize>(__builtin_ctzll(lanes[1])) / 8U);
    }
    return 16;
}

static CR_INLINE void skip_ws(core_json_reader* _Nonnull reader) noexcept {
    const char* _Nullable data = reader->data;
    if (data == nullptr) {
        return;
    }
    const usize len = reader->len;
    usize pos = reader->pos;

    constexpr usize CHUNK = 16;
    while ((pos + CHUNK) <= len) {
        usize idx = match_non_whitespace_16(data + pos);
        pos += idx;
        if (idx < CHUNK) {
            reader->pos = pos;
            return;
        }
    }

    while (pos < len) {
        char c = data[pos];
        if (c != ' ' && c != '\t' && c != '\n' && c != '\r') {
            break;
        }
        pos++;
    }
    reader->pos = pos;
}

// ============================================================================
// Core JSON Reader Lifecycle
// ============================================================================

void core_json_reader_init(core_json_reader* _Nonnull reader, const char* _Nullable data,
                           usize len) noexcept {
    reader->data = data;
    reader->len = len;
    reader->pos = 0;
    reader->depth = 0;
}

void core_json_reader_reset(core_json_reader* _Nonnull reader) noexcept {
    reader->pos = 0;
    reader->depth = 0;
}

// ============================================================================
// String Parsing & Token Scanning
// ============================================================================

bool core_json_read_string(core_json_reader* _Nonnull reader,
                           core_string_view* _Nonnull out_str) noexcept {
    skip_ws(reader);
    const char* _Nullable data = reader->data;
    if (data == nullptr || reader->pos >= reader->len || data[reader->pos] != '"') {
        return false;
    }
    reader->pos++; // consume opening '"'
    const usize start = reader->pos;
    const usize len = reader->len;
    usize pos = reader->pos;

    constexpr usize CHUNK = 16;
    while ((pos + CHUNK) <= len) {
        usize idx = match_quote_or_escape_16(data + pos);
        pos += idx;
        if (idx == CHUNK) {
            continue;
        }
        if (data[pos] == '"') {
            out_str->data = data + start;
            out_str->length = pos - start;
            reader->pos = pos + 1; // consume closing '"'
            return true;
        }
        // Guarded escape advance
        pos += ((pos + 1) < len) ? 2 : 1;
    }

    while (pos < len) {
        if (data[pos] == '"') {
            out_str->data = data + start;
            out_str->length = pos - start;
            reader->pos = pos + 1;
            return true;
        }
        if (data[pos] == '\\') {
            pos += ((pos + 1) < len) ? 2 : 1;
        } else {
            pos++;
        }
    }

    reader->pos = pos;
    return false;
}

bool core_json_skip_value(core_json_reader* _Nonnull reader) noexcept {
    skip_ws(reader);
    const char* _Nullable data = reader->data;
    if (data == nullptr || reader->pos >= reader->len) {
        return false;
    }

    char c = data[reader->pos];
    if (c == '"') {
        core_string_view dummy;
        return core_json_read_string(reader, &dummy);
    }

    if (c == '{' || c == '[') {
        char stack[64];
        usize depth = 0;
        stack[depth++] = (c == '{') ? '}' : ']';
        reader->pos++;

        while (reader->pos < reader->len && depth > 0) {
            skip_ws(reader);
            if (reader->pos >= reader->len) {
                break;
            }

            char curr = data[reader->pos];
            if (curr == '"') {
                core_string_view dummy;
                if (!core_json_read_string(reader, &dummy)) {
                    return false;
                }
            } else if (curr == '{') {
                if (depth >= 64) {
                    return false;
                }
                stack[depth++] = '}';
                reader->pos++;
            } else if (curr == '[') {
                if (depth >= 64) {
                    return false;
                }
                stack[depth++] = ']';
                reader->pos++;
            } else if (curr == '}' || curr == ']') {
                if (depth == 0 || stack[depth - 1] != curr) {
                    return false;
                }
                depth--;
                reader->pos++;
            } else {
                reader->pos++;
            }
        }
        return depth == 0;
    }

    // Primitive literal (number, boolean, null)
    const usize len = reader->len;
    usize pos = reader->pos;
    while (pos < len) {
        char ch = data[pos];
        if (ch == ',' || ch == '}' || ch == ']' || ch == ' ' || ch == '\t' || ch == '\n' ||
            ch == '\r') {
            break;
        }
        pos++;
    }
    if (pos == reader->pos) {
        return false;
    }
    reader->pos = pos;
    return true;
}

i32 core_json_peek_type(const char* _Nullable data, usize len) noexcept {
    if (data == nullptr || len == 0) {
        return CR_JSON_TYPE_INVALID;
    }
    usize pos = 0;
    while (pos < len &&
           (data[pos] == ' ' || data[pos] == '\t' || data[pos] == '\n' || data[pos] == '\r')) {
        pos++;
    }
    if (pos >= len) {
        return CR_JSON_TYPE_INVALID;
    }

    char c = data[pos];
    if (c == '{') {
        return CR_JSON_TYPE_OBJECT;
    }
    if (c == '[') {
        return CR_JSON_TYPE_ARRAY;
    }
    if (c == '"') {
        return CR_JSON_TYPE_STRING;
    }
    if (c == 't' || c == 'f') {
        return CR_JSON_TYPE_BOOLEAN;
    }
    if (c == 'n') {
        return CR_JSON_TYPE_NULL;
    }
    if (c == '-' || (c >= '0' && c <= '9')) {
        return CR_JSON_TYPE_NUMBER;
    }
    return CR_JSON_TYPE_INVALID;
}

bool core_json_next_field(core_json_reader* _Nonnull reader, core_string_view* _Nonnull out_key,
                          core_string_view* _Nonnull out_value) noexcept {
    skip_ws(reader);
    const char* _Nullable data = reader->data;
    if (data == nullptr || reader->pos >= reader->len) {
        return false;
    }

    if (data[reader->pos] == '{') {
        reader->pos++;
    }

    skip_ws(reader);
    if (reader->pos >= reader->len) {
        return false;
    }
    if (data[reader->pos] == '}') {
        reader->pos++;
        return false;
    }

    if (!core_json_read_string(reader, out_key)) {
        return false;
    }

    skip_ws(reader);
    if (reader->pos >= reader->len || data[reader->pos] != ':') {
        return false;
    }
    reader->pos++; // consume ':'

    skip_ws(reader);
    if (reader->pos >= reader->len) {
        return false;
    }

    const usize val_start = reader->pos;
    if (!core_json_skip_value(reader)) {
        return false;
    }

    out_value->data = data + val_start;
    out_value->length = reader->pos - val_start;

    skip_ws(reader);
    if (reader->pos < reader->len && data[reader->pos] == ',') {
        reader->pos++;
    }

    return true;
}

bool core_json_find(core_json_reader* _Nonnull reader, const char* _Nonnull key, usize key_len,
                    core_string_view* _Nonnull out_value) noexcept {
    core_string_view current_key;
    core_string_view current_val;
    const core_string_view target_key(key, key_len);

    while (core_json_next_field(reader, &current_key, &current_val)) {
        if (current_key == target_key) {
            *out_value = current_val;
            return true;
        }
    }
    return false;
}

bool core_json_find_direct(const char* _Nullable json, usize json_len, const char* _Nonnull key,
                           usize key_len, core_string_view* _Nonnull out_value) noexcept {
    core_json_reader reader;
    core_json_reader_init(&reader, json, json_len);
    return core_json_find(&reader, key, key_len, out_value);
}

// ============================================================================
// Overflow-Safe Number Parsers
// ============================================================================

bool core_json_parse_i64(const char* _Nullable raw, usize len, i64* _Nonnull out_val) noexcept {
    if (raw == nullptr || len == 0) {
        return false;
    }
    usize i = 0;
    bool neg = false;
    if (raw[0] == '-') {
        neg = true;
        i++;
        if (i >= len) {
            return false;
        }
    }

    // Leading zero check: if starts with '0' and has more digits, invalid JSON (e.g. 01)
    if (raw[i] == '0' && (i + 1) < len && raw[i + 1] >= '0' && raw[i + 1] <= '9') {
        return false;
    }

    u64 acc = 0;
    for (; i < len; ++i) {
        char c = raw[i];
        if (c < '0' || c > '9') {
            return false;
        }
        u8 digit = static_cast<u8>(c - '0');
        if (__builtin_mul_overflow(acc, 10ULL, &acc)) {
            return false;
        }
        if (__builtin_add_overflow(acc, digit, &acc)) {
            return false;
        }
    }

    if (neg) {
        constexpr u64 MAX_NEG = 9223372036854775808ULL;
        if (acc > MAX_NEG) {
            return false;
        }
        if (acc == MAX_NEG) {
            *out_val = static_cast<i64>(-9223372036854775807LL - 1LL);
        } else {
            *out_val = -static_cast<i64>(acc);
        }
    } else {
        constexpr u64 MAX_POS = 9223372036854775807ULL;
        if (acc > MAX_POS) {
            return false;
        }
        *out_val = static_cast<i64>(acc);
    }
    return true;
}

bool core_json_parse_u64(const char* _Nullable raw, usize len, u64* _Nonnull out_val) noexcept {
    if (raw == nullptr || len == 0) {
        return false;
    }
    usize i = 0;

    // Reject negative numbers or leading plus sign
    if (raw[0] == '-' || raw[0] == '+') {
        return false;
    }

    if (raw[0] == '0' && len > 1 && raw[1] >= '0' && raw[1] <= '9') {
        return false;
    }

    u64 acc = 0;
    for (; i < len; ++i) {
        char c = raw[i];
        if (c < '0' || c > '9') {
            return false;
        }
        u8 digit = static_cast<u8>(c - '0');
        if (__builtin_mul_overflow(acc, 10ULL, &acc)) {
            return false;
        }
        if (__builtin_add_overflow(acc, digit, &acc)) {
            return false;
        }
    }

    *out_val = acc;
    return true;
}

#if defined(__x86_64__) || defined(__aarch64__) || (defined(__ARM_FP) && ((__ARM_FP & 8) != 0))
#define CR_HAS_HW_DOUBLE 1
#else
#define CR_HAS_HW_DOUBLE 0
#endif

#if !CR_HAS_HW_DOUBLE
static CR_INLINE u64 build_ieee754_double(bool neg, u64 mantissa, i32 exp10) noexcept {
    if (mantissa == 0ULL) {
        return neg ? 0x8000000000000000ULL : 0ULL;
    }

    while (exp10 > 0 && mantissa <= (0xFFFFFFFFFFFFFFFFULL / 10ULL)) {
        mantissa *= 10ULL;
        exp10--;
    }
    while (exp10 < 0 && (mantissa % 10ULL) == 0ULL) {
        mantissa /= 10ULL;
        exp10++;
    }

    int lz = __builtin_clzll(mantissa);
    int msb = 63 - lz;
    i32 bin_exp = 1023 + msb;

    u64 fraction = 0;
    if (msb >= 52) {
        fraction = (mantissa >> static_cast<u32>(msb - 52)) & 0x000FFFFFFFFFFFFFULL;
    } else {
        fraction = (mantissa << static_cast<u32>(52 - msb)) & 0x000FFFFFFFFFFFFFULL;
    }

    u64 sign_bit = neg ? 0x8000000000000000ULL : 0ULL;
    u64 exp_bits = (static_cast<u64>(bin_exp) & 0x7FFULL) << 52U;
    return sign_bit | exp_bits | fraction;
}
#endif

bool core_json_parse_double(const char* _Nullable raw, usize len,
                            double* _Nonnull out_val) noexcept {
    if (raw == nullptr || len == 0) {
        return false;
    }
    usize i = 0;
    bool neg = false;
    if (raw[0] == '-') {
        neg = true;
        i++;
        if (i >= len) {
            return false;
        }
    }

    if (raw[i] == '0' && (i + 1) < len && raw[i + 1] >= '0' && raw[i + 1] <= '9') {
        return false;
    }

#if CR_HAS_HW_DOUBLE
    double acc = 0.0;
    bool has_digits = false;
    for (; i < len && raw[i] >= '0' && raw[i] <= '9'; ++i) {
        acc = (acc * 10.0) + static_cast<double>(raw[i] - '0');
        has_digits = true;
    }
    if (!has_digits) {
        return false;
    }

    if (i < len && raw[i] == '.') {
        i++;
        if (i >= len || raw[i] < '0' || raw[i] > '9') {
            return false;
        }
        double div = 10.0;
        for (; i < len && raw[i] >= '0' && raw[i] <= '9'; ++i, div *= 10.0) {
            acc += static_cast<double>(raw[i] - '0') / div;
        }
    }

    if (i < len && (raw[i] == 'e' || raw[i] == 'E')) {
        i++;
        bool exp_neg = false;
        // Bounds-checked sign: raw is length-delimited, NOT NUL-terminated.
        if (i < len && (raw[i] == '-' || raw[i] == '+')) {
            exp_neg = (raw[i] == '-');
            i++;
        }
        if (i >= len || raw[i] < '0' || raw[i] > '9') {
            return false;
        }

        u32 uexp = 0;
        for (; i < len && raw[i] >= '0' && raw[i] <= '9'; ++i) {
            if (uexp < 1000U) {
                uexp = (uexp * 10U) + static_cast<u32>(raw[i] - '0');
            }
        }

        double scale = 1.0;
        double base = 10.0;
        while (uexp > 0U) {
            if ((uexp & 1U) != 0U) {
                scale *= base;
            }
            base *= base;
            uexp >>= 1U;
        }
        if (exp_neg) {
            acc /= scale;
        } else {
            acc *= scale;
        }
    }

    if (i != len) {
        return false;
    }

    *out_val = neg ? -acc : acc;
    return true;
#else
    u64 mantissa = 0;
    i32 exp10 = 0;
    bool has_digits = false;
    for (; i < len && raw[i] >= '0' && raw[i] <= '9'; ++i) {
        u8 digit = static_cast<u8>(raw[i] - '0');
        if (mantissa <= (0xFFFFFFFFFFFFFFFFULL / 10ULL)) {
            mantissa = (mantissa * 10ULL) + digit;
        } else {
            exp10++;
        }
        has_digits = true;
    }
    if (!has_digits) {
        return false;
    }

    if (i < len && raw[i] == '.') {
        i++;
        if (i >= len || raw[i] < '0' || raw[i] > '9') {
            return false;
        }
        for (; i < len && raw[i] >= '0' && raw[i] <= '9'; ++i) {
            u8 digit = static_cast<u8>(raw[i] - '0');
            if (mantissa <= (0xFFFFFFFFFFFFFFFFULL / 10ULL)) {
                mantissa = (mantissa * 10ULL) + digit;
                exp10--;
            }
        }
    }

    if (i < len && (raw[i] == 'e' || raw[i] == 'E')) {
        i++;
        bool exp_neg = false;
        // Bounds-checked sign: raw is length-delimited, NOT NUL-terminated.
        if (i < len && (raw[i] == '-' || raw[i] == '+')) {
            exp_neg = (raw[i] == '-');
            i++;
        }
        if (i >= len || raw[i] < '0' || raw[i] > '9') {
            return false;
        }
        i32 e_val = 0;
        for (; i < len && raw[i] >= '0' && raw[i] <= '9'; ++i) {
            if (e_val < 1000) {
                e_val = (e_val * 10) + static_cast<i32>(raw[i] - '0');
            }
        }
        exp10 += exp_neg ? -e_val : e_val;
    }

    if (i != len) {
        return false;
    }

    u64 bits = build_ieee754_double(neg, mantissa, exp10);
    *out_val = __builtin_bit_cast(double, bits);
    return true;
#endif
}
