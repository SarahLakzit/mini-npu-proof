# Finding: CRC-16 feedback bug in the Project 2 link — caught by formal verification

## Summary

While proving the end-to-end data-integrity property (E1) of the Project 2
chiplet link, the bounded model checker (`abc bmc3`) produced a
counterexample: a frame whose payload was corrupted in transit was **accepted
and delivered** because the CRC check passed on the corrupted data.

Root cause: the CRC-16/CCITT function in the Project 2 RTL keyed the
polynomial feedback on the CRC register's top bit alone, instead of on
**top bit XOR incoming data bit** (the standard direct form). The variant
still detects all 1-bit and 2-bit errors, but misses about **0.5% of 3-bit
error patterns** (25/5000 sampled) — its effective Hamming distance is 3,
not the 4 that CRC-16/CCITT guarantees.

This is exactly the class of bug simulation-based testing tends to miss:
Project 2's cocotb testbench passed because TX and RX share the same
(self-consistent) CRC, and no test applied this specific corruption pattern.

## The counterexample (from `formal/loopback/engine_0/trace.vcd`)

```
packet  = header 0x00500000, payload [0x03144628, 0x94ac94df, 0, 0]
channel flips payload[1] by mask 0x88100000  (3 bits)
old CRC(packet)          = 0x0760
old CRC(corrupted packet)= 0x0760   <- collision: frame accepted, corrupt data delivered
fixed CRC(packet)        = 0x8a64
fixed CRC(corrupted)     = 0x6e50   <- detected
```

## The bug and the fix

Original (Project 2) per-bit step:

```
top = crc[15];
crc = {crc[14:0], data_bit ^ top};   // data bit enters only at bit 0
if (top) crc = crc ^ 16'h1021;       // feedback ignores the data bit
```

Fixed (standard direct form):

```
fb  = crc[15] ^ data_bit;            // data bit participates in feedback
crc = {crc[14:0], 1'b0};
if (fb) crc = crc ^ 16'h1021;
```

Measured detection over 5,000 random 160-bit frames each (Python reference,
`verification/test_crc.py`):

| error size | old variant missed | fixed CRC missed |
|---|---|---|
| 1 bit | 0 / 5000 | 0 / 5000 |
| 2 bits | 0 / 5000 | 0 / 5000 |
| 3 bits | **25 / 5000** | 0 / 5000 |

## Scope of the fix

- The fix is applied to the Yosys-compatible RTL copies in this repository
  (`rtl/reliable_link_tx.sv`, `rtl/reliable_link_rx.sv`). All proofs in this
  repository run against the **fixed** CRC.
- The Project 2 repository (mini-npu-chiplet-link) intentionally still
  contains the original variant: its accepted test evidence belongs to that
  version, and patching it is a separate reviewed change. Its simulation
  tests still pass with the variant (self-consistent CRC), which is precisely
  why the bug survived until formal verification.
- A second, earlier counterexample also caught a bug in *this* project's own
  proof harness (the channel's drop decision could change mid-frame). That
  was a testbench bug, fixed in `formal/loopback_top.sv`, and documented in
  the source comment.
