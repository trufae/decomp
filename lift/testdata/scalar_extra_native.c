/* Independent x86-64 CPU oracle for the remaining scalar value operations. */
#include <stdint.h>
#include <inttypes.h>
#include <stdio.h>

static uint64_t random_word(uint64_t *state) {
    *state ^= *state << 13; *state ^= *state >> 7; *state ^= *state << 17;
    return *state;
}
#define RUN(bytes, body, mask) do { \
    uint64_t a=av,b=bv,c=cv,d=dv,after,flags=UINT64_C(0x8d7); \
    __asm__ volatile("pushq %[initial]; popfq; " body "; pushfq; popq %%rsi" \
        : "+a"(a), "+b"(b), "+c"(c), "+d"(d), "=S"(after) \
        : [initial]"m"(flags) : "cc","memory"); \
    printf(bytes " %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIx64 \
        " %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIx64 "\n", \
        av,bv,cv,dv,flags,a,b,c,d,after,(uint64_t)(mask)); \
} while(0)
int main(void) {
    uint64_t state=UINT64_C(0x243f6a8885a308d3);
    const uint64_t control[]={0,1,7,8,15,16,31,32,33,63,64,65,255,256,0x100,0x101,0x800,0x807,0x203f,0x4040,0xffff};
    for(unsigned i=0;i<84;i++) {
        uint64_t av=random_word(&state),bv=random_word(&state),cv=control[i%21],dv=random_word(&state);
        if(i%8==0) bv=0;
        if(i%8==1) bv=UINT64_MAX;
        RUN("9f","lahf",0x8d5);
        RUN("9e","sahf",0x8d5);
        if(__builtin_cpu_supports("bmi")) {
            RUN("c4e270f7c3","bextrl %%ecx,%%ebx,%%eax",0x841);
            RUN("c4e2f0f7c3","bextrq %%rcx,%%rbx,%%rax",0x841);
        }
        if(__builtin_cpu_supports("bmi2")) {
            RUN("c4e270f5c3","bzhil %%ecx,%%ebx,%%eax",0x8c1);
            RUN("c4e2f0f5c3","bzhiq %%rcx,%%rbx,%%rax",0x8c1);
            RUN("c4e263f5c1","pdepl %%ecx,%%ebx,%%eax",0x8d5);
            RUN("c4e2e3f5c1","pdepq %%rcx,%%rbx,%%rax",0x8d5);
            RUN("c4e262f5c1","pextl %%ecx,%%ebx,%%eax",0x8d5);
            RUN("c4e2e2f5c1","pextq %%rcx,%%rbx,%%rax",0x8d5);
        }
        if(__builtin_cpu_supports("sse4.2")) {
            RUN("f20f38f0c3","crc32b %%bl,%%eax",0x8d5);
            RUN("66f20f38f1c3","crc32w %%bx,%%eax",0x8d5);
            RUN("f20f38f1c3","crc32l %%ebx,%%eax",0x8d5);
            RUN("f2480f38f1c3","crc32q %%rbx,%%rax",0x8d5);
            RUN("f2480f38f0c3","crc32b %%bl,%%rax",0x8d5);
        }
    }
    return 0;
}
