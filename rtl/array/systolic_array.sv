`default_nettype none
module systolic_array import array_pkg::*; #(
    // 1: capture stage before the column adder; latency is p_total_lat + 1. 0: direct path.
    parameter int CAPTURE = 0,
    parameter bit RAW_COLUMNS = 0
) (
    input logic i_clk,
    input logic [1:0] i_w_load,
    input logic i_w_sel,
    input logic [p_row_w-1:0] i_w_data,
    input logic i_a_advance,
    input logic i_tile_advance,
    input logic i_a_sel,
    input logic [p_row_w-1:0] i_a_data,
    output logic [p_N*p_ACC_W-1:0] o_c_data
);

localparam int N = p_N;
localparam int T = p_tile;
localparam int NT = p_N / p_tile;
localparam int DW = p_DW;
localparam int ACC_W = p_ACC_W;

// Split LVT clock gates by load: one ICG cannot drive about 4,000 advance pins
// (ICGx1 maximum capacitance is 46 fF, or about 100 flops). The gates share an enable.
logic [NT-1:0] clk_w0, clk_w1, clk_adv_tile;
logic [N-1:0] clk_skew [NT];   // [tile row][skew stage]
logic [N-1:0] clk_dsk [NT];    // [tile col][deskew stage]

for (genvar t = 0; t < NT; t++) begin : g_cg_t
    // T tile clock pins, about 3 fF each.
    OPENROAD_CLKGATE #(.VT("L"), .X(3)) u_cg_w0 (.CK(i_clk), .E(i_w_load[0]), .GCK(clk_w0[t]));
    OPENROAD_CLKGATE #(.VT("L"), .X(3)) u_cg_w1 (.CK(i_clk), .E(i_w_load[1]), .GCK(clk_w1[t]));
    OPENROAD_CLKGATE #(.VT("L"), .X(3)) u_cg_adv (.CK(i_clk), .E(i_tile_advance), .GCK(clk_adv_tile[t]));

    // At most T * (DW + 1) flops.
    for (genvar k = 0; k < N; k++) begin : g_skew
        if (k < T * (t + 1)) begin : g_on
            OPENROAD_CLKGATE #(.VT("L"), .X(4)) u_cg (.CK(i_clk), .E(i_a_advance), .GCK(clk_skew[t][k]));
        end else begin : g_off
            assign clk_skew[t][k] = 1'b0;
        end
    end

    // At most T * ACC_W flops.
    for (genvar k = 0; k < N; k++) begin : g_dsk
        if (!RAW_COLUMNS && k < N - T * t) begin : g_on
            OPENROAD_CLKGATE #(.VT("L"), .X(8)) u_cg (.CK(i_clk), .E(i_a_advance), .GCK(clk_dsk[t][k]));
        end else begin : g_off
            assign clk_dsk[t][k] = 1'b0;
        end
    end
end

// Row r enters r advances late; a_sel leads a by one cycle.
logic [N*DW-1:0] a_skewed;
logic [N-1:0] sel_skewed;

for (genvar r = 0; r < N; r++) begin : g_skew
    localparam int TR = r / T;
    logic [N-1:0] clk_row;
    logic unused_clk_row;
    assign clk_row = clk_skew[TR];
    assign unused_clk_row = |clk_row;   // Stages beyond this row's depth.

    // All rows see the same select stream. Tap one stage per row.
    if (r == 0) begin : g_first
        assign sel_skewed[r] = i_a_sel;
    end else begin : g_sel
        always_ff @(posedge clk_row[r-1]) sel_skewed[r] <= sel_skewed[r-1];
    end
    delay_line #(.W(DW), .DEPTH(r + 1)) u_a_dly (
        .i_clk(clk_row[r:0]),
        .i_d(i_a_data[r*DW +: DW]),
        .o_q(a_skewed[r*DW +: DW])
    );
end

logic [T*DW-1:0] a_out [NT][NT] /* verilator split_var */;
logic [T-1:0] sel_out [NT][NT] /* verilator split_var */;
psum_link_t [T-1:0] p_out [NT][NT] /* verilator split_var */;
logic [T*DW-1:0] w_out [NT][NT] /* verilator split_var */;
psum_link_t [N-1:0] c_bottom;

for (genvar tr = 0; tr < NT; tr++) begin : g_tr
    for (genvar tc = 0; tc < NT; tc++) begin : g_tc
        logic [T*DW-1:0] a_in, w_in;
        logic [T-1:0] sel_in;
        psum_link_t [T-1:0] p_in;

        if (tc == 0) begin : g_a_edge
            assign a_in = a_skewed[tr*T*DW +: T*DW];
            assign sel_in = sel_skewed[tr*T +: T];
        end else begin : g_a
            assign a_in = a_out[tr][tc-1];
            assign sel_in = sel_out[tr][tc-1];
        end

        if (tr == 0) begin : g_p_edge
            assign p_in = '0;
        end else begin : g_p
            assign p_in = p_out[tr-1][tc];
        end

        if (tr == 0) begin : g_w_edge
            assign w_in = i_w_data[tc*T*DW +: T*DW];
        end else begin : g_w
            assign w_in = w_out[tr-1][tc];
        end

        pe_tile u_tile (
            .i_clk_w0(clk_w0[tr]),
            .i_clk_w1(clk_w1[tr]),
            .i_clk_adv(clk_adv_tile[tr]),
            .i_w_sel(i_w_sel),
            .i_a_left(a_in),
            .i_a_sel_left(sel_in),
            .o_a_right(a_out[tr][tc]),
            .o_a_sel_right(sel_out[tr][tc]),
            .i_psum_top(p_in),
            .o_psum_bottom(p_out[tr][tc]),
            .i_w_top(w_in),
            .o_w_bottom(w_out[tr][tc])
        );
    end
end

for (genvar tc = 0; tc < NT; tc++) begin : g_bottom
    assign c_bottom[tc*T +: T] = p_out[NT-1][tc];
end

// Column c sums s + c, then uses N-c deskew stages to align each row's results.
// CAPTURE=0: the adder directly feeds the first flop; low bits risk hold and high bits risk setup.
// CAPTURE=1: capture on the falling edge, then the rising edge, then add. The first path has
// half a cycle for hold and wire delay.
for (genvar c = 0; c < N; c++) begin : g_deskew
    localparam int TC = c / T;
    logic [N-1:0] clk_col;
    logic unused_clk_col;
    logic [ACC_W-1:0] sum;
    assign clk_col = clk_dsk[TC];
    assign unused_clk_col = |clk_col;   // Stages beyond this column's depth.

    if (CAPTURE != 0) begin : g_cap
        logic clk_cap;
        psum_link_t cap_n, cap_p;
        OPENROAD_CLKGATE #(.VT("L"), .X(8)) u_cg (.CK(i_clk), .E(i_a_advance), .GCK(clk_cap));
        always_ff @(negedge clk_cap) begin
            // Pair QN outputs across both capture edges.
            cap_n <= ~c_bottom[c];
        end
        always_ff @(posedge clk_cap) begin
            cap_p <= ~cap_n;
        end
        assign sum = cap_p.s + {cap_p.c, 2'b00};
    end else begin : g_direct
        assign sum = c_bottom[c].s + {c_bottom[c].c, 2'b00};
    end

    // Standalone array users request aligned accumulators. The accelerator consumes each sum
    // immediately and aligns only the quantized bytes.
    if (RAW_COLUMNS) begin : g_raw
        assign o_c_data[c*ACC_W +: ACC_W] = sum;
    end else begin : g_aligned
        delay_line #(.W(ACC_W), .DEPTH(N - c)) u_dly (
            .i_clk(clk_col[N-c-1:0]),
            .i_d(sum),
            .o_q(o_c_data[c*ACC_W +: ACC_W])
        );
    end
end

if (N % T != 0) begin : g_bad_tile
    $error("systolic_array: p_N (%0d) must be a multiple of p_tile (%0d)", N, T);
end

endmodule
`default_nettype wire
