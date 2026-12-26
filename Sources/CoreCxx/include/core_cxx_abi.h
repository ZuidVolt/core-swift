#ifndef CORE_CXX_ABI_H
#define CORE_CXX_ABI_H

#if defined(CORE_HAS_HOST_OS) && CORE_HAS_HOST_OS != 0
#define CORE_HAS_HOST_SERVICES 1
#elif !defined(CORE_FREESTANDING) && defined(__STDC_HOSTED__) && __STDC_HOSTED__ != 0 &&           \
    (defined(__APPLE__) || defined(__linux__))
#define CORE_HAS_HOST_SERVICES 1
#else
#define CORE_HAS_HOST_SERVICES 0
#endif

#ifndef __cplusplus
#include <stdbool.h>
#endif

typedef __UINT8_TYPE__ u8;
typedef __UINT16_TYPE__ u16;
typedef __UINT32_TYPE__ u32;
typedef __UINT64_TYPE__ u64;
typedef __INT8_TYPE__ i8;
typedef __INT16_TYPE__ i16;
typedef __INT32_TYPE__ i32;
typedef __INT64_TYPE__ i64;
typedef __SIZE_TYPE__ usize;
typedef __PTRDIFF_TYPE__ isize;
typedef __UINTPTR_TYPE__ uptr;

typedef u8 u8x16 __attribute__((ext_vector_type(16)));

