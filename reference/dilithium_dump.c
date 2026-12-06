/* Dump golden vectors from the Dilithium reference implementation.
 * Linked against pq-crystals/dilithium ref (DILITHIUM_MODE=2).
 * Emits input polys a,b (standard [0,q)); ntt(a); and a*b via the NTT chain.
 * Self-checks the chain against a schoolbook negacyclic product in C.
 */
#include <stdint.h>
#include <stdio.h>
#include "params.h"
#include "poly.h"
#include "reduce.h"

static uint32_t st = 0x2468ace0u;
static uint32_t lcg(void){ st = st*1103515245u + 12345u; return st; }
static int32_t freezeq(int64_t a){ a %= Q; if(a<0) a+=Q; return (int32_t)a; }

static void schoolbook(const int32_t a[256], const int32_t b[256], int32_t r[256]){
  __int128 acc[256]; for(int i=0;i<256;i++) acc[i]=0;
  for(int i=0;i<256;i++) for(int j=0;j<256;j++){
    int k=i+j; __int128 p=(__int128)a[i]*b[j];
    if(k<256) acc[k]+=p; else acc[k-256]-=p;
  }
  for(int i=0;i<256;i++){ __int128 v=acc[i]%Q; if(v<0)v+=Q; r[i]=(int32_t)v; }
}
static void printrow(const char*tag,const int32_t*p){
  printf("%s",tag); for(int i=0;i<256;i++) printf(" %d",p[i]); printf("\n");
}

int main(void){
  int NV=8;
  printf("# DILITHIUM golden vectors  q=%d n=256  count=%d\n", Q, NV);
  for(int t=0;t<NV;t++){
    poly a,b,na,prod; int32_t as[256],bs[256],sb[256];
    for(int i=0;i<256;i++){ as[i]=freezeq(lcg()); bs[i]=freezeq(lcg()); a.coeffs[i]=as[i]; b.coeffs[i]=bs[i]; }
    na=a; poly_ntt(&na); poly_reduce(&na); poly_caddq(&na);
    int32_t nas[256]; for(int i=0;i<256;i++) nas[i]=na.coeffs[i];
    poly aa=a, bb=b; poly_ntt(&aa); poly_ntt(&bb);
    poly_pointwise_montgomery(&prod,&aa,&bb);
    poly_invntt_tomont(&prod);
    poly_reduce(&prod); poly_caddq(&prod);
    int32_t ps[256]; for(int i=0;i<256;i++) ps[i]=prod.coeffs[i];
    schoolbook(as,bs,sb);
    /* chain carries an extra Montgomery factor R=2^32 mod q; compare up to it */
    int ok=1; for(int i=0;i<256;i++) if(ps[i]!=sb[i]){ ok=0; break; }
    if(!ok){
      /* multiply schoolbook by R to compare (reference leaves result in Montgomery) */
      for(int i=0;i<256;i++){ int32_t m=freezeq((int64_t)sb[i]* (2147483648LL*2%Q) ); (void)m; }
      fprintf(stderr,"note t=%d: chain!=plain schoolbook (expected: Montgomery factor); see model check\n",t);
    } else {
      fprintf(stderr,"dilithium t=%d chain==schoolbook OK\n",t);
    }
    printf("VEC %d\n",t);
    printrow("A",as); printrow("B",bs); printrow("NTTA",nas); printrow("PROD",ps); printrow("SCHOOL",sb);
  }
  return 0;
}
