"""
Kyber768 (Round-3) macro-instruction programs for the hardware sequencer,
plus an instruction-level simulator that runs them on golden primitives.

The SAME programs are emitted as a Verilog ROM (rtl/kyber_prog_rom.vh), so a
pass here proves the schedule; RTL then only has to execute instructions.

Machine state
  iobuf : 2048 x 32-bit words shared with the host (byte order = little endian)
  regs  : 8 x 32-byte registers
  slots : 16 polynomial slots (256 coeffs, values in [0, q))
  fo_ok : 1-bit FO comparison flag
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import kyber_ref as ky

K = 3
DU, DV = 10, 4

# ---------------------------------------------------------------- iobuf map (word addresses)
SEED_D, SEED_Z, SEED_M, SS = 0x000, 0x008, 0x010, 0x018
PK = 0x020                    # 296 words (t_hat 288 + rho 8)
SK = 0x200                    # 600 words
SK_PK = SK + 288              # pk copy inside sk
SK_HPK = SK + 288 + 296       # H(pk)
SK_Z = SK_HPK + 8             # z
CT = 0x500                    # 272 words (c1 240 + c2 32)
CT_V = CT + 80 * K
IOBUF_WORDS = 2048
PK_WORDS, SK_WORDS, CT_WORDS = 296, 600, 272

# ---------------------------------------------------------------- opcodes
OPS = ['END', 'HASH', 'SAMPA', 'SAMPC', 'NTT', 'INTT', 'BMAC', 'ADD', 'SUB',
       'UNPACK', 'PACK', 'M2P', 'P2M', 'I2R', 'R2I', 'ICOPY', 'CMOV', 'CLRFO']
OP = {n: i for i, n in enumerate(OPS)}
H_SHA3_256, H_SHA3_512, H_KDF = 0, 1, 2
SRC_IOB, SRC_REG1, SRC_REG2 = 0, 1, 2
D12, D10, D4 = 0, 1, 2
DSEL = {D12: 12, D10: 10, D4: 4}

# field layout (LSB first): name -> (lsb, width)
FIELDS = [('op', 5), ('sa', 4), ('sb', 4), ('sd', 4), ('ra', 3), ('rb', 3),
          ('rd', 3), ('addr', 11), ('addr2', 11), ('n', 10), ('imm', 8), ('flags', 6)]
LAYOUT, _pos = {}, 0
for _name, _w in FIELDS:
    LAYOUT[_name] = (_pos, _w)
    _pos += _w
INSTR_BITS = _pos   # 72

# flags bits
F_ACC = 1 << 0      # BMAC: accumulate into sd
F_CMP = 1 << 2      # PACK: compare with iobuf instead of writing
# flags[1:0] also used as DSEL for UNPACK/PACK and as SRC for HASH


def I(op, **kw):
    d = {k: 0 for k, _ in FIELDS}
    d['op'] = OP[op]
    d.update(kw)
    return d


def encode_instr(d):
    v = 0
    for name, (lsb, w) in LAYOUT.items():
        assert 0 <= d[name] < (1 << w), (name, d[name])
        v |= d[name] << lsb
    return v


# ---------------------------------------------------------------- programs
# slot / register allocation (documented in docs/INTERFACE_SPEC.md)
def prog_keygen():
    p = []
    # (rho, sigma) = G(d)  -> R0 = rho, R1 = sigma
    p.append(I('HASH', imm=H_SHA3_512, flags=SRC_IOB, addr=SEED_D, n=8, rd=0))
    for n in range(K):                       # s_hat -> slots 0..2
        p.append(I('SAMPC', sd=n, ra=1, imm=n))
        p.append(I('NTT', sa=n))
    for n in range(K):                       # e_hat -> slots 3..5 (become t_hat)
        p.append(I('SAMPC', sd=3 + n, ra=1, imm=K + n))
        p.append(I('NTT', sa=3 + n))
    for i in range(K):
        for j in range(K):                   # A[i][j] = Parse(XOF(rho, j, i))
            p.append(I('SAMPA', sd=6, ra=0, imm=j | (i << 4)))
            p.append(I('BMAC', sd=3 + i, sa=6, sb=j, flags=F_ACC))
    for i in range(K):
        p.append(I('PACK', sa=3 + i, addr=PK + 96 * i, flags=D12))
        p.append(I('PACK', sa=i, addr=SK + 96 * i, flags=D12))
    p.append(I('R2I', ra=0, addr=PK + 288))                   # rho
    p.append(I('ICOPY', addr=PK, addr2=SK_PK, n=PK_WORDS))    # sk ||= pk
    p.append(I('HASH', imm=H_SHA3_256, flags=SRC_IOB, addr=PK, n=PK_WORDS, rd=2))
    p.append(I('R2I', ra=2, addr=SK_HPK))                     # sk ||= H(pk)
    p.append(I('ICOPY', addr=SEED_Z, addr2=SK_Z, n=8))        # sk ||= z
    p.append(I('END'))
    return p


def _cpa_enc(p, pk_addr, compare):
    """Body shared by Encaps and Decaps re-encryption.
    Expects R3 = coins, R0 = m.  Uses R4 = rho, slots 0..2 r_hat, 6..9 temps."""
    cmpf = F_CMP if compare else 0
    p.append(I('I2R', rd=4, addr=pk_addr + 288))              # rho
    for n in range(K):                                        # r_hat -> slots 0..2
        p.append(I('SAMPC', sd=n, ra=3, imm=n))
        p.append(I('NTT', sa=n))
    for i in range(K):                                        # u_i
        for j in range(K):                                    # A^T[i][j] = Parse(XOF(rho, i, j))
            p.append(I('SAMPA', sd=6, ra=4, imm=i | (j << 4)))
            p.append(I('BMAC', sd=7, sa=6, sb=j, flags=(F_ACC if j else 0)))
        p.append(I('INTT', sa=7))
        p.append(I('SAMPC', sd=8, ra=3, imm=K + i))           # e1_i
        p.append(I('ADD', sd=7, sa=7, sb=8))
        p.append(I('PACK', sa=7, addr=CT + 80 * i, flags=D10 | cmpf))
    for j in range(K):                                        # v
        p.append(I('UNPACK', sd=9, addr=pk_addr + 96 * j, flags=D12))
        p.append(I('BMAC', sd=7, sa=9, sb=j, flags=(F_ACC if j else 0)))
    p.append(I('INTT', sa=7))
    p.append(I('SAMPC', sd=8, ra=3, imm=2 * K))               # e2
    p.append(I('ADD', sd=7, sa=7, sb=8))
    p.append(I('M2P', sd=8, ra=0))
    p.append(I('ADD', sd=7, sa=7, sb=8))
    p.append(I('PACK', sa=7, addr=CT_V, flags=D4 | cmpf))


def prog_encaps():
    p = []
    p.append(I('HASH', imm=H_SHA3_256, flags=SRC_IOB, addr=SEED_M, n=8, rd=0))     # m = H(m0)
    p.append(I('HASH', imm=H_SHA3_256, flags=SRC_IOB, addr=PK, n=PK_WORDS, rd=1))  # H(pk)
    p.append(I('HASH', imm=H_SHA3_512, flags=SRC_REG2, ra=0, rb=1, rd=2))          # R2=Kbar R3=coins
    _cpa_enc(p, PK, compare=False)
    p.append(I('HASH', imm=H_SHA3_256, flags=SRC_IOB, addr=CT, n=CT_WORDS, rd=5))  # H(c)
    p.append(I('HASH', imm=H_KDF, flags=SRC_REG2, ra=2, rb=5, rd=6))               # K
    p.append(I('R2I', ra=6, addr=SS))
    p.append(I('END'))
    return p


def prog_decaps():
    p = []
    p.append(I('CLRFO'))
    for j in range(K):
        p.append(I('UNPACK', sd=j, addr=SK + 96 * j, flags=D12))          # s_hat_j
        p.append(I('UNPACK', sd=3 + j, addr=CT + 80 * j, flags=D10))      # u_j
        p.append(I('NTT', sa=3 + j))
        p.append(I('BMAC', sd=7, sa=j, sb=3 + j, flags=(F_ACC if j else 0)))
    p.append(I('INTT', sa=7))
    p.append(I('UNPACK', sd=8, addr=CT_V, flags=D4))                      # v
    p.append(I('SUB', sd=8, sa=8, sb=7))
    p.append(I('P2M', sa=8, rd=0))                                        # m'
    p.append(I('I2R', rd=1, addr=SK_HPK))                                 # h
    p.append(I('HASH', imm=H_SHA3_512, flags=SRC_REG2, ra=0, rb=1, rd=2)) # R2=Kbar' R3=r'
    _cpa_enc(p, SK_PK, compare=True)
    p.append(I('HASH', imm=H_SHA3_256, flags=SRC_IOB, addr=CT, n=CT_WORDS, rd=5))  # H(c)
    p.append(I('I2R', rd=6, addr=SK_Z))
    p.append(I('CMOV', rd=2, ra=6))                                       # if !fo_ok: R2 = z
    p.append(I('HASH', imm=H_KDF, flags=SRC_REG2, ra=2, rb=5, rd=7))
    p.append(I('R2I', ra=7, addr=SS))
    p.append(I('END'))
    return p


PROGRAMS = [('KEYGEN', prog_keygen()), ('ENCAPS', prog_encaps()), ('DECAPS', prog_decaps())]


# ---------------------------------------------------------------- instruction-level simulator
class Machine:
    def __init__(self):
        self.iob = [0] * IOBUF_WORDS
        self.regs = [bytes(32)] * 8
        self.slots = [[0] * 256 for _ in range(16)]
        self.fo_ok = 1

    def iob_bytes(self, addr, n):
        return b''.join(self.iob[addr + i].to_bytes(4, 'little') for i in range(n))

    def iob_write(self, addr, b):
        assert len(b) % 4 == 0
        for i in range(len(b) // 4):
            self.iob[addr + i] = int.from_bytes(b[4 * i:4 * i + 4], 'little')

    def run(self, prog):
        for ins in prog:
            if self.step(ins):
                return

    def step(self, d):
        op = OPS[d['op']]
        S, R = self.slots, self.regs
        if op == 'END':
            return True
        elif op == 'HASH':
            src = d['flags'] & 3
            if src == SRC_IOB:  msg = self.iob_bytes(d['addr'], d['n'])
            elif src == SRC_REG1: msg = R[d['ra']]
            else:               msg = R[d['ra']] + R[d['rb']]
            fn = d['imm']
            if fn == H_SHA3_256: R[d['rd']] = ky.H(msg)
            elif fn == H_SHA3_512:
                a, b = ky.G(msg); R[d['rd']] = a; R[d['rd'] + 1] = b
            else: R[d['rd']] = ky.KDF(msg)
        elif op == 'SAMPA':
            x, y = d['imm'] & 15, d['imm'] >> 4
            rho = R[d['ra']]
            S[d['sd']] = ky.parse(lambda n: ky.XOF(rho, x, y, n))
        elif op == 'SAMPC':
            S[d['sd']] = ky.cbd(ky.PRF(R[d['ra']], d['imm'], 128), 2)
        elif op == 'NTT':  S[d['sa']] = ky.ntt(S[d['sa']])
        elif op == 'INTT': S[d['sa']] = ky.intt(S[d['sa']])
        elif op == 'BMAC':
            prod = ky.basemul(S[d['sa']], S[d['sb']])
            S[d['sd']] = ky.padd(S[d['sd']], prod) if d['flags'] & F_ACC else prod
        elif op == 'ADD': S[d['sd']] = ky.padd(S[d['sa']], S[d['sb']])
        elif op == 'SUB': S[d['sd']] = ky.psub(S[d['sa']], S[d['sb']])
        elif op == 'UNPACK':
            dd = DSEL[d['flags'] & 3]
            p = ky.decode(self.iob_bytes(d['addr'], dd * 8), dd)
            S[d['sd']] = p if dd == 12 else ky.pdecompress(p, dd)
        elif op == 'PACK':
            dd = DSEL[d['flags'] & 3]
            p = S[d['sa']] if dd == 12 else ky.pcompress(S[d['sa']], dd)
            b = ky.encode(p, dd)
            if d['flags'] & F_CMP:
                if self.iob_bytes(d['addr'], dd * 8) != b:
                    self.fo_ok = 0
            else:
                self.iob_write(d['addr'], b)
        elif op == 'M2P': S[d['sd']] = ky.pdecompress(ky.decode(R[d['ra']], 1), 1)
        elif op == 'P2M': R[d['rd']] = ky.encode(ky.pcompress(S[d['sa']], 1), 1)
        elif op == 'I2R': R[d['rd']] = self.iob_bytes(d['addr'], 8)
        elif op == 'R2I': self.iob_write(d['addr'], R[d['ra']])
        elif op == 'ICOPY':
            for i in range(d['n']):
                self.iob[d['addr2'] + i] = self.iob[d['addr'] + i]
        elif op == 'CMOV':
            if not self.fo_ok: R[d['rd']] = R[d['ra']]
        elif op == 'CLRFO': self.fo_ok = 1
        else:
            raise ValueError(op)
        return False


def hw_keygen(d, z):
    m = Machine(); m.iob_write(SEED_D, d); m.iob_write(SEED_Z, z)
    m.run(prog_keygen())
    return m.iob_bytes(PK, PK_WORDS), m.iob_bytes(SK, SK_WORDS)


def hw_encaps(pk, m0):
    m = Machine(); m.iob_write(PK, pk); m.iob_write(SEED_M, m0)
    m.run(prog_encaps())
    return m.iob_bytes(CT, CT_WORDS), m.iob_bytes(SS, 8)


def hw_decaps(ct, sk):
    m = Machine(); m.iob_write(SK, sk); m.iob_write(CT, ct)
    m.run(prog_decaps())
    return m.iob_bytes(SS, 8), m.fo_ok


# ---------------------------------------------------------------- ROM export
def emit_rom(path):
    lines = ['// AUTO-GENERATED by golden_py/kyber_prog.py -- do not edit by hand.',
             '// Kyber768 Round-3 macro-instruction programs (%d-bit instructions).' % INSTR_BITS,
             '// Field layout (LSB first): ' + ', '.join('%s[%d:%d]' % (n, l + w - 1, l)
                                                     for n, (l, w) in LAYOUT.items()), '']
    starts, rom, addr = {}, [], 0
    for name, prog in PROGRAMS:
        starts[name] = addr
        for ins in prog:
            rom.append((addr, encode_instr(ins), name, OPS[ins['op']]))
            addr += 1
    for name in starts:
        lines.append('localparam [8:0] PROG_%s = 9\'d%d;' % (name, starts[name]))
    lines.append('localparam integer PROG_LEN = %d;' % addr)
    lines.append('')
    lines.append('function [%d:0] prog_rom;' % (INSTR_BITS - 1))
    lines.append('    input [8:0] a;')
    lines.append('    begin')
    lines.append('        case (a)')
    for a, v, name, op in rom:
        lines.append("            9'd%-3d: prog_rom = %d'h%0*x; // %s %s" % (
            a, INSTR_BITS, (INSTR_BITS + 3) // 4, v, name, op))
    lines.append("            default: prog_rom = %d'h0;" % INSTR_BITS)
    lines.append('        endcase')
    lines.append('    end')
    lines.append('endfunction')
    with open(path, 'w', newline='\n') as f:
        f.write('\n'.join(lines) + '\n')
    return addr


if __name__ == '__main__':
    from test_golden import read_kat, kat_inputs
    here = os.path.dirname(os.path.abspath(__file__))
    vecs = read_kat(os.path.join(here, 'kat', 'PQCkemKAT_2400.rsp'))
    fails = 0
    for v in vecs:
        d, z, m0 = kat_inputs(v['seed'])
        pk, sk = hw_keygen(d, z)
        ct, ss = hw_encaps(pk, m0)
        ss2, ok = hw_decaps(ct, sk)
        bad = bytearray(ct); bad[100] ^= 0x10
        ss3, ok3 = hw_decaps(bytes(bad), sk)
        if not (pk == v['pk'] and sk == v['sk'] and ct == v['ct'] and ss == v['ss']
                and ss2 == v['ss'] and ok == 1 and ok3 == 0 and ss3 != v['ss']):
            fails += 1
            print('FAIL count', v['count'])
    print('PROGRAM-LEVEL KAT: %d/%d pass' % (len(vecs) - fails, len(vecs)))
    for name, prog in PROGRAMS:
        print('  %-7s %3d instructions' % (name, len(prog)))
    if len(sys.argv) > 1:
        n = emit_rom(sys.argv[1])
        print('ROM written: %s (%d words)' % (sys.argv[1], n))
    sys.exit(1 if fails else 0)
