/* Native CPU oracle for sem_str.rs, including 32-bit zero-count corner cases. */
#define _GNU_SOURCE
#include <stdint.h>
#include <inttypes.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>

static void dump_bytes(const uint8_t *p) { for (unsigned i=0;i<128;i++) printf("%02x",p[i]); }
#define RUN(hex, body, narrow) do { \
    uint8_t original[128]; \
    for(unsigned j=0;j<64;j++) arena[j]=(uint8_t)(j*17+scenario*29+7); \
    memcpy(arena+64,arena,64); arena[64+24]^=0x40; \
    memcpy(original,arena,128); \
    uint64_t offset=direction?56:0; \
    uint64_t s=(uintptr_t)(arena+offset),d=(uintptr_t)(arena+64+offset); \
    uint64_t c=counts[scenario],a=0; memcpy(&a,arena+64+offset,8); \
    if(scenario&1) a^=0x80; \
    if(narrow) { s|=UINT64_C(0xaabbccdd00000000); d|=UINT64_C(0x1122334400000000); c|=UINT64_C(0x778899aa00000000); } \
    uint64_t olda=a,oldc=c,olds=s,oldd=d,flags=UINT64_C(0x8d7)|(direction?0x400:0),after; \
    __asm__ volatile("pushq %[initial]; popfq; " body "; pushfq; popq %[after]; cld" \
        : "+a"(a),"+c"(c),"+S"(s),"+D"(d),[after]"=&r"(after) \
        : [initial]"r"(flags) : "cc","memory"); \
    printf(hex " %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIx64 \
        " %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIxPTR " ", \
        olda,oldc,olds,oldd,flags,a,c,s,d,after,(uintptr_t)arena); \
    dump_bytes(original); putchar(' '); dump_bytes(arena); putchar('\n'); \
} while(0)
int main(void) {
    uint8_t *arena=mmap(0,4096,PROT_READ|PROT_WRITE,MAP_PRIVATE|MAP_ANONYMOUS|MAP_32BIT,-1,0);
    if(arena==MAP_FAILED) return 2;
    const uint64_t counts[]={0,1,3,7};
    for(unsigned direction=0;direction<2;direction++) for(unsigned scenario=0;scenario<4;scenario++) {
        RUN("a4","movsb",0);
        RUN("66a5","movsw",0);
        RUN("a5","movsl",0);
        RUN("48a5","movsq",0);
        RUN("aa","stosb",0);
        RUN("66ab","stosw",0);
        RUN("ab","stosl",0);
        RUN("48ab","stosq",0);
        RUN("ac","lodsb",0);
        RUN("66ad","lodsw",0);
        RUN("ad","lodsl",0);
        RUN("48ad","lodsq",0);
        RUN("ae","scasb",0);
        RUN("66af","scasw",0);
        RUN("af","scasl",0);
        RUN("48af","scasq",0);
        RUN("a6","cmpsb",0);
        RUN("66a7","cmpsw",0);
        RUN("a7","cmpsl",0);
        RUN("48a7","cmpsq",0);
        RUN("f3a4","rep movsb",0);
        RUN("f366a5","rep movsw",0);
        RUN("f3a5","rep movsl",0);
        RUN("f348a5","rep movsq",0);
        RUN("f3aa","rep stosb",0);
        RUN("f366ab","rep stosw",0);
        RUN("f3ab","rep stosl",0);
        RUN("f348ab","rep stosq",0);
        RUN("f3ac","rep lodsb",0);
        RUN("f366ad","rep lodsw",0);
        RUN("f3ad","rep lodsl",0);
        RUN("f348ad","rep lodsq",0);
        RUN("f3ae","rep scasb",0);
        RUN("f366af","rep scasw",0);
        RUN("f3af","rep scasl",0);
        RUN("f348af","rep scasq",0);
        RUN("f3a6","rep cmpsb",0);
        RUN("f366a7","rep cmpsw",0);
        RUN("f3a7","rep cmpsl",0);
        RUN("f348a7","rep cmpsq",0);
        RUN("f2a4","repne movsb",0);
        RUN("f266a5","repne movsw",0);
        RUN("f2a5","repne movsl",0);
        RUN("f248a5","repne movsq",0);
        RUN("f2aa","repne stosb",0);
        RUN("f266ab","repne stosw",0);
        RUN("f2ab","repne stosl",0);
        RUN("f248ab","repne stosq",0);
        RUN("f2ac","repne lodsb",0);
        RUN("f266ad","repne lodsw",0);
        RUN("f2ad","repne lodsl",0);
        RUN("f248ad","repne lodsq",0);
        RUN("f2ae","repne scasb",0);
        RUN("f266af","repne scasw",0);
        RUN("f2af","repne scasl",0);
        RUN("f248af","repne scasq",0);
        RUN("f2a6","repne cmpsb",0);
        RUN("f266a7","repne cmpsw",0);
        RUN("f2a7","repne cmpsl",0);
        RUN("f248a7","repne cmpsq",0);
        RUN("67a4",".byte 0x67; movsb",1);
        RUN("6766a5",".byte 0x67; movsw",1);
        RUN("67a5",".byte 0x67; movsl",1);
        RUN("6748a5",".byte 0x67; movsq",1);
        RUN("67aa",".byte 0x67; stosb",1);
        RUN("6766ab",".byte 0x67; stosw",1);
        RUN("67ab",".byte 0x67; stosl",1);
        RUN("6748ab",".byte 0x67; stosq",1);
        RUN("67ac",".byte 0x67; lodsb",1);
        RUN("6766ad",".byte 0x67; lodsw",1);
        RUN("67ad",".byte 0x67; lodsl",1);
        RUN("6748ad",".byte 0x67; lodsq",1);
        RUN("67ae",".byte 0x67; scasb",1);
        RUN("6766af",".byte 0x67; scasw",1);
        RUN("67af",".byte 0x67; scasl",1);
        RUN("6748af",".byte 0x67; scasq",1);
        RUN("67a6",".byte 0x67; cmpsb",1);
        RUN("6766a7",".byte 0x67; cmpsw",1);
        RUN("67a7",".byte 0x67; cmpsl",1);
        RUN("6748a7",".byte 0x67; cmpsq",1);
        RUN("67f3a4",".byte 0x67; rep movsb",1);
        RUN("67f366a5",".byte 0x67; rep movsw",1);
        RUN("67f3a5",".byte 0x67; rep movsl",1);
        RUN("67f348a5",".byte 0x67; rep movsq",1);
        RUN("67f3aa",".byte 0x67; rep stosb",1);
        RUN("67f366ab",".byte 0x67; rep stosw",1);
        RUN("67f3ab",".byte 0x67; rep stosl",1);
        RUN("67f348ab",".byte 0x67; rep stosq",1);
        RUN("67f3ac",".byte 0x67; rep lodsb",1);
        RUN("67f366ad",".byte 0x67; rep lodsw",1);
        RUN("67f3ad",".byte 0x67; rep lodsl",1);
        RUN("67f348ad",".byte 0x67; rep lodsq",1);
        RUN("67f3ae",".byte 0x67; rep scasb",1);
        RUN("67f366af",".byte 0x67; rep scasw",1);
        RUN("67f3af",".byte 0x67; rep scasl",1);
        RUN("67f348af",".byte 0x67; rep scasq",1);
        RUN("67f3a6",".byte 0x67; rep cmpsb",1);
        RUN("67f366a7",".byte 0x67; rep cmpsw",1);
        RUN("67f3a7",".byte 0x67; rep cmpsl",1);
        RUN("67f348a7",".byte 0x67; rep cmpsq",1);
        RUN("67f2a4",".byte 0x67; repne movsb",1);
        RUN("67f266a5",".byte 0x67; repne movsw",1);
        RUN("67f2a5",".byte 0x67; repne movsl",1);
        RUN("67f248a5",".byte 0x67; repne movsq",1);
        RUN("67f2aa",".byte 0x67; repne stosb",1);
        RUN("67f266ab",".byte 0x67; repne stosw",1);
        RUN("67f2ab",".byte 0x67; repne stosl",1);
        RUN("67f248ab",".byte 0x67; repne stosq",1);
        RUN("67f2ac",".byte 0x67; repne lodsb",1);
        RUN("67f266ad",".byte 0x67; repne lodsw",1);
        RUN("67f2ad",".byte 0x67; repne lodsl",1);
        RUN("67f248ad",".byte 0x67; repne lodsq",1);
        RUN("67f2ae",".byte 0x67; repne scasb",1);
        RUN("67f266af",".byte 0x67; repne scasw",1);
        RUN("67f2af",".byte 0x67; repne scasl",1);
        RUN("67f248af",".byte 0x67; repne scasq",1);
        RUN("67f2a6",".byte 0x67; repne cmpsb",1);
        RUN("67f266a7",".byte 0x67; repne cmpsw",1);
        RUN("67f2a7",".byte 0x67; repne cmpsl",1);
        RUN("67f248a7",".byte 0x67; repne cmpsq",1);
    }
    munmap(arena,4096);
    return 0;
}
