#!/usr/bin/env python3
"""Regenerate the standalone native SIMD oracle from GNU assembler encodings."""
import pathlib, subprocess, tempfile
cases=[]
def add(instruction, kind='integer'): cases.append((instruction,kind))
def binary(name,kind='integer',immediate=None):
 tail='' if immediate is None else ', '+str(immediate)
 add(f'{name} xmm0, xmm1{tail}',kind)
 for r in ['xmm','ymm']:add(f'v{name} {r}0, {r}1, {r}2{tail}',kind)

for n in ['paddsb','paddsw','paddusb','paddusw','psubsb','psubsw','psubusb','psubusw','pmulhw','pmulhuw','psignb','psignw','psignd','pmuludq','pmuldq','pmaddwd','pmaddubsw','pmulhrsw','psadbw','phaddw','phaddd','phaddsw','phsubw','phsubd','phsubsw','packsswb','packssdw','packuswb','packusdw']:
 binary(n)
for n in ['pabsb','pabsw','pabsd','movddup','movsldup','movshdup']:
 add(f'{n} xmm0, xmm1')
 for r in ['xmm','ymm']:add(f'v{n} {r}0, {r}1')
for n in ['psllvd','psllvq','psrlvd','psrlvq','psravd']:
 for r in ['xmm','ymm']:add(f'v{n} {r}0, {r}1, {r}2')
for n in ['psllw','pslld','psllq','psrlw','psrld','psrlq','psraw','psrad']:
 add(f'{n} xmm0, xmm1')
 for r in ['xmm','ymm']:add(f'v{n} {r}0, {r}1, xmm2')
 for count in [0,7,15,16,31,32,63,64,255]:
  add(f'{n} xmm0, {count}')
  for r in ['xmm','ymm']:add(f'v{n} {r}0, {r}1, {count}')
for n in ['pmovsxbw','pmovsxbd','pmovsxbq','pmovsxwd','pmovsxwq','pmovsxdq','pmovzxbw','pmovzxbd','pmovzxbq','pmovzxwd','pmovzxwq','pmovzxdq']:
 add(f'{n} xmm0, xmm1')
 add(f'{n} xmm0, [rax]')
 for r in ['xmm','ymm']:
  add(f'v{n} {r}0, xmm1')
  add(f'v{n} {r}0, [rax]')
for n in ['pextrb','pextrw','pextrd','pextrq','extractps']:
 scalar='rax' if n.endswith('q') else 'eax'
 add(f'{n} {scalar}, xmm1, 5')
 add(f'{n} [rax], xmm1, 5')
 add(f'v{n} {scalar}, xmm1, 5')
 add(f'v{n} [rax], xmm1, 5')
for n in ['pinsrb','pinsrw','pinsrd','pinsrq']:
 scalar='rax' if n.endswith('q') else 'eax'
 for src in [scalar,'[rax]']:
  add(f'{n} xmm0, {src}, 5')
  add(f'v{n} xmm0, xmm1, {src}, 5')
for n in ['ptest','vtestps','vtestpd']:
 if n=='ptest':add('ptest xmm0, xmm1')
 for r in ['xmm','ymm']:add(f'{"vptest" if n=="ptest" else n} {r}0, {r}1')
for n in ['shufps','shufpd','palignr','blendps','blendpd','pblendw']:
 for control in [0,1,15,27,31,32,255]:binary(n,immediate=control)
for n in ['permilps','permilpd','permq','permpd']:
 for r in (['ymm'] if n in ['permq','permpd'] else ['xmm','ymm']):
  add(f'v{n} {r}0, {r}1, 27')
for r in ['xmm','ymm']:add(f'vpblendd {r}0, {r}1, {r}2, 165')
for n in ['pslldq','psrldq']:
 for count in [0,1,7,15,16,17,255]:
  add(f'{n} xmm0, {count}')
  for r in ['xmm','ymm']:add(f'v{n} {r}0, {r}1, {count}')
for control in [0,1,27,78,255]:
 for src in ['xmm1','[rax]']:add(f'insertps xmm0, {src}, {control}')
 for src in ['xmm2','[rax]']:add(f'vinsertps xmm0, xmm1, {src}, {control}')
for n in ['blendvps','blendvpd','pblendvb']:
 add(f'{n} xmm0, xmm1, xmm0')
 for r in ['xmm','ymm']:add(f'v{n} {r}0, {r}1, {r}2, {r}0')
for n in ['broadcastss','broadcastsd','pbroadcastb','pbroadcastw','pbroadcastd','pbroadcastq']:
 for r in (['ymm'] if n=='broadcastsd' else ['xmm','ymm']):
  for src in ['xmm1','[rax]']:add(f'v{n} {r}0, {src}')
for n in ['broadcastf128','broadcasti128']:add(f'v{n} ymm0, [rax]')
for n in ['insertf128','inserti128']:
 for control in [0,1,255]:
  for src in ['xmm2','[rax]']:add(f'v{n} ymm0, ymm1, {src}, {control}')
for n in ['extractf128','extracti128']:
 for control in [0,1,255]:
  for dst in ['xmm0','[rax]']:add(f'v{n} {dst}, ymm1, {control}')
for n in ['perm2f128','perm2i128']:
 for control in [0,1,2,3,16,49,128,136,255]:add(f'v{n} ymm0, ymm1, ymm2, {control}')
for n in ['movlps','movhps','movlpd','movhpd']:
 add(f'{n} xmm0, [rax]');add(f'{n} [rax], xmm0')
 add(f'v{n} xmm0, xmm1, [rax]');add(f'v{n} [rax], xmm0')
for n in ['movlhps','movhlps']:
 add(f'{n} xmm0, xmm1');add(f'v{n} xmm0, xmm1, xmm2')
