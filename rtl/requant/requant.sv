// Requantiser: N accumulators to N bytes per cycle
`default_nettype none
module requant import array_pkg::*, requant_pkg::*; (
    input logic i_clk,
    input logic i_rstn,
    input logic i_valid,
    input logic [p_N*p_ACC_W-1:0] i_acc,
    input rq_t i_rq,
    output logic [p_row_w-1:0] o_res
);

localparam int N = p_N;
localparam int DW = p_DW;
localparam int ACC_W = p_ACC_W;
localparam int SW = p_rq_shift_w;
localparam int TW = DW + 1;
localparam int LAST = N + p_rq_lat - 1;

// Stage age follows a row across columns, including bubbles between jobs.
// age[0] qualifies the column-zero adder. Only the validity state needs reset.
logic [LAST:0] age;
logic [LAST:1] valid_q;
assign age = {valid_q, i_valid};
always_ff @(posedge i_clk)
    valid_q <= i_rstn ? age[LAST-1:0] : '0;

// Each column's registered Booth digits also feed the next column.
// Shift and zero point travel through three and four stages, respectively.
digits_t d [N];
logic [SW-1:0] shifts [N+3];
logic signed [DW-1:0] zeros [N+4];
assign shifts[0] = i_rq.shift;
assign zeros[0] = i_rq.zp;
for (genvar j = 0; j < N+3; j++) begin : g_meta
    logic clk;
    OPENROAD_CLKGATE #(.X(2)) u_cg (.CK(i_clk), .E(age[j]), .GCK(clk));
    if (j < N+2) begin : g_shift
        logic [SW-1:0] shift_q;
        always_ff @(posedge clk) shift_q <= shifts[j];
        assign shifts[j+1] = shift_q;
    end
    logic signed [DW-1:0] zero_q;
    always_ff @(posedge clk) zero_q <= zeros[j];
    assign zeros[j+1] = zero_q;
end

// Delay slots on a diagonal consume the same row. Split every eight columns to limit each
// clock gate to 64 byte-pipeline flops.
logic [N-1:0] desk_clk [N/8];
for (genvar b = 0; b < N/8; b++) begin : g_bank
    for (genvar j = 0; j < N; j++) begin : g_age
        if (j >= b*8) begin : g_used
            OPENROAD_CLKGATE #(.VT("L"), .X(8)) u_cg (
                .CK(i_clk), .E(age[p_rq_lat+j]), .GCK(desk_clk[b][j]));
        end else begin : g_idle
            assign desk_clk[b][j] = 1'b0;
        end
    end
end

for (genvar C = 0; C < N; C++) begin : g_col
    logic clk1, clk4, clk5;
    digits_t d1, next_digits;
    logic [SW-1:0] shift3;
    logic signed [DW-1:0] zp4;
    if (C == 0) begin : g_first
        assign next_digits = digits(i_rq.mult);
    end else begin : g_forward
        assign next_digits = d[C-1];
    end
    assign d[C] = d1;
    assign shift3 = shifts[C+3];
    assign zp4 = zeros[C+4];

    OPENROAD_CLKGATE #(.X(5)) u_cg1 (.CK(i_clk), .E(age[C]), .GCK(clk1));
    OPENROAD_CLKGATE #(.X(1)) u_cg4 (.CK(i_clk), .E(age[C+3]), .GCK(clk4));
    OPENROAD_CLKGATE #(.X(1)) u_cg5 (.CK(i_clk), .E(age[C+4]), .GCK(clk5));
    always_ff @(posedge clk1) d1 <= next_digits;

    logic signed [ACC_W-1:0] acc1;
    cs_t p2;
    logic signed [XW-1:0] x3;
    logic signed [XW:0] coarse;
    logic [TW+6:0] t;
    logic round_bit, fits;
    logic [TW-1:0] t4;
    logic r4;
    logic signed [TW:0] y;
    logic [TW+1:0] y2;
    logic unused_y2;
    logic [DW-1:0] res5;
    logic clk_c2, clk_c3;

    OPENROAD_CLKGATE #(.X(8)) u_cg_c2 (.CK(i_clk), .E(age[C+1]), .GCK(clk_c2));        // p2
    OPENROAD_CLKGATE #(.X(4)) u_cg_c3 (.CK(i_clk), .E(age[C+2]), .GCK(clk_c3));        // x3

    // Stage 1: capture.
    always_ff @(posedge clk1) begin
        acc1 <= i_acc[C*ACC_W +: ACC_W];
    end

    // Stage 2: multiply in carry-save form.
`ifndef RQ_P2_POSITIVE
    // Store inverted values (FAx1 SN/CON); QN provides the true sum and carry.
    cs_t p2_n;
    always_ff @(posedge clk_c2) begin
        p2_n <= ~product(acc1, d1);
    end
    assign p2 = ~p2_n;
`else
    always_ff @(posedge clk_c2) begin
        p2 <= product(acc1, d1);
    end
`endif

    // Stage 3: resolve the carry-save representation.
    always_ff @(posedge clk_c3) begin
        x3 <= p2.s + p2.c;
    end

    // Coarse shift by bytes. Only TW + 7 bits and the rounding bit can reach the fine-shift
    // output; check the remaining bits in parallel.
    assign coarse = $signed({x3, 1'b0}) >>> {shift3[SW-1:3], 3'b000};
    assign {t, round_bit} = $signed(coarse[TW+7:0]) >>> shift3[2:0];
    assign fits = ((&coarse[XW:TW+7]) && (&t[TW+6:TW-1])) ||
                  (!(|coarse[XW:TW+7]) && !(|t[TW+6:TW-1]));
    always_ff @(posedge clk4) begin
        r4 <= round_bit;
        t4 <= fits ? t[TW-1:0] : {x3[XW-1], {(TW-1){~x3[XW-1]}}};
    end

    // Stage 5: add zp and the rounding bit as carry-in, then saturate to DW.
    assign y2 = {(TW+1)'($signed(t4)), 1'b1} + {(TW+1)'(zp4), r4};
    assign y = y2[TW+1:1];
    assign unused_y2 = y2[0];

    always_ff @(posedge clk5) begin
        if (y[TW:DW-1] == '0 || y[TW:DW-1] == '1) begin
            res5 <= y[DW-1:0];
        end else begin
            res5 <= {y[TW], {(DW-1){~y[TW]}}};
        end
    end

    delay_line #(.W(DW), .DEPTH(N-C)) u_bytes (
        .i_clk(desk_clk[C/8][N-1:C]), .i_d(res5),
        .o_q(o_res[C*DW +: DW])
    );
end

if (N % 8 != 0 || ND != 9 || p_rq_lat != 5) begin : g_bad_config
    $error("requant requires groups of eight, nine Booth rows and five arithmetic stages");
end
endmodule
`default_nettype wire
