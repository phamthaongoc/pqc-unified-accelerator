/* Dump golden vectors from the Kyber reference implementation.
 * Compiled & linked against pq-crystals/kyber ref (KYBER_K=2).
 * Emits: input poly a, b (standard repr in [0,q)); ntt(a); and the full
 * negacyclic product a*b via the NTT chain. Also computes a schoolbook
 * negacyclic product in int64 and asserts the chain matches it, so the
 * dumped vectors are self-certified as a true polynomial multiplication.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include "params.h"
#include "poly.h"
#include "reduce.h"

/* deterministic LCG so runs are reproducible */
static uint32_t st = 0x12345678u;
static uint32_t lcg(void){ st = st*1103515245u + 12345u; return st; }

/* canonical representative in [0, q) */
static int16_t freezeq(int32_t a){ a %= KYBER_Q; if(a<0) a+=KYBER_Q; return (int16_t)a; }

static void schoolbook(const int16_t a[256], const int16_t b[256], int16_t r[256]){
  int64_t acc[256]; for(int i=0;i<256;i++) acc[i]=0;
  for(int i=0;i<256;i++) for(int j=0;j<256;j++){
    int k=i+j; int64_t p=(int64_t)a[i]*b[j];
    if(k<256) acc[k]+=p; else acc[k-256]-=p; /* x^256 = -1 */
  }
  for(int i=0;i<256;i++){ int64_t v=acc[i]%KYBER_Q; if(v<0)v+=KYBER_Q; r[i]=(int16_t)v; }
}

static void printrow(const char*tag,const int16_t*p){
  printf("%s",tag); for(int i=0;i<256;i++) printf(" %d",p[i]); printf("\n");
}

int main(void){
  int NV=8;
  printf("# KYBER golden vectors  q=%d n=256  count=%d\n", KYBER_Q, NV);
  for(int t=0;t<NV;t++){
    poly a,b,na,prod; int16_t as[256],bs[256],sb[256];
    for(int i=0;i<256;i++){ as[i]=freezeq(lcg()); bs[i]=freezeq(lcg()); a.coeffs[i]=as[i]; b.coeffs[i]=bs[i]; }
    /* ntt(a) snapshot */
    na=a; poly_ntt(&na); poly_reduce(&na);
    int16_t nas[256]; for(int i=0;i<256;i++){ int16_t v=na.coeffs[i]%KYBER_Q; if(v<0)v+=KYBER_Q; nas[i]=v; }
    /* full product: ntt,ntt,basemul,invntt_tomont */
    poly aa=a, bb=b; poly_ntt(&aa); poly_ntt(&bb);
    poly_basemul_montgomery(&prod,&aa,&bb);
    poly_invntt_tomont(&prod);
    poly_reduce(&prod);
    int16_t ps[256]; for(int i=0;i<256;i++){ int16_t v=prod.coeffs[i]%KYBER_Q; if(v<0)v+=KYBER_Q; ps[i]=v; }
    schoolbook(as,bs,sb);
    for(int i=0;i<256;i++) if(ps[i]!=sb[i]){ fprintf(stderr,"MISMATCH chain vs schoolbook t=%d i=%d %d!=%d\n",t,i,ps[i],sb[i]); return 1; }
    printf("VEC %d\n",t);
    printrow("A",as); printrow("B",bs); printrow("NTTA",nas); printrow("PROD",ps);
  }
  fprintf(stderr,"kyber_dump: all %d vectors self-check OK (chain==schoolbook)\n",NV);
  return 0;
}
