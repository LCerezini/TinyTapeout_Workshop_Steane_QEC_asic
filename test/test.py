# SPDX-FileCopyrightText: © 2024 Tiny Tapeout
# SPDX-License-Identifier: Apache-2.0

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, Timer

CMD_READ_FRAME = 0b111111
CMD_READ_MISR  = 0b111010
CMD_READ_STATS = 0b111011
CMD_CLEAR_ALL  = 0b111000

BIST_ENABLE = 1 << 7
BIST_INJECT = (1 << 7) | (1 << 6)
LFSR_SEED = 0xACE1
LFSR_POLY = 0xB400


def expected_corr(syn: int) -> int:
    if not 0 <= syn <= 7:
        raise ValueError(f"syndrome out of range: {syn}")
    return 0 if syn == 0 else (1 << (syn - 1))


def calc_syndrome(corr: int) -> int:
    b = [(corr >> bit) & 1 for bit in range(7)]
    s0 = b[0] ^ b[2] ^ b[4] ^ b[6]
    s1 = b[1] ^ b[2] ^ b[5] ^ b[6]
    s2 = b[3] ^ b[4] ^ b[5] ^ b[6]
    return (s2 << 2) | (s1 << 1) | s0


def lfsr_step(value: int) -> int:
    return ((value >> 1) ^ LFSR_POLY) & 0xFFFF if (value & 1) else (value >> 1)


def expected_clean_bist_signature(cycles: int) -> int:
    lfsr = LFSR_SEED
    misr = 0

    for _ in range(cycles):
        syn_x = lfsr & 0x7
        syn_z = (lfsr >> 3) & 0x7
        corr_x = expected_corr(syn_x)
        corr_z = expected_corr(syn_z)

        mismatch = (
            calc_syndrome(corr_x) != syn_x
            or calc_syndrome(corr_z) != syn_z
        )
        misr_in = (int(mismatch) << 15) | (corr_z << 8) | corr_x

        misr = lfsr_step(misr) ^ misr_in
        lfsr = lfsr_step(lfsr)

    return misr & 0xFFFF


async def step_cycles(dut, cycles: int = 1) -> None:
    if cycles < 0:
        raise ValueError("cycles must be non-negative")
    if cycles:
        await ClockCycles(dut.clk, cycles)
        await Timer(2, unit="ns")


async def read_outputs(dut):
    return int(dut.uo_out.value), int(dut.uio_out.value)


async def exec_cmd(dut, cmd: int):
    dut.ui_in.value = cmd & 0x3F
    await step_cycles(dut, 1)
    outputs = await read_outputs(dut)
    dut.ui_in.value = 0
    return outputs


async def send_syndrome(dut, syn_z: int, syn_x: int):
    if not (0 <= syn_x <= 7 and 0 <= syn_z <= 7):
        raise ValueError("syndromes must be 0..7")

    dut.ui_in.value = (1 << 6) | (syn_z << 3) | syn_x
    await step_cycles(dut, 1)
    outputs = await read_outputs(dut)
    dut.ui_in.value = 0
    return outputs


async def read_misr(dut):
    uo_low, uio_misr = await exec_cmd(dut, CMD_READ_MISR)
    uo_stats, uio_stats = await exec_cmd(dut, CMD_READ_STATS)

    assert ((uo_low >> 7) & 1) == 1, "CMD_READ_MISR must assert valid"
    assert ((uo_stats >> 7) & 1) == 1, "CMD_READ_STATS must assert valid"

    signature = (
        ((uio_stats & 0x03) << 14)
        | ((uio_misr & 0x7F) << 7)
        | (uo_low & 0x7F)
    )
    bist_fail = (uio_misr >> 7) & 1
    return signature, bist_fail