#ifdef __cplusplus
#define CR_ABI_NOEXCEPT noexcept
#define CR_ABI_NODISCARD [[nodiscard]]
#define CR_ABI_NULL nullptr
extern "C" {
#else
#define CR_ABI_NOEXCEPT
#define CR_ABI_NODISCARD __attribute__((warn_unused_result))
#define CR_ABI_NULL ((void*)0)
#endif

#ifdef __clang__
#define CR_ABI_NULLABLE _Nullable
#define CR_ABI_NONNULL _Nonnull
#else
#define CR_ABI_NULLABLE
#define CR_ABI_NONNULL
#endif

// ============================================================================
// Arena Allocator
// ============================================================================

typedef struct CRArena {
    u8* CR_ABI_NULLABLE buffer;
    usize capacity;
    usize offset;
} CRArena;

CR_ABI_NODISCARD void* CR_ABI_NULLABLE core_arena_alloc(CRArena* CR_ABI_NONNULL arena, usize size,
                                                        usize alignment) CR_ABI_NOEXCEPT;
void core_arena_reset(CRArena* CR_ABI_NONNULL arena) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD usize core_arena_remaining(const CRArena* CR_ABI_NONNULL arena) CR_ABI_NOEXCEPT;

// ============================================================================
// Fixed-Block Pool Allocator
// ============================================================================

typedef struct CRPool {
    u8* CR_ABI_NULLABLE buffer;
    usize capacity;
    usize block_size;
    usize block_align;
    usize actual_block_size;
    void* CR_ABI_NULLABLE free_list;
    usize allocated_count;
    usize total_blocks;
} CRPool;

void core_pool_init(CRPool* CR_ABI_NONNULL pool, u8* CR_ABI_NULLABLE mem, usize cap, usize block_sz,
                    usize block_aln) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD void* CR_ABI_NULLABLE core_pool_alloc(CRPool* CR_ABI_NONNULL pool) CR_ABI_NOEXCEPT;
void core_pool_dealloc(CRPool* CR_ABI_NONNULL pool, void* CR_ABI_NONNULL ptr) CR_ABI_NOEXCEPT;
void core_pool_reset(CRPool* CR_ABI_NONNULL pool) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD bool core_pool_owns(const CRPool* CR_ABI_NONNULL pool,
                                     const void* CR_ABI_NONNULL ptr) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD usize core_pool_remaining_blocks(const CRPool* CR_ABI_NONNULL pool)
    CR_ABI_NOEXCEPT;

CR_ABI_NODISCARD static inline usize
core_pool_required_buffer_size(usize block_count, usize block_sz, usize block_aln) CR_ABI_NOEXCEPT {
    const usize align = (block_aln < sizeof(void*)) ? sizeof(void*) : block_aln;
    const usize min_sz = (block_sz < sizeof(void*)) ? sizeof(void*) : block_sz;
    const usize actual_sz = (min_sz + (align - 1U)) & ~(align - 1U);
    return (block_count * actual_sz) + align;
}

// ============================================================================
// Bytes Utilities
// ============================================================================

CR_ABI_NODISCARD bool core_bytes_equal(const u8* CR_ABI_NULLABLE a, const u8* CR_ABI_NULLABLE b,
                                       usize len) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD isize core_bytes_find_byte(const u8* CR_ABI_NULLABLE data, usize len,
                                            u8 target) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD u32 core_bytes_crc32(u32 init_crc, const u8* CR_ABI_NULLABLE data,
                                      usize len) CR_ABI_NOEXCEPT;
void core_bytes_to_hex(const u8* CR_ABI_NONNULL src, usize len,
                       char* CR_ABI_NONNULL dst) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD usize
core_bytes_b64_encode_blocks(const u8* CR_ABI_NONNULL src, usize len, u8* CR_ABI_NONNULL dst,
                             const u8* CR_ABI_NONNULL alphabet) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD usize core_bytes_b64_decode_blocks(const u8* CR_ABI_NONNULL src, usize len,
                                                    u8* CR_ABI_NONNULL dst,
                                                    bool url_safe) CR_ABI_NOEXCEPT;

// ============================================================================
// Freestanding Hash Core (Wyhash64 & SplitMix64)
// ============================================================================

CR_ABI_NODISCARD static inline u64 core_splitmix64(u64 x) CR_ABI_NOEXCEPT {
    x ^= x >> 30U;
    x *= 0xbf58476d1ce4e5b9ULL;
    x ^= x >> 27U;
    x *= 0x94d049bb133111ebULL;
    x ^= x >> 31U;
    return x;
}

#ifdef __SIZEOF_INT128__
static inline u64 _core_wymum(u64 a_val, u64 b_val) CR_ABI_NOEXCEPT {
    unsigned __int128 r = (unsigned __int128)a_val * (unsigned __int128)b_val;
    return (u64)(r ^ (r >> 64U));
}
#else
static inline u64 _core_wymum(u64 a_val, u64 b_val) CR_ABI_NOEXCEPT {
    u64 ha = a_val >> 32U;
    u64 la = (u32)a_val;
    u64 hb = b_val >> 32U;
    u64 lb = (u32)b_val;
    u64 rh = ha * hb;
    u64 rm0 = ha * lb;
    u64 rm1 = hb * la;
    u64 rl = la * lb;
    u64 t = rl + (rm0 << 32U);
    u64 c = (t < rl) ? 1U : 0U;
    u64 lo = t + (rm1 << 32U);
    c += (lo < t) ? 1U : 0U;
    u64 hi = rh + (rm0 >> 32U) + (rm1 >> 32U) + c;
    return hi ^ lo;
}
#endif

static inline u64 _core_wyr8(const u8* CR_ABI_NONNULL p) CR_ABI_NOEXCEPT {
    u64 v = 0;
    __builtin_memcpy(&v, p, 8);
    return v;
}

static inline u64 _core_wyr4(const u8* CR_ABI_NONNULL p) CR_ABI_NOEXCEPT {
    u32 v = 0;
    __builtin_memcpy(&v, p, 4);
    return (u64)v;
}

static inline u64 _core_wyr3(const u8* CR_ABI_NONNULL p, usize k) CR_ABI_NOEXCEPT {
    return (((u64)p[0]) << 16U) | (((u64)p[k >> 1U]) << 8U) | ((u64)p[k - 1U]);
}

CR_ABI_NODISCARD static inline u64 core_wyhash(const void* CR_ABI_NULLABLE key, usize len,
                                               u64 seed) CR_ABI_NOEXCEPT {
    if (key == CR_ABI_NULL || len == 0) {
        return core_splitmix64(seed);
    }
    const u8* CR_ABI_NONNULL p = (const u8*)key;
    const u64 wyp0 = 0xa0761d6478bd642fULL;
    const u64 wyp1 = 0xe7037ed1a0b428dbULL;
    const u64 wyp2 = 0x8ebc6af09c88c6e3ULL;
    const u64 wyp3 = 0x589965cc75374cc3ULL;

    u64 a = 0;
    u64 b = 0;
    seed ^= _core_wymum(seed ^ wyp0, wyp1);

    if (len <= 16) {
        if (len >= 4) {
            a = (_core_wyr4(p) << 32U) | _core_wyr4(p + ((len >> 3U) << 2U));
            b = (_core_wyr4(p + len - 4) << 32U) | _core_wyr4(p + len - 4 - ((len >> 3U) << 2U));
        } else if (len > 0) {
            a = _core_wyr3(p, len);
            b = 0;
        } else {
            a = 0;
            b = 0;
        }
    } else {
        usize l = len;
        if (l > 48) {
            u64 see1 = seed;
            u64 see2 = seed;
            do {
                seed = _core_wymum(_core_wyr8(p) ^ wyp1, _core_wyr8(p + 8) ^ seed);
                see1 = _core_wymum(_core_wyr8(p + 16) ^ wyp2, _core_wyr8(p + 24) ^ see1);
                see2 = _core_wymum(_core_wyr8(p + 32) ^ wyp3, _core_wyr8(p + 40) ^ see2);
                p += 48;
                l -= 48;
            } while (l > 48);
            seed ^= see1 ^ see2;
        }
        while (l > 16) {
            seed = _core_wymum(_core_wyr8(p) ^ wyp1, _core_wyr8(p + 8) ^ seed);
            p += 16;
            l -= 16;
        }
        a = _core_wyr8(p + l - 16);
        b = _core_wyr8(p + l - 8);
    }
    a ^= wyp1;
    b ^= seed;
    _core_wymum(a, b);
    return _core_wymum(a ^ wyp0 ^ (u64)len, b ^ wyp1);
}

// ============================================================================
// String View & SIMD Acceleration
// ============================================================================

typedef struct core_string_view {
    const char* CR_ABI_NULLABLE data;
    usize length;
} core_string_view;

CR_ABI_NODISCARD isize core_simd_find_byte(const u8* CR_ABI_NULLABLE data, usize len,
                                           u8 needle) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_simd_is_ascii(const u8* CR_ABI_NULLABLE data, usize len) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_simd_memcmp(const void* CR_ABI_NULLABLE s1,
                                      const void* CR_ABI_NULLABLE s2, usize len) CR_ABI_NOEXCEPT;

// ============================================================================
// JSON Reader
// ============================================================================

typedef enum core_json_type {
    CR_JSON_TYPE_INVALID = 0,
    CR_JSON_TYPE_OBJECT = 1,
    CR_JSON_TYPE_ARRAY = 2,
    CR_JSON_TYPE_STRING = 3,
    CR_JSON_TYPE_NUMBER = 4,
    CR_JSON_TYPE_BOOLEAN = 5,
    CR_JSON_TYPE_NULL = 6,
} core_json_type;

typedef struct core_json_reader {
    const char* CR_ABI_NULLABLE data;
    usize len;
    usize pos;
    usize depth;
} core_json_reader;

void core_json_reader_init(core_json_reader* CR_ABI_NONNULL reader,
                           const char* CR_ABI_NULLABLE data, usize len) CR_ABI_NOEXCEPT;
void core_json_reader_reset(core_json_reader* CR_ABI_NONNULL reader) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD bool core_json_find(core_json_reader* CR_ABI_NONNULL reader,
                                     const char* CR_ABI_NONNULL key, usize key_len,
                                     core_string_view* CR_ABI_NONNULL out_value) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD bool
core_json_next_field(core_json_reader* CR_ABI_NONNULL reader,
                     core_string_view* CR_ABI_NONNULL out_key,
                     core_string_view* CR_ABI_NONNULL out_value) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD bool core_json_skip_value(core_json_reader* CR_ABI_NONNULL reader) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD bool
core_json_read_string(core_json_reader* CR_ABI_NONNULL reader,
                      core_string_view* CR_ABI_NONNULL out_str) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_json_peek_type(const char* CR_ABI_NULLABLE data,
                                         usize len) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD bool core_json_parse_i64(const char* CR_ABI_NULLABLE raw, usize len,
                                          i64* CR_ABI_NONNULL out_val) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD bool core_json_parse_u64(const char* CR_ABI_NULLABLE raw, usize len,
                                          u64* CR_ABI_NONNULL out_val) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD bool core_json_parse_double(const char* CR_ABI_NULLABLE raw, usize len,
                                             double* CR_ABI_NONNULL out_val) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD bool
core_json_find_direct(const char* CR_ABI_NULLABLE json, usize json_len,
                      const char* CR_ABI_NONNULL key, usize key_len,
                      core_string_view* CR_ABI_NONNULL out_value) CR_ABI_NOEXCEPT;

// ============================================================================
// Swiss Table 16 / Boost FOA SIMD Engine
// ============================================================================

#define CORE_CTRL_EMPTY ((u8)0x80)
#define CORE_CTRL_SENTINEL ((u8)0xFE)
#define CORE_CTRL_DELETED ((u8)0xFF)

typedef bool (*core_key_equals_fn)(const void* CR_ABI_NULLABLE user_ctx, usize slot_idx);

typedef struct core_probe_seq {
    usize group_idx;
    usize step;
    usize num_groups;
    u8 h2;
} core_probe_seq;

CR_ABI_NODISCARD static inline core_probe_seq core_probe_init(usize capacity,
                                                              u64 hash) CR_ABI_NOEXCEPT {
    core_probe_seq seq;
    seq.num_groups = capacity >> 4U;
    seq.group_idx = (usize)((hash >> 7U) & (u64)(seq.num_groups - 1U));
    seq.step = 0;
    seq.h2 = (u8)(hash & 0x7FU);
    return seq;
}

typedef struct core_group_result {
    u16 match_mask;
    u16 empty_mask;
    u16 deleted_mask;
    u16 _reserved;
} core_group_result;

static inline u32 core_vector_to_bitmask(u8x16 v) CR_ABI_NOEXCEPT {
#if defined(__SIZEOF_POINTER__) && (__SIZEOF_POINTER__ >= 8)
    u64 w0 = 0;
    u64 w1 = 0;
    __builtin_memcpy(&w0, &v, 8);
    __builtin_memcpy(&w1, ((const u8*)&v) + 8, 8);
    const u64 mask = 0x8080808080808080ULL;
    const u64 mult = 0x0002040810204081ULL;
    const u32 b0 = (u32)(((w0 & mask) * mult) >> 56U);
    const u32 b1 = (u32)(((w1 & mask) * mult) >> 56U);
    return b0 | (b1 << 8U);
#else
    u32 mask = 0;
    for (usize i = 0; i < 16; ++i) {
        mask |= (((u32)v[i] >> 7U) & 1U) << (u32)i;
    }
    return mask;
#endif
}

CR_ABI_NODISCARD static inline core_group_result
core_probe_group_fast(core_probe_seq* CR_ABI_NONNULL seq, const u8* CR_ABI_NONNULL ctrl,
                      bool has_tombstones) CR_ABI_NOEXCEPT {
    const usize group_start = seq->group_idx << 4U;
    u8x16 group;
    __builtin_memcpy(&group, ctrl + group_start, 16);

    u8x16 h2_vec = {
        seq->h2, seq->h2, seq->h2, seq->h2, seq->h2, seq->h2, seq->h2, seq->h2,
        seq->h2, seq->h2, seq->h2, seq->h2, seq->h2, seq->h2, seq->h2, seq->h2,
    };
    u8x16 match_vec = (u8x16)(group == h2_vec);
    u16 match_mask = (u16)core_vector_to_bitmask(match_vec);

    u16 special_mask = (u16)core_vector_to_bitmask(group);
    u16 del_mask = 0;

    if (has_tombstones && special_mask != 0) {
        u8x16 del_vec = {
            CORE_CTRL_DELETED, CORE_CTRL_DELETED, CORE_CTRL_DELETED, CORE_CTRL_DELETED,
            CORE_CTRL_DELETED, CORE_CTRL_DELETED, CORE_CTRL_DELETED, CORE_CTRL_DELETED,
            CORE_CTRL_DELETED, CORE_CTRL_DELETED, CORE_CTRL_DELETED, CORE_CTRL_DELETED,
            CORE_CTRL_DELETED, CORE_CTRL_DELETED, CORE_CTRL_DELETED, CORE_CTRL_DELETED,
        };
        u8x16 del_match = (u8x16)(group == del_vec);
        del_mask = (u16)core_vector_to_bitmask(del_match);
    }

    seq->step += 1U;
    seq->group_idx = (seq->group_idx + seq->step) & (seq->num_groups - 1U);

    core_group_result res;
    res.match_mask = match_mask;
    res.empty_mask = special_mask ^ del_mask;
    res.deleted_mask = del_mask;
    res._reserved = 0;
    return res;
}

CR_ABI_NODISCARD u32 core_probe_group(core_probe_seq* CR_ABI_NONNULL seq,
                                      const u8* CR_ABI_NONNULL ctrl,
                                      usize* CR_ABI_NONNULL out_group_start,
                                      isize* CR_ABI_NONNULL out_empty_slot,
                                      isize* CR_ABI_NONNULL out_deleted_slot,
                                      bool* CR_ABI_NONNULL out_has_next) CR_ABI_NOEXCEPT;
void core_table_ctrl_init(u8* CR_ABI_NONNULL ctrl, usize capacity) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD isize core_table_lookup(const u8* CR_ABI_NONNULL ctrl, usize capacity, u64 hash,
                                         core_key_equals_fn CR_ABI_NONNULL equals_fn,
                                         const void* CR_ABI_NULLABLE user_ctx,
                                         isize* CR_ABI_NULLABLE out_insert_slot) CR_ABI_NOEXCEPT;
void core_table_set_tag(u8* CR_ABI_NONNULL ctrl, usize capacity, usize slot, u8 h2) CR_ABI_NOEXCEPT;
void core_table_clear_tag(u8* CR_ABI_NONNULL ctrl, usize capacity, usize slot) CR_ABI_NOEXCEPT;

CR_ABI_NODISCARD static inline bool core_table_rehash_needed(usize count, usize tombstones,
                                                             usize capacity) CR_ABI_NOEXCEPT {
    return ((count + tombstones) * 16U) >= (capacity * 14U);
}

// ============================================================================
// Platform Virtual Memory, Descriptor, Socket, Reactor, Process & Atomics
// ============================================================================

CR_ABI_NODISCARD void* CR_ABI_NULLABLE core_virtual_reserve(usize size) CR_ABI_NOEXCEPT;
void core_virtual_free(void* CR_ABI_NONNULL ptr, usize size) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD usize core_page_size(void) CR_ABI_NOEXCEPT;

CR_ABI_NODISCARD i32 core_pipe2(i32* CR_ABI_NONNULL fds, i32 flags) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_fdatasync(i32 fd) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_flock(i32 fd, i32 operation) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_ftruncate(i32 fd, i64 length) CR_ABI_NOEXCEPT;
#ifdef __APPLE__
CR_ABI_NODISCARD i32 core_host_preallocate_darwin(i32 fd, u64 delta) CR_ABI_NOEXCEPT;
#endif
CR_ABI_NODISCARD i32 core_host_clone_file(const char* CR_ABI_NONNULL src,
                                          const char* CR_ABI_NONNULL dst) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i64 core_host_copy_file_range(i32 in_fd, i32 out_fd, usize len) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_duplicate(i32 fd) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_get_flags(i32 fd) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_set_flags(i32 fd, i32 flags) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_is_nonblocking(i32 fd) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_set_nonblocking(i32 fd, i32 enable) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i64 core_writev(i32 fd, const void* CR_ABI_NULLABLE iovs,
                                 i32 count) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i64 core_readv(i32 fd, void* CR_ABI_NULLABLE iovs, i32 count) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_openat(i32 dirfd, const char* CR_ABI_NONNULL path, i32 flags,
                                 u32 mode) CR_ABI_NOEXCEPT;

CR_ABI_NODISCARD i32 core_host_open(const char* CR_ABI_NONNULL path, i32 flags,
                                    u32 mode) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_host_errno(void) CR_ABI_NOEXCEPT;
void core_host_errno_set(i32 value) CR_ABI_NOEXCEPT;

CR_ABI_NODISCARD i32 core_socket(i32 domain, i32 type, i32 protocol, i32 nonblocking,
                                 i32 cloexec) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_socketpair(i32 domain, i32 type, i32 protocol, i32 nonblocking,
                                     i32 cloexec, i32* CR_ABI_NONNULL fds) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_bind(i32 fd, const void* CR_ABI_NONNULL addr,
                               u32 addrlen) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_listen(i32 fd, i32 backlog) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_accept(i32 fd, void* CR_ABI_NULLABLE addr, u32* CR_ABI_NULLABLE addrlen,
                                 i32 nonblocking, i32 cloexec) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_connect(i32 fd, const void* CR_ABI_NONNULL addr,
                                  u32 addrlen) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_shutdown(i32 fd, i32 how) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_getsockname(i32 fd, void* CR_ABI_NONNULL addr,
                                      u32* CR_ABI_NONNULL addrlen) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_getpeername(i32 fd, void* CR_ABI_NONNULL addr,
                                      u32* CR_ABI_NONNULL addrlen) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_setsockopt(i32 fd, i32 level, i32 optname,
                                     const void* CR_ABI_NULLABLE optval,
                                     u32 optlen) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_getsockopt(i32 fd, i32 level, i32 optname, void* CR_ABI_NULLABLE optval,
                                     u32* CR_ABI_NULLABLE optlen) CR_ABI_NOEXCEPT;

typedef struct core_reactor_event_t {
    u64 token;
    u32 flags;
    i32 error;
} core_reactor_event_t;

CR_ABI_NODISCARD i32 core_reactor_create(i32 cloexec) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_reactor_ctl(i32 reactor_fd, i32 op, i32 target_fd, u32 interests,
                                      u64 token) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_reactor_poll(i32 reactor_fd, core_reactor_event_t* CR_ABI_NONNULL events,
                                       i32 max_events, i64 timeout_nanos) CR_ABI_NOEXCEPT;

typedef struct core_spawn_file_actions_t {
    i32 stdin_fd;
    i32 stdout_fd;
    i32 stderr_fd;
    const char* CR_ABI_NULLABLE working_dir;
    i32 create_session;
    i32 process_group_id;
    i32 has_credentials;
    u32 user_id;
    u32 group_id;
    i32 sgroups_count;
    const u32* CR_ABI_NULLABLE sgroups;
    i32 qos_class;
    i32 (*CR_ABI_NULLABLE configurator)(void* CR_ABI_NULLABLE ctx, void* CR_ABI_NONNULL spawn_attrs,
                                        void* CR_ABI_NONNULL file_actions);
    void* CR_ABI_NULLABLE configurator_ctx;
    i32 strict_executable_path;
} core_spawn_file_actions_t;

CR_ABI_NODISCARD i32
core_spawn(i32* CR_ABI_NONNULL out_pid, i32* CR_ABI_NONNULL out_pidfd,
           const char* CR_ABI_NONNULL path, const char* CR_ABI_NULLABLE const* CR_ABI_NONNULL argv,
           const char* CR_ABI_NULLABLE const* CR_ABI_NULLABLE envp,
           const core_spawn_file_actions_t* CR_ABI_NULLABLE actions) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_waitpid(i32 pid, i32 pidfd, i32* CR_ABI_NONNULL out_status,
                                  i32 options) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_kill(i32 pid, i32 pidfd, i32 signal,
                               i32 to_process_group) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD i32 core_process_peek_exited(i32 pid) CR_ABI_NOEXCEPT;
CR_ABI_NODISCARD const char* CR_ABI_NULLABLE const* CR_ABI_NULLABLE core_get_environ(void)
    CR_ABI_NOEXCEPT;
void core_lock_environ(void) CR_ABI_NOEXCEPT;
void core_unlock_environ(void) CR_ABI_NOEXCEPT;

CR_ABI_NODISCARD u32 core_atomic_load32_acquire(const u32* CR_ABI_NONNULL ptr) CR_ABI_NOEXCEPT;
void core_atomic_store32_release(u32* CR_ABI_NONNULL ptr, u32 val) CR_ABI_NOEXCEPT;
void core_memory_barrier(void) CR_ABI_NOEXCEPT;

// ============================================================================
// Cryptographic Hashing (Freestanding SHA-256 & BLAKE2s-256)
// ============================================================================

typedef struct core_sha256_ctx {
    u32 state[8];
    u64 total_bytes;
    u8 buffer[64];
    u32 buffer_len;
    u32 _pad;
} core_sha256_ctx_t;

void core_sha256_init(core_sha256_ctx_t* CR_ABI_NONNULL ctx) CR_ABI_NOEXCEPT;
void core_sha256_update(core_sha256_ctx_t* CR_ABI_NONNULL ctx, const u8* CR_ABI_NULLABLE data,
                        usize len) CR_ABI_NOEXCEPT;
void core_sha256_final(core_sha256_ctx_t* CR_ABI_NONNULL ctx,
                       u8* CR_ABI_NONNULL out_digest32) CR_ABI_NOEXCEPT;

typedef struct core_blake2s_ctx {
    u32 h[8];
    u32 t[2];
    u8 buffer[64];
    u32 buffer_len;
    u32 _pad;
} core_blake2s_ctx_t;

void core_blake2s_init(core_blake2s_ctx_t* CR_ABI_NONNULL ctx) CR_ABI_NOEXCEPT;
void core_blake2s_update(core_blake2s_ctx_t* CR_ABI_NONNULL ctx, const u8* CR_ABI_NULLABLE data,
                         usize len) CR_ABI_NOEXCEPT;
void core_blake2s_final(core_blake2s_ctx_t* CR_ABI_NONNULL ctx,
                        u8* CR_ABI_NONNULL out_digest32) CR_ABI_NOEXCEPT;

typedef struct core_ascon256_ctx {
    u64 s[5];
    u8 buffer[8];
    u32 buffer_len;
    u32 _pad;
} core_ascon256_ctx_t;

void core_ascon256_init(core_ascon256_ctx_t* CR_ABI_NONNULL ctx) CR_ABI_NOEXCEPT;
void core_ascon256_update(core_ascon256_ctx_t* CR_ABI_NONNULL ctx, const u8* CR_ABI_NULLABLE data,
                          usize len) CR_ABI_NOEXCEPT;
void core_ascon256_final(core_ascon256_ctx_t* CR_ABI_NONNULL ctx,
                         u8* CR_ABI_NONNULL out_digest32) CR_ABI_NOEXCEPT;

CR_ABI_NODISCARD u64 core_rapidhash(const u8* CR_ABI_NULLABLE data, usize len,
                                    u64 seed) CR_ABI_NOEXCEPT;

#ifdef __cplusplus
}
#endif

#undef CR_ABI_NOEXCEPT
#undef CR_ABI_NODISCARD
#undef CR_ABI_NULL
#undef CR_ABI_NULLABLE
#undef CR_ABI_NONNULL

#endif
