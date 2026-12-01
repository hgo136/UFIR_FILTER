/*
 * ============================================================================
 * Proyecto: Filtro FIR Insesgado (UFIR) para Modelos TIE de Relojes
 * Top Module: tt_um_ufir_filter (Tiny Tapeout Wrapper)
 * Version compacta para 1 tile (N=16, MAC bit-serial)
 * Licencia: Apache-2.0
 * ============================================================================
 */

`default_nettype none

module tt_um_ufir_filter (
    input  wire [7:0] ui_in,    // Entradas dedicadas
    output wire [7:0] uo_out,   // Salidas dedicadas
    input  wire [7:0] uio_in,   // Pines bidireccionales (Entradas)
    output wire [7:0] uio_out,  // Pines bidireccionales (Salidas)
    output wire [7:0] uio_oe,   // Control de direccion (1 = Salida, 0 = Entrada)
    input  wire       ena,      // Habilitador global del chip (siempre 1)
    input  wire       clk,      // Reloj principal (10 MHz)
    input  wire       rst_n     // Reset asincrono activo en bajo
);

    // ------------------------------------------------------------------------
    // MAPEO DE ENTRADAS (11 bits TIE + 1 bit Control)
    //   ui_in[7:0]  -> tie_in[7:0]
    //   uio_in[2:0] -> tie_in[10:8]
    //   uio_in[3]   -> sample_valid (pulso de 1 ciclo; se ignora si busy=1)
    // ------------------------------------------------------------------------
    wire signed [10:0] tie_in;
    wire sample_valid;

    assign tie_in       = {uio_in[2:0], ui_in[7:0]};
    assign sample_valid = uio_in[3];

    // ------------------------------------------------------------------------
    // MAPEO DE SALIDAS
    //   uo_out[7:0]  -> filter_out[11:4]
    //   uio_out[5:4] -> filter_out[3:2]
    //   uio_out[6]   -> out_valid
    //   uio_out[7]   -> busy (tambien en 1 durante la limpieza tras el reset)
    // ------------------------------------------------------------------------
    wire signed [11:0] filter_out;
    wire out_valid;
    wire busy;

    assign uo_out       = filter_out[11:4];
    assign uio_out[3:0] = 4'b0000;
    assign uio_out[5:4] = filter_out[3:2];
    assign uio_out[6]   = out_valid;
    assign uio_out[7]   = busy;

    // uio[3:0] = entradas, uio[7:4] = salidas
    assign uio_oe = 8'b11110000;

    wire _unused = &{ena, uio_in[7:4], filter_out[1:0], 1'b0};

    ufir_filter #(
        .N(16),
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
// NUCLEO: UFIR secuencial con MAC bit-serial
//
// Idea: en lugar de un multiplicador 11x14 en paralelo, se procesa un plano de
// bits de las muestras a la vez (MSB primero, esquema de Horner):
//
//   y = sum_k c[k]*x[k] = sum_j 2^j * ( sum_k c[k]*x[k][j] ),  j = 10..0
//   (el bit 10 pesa -2^10 por ser complemento a dos)
//
// Cada ciclo solo se suma (o no) un coeficiente al acumulador: no hay
// multiplicador. Las muestras viven en un anillo que rota 1 posicion por ciclo,
// de modo que la muestra "actual" siempre esta en s[0] (sin mux de lectura).
//
// Anillo: s[0] = muestra mas reciente ... s[N-1] = la mas antigua.
// Latencia por muestra: (N-1) + IN_WIDTH*N + 1 ciclos  (N=16 -> 192 ciclos)
// ============================================================================
module ufir_filter #(
    parameter N           = 16,   // 3..32
    parameter IN_WIDTH    = 11,   // <= 16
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

    // Peor caso |acc| = sum|c| * 2^(IN_WIDTH-1) ~ 8e6 para N<=24 -> 26 bits bastan
    localparam ACC_W = 26;

    localparam [2:0] S_INIT  = 3'd0;  // limpia el anillo despues del reset
    localparam [2:0] S_IDLE  = 3'd1;
    localparam [2:0] S_ALIGN = 3'd2;  // rota N-1 veces para poner la nueva muestra en s[0]
    localparam [2:0] S_MAC   = 3'd3;  // IN_WIDTH planos x N taps
    localparam [2:0] S_DONE  = 3'd4;

    localparam [4:0] N_MINUS_1 = N - 1;
    localparam [4:0] N_MINUS_2 = N - 2;

    reg [2:0] state;
    reg [4:0] count;                         // tap actual (0..N-1)
    reg [3:0] plane;                         // plano de bits actual (IN_WIDTH-1..0)
    reg signed [ACC_W-1:0] acc;

    // Anillo de muestras (sin reset: se limpia en S_INIT)
    reg signed [IN_WIDTH-1:0] s [0:N-1];

    wire rot   = (state == S_INIT) || (state == S_ALIGN) || (state == S_MAC);
    wire clear = (state == S_INIT);
    wire load  = (state == S_IDLE) && sample_valid;

    integer i;
    always @(posedge clk) begin
        if (load) begin
            s[N-1] <= tie_in;                // sobrescribe la muestra mas antigua
        end else if (rot) begin
            for (i = 0; i < N-1; i = i + 1)
                s[i] <= s[i+1];
            s[N-1] <= clear ? {IN_WIDTH{1'b0}} : s[0];
        end
    end

    // ROM de coeficientes
    wire signed [COEFF_WIDTH-1:0] coeff;
    ufir_coeff_rom coeff_rom_inst (
        .addr(count),
        .coeff(coeff)
    );

    // Datapath MAC
    wire [IN_WIDTH-1:0] head = s[0];
    wire cur_bit   = head[plane];
    wire msb_plane = (plane == IN_WIDTH-1);

    wire signed [ACC_W-1:0] coeff_ext = {{(ACC_W-COEFF_WIDTH){coeff[COEFF_WIDTH-1]}}, coeff};
    wire signed [ACC_W-1:0] term      = cur_bit ? coeff_ext : {ACC_W{1'b0}};
    // Resta en el plano MSB: x ^ 1...1 + 1 = -x
    wire signed [ACC_W-1:0] term_x    = term ^ {ACC_W{msb_plane}};
    wire signed [ACC_W-1:0] acc_base  = (count == 5'd0) ? (acc <<< 1) : acc;
    wire signed [ACC_W-1:0] acc_next  = acc_base + term_x + {{(ACC_W-1){1'b0}}, msb_plane};

    // Redondeo: (acc + 0.5) >> 12; se conservan los OUT_WIDTH bits bajos
    wire signed [ACC_W-1:0] acc_round = (acc + 26'sd2048) >>> 12;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state      <= S_INIT;
            count      <= 5'd0;
            plane      <= 4'd0;
            acc        <= {ACC_W{1'b0}};
            busy       <= 1'b1;
            out_valid  <= 1'b0;
            filter_out <= {OUT_WIDTH{1'b0}};
        end else begin
            case (state)
                S_INIT: begin
                    busy <= 1'b1;
                    if (count == N_MINUS_1) begin
                        count <= 5'd0;
                        busy  <= 1'b0;
                        state <= S_IDLE;
                    end else begin
                        count <= count + 5'd1;
                    end
                end

                S_IDLE: begin
                    out_valid <= 1'b0;
                    if (sample_valid) begin
                        count <= 5'd0;
                        plane <= IN_WIDTH - 1;
                        acc   <= {ACC_W{1'b0}};
                        busy  <= 1'b1;
                        state <= S_ALIGN;
                    end else begin
                        busy <= 1'b0;
                    end
                end

                S_ALIGN: begin
                    if (count == N_MINUS_2) begin
                        count <= 5'd0;
                        state <= S_MAC;
                    end else begin
                        count <= count + 5'd1;
                    end
                end

                S_MAC: begin
                    acc <= acc_next;
                    if (count == N_MINUS_1) begin
                        count <= 5'd0;
                        if (plane == 4'd0)
                            state <= S_DONE;
                        else
                            plane <= plane - 4'd1;
                    end else begin
                        count <= count + 5'd1;
                    end
                end

                S_DONE: begin
                    filter_out <= acc_round[OUT_WIDTH-1:0];
                    out_valid  <= 1'b1;
                    busy       <= 1'b0;
                    state      <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule


// ============================================================================
// ROM de coeficientes UFIR (N=16, K=2, Q2.12, 14 bits con signo)
// Regenerar para otro N con:  python3 gen_coeffs.py <N>
// ============================================================================
module ufir_coeff_rom (
    input  wire [4:0] addr,
    output reg  signed [13:0] coeff
);

    always @(*) begin
        case (addr)
            5'd0:  coeff = 14'sh0714;  // 1812
            5'd1:  coeff = 14'sh055A;  // 1370
            5'd2:  coeff = 14'sh03D3;  // 979
            5'd3:  coeff = 14'sh027D;  // 637
            5'd4:  coeff = 14'sh015A;  // 346
            5'd5:  coeff = 14'sh0069;  // 105
            5'd6:  coeff = 14'sh3FAB;  // -85
            5'd7:  coeff = 14'sh3F1E;  // -226
            5'd8:  coeff = 14'sh3EC4;  // -316
            5'd9:  coeff = 14'sh3E9C;  // -356
            5'd10: coeff = 14'sh3EA6;  // -346
            5'd11: coeff = 14'sh3EE2;  // -286
            5'd12: coeff = 14'sh3F50;  // -176
            5'd13: coeff = 14'sh3FF1;  // -15
            5'd14: coeff = 14'sh00C4;  // 196
            5'd15: coeff = 14'sh01C9;  // 457
            default: coeff = 14'sh0000;
        endcase
    end

endmodule
