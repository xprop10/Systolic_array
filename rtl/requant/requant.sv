// Requantiser: N accumulators to N bytes per cycle
`default_nettype none
module requant import array_pkg::*, requant_pkg::*; (
    input logic i_clk,
    input logic i_valid,
    input logic [p_N*p_ACC_W-1:0] i_acc,
    input rq_t i_rq,
    output logic [p_row_w-1:0] o_res
);

localparam int N = p_N;
localparam int G = 2;
localparam int DW = p_DW;
localparam int ACC_W = p_ACC_W;
localparam int SW = p_rq_shift_w;
localparam int TW = DW + 1;

logic v1, v2, v3, v4;

always_ff @(posedge i_clk) begin
    v1 <= i_valid;
    v2 <= v1;
    v3 <= v2;
    v4 <= v3;
end

// shared config pipeline
logic clk_meta1, clk_meta2, clk_meta3;
logic [SW-1:0] shift1, shift2;
logic signed [DW-1:0] zp1, zp2, zp3;
OPENROAD_CLKGATE #(.X(2)) u_meta1 (.CK(i_clk), .E(i_valid), .GCK(clk_meta1));
OPENROAD_CLKGATE #(.X(2)) u_meta2 (.CK(i_clk), .E(v1), .GCK(clk_meta2));
OPENROAD_CLKGATE #(.X(1)) u_meta3 (.CK(i_clk), .E(v2), .GCK(clk_meta3));

always_ff @(posedge clk_meta1) begin
    shift1 <= i_rq.shift;
    zp1 <= i_rq.zp;
end
always_ff @(posedge clk_meta2) begin
    shift2 <= shift1;
    zp2 <= zp1;
end
always_ff @(posedge clk_meta3) begin
    zp3 <= zp2;
end

for (genvar g = 0; g < N / G; g++) begin : g_grp
    // per-group copies of config
    logic clk1, clk3, clk4, clk5;
    digits_t d1;
    logic [SW-1:0] shift3;
    logic signed [DW-1:0] zp4;

    OPENROAD_CLKGATE #(.X(3)) u_cg1 (.CK(i_clk), .E(i_valid), .GCK(clk1));
    OPENROAD_CLKGATE #(.X(1)) u_cg3 (.CK(i_clk), .E(v2), .GCK(clk3));
    OPENROAD_CLKGATE #(.X(3)) u_cg4 (.CK(i_clk), .E(v3), .GCK(clk4));
    OPENROAD_CLKGATE #(.X(2)) u_cg5 (.CK(i_clk), .E(v4), .GCK(clk5));

    always_ff @(posedge clk1) begin
        d1 <= digits(i_rq.mult);
    end
    always_ff @(posedge clk3) begin
        shift3 <= shift2;
    end
    always_ff @(posedge clk4) begin
        zp4 <= zp3;
    end

    for (genvar k = 0; k < G; k++) begin : g_col
        localparam int C = g * G + k;
        logic signed [ACC_W-1:0] acc1;
        cs_t p2;
        logic signed [XW-1:0] x3;
        logic signed [XW:0] u;
        logic [XW-1:0] t;
        logic [TW-1:0] t4;
        logic r4;
        logic signed [TW:0] y;
        logic [TW+1:0] y2;
        logic unused_y2;
        logic [DW-1:0] res5;
        logic clk_c1, clk_c2, clk_c3;

        OPENROAD_CLKGATE #(.X(2)) u_cg_c1 (.CK(i_clk), .E(i_valid), .GCK(clk_c1));   // acc1
        OPENROAD_CLKGATE #(.X(8)) u_cg_c2 (.CK(i_clk), .E(v1), .GCK(clk_c2));        // p2
        OPENROAD_CLKGATE #(.X(4)) u_cg_c3 (.CK(i_clk), .E(v2), .GCK(clk_c3));        // x3

        // 1: capture
        always_ff @(posedge clk_c1) begin
            acc1 <= i_acc[C*ACC_W +: ACC_W];
        end

        // 2: multiply, carry-save
`ifndef RQ_P2_POSITIVE
        // Store inverted (FAx1 SN/CON); QN gives true sum/carry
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

        // 3: resolve carry-save
        always_ff @(posedge clk_c3) begin
            x3 <= p2.s + p2.c;
        end

        // 4: shift, keep round bit, saturate to TW
        assign u = $signed({x3, 1'b0}) >>> shift3;
        assign t = u[XW:1];

        always_ff @(posedge clk4) begin
            r4 <= u[0];
            if (t[XW-1:TW-1] == '0 || t[XW-1:TW-1] == '1) begin
                t4 <= t[TW-1:0];
            end else begin
                t4 <= {t[XW-1], {(TW-1){~t[XW-1]}}};
            end
        end

        // 5: add zp and round bit (as carry-in), saturate to DW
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

        assign o_res[C*DW +: DW] = res5;
    end
end

if (N % G != 0 || p_rq_mult_w % 2 != 0 || ND != 9 || p_rq_lat != 5) begin : g_bad_config
    $error("requant: needs p_N %% %0d == 0, an even p_rq_mult_w, nine Booth rows and p_rq_lat == 5", G);
end

endmodule
`default_nettype wire
