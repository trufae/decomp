/* Native memory oracle: CMPXCHG8B/16B, MOVBE, XLAT and nested ENTER. */
#define _GNU_SOURCE
#include <stdint.h>
#include <inttypes.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <cpuid.h>

typedef struct { uint64_t a,b,c,d,s,bp,sp,f; } State;
static void bytes(const uint8_t *p) { for(unsigned i=0;i<512;i++) printf("%02x",p[i]); }
static void state(State s) { printf(" %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIx64,s.a,s.b,s.c,s.d,s.s,s.bp,s.sp,s.f); }
static void print(const char *code, State before,State after,uint8_t *arena,uint8_t *original) {
    fputs(code,stdout);state(before);state(after);printf(" %" PRIxPTR " ",(uintptr_t)arena);bytes(original);putchar(' ');bytes(arena);putchar('\n');
}
#define MEMORY(code,body) do { \
    uint8_t original[512];memcpy(original,arena,512);State after=before; \
    __asm__ volatile("pushq %[flags]; popfq; " body "; pushfq; popq %%rdi" \
        : "+a"(after.a),"+b"(after.b),"+c"(after.c),"+d"(after.d),"+S"(after.s),"=D"(after.f) \
        : [flags]"m"(before.f) : "cc","memory"); \
    print(code,before,after,arena,original); \
} while(0)
#define ENTER(code,size,level) do { \
    uint8_t original[512];memcpy(original,arena,512);State after=before; \
    uint64_t sp=before.sp,bp=before.bp,flags; \
    __asm__ volatile("pushq %[flags]; popfq; movq %%rsp,%%r10; movq %%rbp,%%r11; movq %[sp],%%rsp; movq %[bp],%%rbp; enter $" #size ",$" #level "; movq %%rsp,%[sp]; movq %%rbp,%[bp]; movq %%r11,%%rbp; movq %%r10,%%rsp; pushfq; popq %[after]" \
        : [sp]"+a"(sp),[bp]"+d"(bp),[after]"=&c"(flags) : [flags]"m"(before.f) : "r10","r11","cc","memory"); \
    after.sp=sp;after.bp=bp;after.f=flags;print(code,before,after,arena,original); \
} while(0)
int main(void) {
    uint8_t *arena=mmap(0,4096,PROT_READ|PROT_WRITE,MAP_PRIVATE|MAP_ANONYMOUS|MAP_32BIT,-1,0);
    if(arena==MAP_FAILED) return 2;
    unsigned cpu_a,cpu_b,cpu_c,cpu_d;
    int wide_compare=__get_cpuid(1,&cpu_a,&cpu_b,&cpu_c,&cpu_d) && (cpu_c&bit_CMPXCHG16B);
    for(unsigned i=0;i<12;i++) {
        for(unsigned j=0;j<512;j++) arena[j]=(uint8_t)(j*17+i*29);
        State before={UINT64_C(0xaabbccdd12345678),UINT64_C(0xfeed123487658712),UINT64_C(0xbbaaddccaabbccdd),UINT64_C(0x1122334455667788),(uintptr_t)(arena+64),(uintptr_t)(arena+256),(uintptr_t)(arena+384),UINT64_C(0x8d7)};
        uint32_t low,high;memcpy(&low,arena+64,4);memcpy(&high,arena+68,4);
        if(i%2==0) { before.a=(before.a&UINT64_C(0xffffffff00000000))|low;before.d=(before.d&UINT64_C(0xffffffff00000000))|high; }
        MEMORY("0fc70e","cmpxchg8b (%%rsi)");
        MEMORY("f00fc70e","lock cmpxchg8b (%%rsi)");
        if(wide_compare) {
            if(i%2==0) { memcpy(&before.a,arena+64,8);memcpy(&before.d,arena+72,8); }
            MEMORY("480fc70e","cmpxchg16b (%%rsi)");
            MEMORY("f0480fc70e","lock cmpxchg16b (%%rsi)");
        }
        if(__builtin_cpu_supports("movbe")) {
            MEMORY("660f38f006","movbew (%%rsi),%%ax");
            MEMORY("0f38f006","movbel (%%rsi),%%eax");
            MEMORY("480f38f006","movbeq (%%rsi),%%rax");
            MEMORY("660f38f106","movbew %%ax,(%%rsi)");
            MEMORY("0f38f106","movbel %%eax,(%%rsi)");
            MEMORY("480f38f106","movbeq %%rax,(%%rsi)");
        }
        before.a=UINT64_C(0x1122334455667700)|(i*19);before.b=(uintptr_t)arena;
        MEMORY("d7","xlatb");
        before.b|=UINT64_C(0xaabbccdd00000000);
        MEMORY("67d7",".byte 0x67; xlatb");
        ENTER("c8000000",0,0);
        ENTER("c8100001",16,1);
        ENTER("c81f0002",31,2);
        ENTER("c8600003",96,3);
        ENTER("c810001f",16,31);
        ENTER("c8100021",16,33);
        ENTER("c81000ff",16,255);
    }
    munmap(arena,4096);return 0;
}
