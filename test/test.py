# SPDX-License-Identifier: Apache-2.0
# Pruebas cocotb para tt_um_ufir_filter (UFIR, N=60, entrada 11 bits, salida 12 bits)

import random

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge

N = 60
SAMPLE_VALID = 1 << 3          # uio_in[3]
TIMEOUT_CYCLES = N + 20        # el filtro tarda ~62 ciclos por muestra

# Coeficientes de la ROM (Q2.12, con signo). Suma = 4096 -> ganancia DC = 1
COEFFS = [
    577, 537, 500, 464, 429, 395, 363, 331, 301, 271, 243, 215, 189, 164, 140,
    117, 95, 74, 55, 36, 19, 2, -13, -28, -41, -53, -64, -74, -83, -91, -97,
    -103, -108, -111, -113, -115, -115, -114, -112, -109, -105, -100, -93, -86,
    -78, -68, -58, -46, -33, -19, -4, 12, 29, 47, 66, 87, 108, 131, 154, 179,
]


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
    await ClockCycles(dut.clk, 2)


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
    await reset(dut)
    await FallingEdge(dut.clk)

    assert int(dut.uio_oe.value) == 0xF0, "uio[7:4] salidas, uio[3:0] entradas"
    assert (int(dut.uio_out.value) >> 6) & 1 == 0, "out_valid debe ser 0 tras reset"
    assert (int(dut.uio_out.value) >> 7) & 1 == 0, "busy debe ser 0 tras reset"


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
