import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles

@cocotb.test()
async def test_ufir_filter(dut):
    dut._log.info("Iniciando prueba del filtro UFIR en Cocotb...")

    # Crear reloj a 10 MHz (periodo de 100 ns)
    clock = Clock(dut.clk, 100, units="ns")
    cocotb.start_soon(clock.start())

    # Aplicar Reset inicial activo en bajo
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)

    # Liberar Reset
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 5)

    # Muestra de prueba tie_in = 100 (0x64), sample_valid = 1 en bit 3 de uio_in (0x08)
    dut.ui_in.value = 100
    dut.uio_in.value = 0x08
    await ClockCycles(dut.clk, 1)

    # Retirar pulso de disparo
    dut.uio_in.value = 0

    # Esperar los 60 ciclos de reloj para la convolución secuencial + margen
    await ClockCycles(dut.clk, 65)

    dut._log.info(f"Estado de salida uo_out (MSBs): {dut.uo_out.value}")
    dut._log.info(f"Estado de salida uio_out: {dut.uio_out.value}")
    dut._log.info("¡Simulación del filtro UFIR finalizada con éxito en Tiny Tapeout!")