for n in ['movmskps','movmskpd','pmovmskb']:
 add(f'{n} eax, xmm1')
 for r in ['xmm','ymm']:add(f'v{n} eax, {r}1')
for n in ['lddqu','movntdqa']:
 add(f'{n} xmm0, [rax]')
 for r in ['xmm','ymm']:add(f'v{n} {r}0, [rax]')
for n in ['movntps','movntpd','movntdq']:
 add(f'{n} [rax], xmm0')
 for r in ['xmm','ymm']:add(f'v{n} [rax], {r}0')
add('movnti [rax], eax');add('movnti [rax], rax')
for suffix in ['ps','pd']:
 kind='float32' if suffix=='ps' else 'float64'
 for stem in ['hadd','hsub','addsub']:binary(stem+suffix,kind)
for suffix in ['ps','pd','ss','sd']:
 kind='float32' if suffix in ['ps','ss'] else 'float64'
 for mode in range(8):
  add(f'round{suffix} xmm0, xmm1, {mode}',kind)
  if suffix in ['ps','pd']:
   for r in ['xmm','ymm']:add(f'vround{suffix} {r}0, {r}1, {mode}',kind)
  else:add(f'vround{suffix} xmm0, xmm1, xmm2, {mode}',kind)
 for predicate in range(32):
  if predicate<8:add(f'cmp{suffix} xmm0, xmm1, {predicate}',kind)
  for r in (['xmm','ymm'] if suffix in ['ps','pd'] else ['xmm']):add(f'vcmp{suffix} {r}0, {r}1, {r}2, {predicate}',kind)
for stem in ['fmadd','fmsub','fnmadd','fnmsub','fmaddsub','fmsubadd']:
 for order in [132,213,231]:
  for suffix in (['ps','pd'] if stem.endswith(('addsub','subadd')) else ['ps','pd','ss','sd']):
   kind='float32' if suffix in ['ps','ss'] else 'float64'
   for r in (['xmm','ymm'] if suffix in ['ps','pd'] else ['xmm']):add(f'v{stem}{order}{suffix} {r}0, {r}1, {r}2',kind)

root=pathlib.Path(__file__).parent
with tempfile.TemporaryDirectory(prefix='vector-encodings-',dir='/home/agent/.codex/skills/remote-skills/.decomp-build-81516c161dce') as temporary:
 tmp=pathlib.Path(temporary)
 (tmp/'code.s').write_text('.intel_syntax noprefix\n.text\n'+''.join(f'case_{i}:\n {instruction}\n' for i,(instruction,kind) in enumerate(cases))+f'case_{len(cases)}:\n')
 subprocess.run(['as','--64','-o',str(tmp/'code.o'),str(tmp/'code.s')],check=True)
 subprocess.run(['objcopy','-O','binary','--only-section=.text',str(tmp/'code.o'),str(tmp/'code.bin')],check=True)
 symbols=subprocess.check_output(['nm','-n',str(tmp/'code.o')],text=True)
 offsets={int(line.split()[2][5:]):int(line.split()[0],16) for line in symbols.splitlines()}
 data=(tmp/'code.bin').read_bytes()
 encoded=[data[offsets[i]:offsets[i+1]] for i in range(len(cases))]
header=(root/'vector_native.c').read_text().split('int main(void)')[0]
header=header.replace('uint64_t a[4],b[4],c[4],out[4],flags;', '_Alignas(32) uint64_t a[4],b[4],c[4],out[4]; uint64_t flags;')
header=header.replace('; pushfq; popq %%rsi;', '; sfence; pushfq; popq %%rsi;')
lines=[header,'int main(void) {','if (!__builtin_cpu_supports("avx2") || !__builtin_cpu_supports("fma")) return 0;','uint64_t state=0x9e3779b97f4a7c15ULL;','for(unsigned i=0;i<8;i++) {','uint64_t av[4],bv[4],cv[4];']
for kind in ['integer','float32','float64']:
 if kind=='integer':
  lines.append('for(int k=0;k<4;k++){av[k]=random_word(&state);bv[k]=random_word(&state);cv[k]=random_word(&state);}')
  lines.append('if(i==0)for(int k=0;k<4;k++){av[k]=0x80807fff8000ffffULL;bv[k]=0xff80007fffffff00ULL;cv[k]=0x8000800080008000ULL;}')
  lines.append('if(i==1){bv[0]=15;cv[0]=31;cv[1]=0x100000001ULL;cv[2]=0xffffffffULL;cv[3]=0;}')
 elif kind=='float32':
  lines.append('for(int k=0;k<4;k++){av[k]=pair((i+1)*(k+1)*0.375f,(i+1)*(k+1)*-0.5f);bv[k]=pair((i+1)*(k+2)*-0.25f,(i+1)*(k+2)*0.75f);cv[k]=pair((i+1)*(k+3)*-0.125f,(i+1)*(k+3)*0.625f);}')
 else:
  lines.append('for(int k=0;k<4;k++){av[k]=dbl((i+1)*(k+1)*0.375);bv[k]=dbl((i+1)*(k+2)*-0.25);cv[k]=dbl((i+1)*(k+3)*0.625);}')
 for (instruction,case_kind),encoding in zip(cases,encoded):
  if case_kind==kind:
   body='.byte '+','.join('0x%02x'%b for b in encoding)
   lines.append(f'RUN("{encoding.hex()}","{body}"); /* {instruction} */')
lines.extend(['}','return 0;','}'])
(root/'vector_extra_native.c').write_text('\n'.join(lines)+'\n')
print('generated',len(cases),'instruction forms,',len(cases)*8,'native comparisons')
