/* Native oracle for pure byte-shuffle and carry-less multiplication intrinsics. */
#include <stdint.h>
#include <inttypes.h>
#include <stdio.h>
static uint64_t word(uint64_t *s) { *s^=*s<<13;*s^=*s>>7;*s^=*s<<17;return *s; }
#define RUN(code,body) do { \
    uint64_t result[4],flags,initial=UINT64_C(0x8d7); \
    __asm__ volatile("vmovdqu %[a],%%ymm0; vmovdqu %[b],%%ymm1; vmovdqu %[c],%%ymm2; pushq %[flags]; popfq; " body "; pushfq; popq %[after]; vmovdqu %%ymm0,%[result]; vzeroupper" \
        : [result]"=m"(result),[after]"=&r"(flags) : [a]"m"(a),[b]"m"(b),[c]"m"(c),[flags]"m"(initial) : "xmm0","xmm1","xmm2","cc","memory"); \
    fputs(code,stdout);for(unsigned j=0;j<4;j++) printf(" %" PRIx64,a[j]);for(unsigned j=0;j<4;j++) printf(" %" PRIx64,b[j]);for(unsigned j=0;j<4;j++) printf(" %" PRIx64,c[j]);for(unsigned j=0;j<4;j++) printf(" %" PRIx64,result[j]);printf(" %" PRIx64 "\n",flags); \
} while(0)
int main(void) {
    if(!__builtin_cpu_supports("avx2")) return 0;
    uint64_t seed=UINT64_C(0xd1342543de82ef95);
    for(unsigned i=0;i<64;i++) {
        uint64_t a[4],b[4],c[4];
        for(unsigned j=0;j<4;j++) { a[j]=word(&seed);b[j]=word(&seed);c[j]=word(&seed); }
        RUN("660f3800c1","pshufb %%xmm1,%%xmm0");
        RUN("c4e27100c2","vpshufb %%xmm2,%%xmm1,%%xmm0");
        RUN("c4e27500c2","vpshufb %%ymm2,%%ymm1,%%ymm0");
        if(__builtin_cpu_supports("pclmul")) {
            RUN("660f3a44c100","pclmulqdq $0,%%xmm1,%%xmm0");
            RUN("660f3a44c101","pclmulqdq $1,%%xmm1,%%xmm0");
            RUN("660f3a44c110","pclmulqdq $16,%%xmm1,%%xmm0");
            RUN("660f3a44c111","pclmulqdq $17,%%xmm1,%%xmm0");
            RUN("c4e37144c200","vpclmulqdq $0,%%xmm2,%%xmm1,%%xmm0");
            RUN("c4e37144c201","vpclmulqdq $1,%%xmm2,%%xmm1,%%xmm0");
            RUN("c4e37144c210","vpclmulqdq $16,%%xmm2,%%xmm1,%%xmm0");
            RUN("c4e37144c2ff","vpclmulqdq $255,%%xmm2,%%xmm1,%%xmm0");
        }
    }
    return 0;
}
