`default_nettype none
module test_qn;
import array_pkg::*;

localparam int LAT = p_N + p_rq_lat;
bit clk, valid, advance, rstn;
logic [p_N-1:0][p_ACC_W-1:0] lanes;
logic [p_N-1:0][p_ACC_W-1:0] rows [p_N];
logic [p_row_w-1:0] result;
rq_t rq;
logic [p_row_w-1:0] expected [LAT];
logic [LAT-1:0] valid_q = '0;

requant dut (
    .i_clk(clk), .i_rstn(rstn), .i_valid(valid), .i_acc(lanes), .i_rq(rq), .o_res(result)
);

logic [7:0] history [0:p_N];
logic [7:0] delayed [0:p_N];
logic [7:0] data;
int advances = 0;
wire gck = advance && clk;

for (genvar k = 0; k <= p_N; k++) begin : g_test
    localparam int M = k == 0 ? 1 : k;
    delay_line #(.W(8), .DEPTH(k)) line (
        .i_clk({M{gck}}), .i_d(data), .o_q(delayed[k])
    );
end

initial begin
    for (int i = 0; i < 3000; i++) begin
        valid = 1'($urandom());
        rq = rq_t'($urandom());
        rstn = (i % 733) != 0;
        for (int k = p_N-1; k > 0; k--) rows[k] = rows[k-1];
        for (int k = 0; k < p_N; k++) begin
            rows[0][k] = p_ACC_W'($urandom());
            lanes[k] = rows[k][k];
        end
        data = 8'($urandom());
        advance = 1'($urandom());
        #2;
        clk = 1;
        if (advance) begin
            for (int k = p_N; k > 1; k--) history[k] = history[k-1];
            history[1] = data;
            advances++;
        end
        history[0] = data;
        for (int k = LAT-1; k > 0; k--) expected[k] = expected[k-1];
        for (int k = 0; k < p_N; k++)
            expected[0][k*p_DW +: p_DW] = array_pkg::requant(rows[0][k], rq);
        valid_q = rstn ? {valid_q[LAT-2:0], valid} : '0;
        #2;
        if (valid_q[LAT-1] && result !== expected[LAT-1])
            $fatal(1, "requant mismatch at cycle %0d", i);
        for (int k = 0; k <= p_N; k++) begin
            if (advances >= k && delayed[k] !== history[k])
                $fatal(1, "delay mismatch at cycle %0d depth %0d", i, k);
        end
        clk = 0;
        #2;
    end
    $display("PASS 3000 cycles of requant and delay lines with stalls");
    $finish;
end
endmodule
`default_nettype wire
