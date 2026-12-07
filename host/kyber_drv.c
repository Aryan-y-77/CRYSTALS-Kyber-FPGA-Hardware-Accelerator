/* kyber_drv.c -- bare-metal driver for the Kyber768 PL accelerator. */
#include "kyber_drv.h"
#include "xil_io.h"

#define R_CTRL    0x0000u
#define R_STATUS  0x0004u
#define R_CYCLES  0x0008u
#define R_VERSION 0x000Cu
#define R_WIN     0x2000u
/* I/O buffer word addresses */
#define W_SEED_D  0x000u
#define W_SEED_Z  0x008u
#define W_SEED_M  0x010u
#define W_SS      0x018u
#define W_PK      0x020u
#define W_SK      0x200u
#define W_CT      0x500u

static void put_bytes(uint32_t word, const uint8_t *b, int n)
{
    for (int i = 0; i < n; i += 4) {
        uint32_t w = (uint32_t)b[i] | ((uint32_t)b[i + 1] << 8) |
                     ((uint32_t)b[i + 2] << 16) | ((uint32_t)b[i + 3] << 24);
        Xil_Out32(KYBER_BASE + R_WIN + 4u * (word + i / 4), w);
    }
}

static void get_bytes(uint32_t word, uint8_t *b, int n)
{
    for (int i = 0; i < n; i += 4) {
        uint32_t w = Xil_In32(KYBER_BASE + R_WIN + 4u * (word + i / 4));
        b[i] = w; b[i + 1] = w >> 8; b[i + 2] = w >> 16; b[i + 3] = w >> 24;
    }
}

static uint32_t run(uint32_t op)
{
    Xil_Out32(KYBER_BASE + R_CTRL, (op << 1) | 1u);
    uint32_t s;
    do { s = Xil_In32(KYBER_BASE + R_STATUS); } while ((s & 1u) || !(s & 2u));
    return s;
}

int kyber_hw_present(void) { return Xil_In32(KYBER_BASE + R_VERSION) == 0x4B590301u; }
uint32_t kyber_last_cycles(void) { return Xil_In32(KYBER_BASE + R_CYCLES); }

void kyber_keygen(const uint8_t d[32], const uint8_t z[32], uint8_t *pk, uint8_t *sk)
{
    put_bytes(W_SEED_D, d, 32);
    put_bytes(W_SEED_Z, z, 32);
    run(0);
    get_bytes(W_PK, pk, KYBER_PK_BYTES);
    get_bytes(W_SK, sk, KYBER_SK_BYTES);
}

void kyber_encaps(const uint8_t *pk, const uint8_t m0[32], uint8_t *ct, uint8_t *ss)
{
    put_bytes(W_PK, pk, KYBER_PK_BYTES);
    put_bytes(W_SEED_M, m0, 32);
    run(1);
    get_bytes(W_CT, ct, KYBER_CT_BYTES);
    get_bytes(W_SS, ss, KYBER_SS_BYTES);
}

int kyber_decaps(const uint8_t *ct, const uint8_t *sk, uint8_t *ss)
{
    put_bytes(W_SK, sk, KYBER_SK_BYTES);
    put_bytes(W_CT, ct, KYBER_CT_BYTES);
    uint32_t s = run(2);
    get_bytes(W_SS, ss, KYBER_SS_BYTES);
    return (s >> 2) & 1u;
}
