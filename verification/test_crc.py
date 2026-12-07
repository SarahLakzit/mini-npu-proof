"""CRC-16 regression tests tied to the Project 5 formal-verification finding.

The Project 2 RTL CRC variant keyed the polynomial feedback on the CRC top
bit alone. Formal verification (abc bmc3 counterexample) found a 3-bit
corruption that this variant fails to detect:

    packet  = [0x00500000, 0x03144628, 0x94ac94df, 0, 0]
    corrupt = payload[1] ^ 0x88100000   ->  same checksum (0x0760)

The fixed RTL uses the standard direct form (feedback keyed on
top-bit XOR data-bit). These tests pin the reference math that the
fixed RTL implements bit-for-bit.
"""

import random
import unittest

POLY = 0x1021


def crc16_update_rtl_buggy(crc, data):
    """The original Project 2 variant (kept only to document the finding)."""
    for bit in range(31, -1, -1):
        incoming = (data >> bit) & 1
        top = (crc >> 15) & 1
        crc = ((crc & 0x7FFF) << 1) | (incoming ^ top)
        if top:
            crc ^= POLY
    return crc & 0xFFFF


def crc16_update_fixed(crc, data):
    """Standard CRC-16/CCITT direct form — what the fixed RTL computes."""
    for bit in range(31, -1, -1):
        fb = ((crc >> 15) & 1) ^ ((data >> bit) & 1)
        crc = (crc & 0x7FFF) << 1
        if fb:
            crc ^= POLY
    return crc & 0xFFFF


def packet_crc(fn, words):
    crc = 0xFFFF
    for w in words:
        crc = fn(crc, w)
    return crc


class TestCrc16Finding(unittest.TestCase):
    PACKET = [0x00500000, 0x03144628, 0x94AC94DF, 0, 0]
    FLIP = 0x88100000  # 3-bit corruption mask from the counterexample trace

    def test_buggy_variant_misses_the_trace_counterexample(self):
        """Documents the bug: the old variant gives the same checksum."""
        good = packet_crc(crc16_update_rtl_buggy, self.PACKET)
        bad = self.PACKET[:]
        bad[2] ^= self.FLIP
        self.assertEqual(good, 0x0760)  # matches the formal trace
        self.assertEqual(packet_crc(crc16_update_rtl_buggy, bad), good)

    def test_fixed_crc_detects_the_trace_counterexample(self):
        good = packet_crc(crc16_update_fixed, self.PACKET)
        bad = self.PACKET[:]
        bad[2] ^= self.FLIP
        self.assertNotEqual(packet_crc(crc16_update_fixed, bad), good)

    def test_fixed_crc_golden_value(self):
        # Computed once from the reference and pinned here.
        self.assertEqual(packet_crc(crc16_update_fixed, self.PACKET), 0x8A64)

    def test_fixed_crc_detects_all_sampled_1_to_3_bit_errors(self):
        rng = random.Random(2026)
        for nbits in (1, 2, 3):
            for _ in range(2000):
                words = [rng.getrandbits(32) for _ in range(5)]
                good = packet_crc(crc16_update_fixed, words)
                bad = words[:]
                wi = rng.randrange(5)
                for pos in rng.sample(range(32), nbits):
                    bad[wi] ^= 1 << pos
                self.assertNotEqual(packet_crc(crc16_update_fixed, bad), good,
                                    f"{nbits}-bit error missed")


if __name__ == "__main__":
    unittest.main()
