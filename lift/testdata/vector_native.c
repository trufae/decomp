/* Native SSE/AVX oracle; generated instruction encodings were verified by GNU as. */
#include <stdint.h>
#include <inttypes.h>
#include <stdio.h>
#include <string.h>
static uint64_t random_word(uint64_t *s) { *s^=*s<<13; *s^=*s>>7; *s^=*s<<17; return *s; }
static uint64_t pair(float a,float b) { union {float f[2];uint64_t u;} x={{a,b}};return x.u; }
static uint64_t dbl(double a) { union {double f;uint64_t u;} x={a};return x.u; }
#define RUN(bytes,body) do { \
 uint64_t a[4],b[4],c[4],out[4],flags; \
 memcpy(a,av,sizeof(a));memcpy(b,bv,sizeof(b));memcpy(c,cv,sizeof(c)); \
 uint64_t pointer=(uintptr_t)b, before=0x8d7; \
 __asm__ volatile("vmovdqu %[a],%%ymm0; vmovdqu %[b],%%ymm1; vmovdqu %[c],%%ymm2; pushq %[init]; popfq; " body \
 "; pushfq; popq %%rsi; vmovdqu %%ymm0,%[out]; vzeroupper" \
 : [out]"=m"(out),[b]"+m"(b),"+a"(pointer),"=S"(flags) \
 : [a]"m"(a),[c]"m"(c),[init]"m"(before) : "xmm0","xmm1","xmm2","cc","memory"); \
 printf(bytes);for(int k=0;k<4;k++)printf(" %" PRIx64,av[k]); \
 for(int k=0;k<4;k++)printf(" %" PRIx64,bv[k]);for(int k=0;k<4;k++)printf(" %" PRIx64,cv[k]); \
 for(int k=0;k<4;k++)printf(" %" PRIx64,out[k]);for(int k=0;k<4;k++)printf(" %" PRIx64,b[k]); \
 printf(" %" PRIxPTR " %" PRIx64 " %" PRIx64 "\n",(uintptr_t)b,pointer,flags); \
} while(0)
int main(void) {
 if (!__builtin_cpu_supports("avx2")) return 0;
 uint64_t state=0x9e3779b97f4a7c15ULL;
 for(unsigned i=0;i<12;i++) {
 uint64_t av[4],bv[4],cv[4];
 for(int k=0;k<4;k++){av[k]=random_word(&state);bv[k]=random_word(&state);cv[k]=random_word(&state);}
 RUN("0f10c1",".byte 0x0f,0x10,0xc1"); /* movups xmm0, xmm1 */
 RUN("0f28c1",".byte 0x0f,0x28,0xc1"); /* movaps xmm0, xmm1 */
 RUN("660f10c1",".byte 0x66,0x0f,0x10,0xc1"); /* movupd xmm0, xmm1 */
 RUN("f30f6fc1",".byte 0xf3,0x0f,0x6f,0xc1"); /* movdqu xmm0, xmm1 */
 RUN("660f6ec0",".byte 0x66,0x0f,0x6e,0xc0"); /* movd xmm0, eax */
 RUN("66480f6ec0",".byte 0x66,0x48,0x0f,0x6e,0xc0"); /* movq xmm0, rax */
 RUN("66480f7ec0",".byte 0x66,0x48,0x0f,0x7e,0xc0"); /* movq rax, xmm0 */
 RUN("f30f7ec1",".byte 0xf3,0x0f,0x7e,0xc1"); /* movq xmm0, xmm1 */
 RUN("f30f10c1",".byte 0xf3,0x0f,0x10,0xc1"); /* movss xmm0, xmm1 */
 RUN("f20f10c1",".byte 0xf2,0x0f,0x10,0xc1"); /* movsd xmm0, xmm1 */
 RUN("f30f1000",".byte 0xf3,0x0f,0x10,0x00"); /* movss xmm0, DWORD PTR [rax] */
 RUN("f20f1000",".byte 0xf2,0x0f,0x10,0x00"); /* movsd xmm0, QWORD PTR [rax] */
 RUN("f30f6f00",".byte 0xf3,0x0f,0x6f,0x00"); /* movdqu xmm0, XMMWORD PTR [rax] */
 RUN("f30f7f00",".byte 0xf3,0x0f,0x7f,0x00"); /* movdqu XMMWORD PTR [rax], xmm0 */
 RUN("f30f1100",".byte 0xf3,0x0f,0x11,0x00"); /* movss DWORD PTR [rax], xmm0 */
 RUN("660fefc1",".byte 0x66,0x0f,0xef,0xc1"); /* pxor xmm0, xmm1 */
 RUN("660fdbc1",".byte 0x66,0x0f,0xdb,0xc1"); /* pand xmm0, xmm1 */
 RUN("660fdfc1",".byte 0x66,0x0f,0xdf,0xc1"); /* pandn xmm0, xmm1 */
 RUN("660febc1",".byte 0x66,0x0f,0xeb,0xc1"); /* por xmm0, xmm1 */
 RUN("660ffcc1",".byte 0x66,0x0f,0xfc,0xc1"); /* paddb xmm0, xmm1 */
 RUN("660ffdc1",".byte 0x66,0x0f,0xfd,0xc1"); /* paddw xmm0, xmm1 */
 RUN("660ffec1",".byte 0x66,0x0f,0xfe,0xc1"); /* paddd xmm0, xmm1 */
 RUN("660fd4c1",".byte 0x66,0x0f,0xd4,0xc1"); /* paddq xmm0, xmm1 */
 RUN("660ff8c1",".byte 0x66,0x0f,0xf8,0xc1"); /* psubb xmm0, xmm1 */
 RUN("660ff9c1",".byte 0x66,0x0f,0xf9,0xc1"); /* psubw xmm0, xmm1 */
 RUN("660ffac1",".byte 0x66,0x0f,0xfa,0xc1"); /* psubd xmm0, xmm1 */
 RUN("660ffbc1",".byte 0x66,0x0f,0xfb,0xc1"); /* psubq xmm0, xmm1 */
 RUN("660fd5c1",".byte 0x66,0x0f,0xd5,0xc1"); /* pmullw xmm0, xmm1 */
 RUN("660f74c1",".byte 0x66,0x0f,0x74,0xc1"); /* pcmpeqb xmm0, xmm1 */
 RUN("660f65c1",".byte 0x66,0x0f,0x65,0xc1"); /* pcmpgtw xmm0, xmm1 */
 RUN("660fdac1",".byte 0x66,0x0f,0xda,0xc1"); /* pminub xmm0, xmm1 */
 RUN("660feec1",".byte 0x66,0x0f,0xee,0xc1"); /* pmaxsw xmm0, xmm1 */
 RUN("660fe0c1",".byte 0x66,0x0f,0xe0,0xc1"); /* pavgb xmm0, xmm1 */
 RUN("660fe3c1",".byte 0x66,0x0f,0xe3,0xc1"); /* pavgw xmm0, xmm1 */
 RUN("660f70c11b",".byte 0x66,0x0f,0x70,0xc1,0x1b"); /* pshufd xmm0, xmm1, 27 */
 RUN("f20f70c11b",".byte 0xf2,0x0f,0x70,0xc1,0x1b"); /* pshuflw xmm0, xmm1, 27 */
 RUN("f30f70c11b",".byte 0xf3,0x0f,0x70,0xc1,0x1b"); /* pshufhw xmm0, xmm1, 27 */
 RUN("660f60c1",".byte 0x66,0x0f,0x60,0xc1"); /* punpcklbw xmm0, xmm1 */
 RUN("660f69c1",".byte 0x66,0x0f,0x69,0xc1"); /* punpckhwd xmm0, xmm1 */
 RUN("660f6dc1",".byte 0x66,0x0f,0x6d,0xc1"); /* punpckhqdq xmm0, xmm1 */
 RUN("c5fe6fc1",".byte 0xc5,0xfe,0x6f,0xc1"); /* vmovdqu ymm0, ymm1 */
 RUN("c5f210c2",".byte 0xc5,0xf2,0x10,0xc2"); /* vmovss xmm0, xmm1, xmm2 */
 RUN("c5f310c2",".byte 0xc5,0xf3,0x10,0xc2"); /* vmovsd xmm0, xmm1, xmm2 */
 RUN("c5f1efc2",".byte 0xc5,0xf1,0xef,0xc2"); /* vpxor xmm0, xmm1, xmm2 */
 RUN("c5f5efc2",".byte 0xc5,0xf5,0xef,0xc2"); /* vpxor ymm0, ymm1, ymm2 */
 RUN("c5f5fcc2",".byte 0xc5,0xf5,0xfc,0xc2"); /* vpaddb ymm0, ymm1, ymm2 */
 RUN("c5f575c2",".byte 0xc5,0xf5,0x75,0xc2"); /* vpcmpeqw ymm0, ymm1, ymm2 */
 RUN("c5fd70c11b",".byte 0xc5,0xfd,0x70,0xc1,0x1b"); /* vpshufd ymm0, ymm1, 27 */
 RUN("c5f569c2",".byte 0xc5,0xf5,0x69,0xc2"); /* vpunpckhwd ymm0, ymm1, ymm2 */
 RUN("0f5bc1",".byte 0x0f,0x5b,0xc1"); /* cvtdq2ps xmm0, xmm1 */
 RUN("c5fc5bc1",".byte 0xc5,0xfc,0x5b,0xc1"); /* vcvtdq2ps ymm0, ymm1 */
 RUN("f30fe6c1",".byte 0xf3,0x0f,0xe6,0xc1"); /* cvtdq2pd xmm0, xmm1 */
 RUN("c5fee6c1",".byte 0xc5,0xfe,0xe6,0xc1"); /* vcvtdq2pd ymm0, xmm1 */
 RUN("f30f2ac0",".byte 0xf3,0x0f,0x2a,0xc0"); /* cvtsi2ss xmm0, eax */
 RUN("f3480f2ac0",".byte 0xf3,0x48,0x0f,0x2a,0xc0"); /* cvtsi2ss xmm0, rax */
 RUN("f20f2ac0",".byte 0xf2,0x0f,0x2a,0xc0"); /* cvtsi2sd xmm0, eax */
 RUN("f2480f2ac0",".byte 0xf2,0x48,0x0f,0x2a,0xc0"); /* cvtsi2sd xmm0, rax */
 RUN("c4e1f22ac0",".byte 0xc4,0xe1,0xf2,0x2a,0xc0"); /* vcvtsi2ss xmm0, xmm1, rax */
 RUN("c4e1f32ac0",".byte 0xc4,0xe1,0xf3,0x2a,0xc0"); /* vcvtsi2sd xmm0, xmm1, rax */
 for(int k=0;k<4;k++){av[k]=pair((i+1)*(k+1)*0.25f,(i+1)*(k+1)*-0.5f);bv[k]=pair((i+1)*(k+2)*0.5f,(i+1)*(k+2)*0.75f);cv[k]=pair((i+1)*(k+3)*-0.125f,(i+1)*(k+3)*0.25f);}
 RUN("f30f58c1",".byte 0xf3,0x0f,0x58,0xc1"); /* addss xmm0, xmm1 */
 RUN("f30f5cc1",".byte 0xf3,0x0f,0x5c,0xc1"); /* subss xmm0, xmm1 */
 RUN("f30f59c1",".byte 0xf3,0x0f,0x59,0xc1"); /* mulss xmm0, xmm1 */
 RUN("f30f5ec1",".byte 0xf3,0x0f,0x5e,0xc1"); /* divss xmm0, xmm1 */
 RUN("f30f51c1",".byte 0xf3,0x0f,0x51,0xc1"); /* sqrtss xmm0, xmm1 */
 RUN("f30f5dc1",".byte 0xf3,0x0f,0x5d,0xc1"); /* minss xmm0, xmm1 */
 RUN("f30f5fc1",".byte 0xf3,0x0f,0x5f,0xc1"); /* maxss xmm0, xmm1 */
 RUN("0f58c1",".byte 0x0f,0x58,0xc1"); /* addps xmm0, xmm1 */
 RUN("0f5cc1",".byte 0x0f,0x5c,0xc1"); /* subps xmm0, xmm1 */
 RUN("0f59c1",".byte 0x0f,0x59,0xc1"); /* mulps xmm0, xmm1 */
 RUN("0f5ec1",".byte 0x0f,0x5e,0xc1"); /* divps xmm0, xmm1 */
 RUN("0f51c1",".byte 0x0f,0x51,0xc1"); /* sqrtps xmm0, xmm1 */
 RUN("0f5dc1",".byte 0x0f,0x5d,0xc1"); /* minps xmm0, xmm1 */
 RUN("0f5fc1",".byte 0x0f,0x5f,0xc1"); /* maxps xmm0, xmm1 */
 RUN("0f2ec1",".byte 0x0f,0x2e,0xc1"); /* ucomiss xmm0, xmm1 */
 RUN("0f2fc1",".byte 0x0f,0x2f,0xc1"); /* comiss xmm0, xmm1 */
 RUN("0f15c1",".byte 0x0f,0x15,0xc1"); /* unpckhps xmm0, xmm1 */
 RUN("c5f258c2",".byte 0xc5,0xf2,0x58,0xc2"); /* vaddss xmm0, xmm1, xmm2 */
 RUN("c5f251c2",".byte 0xc5,0xf2,0x51,0xc2"); /* vsqrtss xmm0, xmm1, xmm2 */
 RUN("c5f458c2",".byte 0xc5,0xf4,0x58,0xc2"); /* vaddps ymm0, ymm1, ymm2 */
 RUN("c5f45dc2",".byte 0xc5,0xf4,0x5d,0xc2"); /* vminps ymm0, ymm1, ymm2 */
 RUN("c5fc51c1",".byte 0xc5,0xfc,0x51,0xc1"); /* vsqrtps ymm0, ymm1 */
 RUN("f30f5ac1",".byte 0xf3,0x0f,0x5a,0xc1"); /* cvtss2sd xmm0, xmm1 */
 RUN("c5f25ac2",".byte 0xc5,0xf2,0x5a,0xc2"); /* vcvtss2sd xmm0, xmm1, xmm2 */
 RUN("f3480f2dc1",".byte 0xf3,0x48,0x0f,0x2d,0xc1"); /* cvtss2si rax, xmm1 */
 RUN("f30f2cc1",".byte 0xf3,0x0f,0x2c,0xc1"); /* cvttss2si eax, xmm1 */
 RUN("f3480f2cc1",".byte 0xf3,0x48,0x0f,0x2c,0xc1"); /* cvttss2si rax, xmm1 */
 RUN("f30f2dc1",".byte 0xf3,0x0f,0x2d,0xc1"); /* cvtss2si eax, xmm1 */
 RUN("660f5bc1",".byte 0x66,0x0f,0x5b,0xc1"); /* cvtps2dq xmm0, xmm1 */
 RUN("f30f5bc1",".byte 0xf3,0x0f,0x5b,0xc1"); /* cvttps2dq xmm0, xmm1 */
 RUN("0f5ac1",".byte 0x0f,0x5a,0xc1"); /* cvtps2pd xmm0, xmm1 */
 RUN("c5fc5ac1",".byte 0xc5,0xfc,0x5a,0xc1"); /* vcvtps2pd ymm0, xmm1 */
 RUN("c5fe5bc1",".byte 0xc5,0xfe,0x5b,0xc1"); /* vcvttps2dq ymm0, ymm1 */
 RUN("c5fd5bc1",".byte 0xc5,0xfd,0x5b,0xc1"); /* vcvtps2dq ymm0, ymm1 */
 for(int k=0;k<4;k++){av[k]=dbl((i+1)*(k+1)*0.25);bv[k]=dbl((i+1)*(k+2)*0.5);cv[k]=dbl((i+1)*(k+3)*0.125);}
 RUN("f20f58c1",".byte 0xf2,0x0f,0x58,0xc1"); /* addsd xmm0, xmm1 */
 RUN("f20f5cc1",".byte 0xf2,0x0f,0x5c,0xc1"); /* subsd xmm0, xmm1 */
 RUN("f20f59c1",".byte 0xf2,0x0f,0x59,0xc1"); /* mulsd xmm0, xmm1 */
 RUN("f20f5ec1",".byte 0xf2,0x0f,0x5e,0xc1"); /* divsd xmm0, xmm1 */
 RUN("f20f51c1",".byte 0xf2,0x0f,0x51,0xc1"); /* sqrtsd xmm0, xmm1 */
 RUN("f20f5dc1",".byte 0xf2,0x0f,0x5d,0xc1"); /* minsd xmm0, xmm1 */
 RUN("f20f5fc1",".byte 0xf2,0x0f,0x5f,0xc1"); /* maxsd xmm0, xmm1 */
 RUN("660f58c1",".byte 0x66,0x0f,0x58,0xc1"); /* addpd xmm0, xmm1 */
 RUN("660f5cc1",".byte 0x66,0x0f,0x5c,0xc1"); /* subpd xmm0, xmm1 */
 RUN("660f59c1",".byte 0x66,0x0f,0x59,0xc1"); /* mulpd xmm0, xmm1 */
 RUN("660f5ec1",".byte 0x66,0x0f,0x5e,0xc1"); /* divpd xmm0, xmm1 */
 RUN("660f51c1",".byte 0x66,0x0f,0x51,0xc1"); /* sqrtpd xmm0, xmm1 */
 RUN("660f5dc1",".byte 0x66,0x0f,0x5d,0xc1"); /* minpd xmm0, xmm1 */
 RUN("660f5fc1",".byte 0x66,0x0f,0x5f,0xc1"); /* maxpd xmm0, xmm1 */
 RUN("660f2ec1",".byte 0x66,0x0f,0x2e,0xc1"); /* ucomisd xmm0, xmm1 */
 RUN("660f2fc1",".byte 0x66,0x0f,0x2f,0xc1"); /* comisd xmm0, xmm1 */
 RUN("660f14c1",".byte 0x66,0x0f,0x14,0xc1"); /* unpcklpd xmm0, xmm1 */
 RUN("c5f358c2",".byte 0xc5,0xf3,0x58,0xc2"); /* vaddsd xmm0, xmm1, xmm2 */
 RUN("c5f351c2",".byte 0xc5,0xf3,0x51,0xc2"); /* vsqrtsd xmm0, xmm1, xmm2 */
 RUN("c5f558c2",".byte 0xc5,0xf5,0x58,0xc2"); /* vaddpd ymm0, ymm1, ymm2 */
 RUN("c5f55fc2",".byte 0xc5,0xf5,0x5f,0xc2"); /* vmaxpd ymm0, ymm1, ymm2 */
 RUN("c5fd51c1",".byte 0xc5,0xfd,0x51,0xc1"); /* vsqrtpd ymm0, ymm1 */
 RUN("f20f5ac1",".byte 0xf2,0x0f,0x5a,0xc1"); /* cvtsd2ss xmm0, xmm1 */
 RUN("c5f35ac2",".byte 0xc5,0xf3,0x5a,0xc2"); /* vcvtsd2ss xmm0, xmm1, xmm2 */
 RUN("f2480f2dc1",".byte 0xf2,0x48,0x0f,0x2d,0xc1"); /* cvtsd2si rax, xmm1 */
 RUN("f20f2cc1",".byte 0xf2,0x0f,0x2c,0xc1"); /* cvttsd2si eax, xmm1 */
 RUN("f2480f2cc1",".byte 0xf2,0x48,0x0f,0x2c,0xc1"); /* cvttsd2si rax, xmm1 */
 RUN("f20f2dc1",".byte 0xf2,0x0f,0x2d,0xc1"); /* cvtsd2si eax, xmm1 */
 RUN("660f5ac1",".byte 0x66,0x0f,0x5a,0xc1"); /* cvtpd2ps xmm0, xmm1 */
 RUN("c5fd5ac1",".byte 0xc5,0xfd,0x5a,0xc1"); /* vcvtpd2ps xmm0, ymm1 */
 RUN("f20fe6c1",".byte 0xf2,0x0f,0xe6,0xc1"); /* cvtpd2dq xmm0, xmm1 */
 RUN("660fe6c1",".byte 0x66,0x0f,0xe6,0xc1"); /* cvttpd2dq xmm0, xmm1 */
 RUN("c5ffe6c1",".byte 0xc5,0xff,0xe6,0xc1"); /* vcvtpd2dq xmm0, ymm1 */
 RUN("c5fde6c1",".byte 0xc5,0xfd,0xe6,0xc1"); /* vcvttpd2dq xmm0, ymm1 */
 }
 return 0;
}
