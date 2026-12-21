`default_nettype none
module test_qn;
import array_pkg::*;

bit clk, valid, advance;
logic [p_ACC_W-1:0] acc;
logic [p_row_w-1:0] result;
rq_t rq;
logic [p_DW-1:0] expected [p_rq_lat];
logic [p_rq_lat-1:0] valid_q = '0;

requant dut (
    .i_clk(clk), .i_valid(valid), .i_acc({p_N{acc}}), .i_rq(rq), .o_res(result)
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
        acc = p_ACC_W'($urandom());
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
        for (int k = p_rq_lat-1; k > 0; k--) expected[k] = expected[k-1];
        expected[0] = array_pkg::requant(acc, rq);
        valid_q = {valid_q[p_rq_lat-2:0], valid};
        #2;
        if (valid_q[p_rq_lat-1] && result !== {p_N{expected[p_rq_lat-1]}})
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
