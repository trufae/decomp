/* Deterministic CPU oracle for the V scalar lifter tests; x86-64 GCC/Clang. */
#include <stdint.h>
#include <inttypes.h>
#include <stdio.h>

static uint64_t random_word(uint64_t *state) {
    *state ^= *state << 13; *state ^= *state >> 7; *state ^= *state << 17;
    return *state;
}

#define RUN(bytes, body, mask) do { \
    uint64_t a = av, b = bv, c = cv, d = dv, after; \
    uint64_t before = UINT64_C(0x8d7); \
    __asm__ volatile("pushq %[initial]; popfq; " body "; pushfq; popq %%rsi" \
      : "+a"(a), "+b"(b), "+c"(c), "+d"(d), "=S"(after) \
      : [initial] "m"(before) : "cc", "memory"); \
    printf(bytes " %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIx64 \
      " %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIx64 "\n", \
      av, bv, cv, dv, before, a, b, c, d, after, (uint64_t)(mask)); \
} while (0)

int main(void) {
    uint64_t state = UINT64_C(0x243f6a8885a308d3);
    const uint64_t counts[] = {0,1,2,7,8,9,10,15,16,17,31,32,33,63,64,65};
    for (unsigned i = 0; i < 48; ++i) {
        uint64_t av = random_word(&state), bv = random_word(&state);
        uint64_t cv = counts[i % 16], dv = random_word(&state);
        if (i % 4 == 0) av = bv;
        const uint64_t sm = (cv & 63) == 0 ? 0x8d5 : (cv & 63) == 1 ? 0x8c5 : 0xc5;
        const uint64_t rm = (cv & 63) <= 1 ? 0x8d5 : 0xd5;
        RUN("480fc1d8", "xaddq %%rbx, %%rax", 0x8d5);
        RUN("480fb1cb", "cmpxchgq %%rcx, %%rbx", 0x8d5);
        RUN("0fb1ca", "cmpxchgl %%ecx, %%edx", 0x8d5);
        RUN("0fb0cc", "cmpxchgb %%cl, %%ah", 0x8d5);
        RUN("0fc0c4", "xaddb %%al, %%ah", 0x8d5);
        RUN("48d3d0", "rclq %%cl, %%rax", rm);
        RUN("48d3d8", "rcrq %%cl, %%rax", rm);
        RUN("d2d0", "rclb %%cl, %%al", (cv & 31) <= 1 ? 0x8d5 : 0xd5);
        RUN("d2d8", "rcrb %%cl, %%al", (cv & 31) <= 1 ? 0x8d5 : 0xd5);
        RUN("480fa5d0", "shldq %%cl, %%rdx, %%rax", sm);
        RUN("480fadd0", "shrdq %%cl, %%rdx, %%rax", sm);
        if (__builtin_cpu_supports("adx")) {
            RUN("66480f38f6c3", "adcxq %%rbx, %%rax", 0x8d5);
            RUN("f3480f38f6c3", "adoxq %%rbx, %%rax", 0x8d5);
        }
        if (__builtin_cpu_supports("bmi")) {
            RUN("c4e2e0f2c1", "andnq %%rcx, %%rbx, %%rax", 0x8c1);
            RUN("c4e2f8f3db", "blsiq %%rbx, %%rax", 0x8c1);
            RUN("c4e2f8f3d3", "blsmskq %%rbx, %%rax", 0x8c1);
            RUN("c4e2f8f3cb", "blsrq %%rbx, %%rax", 0x8c1);
        }
        if (__builtin_cpu_supports("bmi2")) {
            RUN("c4e2f3f6c3", "mulxq %%rbx, %%rcx, %%rax", 0x8d5);
            RUN("c4e2f1f7c3", "shlxq %%rcx, %%rbx, %%rax", 0x8d5);
            RUN("c4e2f3f7c3", "shrxq %%rcx, %%rbx, %%rax", 0x8d5);
            RUN("c4e2f2f7c3", "sarxq %%rcx, %%rbx, %%rax", 0x8d5);
            RUN("c4e3fbf0c30d", "rorxq $13, %%rbx, %%rax", 0x8d5);
        }
        cv = (cv + 1) * 0x100000001ULL;
        dv %= cv; /* Unsigned quotient always fits. */
        RUN("48f7f1", "divq %%rcx", 0);
        dv = (int64_t)av < 0 ? UINT64_MAX : 0;
        RUN("48f7f9", "idivq %%rcx", 0);
    }
    return 0;
}
