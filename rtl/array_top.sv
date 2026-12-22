/// Accelerator top level: APB4 CSRs, job queue, scheduler, buffers, and requantizer.
// Buffers have fixed roles, as in a TPU:
//   A 0-3  activations and loop-back results; the host writes them on s_axis_a and reads them
//   W 4-5  weights; the host writes them on s_axis_w
//   R 6-7  results; the host reads them with read commands on s_axis_a, data on m_axis
// Activations enter the array from the east edge, weights from the top, results leave at the bottom.
// Jobs pick banks within each role for double buffering. The array has priority over host accesses.
// i_clk clocks the data path and host ports; i_clk_io clocks the CSRs. Both clocks come from one divider.
`default_nettype none
module array_top import array_pkg::*; #(
    // registers between requant and the A and R banks
    parameter int WB_STAGES = 1
) (
    input logic i_clk,
    input logic i_clk_io,
    input logic i_rstn,
    input logic i_psel,
    input logic i_penable,
    input logic i_pwrite,
    input logic [p_apb_addr_w-1:0] i_paddr,
    input logic [p_apb_data_w-1:0] i_pwdata,
    input logic [p_apb_data_w/8-1:0] i_pstrb,
    output logic o_pready,
    output logic [p_apb_data_w-1:0] o_prdata,
    output logic o_pslverr,
    input logic [63:0] s_axis_a_tdata,
    input logic s_axis_a_tvalid, s_axis_a_tlast,
    output logic s_axis_a_tready,
    input logic [63:0] s_axis_w_tdata,
    input logic s_axis_w_tvalid, s_axis_w_tlast,
    output logic s_axis_w_tready,
    output logic [63:0] m_axis_tdata,
    output logic m_axis_tvalid, m_axis_tlast,
    input logic m_axis_tready,
    output logic o_irq
);

localparam int N = p_N;
localparam int ACC_W = p_ACC_W;
localparam int NB = p_nbufs;
localparam int RW = p_row_addr_w;
localparam int RQ_LAT = p_rq_lat;
localparam int WB_LAT = RQ_LAT + WB_STAGES;   // retirement to bank write
`ifdef ARRAY_NO_CAPTURE
localparam int ARRAY_CAPTURE = 0;
`else
localparam int ARRAY_CAPTURE = 1;
`endif
localparam int ARRAY_LAT = p_total_lat + ARRAY_CAPTURE;

logic rstn, rstn_io;

reset_sync u_reset_sync (
    .i_clk(i_clk), .i_arstn(i_rstn), .o_rstn_sync(rstn)
);

reset_sync u_reset_sync_io (
    .i_clk(i_clk_io), .i_arstn(i_rstn), .o_rstn_sync(rstn_io)
);

// CSRs
accelerator_pkg::accelerator__in_t hwif_in;
accelerator_pkg::accelerator__out_t hwif_out;

