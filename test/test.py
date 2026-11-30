# SPDX-License-Identifier: Apache-2.0
# Pruebas cocotb para tt_um_ufir_filter (UFIR, N=16, entrada 11 bits, salida 12 bits)

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge

N = 16
IN_WIDTH = 11
SAMPLE_VALID = 1 << 3          # uio_in[3]
TIMEOUT_CYCLES = IN_WIDTH * N + N + 40   # el filtro tarda ~193 ciclos por muestra
INIT_CYCLES = N + 6            # limpieza del anillo tras el reset (busy=1)

# Coeficientes de la ROM (Q2.12, con signo). Suma = 4096 -> ganancia DC = 1
# Regenerar con: python3 gen_coeffs.py 16
COEFFS = [1812, 1370, 979, 637, 346, 105, -85, -226, -316, -356, -346, -286, -176, -15, 196, 457]


def wrap_signed(value, bits):
    value &= (1 << bits) - 1
    return value - (1 << bits) if value & (1 << (bits - 1)) else value


class UfirModel:
    """Modelo de referencia bit-exacto del filtro."""

    def __init__(self):
        self.hist = [0] * N          # hist[0] = muestra más reciente

    def push(self, sample):
        self.hist = [sample] + self.hist[:-1]
        acc = sum(c * x for c, x in zip(COEFFS, self.hist))
        out12 = wrap_signed((acc + 2048) >> 12, 12)
        return out12 >> 2            # solo salen filter_out[11:2] (10 bits)


def read_out10(dut):
    """Reconstruye filter_out[11:2] desde uo_out y uio_out[5:4]."""
    raw = (int(dut.uo_out.value) << 2) | ((int(dut.uio_out.value) >> 4) & 0x3)
    return wrap_signed(raw, 10)


async def reset(dut):
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 5)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, INIT_CYCLES)   # espera a que termine la limpieza (busy -> 0)


async def send_sample(dut, sample):
    """Envía una muestra (11 bits con signo) y devuelve la salida de 10 bits."""
    s = sample & 0x7FF
    dut.ui_in.value = s & 0xFF
    dut.uio_in.value = ((s >> 8) & 0x7) | SAMPLE_VALID
    await ClockCycles(dut.clk, 1)                 # sample_valid dura 1 ciclo
    dut.uio_in.value = (s >> 8) & 0x7

    for _ in range(TIMEOUT_CYCLES):
        await FallingEdge(dut.clk)
        if (int(dut.uio_out.value) >> 6) & 1:     # out_valid
            result = read_out10(dut)
            await ClockCycles(dut.clk, 2)
            return result
    assert False, "Timeout: out_valid nunca se activó"


@cocotb.test()
async def test_reset_y_pines(dut):
    cocotb.start_soon(Clock(dut.clk, 100, unit="ns").start())   # 10 MHz
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 5)
    dut.rst_n.value = 1
    await FallingEdge(dut.clk)
    assert (int(dut.uio_out.value) >> 7) & 1 == 1, "busy=1 mientras se limpia el anillo"

    await ClockCycles(dut.clk, INIT_CYCLES)
    await FallingEdge(dut.clk)
    assert int(dut.uio_oe.value) == 0xF0, "uio[7:4] salidas, uio[3:0] entradas"
    assert (int(dut.uio_out.value) >> 6) & 1 == 0, "out_valid debe ser 0 tras reset"
    assert (int(dut.uio_out.value) >> 7) & 1 == 0, "busy debe bajar al terminar la limpieza"


@cocotb.test()
async def test_busy_y_valid(dut):
    cocotb.start_soon(Clock(dut.clk, 100, unit="ns").start())
    await reset(dut)

    dut.ui_in.value = 50
    dut.uio_in.value = SAMPLE_VALID
    await ClockCycles(dut.clk, 1)
    dut.uio_in.value = 0
    await FallingEdge(dut.clk)
    await FallingEdge(dut.clk)
    assert (int(dut.uio_out.value) >> 7) & 1 == 1, "busy debe estar en 1 durante el cálculo"

    for _ in range(TIMEOUT_CYCLES):
        await FallingEdge(dut.clk)
        if (int(dut.uio_out.value) >> 6) & 1:
            break
    else:
        assert False, "Timeout esperando out_valid"
    await FallingEdge(dut.clk)
    assert (int(dut.uio_out.value) >> 7) & 1 == 0, "busy debe bajar al terminar"


@cocotb.test()
async def test_escalon(dut):
    """Muestra 100 tras reset: salida esperada = 100*577/4096 -> modelo."""
    cocotb.start_soon(Clock(dut.clk, 100, unit="ns").start())
    await reset(dut)

    model = UfirModel()
    got = await send_sample(dut, 100)
    exp = model.push(100)
    dut._log.info(f"escalon: salida={got} esperado={exp}")
    assert got == exp


@cocotb.test()
async def test_secuencia_aleatoria(dut):
    """Muestras positivas y negativas comparadas con el modelo bit a bit."""
    cocotb.start_soon(Clock(dut.clk, 100, unit="ns").start())
    await reset(dut)

    random.seed(1234)
    model = UfirModel()
    muestras = [-1024, 1023, 0, -1, 1, 500, -500] + [random.randint(-1024, 1023) for _ in range(8)]
    for s in muestras:
        got = await send_sample(dut, s)
        exp = model.push(s)
        assert got == exp, f"muestra={s}: salida={got}, esperado={exp}"


@cocotb.test()
async def test_ganancia_dc(dut):
    """Con entrada constante, tras N muestras la salida converge a la entrada (ganancia 1)."""
    cocotb.start_soon(Clock(dut.clk, 100, unit="ns").start())
    await reset(dut)

    model = UfirModel()
    for _ in range(N):
        got = await send_sample(dut, 200)
        exp = model.push(200)
        assert got == exp
    # 200 >> 2 = 50 (la salida expone 10 bits: filter_out[11:2])
    assert got == 50, f"ganancia DC inesperada: {got}"


@cocotb.test()
async def test_muestra_ignorada_si_busy(dut):
    """Un sample_valid mientras busy=1 no debe alterar el resultado."""
    cocotb.start_soon(Clock(dut.clk, 100, unit="ns").start())
    await reset(dut)

    model = UfirModel()
    dut.ui_in.value = 80
    dut.uio_in.value = SAMPLE_VALID
    await ClockCycles(dut.clk, 1)
    dut.ui_in.value = 33                           # dato distinto, con valid a 1 mientras busy
    await ClockCycles(dut.clk, 20)
    dut.uio_in.value = 0

    for _ in range(TIMEOUT_CYCLES):
        await FallingEdge(dut.clk)
        if (int(dut.uio_out.value) >> 6) & 1:
            break
    else:
        assert False, "Timeout esperando out_valid"
    got = read_out10(dut)
    exp = model.push(80)
    assert got == exp, f"salida={got}, esperado={exp}"
