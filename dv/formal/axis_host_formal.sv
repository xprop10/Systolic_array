`default_nettype none
// WR_MASK and RD_MASK as on array_top's ports; grants stay inside them and a port without reads
// never answers
module axis_host_formal #(
    parameter logic [7:0] WR_MASK = '1,
    parameter logic [7:0] RD_MASK = '1
) (
    input logic clk, rstn, valid, ready, last,
    input logic [63:0] din,
    input logic [7:0] wr_block, rd_block,
    input logic [7:0][127:0] memory,
    output logic ok
);
logic in_ready, out_valid, out_last, err;
logic [63:0] dout;
logic [7:0] wr, rd, pending;
logic [5:0] wa, ra;
logic [127:0] wd;

axis_host #(.WR_MASK(WR_MASK), .RD_MASK(RD_MASK)) dut (
    .i_clk(clk), .i_rstn(rstn),
    .s_axis_tdata(din), .s_axis_tvalid(valid), .s_axis_tlast(last), .s_axis_tready(in_ready),
    .m_axis_tdata(dout), .m_axis_tvalid(out_valid), .m_axis_tlast(out_last), .m_axis_tready(ready),
    .o_addr_err(err), .i_wr_block(wr_block), .i_rd_block(rd_block),
    .o_wr_sel(wr), .o_rd_sel(rd), .o_wr_pend(pending),
    .o_wr_row(wa), .o_rd_row(ra), .o_wr_data(wd), .i_rd_data(memory)
);

logic started, stalled, upper, blocked;
logic [64:0] saved;
logic [141:0] write_req;

always_ff @(posedge clk) begin
    started <= rstn;
    stalled <= out_valid && !ready;
    saved <= {out_last,dout};
    blocked <= |pending && !(|wr);
    write_req <= {pending,wa,wd};
    if (!rstn) upper <= 0;
    else if (out_valid && ready) upper <= !upper;
end

assign ok = !started || !rstn || (
    (!stalled || (out_valid && saved == {out_last,dout})) &&
    (!blocked || write_req == {pending,wa,wd}) &&
    (!out_last || (out_valid && upper)) &&
    ((wr & (wr - 8'd1)) == 0) && ((rd & (rd - 8'd1)) == 0) && !(|(wr & wr_block)) &&
    !(|(rd & (pending | rd_block))) && !(|(rd & wr)) &&
    !(|(wr & ~WR_MASK)) && !(|(pending & ~WR_MASK)) && !(|(rd & ~RD_MASK)) &&
    (RD_MASK != 0 || !out_valid)
);
endmodule
`default_nettype wire

`default_nettype none
// the address must be in banks both masks have
module axis_roundtrip #(
    parameter logic [7:0] WR_MASK = '1,
    parameter logic [7:0] RD_MASK = '1
) (
    input logic clk,
    input logic [8:0] address,
    input logic [127:0] payload,
    output logic ok
);
logic [3:0] step;
logic [8:0] saved_addr;
logic [127:0] saved_data, row, wd;
logic [63:0] din, dout;
logic ready, valid, last, err;
logic [7:0] wr, rd, pending, bank;
logic [5:0] wa, ra;
logic [7:0][127:0] memory;

always_ff @(posedge clk) begin
    step <= step + 1'b1;
    if (step == 0) begin
        saved_addr <= address;
        saved_data <= payload;
    end
    if (|wr) row <= wd;
end
assign din = step == 2 ? saved_data[63:0] :
             step == 3 ? saved_data[127:64] : {51'b0,saved_addr,4'b0};
assign bank = 8'b1 << saved_addr[8:6];
for (genvar i = 0; i < 8; i++)
    assign memory[i] = bank[i] ? row : '0;

axis_host #(.WR_MASK(WR_MASK), .RD_MASK(RD_MASK)) dut (
    .i_clk(clk), .i_rstn(step != 0),
    .s_axis_tdata(din), .s_axis_tvalid(step >= 1 && step <= 4),
    .s_axis_tlast(step == 3 || step == 4), .s_axis_tready(ready),
    .m_axis_tdata(dout), .m_axis_tvalid(valid), .m_axis_tlast(last), .m_axis_tready(1'b1),
    .o_addr_err(err), .i_wr_block(8'b0), .i_rd_block(8'b0),
    .o_wr_sel(wr), .o_rd_sel(rd), .o_wr_pend(pending),
    .o_wr_row(wa), .o_rd_row(ra), .o_wr_data(wd), .i_rd_data(memory)
);

assign ok = step == 0 || (!err &&
    (step > 4 || ready) &&
    (step == 4 ? wr == bank && wa == saved_addr[5:0] && wd == saved_data : wr == 0) &&
    (step == 6 ? rd == bank && ra == saved_addr[5:0] : rd == 0) &&
    (step == 8 ? valid && !last && dout == saved_data[63:0] :
     step == 9 ? valid && last && dout == saved_data[127:64] : !valid));
endmodule
`default_nettype wire
