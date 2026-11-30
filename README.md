![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/wokwi_test/badge.svg) ![](../../workflows/fpga/badge.svg)

UFIR Filter: unbiased FIR filter for clock TIE models
Unbiased FIR (UFIR) filter of order N=16 and degree-2 polynomial, designed in Verilog for the Tiny Tapeout GF shuttle (GlobalFoundries 180 nm). It receives signed 11-bit time interval error (TIE) samples and outputs the filtered estimate.

Project documentation

Features
Input: signed 11-bit TIE sample (two's complement).

Output: signed 10 bits (the 10 MSBs of a 12-bit internal result).

UFIR filter, N=16 samples, degree-2 polynomial, DC gain = 1.

Q2.12 coefficients (14-bit signed) stored in a ROM.

Bit-serial MAC without a multiplier, to fit in 1 tile (1x1).

Design clock: 10 MHz. Latency of ~193 cycles per sample (≈19 µs).

Pins
Pin	Direction	Function
ui[7:0]	Input	TIE_IN[7:0]
uio[2:0]	Input	TIE_IN[10:8]
uio[3]	Input	SAMPLE_VALID (1-cycle pulse)
uo[7:0]	Output	OUT[11:4]
uio[5:4]	Output	OUT[3:2]
uio[6]	Output	OUT_VALID (1 cycle when there is a result)
uio[7]	Output	BUSY
clk, rst_n	Input	Clock (10 MHz) and asynchronous active-low reset
Quick use
Apply reset (rst_n low for a few cycles). Wait for BUSY to go low (≈16 cleanup cycles).

Put the sample on TIE_IN[10:0] and give a 1-cycle pulse on SAMPLE_VALID.

Wait for OUT_VALID to go high and read OUT[11:2].

To obtain the value in the input units, multiply the 10-bit output by 4.

A SAMPLE_VALID while BUSY=1 is ignored.

Repository structure
Path	Content
src/project.v	Design (top tt_um_ufir_filter, UFIR core, and coefficient ROM)
test/tb.v	Testbench wrapper for cocotb
test/test.py	cocotb tests with bit-exact reference model
info.yaml	Tiny Tapeout configuration (top module, tiles, pinout)
docs/info.md	Project description for the datasheet
gen_coeffs.py	Generates ROM and coefficient list for any N
To change the filter order: python3 gen_coeffs.py <N>, paste the ROM into src/project.v, the list into test/test.py, and adjust .N(...) in the wrapper.

What is Tiny Tapeout?
Tiny Tapeout is an educational project that makes it easier and cheaper to fabricate digital and analog designs on a real chip.

To learn more: https://tinytapeout.com.

How it is built
GitHub Actions automatically generate the GDS with LibreLane and run the cocotb tests. To see the published result, enable GitHub Pages with source GitHub Actions (Settings → Pages).

Enable GitHub Pages

Resources
FAQ

Digital design lessons

How semiconductors work

Discord community

Local hardening

Next steps
Submit the design to the next shuttle.

Add photos or measurements of the chip when it arrives.
