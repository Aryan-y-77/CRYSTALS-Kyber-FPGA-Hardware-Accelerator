/* kyber_drv.h -- bare-metal driver for the Kyber768 PL accelerator (ZedBoard).
 * Register map: docs/INTERFACE_SPEC.md. Byte strings use the NIST API layout. */
#ifndef KYBER_DRV_H
#define KYBER_DRV_H
#include <stdint.h>

#define KYBER_BASE        0x43C00000u   /* set by vivado/build_zedboard.tcl */
#define KYBER_PK_BYTES    1184
#define KYBER_SK_BYTES    2400
#define KYBER_CT_BYTES    1088
#define KYBER_SS_BYTES    32

int      kyber_hw_present(void);                       /* 1 if VERSION reads 0x4B590301 */
/* Byte sizes: pk KYBER_PK_BYTES, sk KYBER_SK_BYTES, ct KYBER_CT_BYTES, ss KYBER_SS_BYTES. */
void     kyber_keygen(const uint8_t *d32, const uint8_t *z32, uint8_t *pk, uint8_t *sk);
void     kyber_encaps(const uint8_t *pk, const uint8_t *m0_32, uint8_t *ct, uint8_t *ss);
int      kyber_decaps(const uint8_t *ct, const uint8_t *sk, uint8_t *ss);   /* returns FO_OK (1 = match) */
uint32_t kyber_last_cycles(void);                       /* PL cycles of last op */
#endif
