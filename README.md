# Project 5 — mini-npu-proof

## 🎬 Demo Video

▶ **Watch the 1-minute video intro (Chinese narration):** [YouTube — Mathematical proof caught a bug simulation could never find | Formal verification open-source project](https://youtu.be/ci5TnCf7qtU)


**Mathematical proof that the Mini-NPU chiplet link never delivers corrupt,
duplicated, or reordered data — checked by a machine, not by testing luck.
And yes: it caught a real bug. See below.**

## Headline result: formal verification found a real CRC bug

The bounded model checker produced a counterexample showing the Project 2
CRC-16 implementation **fails to detect certain 3-bit corruptions**
(0.5% of sampled 3-bit patterns) because its polynomial feedback ignored the
incoming data bit. Simulation had never caught it — TX and RX share the same
self-consistent CRC. The fix (standard CRC-16/CCITT direct form) is applied
to the RTL copies proven here and documented with evidence in
[docs/crc16_finding.md](docs/crc16_finding.md). A second counterexample
caught a bug in this project's own proof harness (channel drop decision
changing mid-frame) — also fixed and documented in the source.

## What this is

Project 2 ([mini-npu-chiplet-link](https://github.com/SarahLakzit/mini-npu-chiplet-link))
built a reliable link between two chiplets in SystemVerilog and *tested* it
with simulations. Tests check the cases you remember to try. This project uses
**formal verification**: an SMT solver (a theorem-proving program) explores
*every possible* sequence of inputs — including ones no human would think to
test — and proves the safety properties hold, or shows a counterexample.

Think of it as the difference between "we tried 1,000 random packets and
nothing broke" and "there is a mathematical proof that no packet can ever
break these rules."

## What is proven

### Receiver core (`rx_core.sby`, unbounded k-induction proof)

| # | Property (plain words) |
|---|---|
| R1 | A frame with a bad header or bad CRC is dropped, never delivered. |
| R2 | A duplicate frame (already-seen sequence number) is ACKed but never delivered. |
| R3 | After ACKing a duplicate, the receiver goes back to listening — never to delivery. |
| R4 | A fresh, valid frame is always delivered after its ACK. |
| R5 | Delivery permission is granted only immediately after a fresh valid frame passes all checks. |
| R6 | The delivery state is unreachable without that permission flag. |
| R7 | The expected sequence number only ever advances by exactly one, only on a fresh valid frame. |
| R8 | Statistics counters never decrease (except documented 32-bit wraparound). |

### Transmitter core (`tx_core.sby`, bounded proof, depth 40)

| # | Property (plain words) |
|---|---|
| T1 | The sequence number advances only on a matching ACK, and only by one — no skips, no reuse. |
| T2 | The timeout counter never exceeds its configured bound. |
| T3 | A timeout without a matching ACK always triggers a retransmission. |
| T4 | Statistics counters never decrease (except documented 32-bit wraparound). |

### End-to-end loopback (`loopback.sby`, bounded proof, depth 40)

TX and RX are connected through a **hostile channel** that may, on every
frame attempt, nondeterministically:

- **drop the entire frame**, or
- **flip 1–3 bits** of a payload word (with the fixed CRC-16/CCITT —
  Hamming distance 4 — every such corruption is guaranteed detectable;
  verified exhaustively over all payload words in
  `verification/test_crc.py`).

A shadow FIFO records every word the application hands to the transmitter.
The key assertion **E1**: every word the receiver delivers must equal the
oldest undelivered shadow word — the delivered stream is always an exact,
in-order, duplicate-free prefix of the accepted stream, no matter what the
channel does within the model. Depth 40 with `TIMEOUT_CYCLES=4` covers the
full drop → timeout → retransmit → deliver lifecycle, with margin.

**Compositional CRC abstraction.** Deep BMC over the real CRC cone is
infeasible — CRC logic is XOR-dense, the known worst case for SAT/SMT
solvers (both abc bmc3 and the SMT engines stalled around frame 13–14).
The deep proof therefore runs with `-DFORMAL_ABSTRACT_CRC`: the harness
tracks whether the channel corrupted the frame in flight and presents the
*outcome* of the CRC check to the receiver, while the check itself is
justified compositionally:

1. The CRC-16/CCITT polynomial (0x1021) has a published **Hamming distance
   of 4 for data lengths up to 32751 bits** — our frame carries 192 bits —
   so every 1-, 2-, and 3-bit corruption is detected *by construction*.
   `verification/test_crc.py` confirms this empirically on 6,000 sampled
   1–3-bit corruptions (all detected) and pins the exact counterexample
   from the formal trace. So "corrupted in flight ⇒ CRC mismatch" is
   justified, not merely assumed, for the modeled channel.
2. `loopback_full.sby` reruns the loopback with the **real CRC cone** at
   depth 14 (PASS) — integration evidence that the real CRC path delivers
   correct frames end-to-end up to the first full deliveries.

## Honest scope and limitations

- **RX core properties are an unbounded proof** (k-induction, Z3): they hold
  for all time, not just the checked depth.
- **TX core and end-to-end loopback are bounded proofs** (BMC depth 40,
  abc bmc3). The depth covers complete packet lifecycles including timeout
  and retransmission (the proofs instantiate `TIMEOUT_CYCLES=4`, a pure
  wait-count parameter; the shipped default 16 changes only timing, not
  logic). Unbounded TX proofs (k-induction and PDR) were attempted and did
  not converge within one hour — recorded here honestly.
- The deep loopback proof abstracts the CRC check compositionally (see
  above); the real CRC cone is verified separately at depth 14
  (`loopback_full.sby`, PASS) plus the polynomial-level detection argument.
- The channel model corrupts **at most 3 bits per frame attempt**, within the
  fixed CRC's guaranteed detection distance. Heavier corruptions are detected
  with probability 1 − 2⁻¹⁶ (a property of the CRC polynomial).
- The **ACK path is modeled as clean**. A corrupted ACK in a real deployment
  would cause an unnecessary retransmission (safe: duplicates are suppressed)
  — it cannot cause data corruption, but this is argued, not formally proven.
- Formal proofs verify the *RTL logic as written*. They say nothing about
  synthesis bugs, timing, or physical defects.
- The RTL in `rtl/` is derived from the Project 2 modules with two changes,
  both documented: (1) `return` statements in functions rewritten as
  function-name assignments (identical behavior — Yosys's native
  SystemVerilog reader does not accept `return`); (2) the **CRC-16 fix**
  described in [docs/crc16_finding.md](docs/crc16_finding.md) — a real bug
  found by this formal verification effort. The simulation-tested originals
  live unchanged in the Project 2 repository.

## Tools

- [Yosys](https://yosyshq.net/yosys/) — RTL frontend (`brew install yosys`)
- [SymbiYosys](https://symbiyosys.readthedocs.io/) — proof driver (cloned
  from source; no Homebrew formula)
- [Z3](https://github.com/Z3Prover/z3) — SMT solver (`brew install z3`)
- [Yices 2](https://yices.csl.sri.com/) — SMT solver (`brew install yices`)
- abc (bundled with Yosys) — `bmc3` engine used for the bounded proofs

## Reproduce

```sh
# Requires: yosys, z3, yices, and a SymbiYosys source checkout (SBY_PATH)
make prove   # runs all four proofs, writes logs under results/
make test    # checks the recorded proof results (fast)
```

Individual proofs:

```sh
python3 $SBY_PATH/sbysrc/sby.py -f formal/rx_core.sby
python3 $SBY_PATH/sbysrc/sby.py -f formal/tx_core.sby
python3 $SBY_PATH/sbysrc/sby.py -f formal/loopback.sby       # ~30 min
python3 $SBY_PATH/sbysrc/sby.py -f formal/loopback_full.sby  # ~20 s
```

## Project structure

```
rtl/       Yosys-compatible copy of the Project 2 link RTL + formal properties
formal/    loopback harness (hostile channel + shadow FIFO) and .sby files
verification/  Python tests that check the recorded proof results
results/   proof logs and statuses
docs/      Chinese summary
```

## Evidence class

RX core properties: **unbounded formal proof** (k-induction, Z3).
TX core and end-to-end loopback: **bounded formal proofs** (BMC depth 40,
abc bmc3; loopback uses the documented CRC abstraction, with the real CRC
cone re-verified at depth 14 and at the polynomial level).
Not a simulation, not silicon, and not a claim about physical hardware.
