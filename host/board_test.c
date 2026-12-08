/* board_test.c -- ZedBoard bring-up test for the Kyber768 PL accelerator.
 * Runs official Round-3 KAT 0 through the hardware (KeyGen, Encaps, Decaps,
 * tampered-ct Decaps), compares every byte, prints PASS/FAIL and timings
 * on the USB-UART (115200 8N1).
 * Vitis: standalone app on ps7_cortexa9_0; source files: board_test.c,
 * kyber_drv.c, kyber_drv.h, kat0.h. */
#include <stdint.h>
#include <string.h>
#include "xil_printf.h"
#include "kyber_drv.h"
#include "kat0.h"

#define PL_CLK_KHZ 90909u   /* FCLK_CLK0 = 90.909 MHz */

static uint8_t pk[KYBER_PK_BYTES], sk[KYBER_SK_BYTES], ct[KYBER_CT_BYTES];
static uint8_t ss[KYBER_SS_BYTES], ss2[KYBER_SS_BYTES];
static int errors;

static void check(const char *name, const uint8_t *got, const uint8_t *exp, int n)
{
    int bad = memcmp(got, exp, n) != 0;
    xil_printf("  %s: %s\r\n", name, bad ? "FAIL" : "ok");
    errors += bad;
}

static void timing(const char *name)
{
    uint32_t c = kyber_last_cycles();
    uint32_t us = (c * 1000u) / PL_CLK_KHZ;
    xil_printf("  %s: %d cycles = %d us\r\n", name, (int)c, (int)us);
}

int main(void)
{
    xil_printf("\r\n=== Kyber768 (Round-3) PL accelerator - board test ===\r\n");
    if (!kyber_hw_present()) {
        xil_printf("ERROR: accelerator not found at 0x%08x (VERSION mismatch)\r\n", KYBER_BASE);
        return 1;
    }
    xil_printf("accelerator found, VERSION ok\r\n");

    kyber_keygen(kat_d, kat_z, pk, sk);
    timing("KeyGen");
    check("pk", pk, kat_pk, KYBER_PK_BYTES);
    check("sk", sk, kat_sk, KYBER_SK_BYTES);

    kyber_encaps(pk, kat_m0, ct, ss);
    timing("Encaps");
    check("ct", ct, kat_ct, KYBER_CT_BYTES);
    check("ss (encaps)", ss, kat_ss, KYBER_SS_BYTES);

    int ok = kyber_decaps(ct, sk, ss2);
    timing("Decaps");
    check("ss (decaps)", ss2, kat_ss, KYBER_SS_BYTES);
    xil_printf("  %s: %s\r\n", "FO check", ok ? "ok (match)" : "FAIL");
    errors += !ok;

    ct[100] ^= 0x10;                                  /* tamper with the ciphertext */
    ok = kyber_decaps(ct, sk, ss2);
    check("ss (reject)", ss2, kat_ss_rej, KYBER_SS_BYTES);
    xil_printf("  %s: %s\r\n", "FO reject", ok ? "FAIL (accepted)" : "ok (rejected)");
    errors += ok;

    xil_printf(errors ? "BOARD KAT: FAIL (%d errors)\r\n" : "BOARD KAT: PASS\r\n", errors);
    return 0;
}
