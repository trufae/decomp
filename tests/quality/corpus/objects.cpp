/* Freestanding C++ objects without a platform runtime. Hosted containers,
 * allocation and exception cases are supplied separately by tests/upstream. */
typedef unsigned long long u64;
typedef unsigned int u32;
#define NOINLINE __attribute__((noinline))

struct Base {
    u64 bias;
    explicit Base(u64 value) : bias(value) {}
    virtual NOINLINE u64 evaluate(u64 value) const { return value + bias; }
};
struct Multiply : Base {
    u64 factor;
    Multiply(u64 value, u64 scale) : Base(value), factor(scale) {}
    NOINLINE u64 evaluate(u64 value) const override { return value * factor + bias; }
};
struct PackedValues { u32 count; int selected; u64 values[4]; };

template <typename T> NOINLINE T folded(const T *values, u32 n) {
    T result = 0;
    for (u32 i = 0; i < n; ++i) result = result * T(3) + values[i];
    return result;
}

extern "C" {
NOINLINE u64 bench_cpp_virtual(const Base *object, u64 value) {
    return object->evaluate(value);
}
NOINLINE u64 bench_cpp_objects(u64 seed) {
    Base base(seed);
    Multiply scaled(seed ^ 9, 7);
    return bench_cpp_virtual(&base, seed + 1) + bench_cpp_virtual(&scaled, seed + 2);
}
NOINLINE u64 bench_cpp_template(const u64 *values, u32 n) { return folded(values, n); }
NOINLINE u32 bench_cpp_template32(const u32 *values, u32 n) { return folded(values, n); }
NOINLINE u64 bench_cpp_fields(PackedValues *object, u64 value) {
    u32 index = (u32)object->selected & 3;
    u64 previous = object->values[index];
    object->values[index] = value;
    ++object->count;
    return previous;
}
NOINLINE u64 bench_cpp_overloads(u64 value, u32 shift) {
    struct Pair {
        u64 first, second;
        NOINLINE u64 combine(u32 amount) const { return first + (second << (amount & 63)); }
        NOINLINE u64 combine() const { return first ^ second; }
    };
    Pair pair = {value, value + 1};
    return pair.combine(shift) + pair.combine();
}
NOINLINE u64 bench_cpp_lambda(const u64 *values, u32 n, u64 bias) {
    auto add = [bias](u64 value) { return value + bias; };
    u64 result = 0;
    for (u32 i = 0; i < n; ++i) result ^= add(values[i]);
    return result;
}
}

static volatile u64 input;
static volatile u64 sink;
extern "C" void entry(void) {
    u64 value = input;
    u64 values[] = {value, 3, 5, 7};
    u32 small[] = {(u32)value, 3, 5, 7};
    PackedValues object = {0, (int)value, {1, 2, 3, 4}};
    sink = bench_cpp_objects(value) + bench_cpp_template(values, 4);
    sink += bench_cpp_template32(small, 4) + bench_cpp_fields(&object, value);
    sink += bench_cpp_overloads(value, (u32)value) + bench_cpp_lambda(values, 4, value);
}