@cocotb.test()
async def test_project(dut):
    dut._log.info("Start")

    # 50 MHz clock (20 ns period)
    clock = Clock(dut.clk, 20, unit="ns")
    cocotb.start_soon(clock.start())

    # Reset check
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await step_cycles(dut, 5)

    uo, uio = await read_outputs(dut)
    assert int(dut.uio_oe.value) == 0xFF, "uio_oe must be 0xFF"
    assert uo == 0x00, f"uo_out should be 0 during reset, got 0x{uo:02X}"
    assert uio == 0x00, f"uio_out should be 0 during reset, got 0x{uio:02X}"

    dut.rst_n.value = 1
    await step_cycles(dut, 1)

    # All 64 (syn_z, syn_x) pairs + 1-cycle latency
    for syn_z in range(8):
        for syn_x in range(8):
            await exec_cmd(dut, CMD_CLEAR_ALL)
            uo, uio = await send_syndrome(dut, syn_z, syn_x)

            valid = (uo >> 7) & 1
            x_corr = uo & 0x7F
            flag = (uio >> 7) & 1
            z_corr = uio & 0x7F

            exp_x = expected_corr(syn_x)
            exp_z = expected_corr(syn_z)
            exp_flag = int(syn_x != 0 and syn_z != 0 and syn_x != syn_z)

            assert valid == 1, f"valid not set for ({syn_z:03b}, {syn_x:03b})"
            assert x_corr == exp_x, f"x_corr mismatch for ({syn_z:03b}, {syn_x:03b})"
            assert z_corr == exp_z, f"z_corr mismatch for ({syn_z:03b}, {syn_x:03b})"
            assert flag == exp_flag, f"flag mismatch for ({syn_z:03b}, {syn_x:03b})"

            # valid should drop back to 0 on the next idle cycle
            await step_cycles(dut, 1)
            uo_idle, _ = await read_outputs(dut)
            assert ((uo_idle >> 7) & 1) == 0, "valid should be 0 when idle"

    # Pauli frame XOR accumulation, cancellation, and event count
    await exec_cmd(dut, CMD_CLEAR_ALL)
    await send_syndrome(dut, 0b000, 0b001)  # X on q0
    await send_syndrome(dut, 0b010, 0b000)  # Z on q1
    await send_syndrome(dut, 0b000, 0b011)  # X on q2
    await send_syndrome(dut, 0b000, 0b001)  # X on q0 again (cancels out)

    uo_pf, uio_pf = await exec_cmd(dut, CMD_READ_FRAME)
    assert ((uo_pf >> 7) & 1) == 1, "CMD_READ_FRAME must assert valid"
    assert (uo_pf & 0x7F) == 0b0000100, f"pf_x got {uo_pf & 0x7F:07b}, expected 0000100"
    assert (uio_pf & 0x7F) == 0b0000010, f"pf_z got {uio_pf & 0x7F:07b}, expected 0000010"
    assert ((uio_pf >> 7) & 1) == 0, "unexpected sticky anomaly"

    uo_stats, uio_stats = await exec_cmd(dut, CMD_READ_STATS)
    assert ((uo_stats >> 7) & 1) == 1, "CMD_READ_STATS must assert valid"
    corr_count = (((uio_stats >> 7) & 1) << 7) | (uo_stats & 0x7F)
    assert corr_count == 4, f"expected 4 events, got {corr_count}"

    # Repeated nonzero syndrome on back-to-back strobes triggers anomaly
    _, uio_repeat = await send_syndrome(dut, 0b000, 0b001)
    assert ((uio_repeat >> 7) & 1) == 1, "repeated syndrome should set anomaly"

    _, uio_frame_after_repeat = await exec_cmd(dut, CMD_READ_FRAME)
    assert ((uio_frame_after_repeat >> 7) & 1) == 1, "sticky anomaly should stay set"

    # Clear command resets frame, stats, and sticky anomaly
    await exec_cmd(dut, CMD_CLEAR_ALL)
    uo_pf, uio_pf = await exec_cmd(dut, CMD_READ_FRAME)
    assert (uo_pf & 0x7F) == 0 and (uio_pf & 0x7F) == 0, "frame not cleared"
    assert ((uio_pf >> 7) & 1) == 0, "sticky anomaly not cleared"

    uo_stats, uio_stats = await exec_cmd(dut, CMD_READ_STATS)
    corr_count = (((uio_stats >> 7) & 1) << 7) | (uo_stats & 0x7F)
    assert corr_count == 0, "event counter not cleared"

    # Clean BIST run and MISR signature check
    await exec_cmd(dut, CMD_CLEAR_ALL)
    dut.ui_in.value = BIST_ENABLE
    lfsr_ref = LFSR_SEED
    bist_cycles = 64

    for cycle in range(bist_cycles):
        syn_x_ref = lfsr_ref & 0x7
        syn_z_ref = (lfsr_ref >> 3) & 0x7
        await step_cycles(dut, 1)
        uo_bist, uio_bist = await read_outputs(dut)

        assert ((uo_bist >> 7) & 1) == 1, f"BIST valid low at cycle {cycle}"
        assert (uo_bist & 0x7F) == expected_corr(syn_x_ref), f"BIST X mismatch at cycle {cycle}"
        assert (uio_bist & 0x7F) == expected_corr(syn_z_ref), f"BIST Z mismatch at cycle {cycle}"
        assert ((uio_bist >> 7) & 1) == 0, f"unexpected BIST fail at cycle {cycle}"
        lfsr_ref = lfsr_step(lfsr_ref)

    dut.ui_in.value = 0
    clean_sig, clean_fail = await read_misr(dut)
    assert clean_fail == 0, "clean BIST should not fail"
    assert clean_sig == expected_clean_bist_signature(bist_cycles), "MISR signature mismatch"
    assert clean_sig != 0, "MISR signature should not be zero"

    # Inject fault on X path (seed 0xACE1 has bit 6 = 1)
    await exec_cmd(dut, CMD_CLEAR_ALL)
    assert ((LFSR_SEED >> 6) & 1) == 1
    dut.ui_in.value = BIST_INJECT
    await step_cycles(dut, 1)
    uo_fault, uio_fault = await read_outputs(dut)
    assert ((uo_fault >> 7) & 1) == 1 and ((uio_fault >> 7) & 1) == 1
    dut.ui_in.value = 0

    _, x_fault_fail = await read_misr(dut)
    assert x_fault_fail == 1, "X-path fault should set bist_fail"

    # Inject fault on Z path (2 BIST steps from 0xACE1 gives bit 6 = 0)
    await exec_cmd(dut, CMD_CLEAR_ALL)
    dut.ui_in.value = BIST_ENABLE
    await step_cycles(dut, 2)
    dut.ui_in.value = BIST_INJECT
    await step_cycles(dut, 1)
    uo_fault, uio_fault = await read_outputs(dut)
    assert ((uo_fault >> 7) & 1) == 1 and ((uio_fault >> 7) & 1) == 1
    dut.ui_in.value = 0

    _, z_fault_fail = await read_misr(dut)
    assert z_fault_fail == 1, "Z-path fault should set bist_fail"

    # Clear resets BIST failure and MISR
    await exec_cmd(dut, CMD_CLEAR_ALL)
    cleared_sig, cleared_fail = await read_misr(dut)
    assert cleared_fail == 0 and cleared_sig == 0

    dut._log.info("All tests passed")
