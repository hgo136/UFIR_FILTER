/*
 * ============================================================================
 * Proyecto: Filtro FIR Insesgado (UFIR) para Modelos TIE de Relojes
 * Top Module: tt_um_ufir_filter (Tiny Tapeout Wrapper)
 * Licencia: Apache-2.0
 * ============================================================================
 */

`default_nettype none

module tt_um_ufir_filter (
    input  wire [7:0] ui_in,    // Entradas dedicadas
    output wire [7:0] uo_out,   // Salidas dedicadas
    input  wire [7:0] uio_in,   // Pines bidireccionales (Entradas)
    output wire [7:0] uio_out,  // Pines bidireccionales (Salidas)
    output wire [7:0] uio_oe,   // Control de dirección (1 = Salida, 0 = Entrada)
    input  wire       ena,      // Habilitador global del chip (siempre 1)
    input  wire       clk,      // Reloj principal (10 MHz)
    input  wire       rst_n     // Reset asíncrono activo en bajo
);

    // ------------------------------------------------------------------------
    // MAPEO DE ENTRADAS (11 bits TIE + 1 bit Control)
    // ------------------------------------------------------------------------
    // ui_in[7:0]   -> tie_in[7:0]   (8 bits LSB de entrada TIE con signo)
    // uio_in[2:0]  -> tie_in[10:8]  (3 bits MSB de entrada TIE con signo)
    // uio_in[3]    -> sample_valid  (Pulso de disparo de muestra)
    // ------------------------------------------------------------------------
    wire signed [10:0] tie_in;
    wire sample_valid;

    assign tie_in       = {uio_in[2:0], ui_in[7:0]};
    assign sample_valid = uio_in[3];

    // ------------------------------------------------------------------------
    // MAPEO DE SALIDAS (10 bits de Salida Filtrada + 2 Banderas de Estado)
    // ------------------------------------------------------------------------
    // uo_out[7:0]  -> filter_out[11:4] (8 bits MSB de la salida filtrada)
    // uio_out[5:4] -> filter_out[3:2]  (2 bits LSB adicionales)
    // uio_out[6]   -> out_valid        (Bandera de salida válida)
    // uio_out[7]   -> busy             (Bandera de cálculo en proceso)
    // ------------------------------------------------------------------------
    wire signed [11:0] filter_out;
    wire out_valid;
    wire busy;

    assign uo_out       = filter_out[11:4];
    assign uio_out[3:0] = 4'b0000;          // Entradas en uio[3:0]
    assign uio_out[5:4] = filter_out[3:2];  // LSBs de salida
    assign uio_out[6]   = out_valid;
    assign uio_out[7]   = busy;

    // Configuración del bus bidireccional:
    // uio[3:0] = Entradas (0)  -> uio_oe[3:0] = 4'b0000
    // uio[7:4] = Salidas (1)   -> uio_oe[7:4] = 4'b1111
    assign uio_oe = 8'b11110000;

    // Evitar advertencias de síntesis para señales no utilizadas
    wire _unused = &{ena, uio_in[7:4], filter_out[1:0], 1'b0};

    // ------------------------------------------------------------------------
    // INSTANCIACIÓN DEL NÚCLEO UFIR (N=60, IN=11, COEFF=14, OUT=12)
    // ------------------------------------------------------------------------
    ufir_filter #(
        .N(60),
        .IN_WIDTH(11),
        .COEFF_WIDTH(14),
        .OUT_WIDTH(12)
    ) ufir_inst (
        .clk(clk),
        .rst_n(rst_n),
        .sample_valid(sample_valid),
        .tie_in(tie_in),
        .out_valid(out_valid),
        .busy(busy),
        .filter_out(filter_out)
    );

endmodule


// ============================================================================
// MÓDULO NÚCLEO: Filtro FIR Insesgado Secuencial
// ============================================================================
module ufir_filter #(
    parameter N           = 60,
    parameter IN_WIDTH    = 11,
    parameter COEFF_WIDTH = 14,
    parameter OUT_WIDTH   = 12
)(
    input  wire clk,
    input  wire rst_n,
    input  wire sample_valid,
    input  wire signed [IN_WIDTH-1:0] tie_in,
    output reg  out_valid,
    output reg  busy,
    output reg  signed [OUT_WIDTH-1:0] filter_out
);

    localparam STATE_IDLE = 2'b00;
    localparam STATE_CALC = 2'b01;
    localparam STATE_DONE = 2'b10;

    localparam [5:0] N_MINUS_1 = N - 1;

    reg [1:0] state;

    reg signed [IN_WIDTH-1:0] ram [0:N-1];
    reg [5:0] wr_ptr;
    reg [5:0] rd_ptr;
    reg [5:0] count;
    reg signed [28:0] acc;

    wire [5:0] rom_addr = count;
    wire signed [COEFF_WIDTH-1:0] rom_coeff;

    ufir_coeff_rom coeff_rom_inst (
        .addr(rom_addr),
        .coeff(rom_coeff)
    );

    wire signed [IN_WIDTH+COEFF_WIDTH-1:0] mult_result;
    assign mult_result = ram[rd_ptr] * rom_coeff;

    integer i;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state      <= STATE_IDLE;
            wr_ptr     <= 6'd0;
            rd_ptr     <= 6'd0;
            count      <= 6'd0;
            acc        <= 29'sd0;
            busy       <= 1'b0;
            out_valid  <= 1'b0;
            filter_out <= {OUT_WIDTH{1'b0}};

            for (i = 0; i < N; i = i + 1)
                ram[i] <= {IN_WIDTH{1'b0}};
        end else begin
            case (state)
                STATE_IDLE: begin
                    out_valid <= 1'b0;
                    if (sample_valid) begin
                        ram[wr_ptr] <= tie_in;
                        rd_ptr      <= wr_ptr;

                        if (wr_ptr == N_MINUS_1)
                            wr_ptr <= 6'd0;
                        else
                            wr_ptr <= wr_ptr + 1'b1;

                        count <= 6'd0;
                        acc   <= 29'sd0;
                        busy  <= 1'b1;
                        state <= STATE_CALC;
                    end else begin
                        busy <= 1'b0;
                    end
                end

                STATE_CALC: begin
                    acc <= acc + mult_result;

                    if (rd_ptr == 6'd0)
                        rd_ptr <= N_MINUS_1;
                    else
                        rd_ptr <= rd_ptr - 1'b1;

                    if (count == N_MINUS_1)
                        state <= STATE_DONE;
                    else
                        count <= count + 1'b1;
                end

                STATE_DONE: begin
                    filter_out <= (acc + 29'sd2048) >>> 12;
                    out_valid  <= 1'b1;
                    busy       <= 1'b0;
                    state      <= STATE_IDLE;
                end

                default: state <= STATE_IDLE;
            endcase
        end
    end

endmodule


// ============================================================================
// MÓDULO ROM: Coeficientes UFIR (N=60, K=2, Q2.12 de 14 bits)
// ============================================================================
module ufir_coeff_rom (
    input  wire [5:0] addr,
    output reg  signed [13:0] coeff
);

    always @(*) begin
        case (addr)
            6'd0:  coeff = 14'sh0241;
            6'd1:  coeff = 14'sh0219;
            6'd2:  coeff = 14'sh01F4;
            6'd3:  coeff = 14'sh01D0;
            6'd4:  coeff = 14'sh01AD;
            6'd5:  coeff = 14'sh018B;
            6'd6:  coeff = 14'sh016B;
            6'd7:  coeff = 14'sh014B;
            6'd8:  coeff = 14'sh012D;
            6'd9:  coeff = 14'sh010F;
            6'd10: coeff = 14'sh00F3;
            6'd11: coeff = 14'sh00D7;
            6'd12: coeff = 14'sh00BD;
            6'd13: coeff = 14'sh00A4;
            6'd14: coeff = 14'sh008C;
            6'd15: coeff = 14'sh0075;
            6'd16: coeff = 14'sh005F;
            6'd17: coeff = 14'sh004A;
            6'd18: coeff = 14'sh0037;
            6'd19: coeff = 14'sh0024;
            6'd20: coeff = 14'sh0013;
            6'd21: coeff = 14'sh0002;
            6'd22: coeff = 14'sh3FF3;
            6'd23: coeff = 14'sh3FE4;
            6'd24: coeff = 14'sh3FD7;
            6'd25: coeff = 14'sh3FCB;
            6'd26: coeff = 14'sh3FC0;
            6'd27: coeff = 14'sh3FB6;
            6'd28: coeff = 14'sh3FAD;
            6'd29: coeff = 14'sh3FA5;
            6'd30: coeff = 14'sh3F9F;
            6'd31: coeff = 14'sh3F99;
            6'd32: coeff = 14'sh3F94;
            6'd33: coeff = 14'sh3F91;
            6'd34: coeff = 14'sh3F8F;
            6'd35: coeff = 14'sh3F8D;
            6'd36: coeff = 14'sh3F8D;
            6'd37: coeff = 14'sh3F8E;
            6'd38: coeff = 14'sh3F90;
            6'd39: coeff = 14'sh3F93;
            6'd40: coeff = 14'sh3F97;
            6'd41: coeff = 14'sh3F9C;
            6'd42: coeff = 14'sh3FA3;
            6'd43: coeff = 14'sh3FAA;
            6'd44: coeff = 14'sh3FB2;
            6'd45: coeff = 14'sh3FBC;
            6'd46: coeff = 14'sh3FC6;
            6'd47: coeff = 14'sh3FD2;
            6'd48: coeff = 14'sh3FDF;
            6'd49: coeff = 14'sh3FED;
            6'd50: coeff = 14'sh3FFC;
            6'd51: coeff = 14'sh000C;
            6'd52: coeff = 14'sh001D;
            6'd53: coeff = 14'sh002F;
            6'd54: coeff = 14'sh0042;
            6'd55: coeff = 14'sh0057;
            6'd56: coeff = 14'sh006C;
            6'd57: coeff = 14'sh0083;
            6'd58: coeff = 14'sh009A;
            6'd59: coeff = 14'sh00B3;
            default: coeff = 14'sh0000;
        endcase
    end

endmodule