accelerator u_csr (
    .clk(i_clk_io),
    .rst(~rstn_io),
    .s_apb_psel(i_psel),
    .s_apb_penable(i_penable),
    .s_apb_pwrite(i_pwrite),
    .s_apb_pprot('0),
    .s_apb_paddr(i_paddr),
    .s_apb_pwdata(i_pwdata),
    .s_apb_pstrb(i_pstrb),
    .s_apb_pready(o_pready),
    .s_apb_prdata(o_prdata),
    .s_apb_pslverr(o_pslverr),
    .hwif_in(hwif_in),
    .hwif_out(hwif_out)
);

logic push_io, push;
job_t job;

always_ff @(posedge i_clk_io) begin
    push_io <= rstn_io && hwif_out.job.rows_m1.swmod;
end

assign job.rows_m1 = hwif_out.job.rows_m1.value;
assign job.a_buf = hwif_out.job.a_buf.value;
assign job.r_buf = hwif_out.job.r_buf.value;
assign job.w_buf = hwif_out.job.w_buf.value;
assign job.w_slot = hwif_out.job.w_slot.value;
assign job.reuse_w = hwif_out.job.reuse_w.value;
assign job.rq.mult = hwif_out.rq.mult.value;
assign job.rq.shift = hwif_out.rq.shift.value;
assign job.rq.zp = hwif_out.rq.zp.value;

// Job scheduler
logic overflow, job_err, full, busy, done;
logic [p_q_count_w-1:0] q_count;
logic [7:0] jobs_done;
logic [p_a_bufs-1:0] hw_pend_a, is_sel, a_sel_oh;
logic [p_w_bufs-1:0] hw_pend_w, ld_sel, ld_oh;
logic [p_wb_bufs-1:0] r_pending, r_sel;
logic [WB_LAT-1:0] wb_we;
logic [RW-1:0] ld_row, is_row, r_row;
logic [1:0] w_load;
logic w_sel, a_advance, tile_advance, a_sel, rq_start;
rq_t rq;

array_scheduler #(.RQ_LAT(WB_LAT), .ARRAY_LAT(ARRAY_LAT)) u_scheduler (
    .i_clk(i_clk),
    .i_rstn(rstn),
    .i_push(push),
    .i_job(job),
    .o_overflow(overflow),
    .o_job_err(job_err),
    .o_full(full),
    .o_q_count(q_count),
    .o_busy(busy),
    .o_done(done),
    .o_jobs_done(jobs_done),
    .i_hw_pend_a(hw_pend_a),
    .i_hw_pend_w(hw_pend_w),
    .o_r_pending(r_pending),
    .o_ld_sel(ld_sel),
    .o_ld_oh(ld_oh),
    .o_ld_row(ld_row),
    .o_is_sel(is_sel),
    .o_is_row(is_row),
    .o_r_sel(r_sel),
    .o_r_row(r_row),
    .o_wb_we(wb_we),
    .o_w_load(w_load),
    .o_w_sel(w_sel),
    .o_a_advance(a_advance),
    .o_tile_advance(tile_advance),
    .o_a_sel(a_sel),
    .o_a_sel_oh(a_sel_oh),
    .o_rq_start(rq_start),
    .o_rq(rq)
);

// Address errors: either host port, or a job outside the buffer roles.
logic addr_err, addr_err_a, addr_err_w;
logic [2:0] ev_io;
assign addr_err = addr_err_a | addr_err_w | job_err;

io_bridge #(.NEV(3)) u_bridge (
    .i_clk(i_clk),
    .i_rstn(rstn),
    .i_clk_io(i_clk_io),
    .i_rstn_io(rstn_io),
    .i_push_io(push_io),
    .o_push(push),
    .i_ev({overflow, addr_err, done}),
    .o_ev_io(ev_io)
);

logic status_busy_q, status_full_q;
logic [p_q_count_w-1:0] status_queued_q;

always_ff @(posedge i_clk) begin
    if (!rstn) begin
        status_busy_q <= 1'b0;
        status_full_q <= 1'b0;
        status_queued_q <= '0;
    end else begin
        status_busy_q <= busy;
        status_full_q <= full;
        status_queued_q <= q_count;
    end
end

assign hwif_in.status.busy.next = status_busy_q;
assign hwif_in.status.full.next = status_full_q;
assign hwif_in.status.queued.next = status_queued_q;
assign hwif_in.status.jobs_done.next = jobs_done;
assign hwif_in.events.done.hwset = ev_io[0];
assign hwif_in.events.addr_err.hwset = ev_io[1];
assign hwif_in.events.overflow.hwset = ev_io[2];
assign o_irq = hwif_out.ctrl.irq_en.value
    & (hwif_out.events.done.value | hwif_out.events.addr_err.value | hwif_out.events.overflow.value);

// Host ports. u_host_a writes A banks and reads A and R banks; u_host_w writes W banks.
// Each bank's grant depends only on that bank's array use and the port's own registers.
logic [NB-1:0] arr_use, rd_block;
logic [NB-1:0][p_row_w-1:0] rdata, host_rdata;
logic [NB-1:0] ha_wr_sel, ha_rd_sel, ha_wr_pend, hw_wr_sel, hw_rd_sel, hw_wr_pend;
logic [RW-1:0] ha_wr_row, ha_rd_row, hw_wr_row, hw_rd_row;
logic [p_row_w-1:0] ha_wr_data, hw_wr_data;
logic [63:0] hw_m_tdata;
logic hw_m_tvalid, hw_m_tlast;

