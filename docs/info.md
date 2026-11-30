## How it works

The UFIR Filter for Clock TIE Models is a digital 16-tap unbiased finite impulse response (UFIR) estimator based on a degree-2 polynomial model. It processes signed 11-bit time interval error (TIE) samples from an external clock measurement system.

The 16 most recent samples are stored in a rotating register ring. A ROM stores the original signed 14-bit Q2.12 coefficients, ordered from newest to oldest:

`1812, 1370, 979, 637, 346, 105, -85, -226, -316, -356, -346, -286, -176, -15, 196, 457`

The integer coefficients sum to 4096, giving unity DC gain before output quantization. The degree-2 polynomial moment conditions are approximate after coefficient quantization.

A bit-serial multiply-accumulate (MAC) implements the FIR dot product using Horner's rule and a signed 26-bit accumulator. It processes 11 bit planes, most significant first, with 16 coefficient operations per plane. The sign plane is subtracted to account for two's-complement inputs. No parallel multiplier is used. The internal 12-bit result is obtained by adding 2048 to the accumulator and applying an arithmetic right shift of 12 bits. Only result bits [11:2] are exposed, forming a signed 10-bit output with a resolution of four input counts.

Applications include clock timing noise estimation, GNSS timing experiments and digital instrumentation. Attenuation of GPS sawtooth error depends on the sampling rate and noise spectrum; it is not guaranteed by the hardware alone.

## How to test

- Supply a 10 MHz clock. Assert the asynchronous active-low reset rst_n, then release it and allow 16 rising edges for initialization. BUSY goes low when the sample history has been cleared.
- With BUSY low, place the signed 11-bit sample on ui[7:0] and uio[2:0]. Assert SAMPLE_VALID (uio[3]) for one rising edge.
- BUSY goes high. SAMPLE_VALID pulses while BUSY is high are ignored.
- Wait 192 additional rising edges: 15 alignment cycles, 176 MAC cycles and one result cycle. OUT_VALID pulses high for one cycle and BUSY goes low.
- Read the signed 10-bit word by concatenating uo[7:0] with uio[5:4]. Multiply the signed value by four to express the quantized result in input counts.
- Repeat for the next sample. The first 15 outputs use a partially zero-filled history.

After reset, a single sample of 100 produces an output of 11 (44 input counts). Sixteen consecutive samples of 200 produce a steady output of 50 (200 input counts).

The original cocotb suite contains six tests covering reset, pin directions, BUSY and OUT_VALID, the initial response, random signed samples, DC gain and ignored samples during processing. RTL and gate-level simulations passed all six tests for revision 10a7f2cd.

## External hardware

A host MCU, FPGA or digital test system provides the clock, reset and signed TIE samples and reads the filtered result. A separate time interval measurement system is required for physical clock signals. The ASIC does not contain an analog time measurement circuit or a GNSS receiver. Use compatible logic levels and a common ground.
