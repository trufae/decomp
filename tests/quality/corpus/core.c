/* Maintained freestanding quality corpus. Compile, inspect, and compare against
 * this source independently; the binary's entry is not an operating-system exit.
 * Integer overflow is intentionally unsigned; FP contraction is disabled by the
 * build recipe. QUALITY_REFERENCE omits the binary-only driver for the oracle. */
typedef unsigned long long u64;
typedef signed long long i64;
typedef unsigned int u32;
#define NOINLINE __attribute__((noinline))

struct bench_node {
    const struct bench_node *next;
    int key;
    unsigned flags;
};
struct bench_pair { u64 first, second; };

NOINLINE u64 bench_mix(u64 value) {
    value ^= value >> 30;
    value *= 0xbf58476d1ce4e5b9ULL;
    value ^= value >> 27;
    value *= 0x94d049bb133111ebULL;
    return value ^ (value >> 31);
}

NOINLINE i64 bench_divide(i64 value) { return value / 37 + value % 37; }
NOINLINE int bench_compare(int x, int y) { return (x > y) - (x < y); }

NOINLINE u32 bench_fill(unsigned char *dst, u32 n, u32 seed) {
    u32 checksum = 0;
    for (u32 i = 0; i < n; ++i) {
        seed = seed * 1664525U + 1013904223U;
        dst[i] = (unsigned char)(seed >> 24);
        checksum = checksum * 33U + dst[i];
    }
    return checksum;
}

NOINLINE u32 bench_callback(u32 (*callback)(u32), u32 value) {
    u32 first = callback(value);
    return callback(first ^ 9U) + first;
}

NOINLINE double bench_dot(const double *x, const double *y, unsigned n) {
    double result = 0.0;
    for (unsigned i = 0; i < n; ++i) result += x[i] * y[i];
    return result;
}

NOINLINE u32 bench_increment(u32 value) { return value + 7; }
NOINLINE u64 bench_tail(u64 value) { return bench_mix(value ^ 17U); }

NOINLINE u32 bench_list(const struct bench_node *node) {
    u32 sum = 0;
    while (node) {
        if (node->flags & 1) sum += (u32)node->key;
        node = node->next;
    }
    return sum;
}

NOINLINE u32 bench_count(const unsigned char *bytes, unsigned n, unsigned char sought) {
    u32 result = 0;
    for (unsigned i = 0; i < n; ++i) result += bytes[i] == sought;
    return result;
}

NOINLINE u64 bench_switch(unsigned mode, u64 x, u64 y) {
    switch (mode) {
    case 0: return x + y;
    case 1: return x - y;
    case 2: return x * y;
    case 3: return x ^ y;
    case 4: return x | y;
    case 5: return (x << 7) | (x >> 57);
    case 6: return bench_tail(x);
    default: return y;
    }
}

NOINLINE u32 bench_sparse_switch(int key, u32 value) {
    switch (key) {
    case -17: return value * 3;
    case 0: return value + 4;
    case 37: return value ^ 0x55;
    case 1000: return value - 7;
    case 65537: return value >> 3;
    default: return value;
    }
}

NOINLINE u32 bench_nested(const u32 *values, u32 rows, u32 cols) {
    u32 sum = 0;
    for (u32 y = 0; y < rows; ++y) {
        for (u32 x = 0; x < cols; ++x) {
            u32 v = values[y * cols + x];
            if (v == 0) break;
            if (v & 1) continue;
            sum += v;
        }
    }
    return sum;
}

NOINLINE u32 bench_switch_continue(const u32 *values, u32 n) {
    u32 result = 0;
    for (u32 i = 0; i < n; ++i) {
        switch (values[i] & 3) {
        case 0: continue;
        case 1: result += values[i]; break;
        case 2: result ^= values[i]; break;
        default: return result;
        }
        result += i;
    }
    return result;
}

NOINLINE u32 bench_irreducible(u32 selector, u32 count) {
    u32 result = 0;
    if (selector & 1) goto second;
first:
    result += count;
    if (count-- == 0) return result;
second:
    result ^= count;
    if (count-- != 0) goto first;
    return result;
}

NOINLINE u64 bench_stack(u64 seed) {
    volatile u64 values[8];
    for (u32 i = 0; i < 8; ++i) values[i] = seed ^ ((u64)i << 17);
    u64 result = 0;
    for (u32 i = 0; i < 8; ++i) result += values[7 - i];
    return result;
}

NOINLINE struct bench_pair bench_aggregate(u64 first, u64 second) {
    struct bench_pair result = {first + second, first ^ second};
    return result;
}

NOINLINE u64 bench_aggregate_use(struct bench_pair pair) {
    return pair.first * 17 + pair.second;
}

NOINLINE u32 bench_parse(const unsigned char *text, u32 n, u32 *value) {
    u32 result = 0;
    for (u32 i = 0; i < n; ++i) {
        if (text[i] < '0' || text[i] > '9') return i;
        result = result * 10 + (u32)(text[i] - '0');
    }
    *value = result;
    return n;
}

NOINLINE void bench_copy_overlap(unsigned char *dst, const unsigned char *src, u32 n) {
    /* The driver supplies slices of one object, making pointer order defined. */
    if (dst < src) {
        for (u32 i = 0; i < n; ++i) dst[i] = src[i];
    } else {
        while (n) { --n; dst[n] = src[n]; }
    }
}

NOINLINE u32 bench_recursive(u32 n) {
    if (n < 2) return n;
    return bench_recursive(n - 1) + bench_recursive(n - 2);
}

#ifndef QUALITY_REFERENCE
static volatile u64 input;
static volatile u64 sink;
static volatile double fp_sink;
/* Keep an address-taken target in data without a direct call to the function. */
static u32 (*volatile saved_callback)(u32) = bench_increment;

void entry(void) {
    u64 x = input;
    unsigned char bytes[32];
    u32 values[] = {2, 4, 6, 8, 10, 0, 12, 14};
    double left[] = {1.5, 2.0, 3.0}, right[] = {4.0, 5.0, 6.0};
    struct bench_node node = {0, (int)x, (u32)x};
    struct bench_pair pair = bench_aggregate(x, x + 1);
    u32 parsed = 0;
    sink = bench_fill(bytes, 32, (u32)x);
    sink += bench_callback(saved_callback, (u32)x) + bench_list(&node);
    sink += bench_count(bytes, 32, (unsigned char)x) + bench_switch((u32)x, x, x + 1);
    sink += bench_sparse_switch((int)x, (u32)x) + bench_nested(values, 2, 4);
    sink += bench_switch_continue(values, 8) + bench_irreducible((u32)x, (u32)x & 15);
    sink += bench_stack(x) + bench_aggregate_use(pair) + bench_recursive((u32)x & 7);
    sink += bench_parse((const unsigned char *)"12345", 5, &parsed) + parsed;
    sink += (u64)bench_divide((i64)x) + (u32)bench_compare((int)x, 37);
    bench_copy_overlap(bytes + 1, bytes, 16);
    sink += bytes[7];
    fp_sink = bench_dot(left, right, 3);
}
#endif