// host reads wait for results bound for the bank
assign rd_block = arr_use
    | {r_pending[p_wb_bufs-1:p_a_bufs], {p_w_bufs{1'b0}}, r_pending[p_a_bufs-1:0]};

axis_host #(.WR_MASK(p_a_mask), .RD_MASK(p_a_mask | p_r_mask)) u_host_a (
    .i_clk(i_clk),
    .i_rstn(rstn),
    .s_axis_tdata(s_axis_a_tdata), .s_axis_tvalid(s_axis_a_tvalid),
    .s_axis_tlast(s_axis_a_tlast), .s_axis_tready(s_axis_a_tready),
    .m_axis_tdata, .m_axis_tvalid, .m_axis_tlast, .m_axis_tready,
    .o_addr_err(addr_err_a),
    .i_wr_block(arr_use),
    .i_rd_block(rd_block),
    .o_wr_sel(ha_wr_sel),
    .o_wr_row(ha_wr_row),
    .o_wr_data(ha_wr_data),
    .o_rd_sel(ha_rd_sel),
    .o_rd_row(ha_rd_row),
    .i_rd_data(host_rdata),
    .o_wr_pend(ha_wr_pend)
);

axis_host #(.WR_MASK(p_w_mask), .RD_MASK('0)) u_host_w (
    .i_clk(i_clk),
    .i_rstn(rstn),
    .s_axis_tdata(s_axis_w_tdata), .s_axis_tvalid(s_axis_w_tvalid),
    .s_axis_tlast(s_axis_w_tlast), .s_axis_tready(s_axis_w_tready),
    .m_axis_tdata(hw_m_tdata), .m_axis_tvalid(hw_m_tvalid), .m_axis_tlast(hw_m_tlast), .m_axis_tready(1'b0),
    .o_addr_err(addr_err_w),
    .i_wr_block(arr_use),
    .i_rd_block('0),
    .o_wr_sel(hw_wr_sel),
    .o_wr_row(hw_wr_row),
    .o_wr_data(hw_wr_data),
    .o_rd_sel(hw_rd_sel),
    .o_rd_row(hw_rd_row),
    .i_rd_data('0),
    .o_wr_pend(hw_wr_pend)
);

assign hw_pend_a = ha_wr_pend[p_a_bufs-1:0];
assign hw_pend_w = hw_wr_pend[p_w_base +: p_w_bufs];

// Bits outside each port's banks, and the write-only port's read side, are constant.
logic unused_host;
assign unused_host = ^{ha_wr_sel, ha_wr_pend, ha_rd_sel, hw_wr_sel, hw_wr_pend, hw_rd_sel, hw_rd_row,
                       hw_m_tdata, hw_m_tvalid, hw_m_tlast, wb_we};

// Requantization. The scheduler writes each row back N + WB_LAT cycles after rq_start.
logic [N*ACC_W-1:0] c_data;
logic [p_row_w-1:0] res, res_q;

requant u_requant (
    .i_clk(i_clk),
    .i_rstn(rstn),
    .i_valid(rq_start),
    .i_acc(c_data),
    .i_rq(rq),
    .o_res(res)
);

// Write-back registers give requant's rows a cycle of wire to the A and R banks. Stage k loads
// when the scheduler's write-back line holds the row k cycles after requant's output.
localparam int WB_NC = WB_STAGES > 0 ? WB_STAGES : 1;
for (genvar h = 0; h < 2; h++) begin : g_wb
    logic [WB_NC-1:0] clk_s;
    for (genvar k = 0; k < WB_NC; k++) begin : g_stage
        if (k < WB_STAGES) begin : g_on
            // 64 flops
            OPENROAD_CLKGATE #(.VT("L"), .X(8)) u_cg (.CK(i_clk), .E(wb_we[RQ_LAT-1+k]), .GCK(clk_s[k]));
        end else begin : g_off
            assign clk_s[k] = 1'b0;
        end
    end
    delay_line #(.W(p_row_w/2), .DEPTH(WB_STAGES)) u_res (
        .i_clk(clk_s),
        .i_d(res[h*p_row_w/2 +: p_row_w/2]),
        .o_q(res_q[h*p_row_w/2 +: p_row_w/2])
    );
end

// Buffers. Each takes at most one request per cycle and is clocked only when used. A bank's
// address selects are registers; a host grant only enables it.
for (genvar b = 0; b < NB; b++) begin : g_buf
    logic ce, clk_b;
    logic [3:0] req;
    logic [RW-1:0] addr;

    // x5: drives one sram clock pin (25 fF)
    OPENROAD_CLKGATE #(.VT("L"), .X(5)) u_cg (.CK(i_clk), .E(ce), .GCK(clk_b));

    if (b < p_w_base) begin : g_activation
        // issue, write-back, host write, host read
        logic use_is, use_r, use_hw, use_hr;
        assign use_is = is_sel[b];
        assign use_r = r_sel[b];
        assign use_hw = ha_wr_sel[b];
        assign use_hr = ha_rd_sel[b];
        assign arr_use[b] = use_is | use_r;
        assign req = {use_is, use_r, use_hw, use_hr};
        // a pending host write takes the next free cycle; host reads wait for it
        assign addr = use_is ? is_row : use_r ? r_row : ha_wr_pend[b] ? ha_wr_row : ha_rd_row;
        assign host_rdata[b] = rdata[b];

        sram_wrap #(.USE_128X64(1'b1)) u_activation_sram (
            .i_clk(clk_b),
            .i_ce(ce),
            .i_we(use_r | use_hw),
            .i_addr(addr),
            .i_wdata(use_r ? res_q : ha_wr_data),
            .o_rdata(rdata[b])
        );
    end else if (b < p_r_base) begin : g_weight
        // weight load, host write
        logic use_ld, use_hw;
        assign use_ld = ld_sel[b - p_w_base];
        assign use_hw = hw_wr_sel[b];
        assign arr_use[b] = use_ld;
        assign req = {use_ld, 1'b0, use_hw, 1'b0};
        assign addr = use_ld ? ld_row : hw_wr_row;
        assign host_rdata[b] = '0;

        sram_wrap u_weight_sram (
            .i_clk(clk_b),
            .i_ce(ce),
            .i_we(use_hw),
            .i_addr(addr),
            .i_wdata(hw_wr_data),
            .o_rdata(rdata[b])
        );
    end else begin : g_result
        // write-back, host read
        logic use_r, use_hr;
        assign use_r = r_sel[b - p_w_bufs];
        assign use_hr = ha_rd_sel[b];
        assign arr_use[b] = use_r;
        assign req = {1'b0, use_r, 1'b0, use_hr};
        assign addr = use_r ? r_row : ha_rd_row;
        assign host_rdata[b] = rdata[b];

        sram_wrap u_result_sram (
            .i_clk(clk_b),
            .i_ce(ce),
            .i_we(use_r),
            .i_addr(addr),
            .i_wdata(res_q),
            .o_rdata(rdata[b])
        );
    end

    assign ce = |req;

`ifndef SYNTHESIS
    always_ff @(posedge i_clk) begin
        if (rstn) begin
            assert ($onehot0(req))
            else $error("buffer %0d: more than one request in a cycle", b);
        end
    end
`endif
end

// Array operands: activations from the A banks, weights from the W banks.
logic [p_row_w-1:0] w_data, a_data;
always_comb begin
    a_data = '0;
    for (int i = 0; i < p_a_bufs; i++) begin
        a_data |= rdata[i] & {p_row_w{a_sel_oh[i]}};
    end
    w_data = '0;
    for (int i = 0; i < p_w_bufs; i++) begin
        w_data |= rdata[p_w_base + i] & {p_row_w{ld_oh[i]}};
    end
end

// Systolic array
systolic_array #(.CAPTURE(ARRAY_CAPTURE), .RAW_COLUMNS(1)) u_array (
    .i_clk(i_clk),
    .i_w_load(w_load),
    .i_w_sel(w_sel),
    .i_w_data(w_data),
    .i_a_advance(a_advance),
    .i_tile_advance(tile_advance),
    .i_a_sel(a_sel),
    .i_a_data(a_data),
    .o_c_data(c_data)
);

endmodule
`default_nettype wire
