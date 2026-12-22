`default_nettype none
// Job queue with three in-order stages that overlap consecutive jobs:
//   load    N weight rows from a W bank into the free array bank (reuse_w keeps the current weights)
//   issue   M activation rows from an A bank, one per cycle, tagged with the job's array bank
//   retire  write result rows to an A or R bank, RQ_LAT cycles after they leave the array
// A job outside the buffer roles is dropped (o_job_err). Issue waits for older results bound for
// its A bank and for the host's pending row; new weights wait for the array bank to drain.
module array_scheduler import array_pkg::*; #(
    // Retirement to bank write: requant and the write-back registers.
    parameter int RQ_LAT = p_rq_lat,
    // Latency from skew-line entry to deskew-line exit.
    parameter int ARRAY_LAT = p_total_lat
)(
    input logic i_clk,
    input logic i_rstn,
    input logic i_push,
    input job_t i_job,
    output logic o_overflow,
    output logic o_job_err,
    output logic o_full,
    output logic [p_q_count_w-1:0] o_q_count,
    output logic o_busy,
    output logic o_done,
    output logic [7:0] o_jobs_done,
    input logic [p_a_bufs-1:0] i_hw_pend_a,
    input logic [p_w_bufs-1:0] i_hw_pend_w,
    output logic [p_wb_bufs-1:0] o_r_pending,
    output logic [p_w_bufs-1:0] o_ld_sel,
    output logic [p_w_bufs-1:0] o_ld_oh,
    output logic [p_row_addr_w-1:0] o_ld_row,
    output logic [p_a_bufs-1:0] o_is_sel,
    output logic [p_row_addr_w-1:0] o_is_row,
    output logic [p_wb_bufs-1:0] o_r_sel,
    output logic [p_row_addr_w-1:0] o_r_row,
    output logic [RQ_LAT-1:0] o_wb_we,
    output logic [1:0] o_w_load,
    output logic o_w_sel,
    output logic o_a_advance,
    output logic o_tile_advance,
    output logic o_a_sel,
    output logic [p_a_bufs-1:0] o_a_sel_oh,
    output logic o_rq_start,
    output rq_t o_rq
);

localparam int D = p_job_queue;
localparam int AW = $clog2(p_job_queue);
localparam int PW = AW + 1;
localparam int N = p_N;
localparam int LAT = ARRAY_LAT;
localparam int BW = p_buf_w;
localparam int RW = p_row_addr_w;
localparam int KW = $clog2(p_N);
localparam int AI = $clog2(p_a_bufs);
localparam int WI = $clog2(p_w_bufs);

// Queue entry: A and W banks as indices within their role.
typedef struct packed {
    logic reuse_w;
    logic [p_slot_w-1:0] w_slot;
    logic [WI-1:0] w_buf;
    logic [BW-1:0] r_buf;
    logic [AI-1:0] a_buf;
    logic [RW-1:0] rows_m1;
    rq_t rq;
} entry_t;

// Queue pointers include a wrap bit.
entry_t q [D];
logic q_bank [D];
logic [PW-1:0] wp, lp, ip, rp;
logic full, valid, accept;
logic [D-1:0] live, older_lp, older_ip;
logic [1:0] bank_busy;
logic [AW-1:0] rt_i;
logic rt_last;

// Write-back delay line.
logic [RQ_LAT-1:0] wb_we, wb_last;
logic [RQ_LAT-1:0][BW-1:0] wb_buf;
logic [RQ_LAT-1:0][RW-1:0] wb_row;

// Is buffer b awaiting write-back, or reserved by an older queue entry?
function automatic logic wb_pending(input logic [BW-1:0] b);
    logic hit;
    hit = 1'b0;
    for (int k = 0; k < RQ_LAT; k++) begin
        if (wb_we[k] && wb_buf[k] == b) begin
            hit = 1'b1;
        end
    end
    return hit;
endfunction

function automatic logic older_pending(input logic [D-1:0] older, input logic [BW-1:0] b);
    logic hit;
    hit = wb_pending(b);
    for (int e = 0; e < D; e++) begin
        if (older[e] && q[e].r_buf == b) begin
            hit = 1'b1;
        end
    end
    return hit;
endfunction

// A job outside the buffer roles is never queued.
assign valid = job_valid(i_job.a_buf, i_job.r_buf, i_job.w_buf, i_job.reuse_w);
// Register full to keep pointer arithmetic off the APB overflow path.
assign accept = i_push && !full && valid;
always_ff @(posedge i_clk) begin
    if (!i_rstn || rt_last) begin
        full <= 1'b0;
    end else if (accept) begin
        full <= (wp - rp) == PW'(D - 1);
    end
end
assign o_full = full;
assign o_q_count = p_q_count_w'(PW'(wp - rp));
assign o_overflow = i_push && full;
assign o_job_err = i_push && !valid;
assign o_busy = (wp != rp) || (|wb_we);

for (genvar e = 0; e < D; e++) begin : g_q
    logic clk_e;
    entry_t entry;

    OPENROAD_CLKGATE #(.X(5)) u_cg (.CK(i_clk), .E(accept && AW'(wp) == AW'(e)), .GCK(clk_e));   // ~44 flops

    always_ff @(posedge clk_e) begin
        entry <= '{reuse_w: i_job.reuse_w, w_slot: i_job.w_slot, w_buf: WI'(i_job.w_buf - BW'(p_w_base)),
                   r_buf: i_job.r_buf, a_buf: AI'(i_job.a_buf), rows_m1: i_job.rows_m1, rq: i_job.rq};
    end

    assign q[e] = entry;
end

// Host-read hazard tracking on the A and R banks, including a push accepted in this cycle.
always_ff @(posedge i_clk) begin
    for (int i = 0; i < p_wb_bufs; i++) begin
        o_r_pending[i] <= i_rstn && (older_pending(live, wb_bank(i)) || (accept && i_job.r_buf == wb_bank(i)));
    end
end

// Weight-load stage.
// Keep the mux select stable through the final weight edge. A separate one-hot request
// clears on that read, removing ld_active from the SRAM clock-gate enables.
logic ld_active, ld_last_q, ld_bank, cur_bank;
logic [p_w_bufs-1:0] ld_req;
logic [p_w_bufs-1:0] ld_oh;
logic [p_slot_w-1:0] ld_slot;
logic [KW-1:0] ld_k;
logic [AW-1:0] ld_i;
logic ld_ready, ld_reuse, ld_start;

assign ld_i = AW'(lp);
assign ld_ready = (lp != wp) && !ld_active && !ld_last_q;
assign ld_reuse = ld_ready && q[ld_i].reuse_w;
// Results never reach a W bank and issue never reads one: wait only for the weight port's row.
assign ld_start = ld_ready && !q[ld_i].reuse_w && !bank_busy[~cur_bank]
    && !i_hw_pend_w[q[ld_i].w_buf];
assign o_ld_sel = ld_req;
assign o_ld_oh = ld_oh;
// Weights shift down, so load row N-1 first.
assign o_ld_row = {ld_slot, (KW'(N - 1) - ld_k)};
assign o_w_sel = ld_bank;

always_ff @(posedge i_clk) begin
    if (!i_rstn) begin
        ld_active <= 1'b0;
        o_w_load <= '0;
        ld_last_q <= 1'b0;
        ld_bank <= 1'b0;
        cur_bank <= 1'b0;
        ld_oh <= '0;
        ld_req <= '0;
        ld_slot <= '0;
        ld_k <= '0;
    end else begin
        // Drive weight clock-gate enables directly from registers.
        o_w_load <= {ld_active && ld_bank, ld_active && !ld_bank};
        ld_last_q <= ld_active && ld_k == KW'(N - 1);
        if (ld_start) begin
            ld_active <= 1'b1;
            ld_bank <= ~cur_bank;
            ld_oh <= p_w_bufs'(1) << q[ld_i].w_buf;
            ld_req <= p_w_bufs'(1) << q[ld_i].w_buf;
            ld_slot <= q[ld_i].w_slot;
            ld_k <= '0;
        end else if (ld_active) begin
            ld_k <= ld_k + 1'b1;
            if (ld_k == KW'(N - 1)) begin
                ld_active <= 1'b0;
                ld_req <= '0;
            end
        end
        if (ld_last_q) begin
            cur_bank <= ld_bank;
        end
    end
end

always_ff @(posedge i_clk) begin
    if (ld_start || ld_reuse) begin
        q_bank[ld_i] <= ld_start ? ~cur_bank : cur_bank;
    end
end

// Activation-issue stage.
logic is_active, is_bank;
logic [RW-1:0] is_row, is_rows_m1;
logic [AW-1:0] is_i;
logic is_end, is_start;
logic a_valid_q, a_sel_q;

assign is_i = AW'(ip);
assign is_end = is_active && is_row == is_rows_m1;
// Loop-back: wait for older jobs' results bound for this A bank.
assign is_start = (!is_active || is_end) && (ip != lp)
    && !older_pending(older_ip, BW'(q[is_i].a_buf)) && !i_hw_pend_a[q[is_i].a_buf];
assign o_is_row = is_row;
assign o_a_sel = a_sel_q;

always_ff @(posedge i_clk) begin
    if (!i_rstn) begin
        is_active <= 1'b0;
        is_bank <= 1'b0;
        o_is_sel <= '0;
        is_row <= '0;
        is_rows_m1 <= '0;
        a_valid_q <= 1'b0;
        a_sel_q <= 1'b0;
        o_a_sel_oh <= '0;
    end else begin
        a_valid_q <= is_active;
        a_sel_q <= is_bank;
        o_a_sel_oh <= o_is_sel;
        if (is_start) begin
            is_active <= 1'b1;
            is_bank <= q_bank[is_i];
            o_is_sel <= p_a_bufs'(1) << q[is_i].a_buf;
            is_row <= '0;
            is_rows_m1 <= q[is_i].rows_m1;
        end else if (is_end) begin
            o_is_sel <= '0;
            is_active <= 1'b0;
        end else if (is_active) begin
            is_row <= is_row + 1'b1;
        end
    end
end

// Retirement stage. vline[k] marks a valid row at depth k+1.
logic [LAT-1:0] vline;
logic [RW-1:0] rt_row;
logic adv_q, adv_n;
(* keep = "true" *) logic tile_idle_q;

// Precompute a_valid_q || |vline so the clock-gate enable comes from a register.
assign adv_n = is_active || (o_a_advance ? (a_valid_q || (|vline[LAT-2:0])) : (|vline));
assign o_a_advance = adv_q;

// A separate register keeps the distant tile gates off the skew/deskew enable tree.
always_ff @(posedge i_clk) begin
    tile_idle_q <= !i_rstn || !(is_active || a_valid_q || (|vline[LAT-2:0]));
end
assign o_tile_advance = !tile_idle_q;
// Column zero reaches its adder N cycles before the deskew exit. Read metadata there,
// but keep retirement and buffer-hazard tracking at LAT.
logic retire;
logic [AW-1:0] rq_index;
logic [RW-1:0] rq_row;
assign o_rq_start = vline[LAT-N-1];
always_ff @(posedge i_clk) begin
    if (!i_rstn) begin
        rq_index <= '0;
        rq_row <= '0;
    end else if (o_rq_start) begin
        if (rq_row == q[rq_index].rows_m1) begin
            rq_index <= rq_index + 1'b1;
            rq_row <= '0;
        end else rq_row <= rq_row + 1'b1;
    end
end

assign retire = vline[LAT-1];
assign rt_i = AW'(rp);
assign rt_last = retire && rt_row == q[rt_i].rows_m1;
assign o_rq = q[rq_index].rq;
// Decode one cycle early so each SRAM sees only its own select bit.
always_ff @(posedge i_clk) begin
    o_r_sel <= i_rstn && wb_we[RQ_LAT-2] ? p_wb_bufs'(1) << wb_index(wb_buf[RQ_LAT-2]) : '0;
end
assign o_r_row = wb_row[RQ_LAT-1];
assign o_wb_we = wb_we;
assign o_done = wb_we[RQ_LAT-1] && wb_last[RQ_LAT-1];

always_ff @(posedge i_clk) begin
    if (!i_rstn) begin
        vline <= '0;
        adv_q <= 1'b0;
        rt_row <= '0;
        wb_we <= '0;
        wb_last <= '0;
        o_jobs_done <= '0;
    end else begin
        adv_q <= adv_n;
        if (o_a_advance) begin
            vline <= {vline[LAT-2:0], a_valid_q};
        end
        wb_we[0] <= retire;
        wb_last[0] <= rt_last;
        for (int k = 1; k < RQ_LAT; k++) begin
            wb_we[k] <= wb_we[k-1];
            wb_last[k] <= wb_last[k-1];
        end
        if (retire) begin
            rt_row <= rt_last ? '0 : rt_row + 1'b1;
        end
        if (o_done) begin
            o_jobs_done <= o_jobs_done + 1'b1;
        end
    end
end

always_ff @(posedge i_clk) begin
    if (retire) begin
        wb_buf[0] <= q[rt_i].r_buf;
        wb_row[0] <= rt_row;
    end
    for (int k = 1; k < RQ_LAT; k++) begin
        wb_buf[k] <= wb_buf[k-1];
        wb_row[k] <= wb_row[k-1];
    end
end

// Loads target the opposite bank; reuse keeps the current bank.
// Updating one cycle late is conservative: reuse waits for a retiring bank.
always_ff @(posedge i_clk) begin
    for (int b = 0; b < 2; b++) begin
        bank_busy[b] <= 1'b0;
        for (int e = 0; e < D; e++) begin
            if (i_rstn && older_lp[e] && q_bank[e] == 1'(b)) bank_busy[b] <= 1'b1;
        end
    end
end

always_ff @(posedge i_clk) begin
    if (!i_rstn) begin
        {wp, lp, ip, rp} <= '0;
    end else begin
        if (accept) begin
            wp <= wp + 1'b1;
        end
        if (ld_reuse || ld_last_q) begin
            lp <= lp + 1'b1;
        end
        if (is_start) begin
            ip <= ip + 1'b1;
        end
        if (rt_last) begin
            rp <= rp + 1'b1;
        end
    end
end

// Track queue entries that have passed each stage but have not retired.
always_ff @(posedge i_clk) begin
    if (!i_rstn) begin
        live <= '0;
        older_lp <= '0;
        older_ip <= '0;
    end else begin
        for (int e = 0; e < D; e++) begin
            if (accept && AW'(wp) == AW'(e)) begin
                live[e] <= 1'b1;
            end else if (rt_last && rt_i == AW'(e)) begin
                live[e] <= 1'b0;
            end
            if ((ld_reuse || ld_last_q) && ld_i == AW'(e)) begin
                older_lp[e] <= 1'b1;
            end else if (rt_last && rt_i == AW'(e)) begin
                older_lp[e] <= 1'b0;
            end
            if (is_start && is_i == AW'(e)) begin
                older_ip[e] <= 1'b1;
            end else if (rt_last && rt_i == AW'(e)) begin
                older_ip[e] <= 1'b0;
            end
        end
    end
end

if (RQ_LAT < 2 || p_buf_rows != p_w_slots * p_N || p_row_addr_w != p_slot_w + KW) begin : g_bad_geometry
    $error("array_scheduler: need RQ_LAT >= 2 and a buffer must hold a whole number of power-of-two weight slots");
end

if (p_a_bufs != 1 << AI || p_w_bufs != 1 << WI || WI < 1 || p_nbufs != p_r_base + p_r_bufs) begin : g_bad_roles
    $error("array_scheduler: A banks from 0, then W and R; A and W counts must be powers of two");
end

`ifndef SYNTHESIS
// Reference model: is buffer b still being written by a job older than upto?
function automatic logic writes_pending(input logic [PW-1:0] upto, input logic [BW-1:0] b);
    logic hit;
    hit = 1'b0;
    for (int k = 0; k < RQ_LAT; k++) begin
        if (wb_we[k] && wb_buf[k] == b) begin
            hit = 1'b1;
        end
    end
    for (int e = 0; e < D; e++) begin
        if (PW'(e) < PW'(upto - rp) && q[AW'(rp + PW'(e))].r_buf == b) begin
            hit = 1'b1;
        end
    end
    return hit;
endfunction


logic prev_bank;
logic [p_w_bufs-1:0] prev_source;
always_ff @(posedge i_clk) begin
    prev_bank <= o_w_sel;
    prev_source <= o_ld_oh;
    if (i_rstn && (|o_w_load)) begin
        assert ($onehot(o_w_load) && o_w_load[o_w_sel]);
        assert (prev_bank == o_w_sel && prev_source == o_ld_oh && $onehot(o_ld_oh))
        else $error("weight select changed within one cycle of a weight edge");
    end
end

always_ff @(posedge i_clk) begin
    if (i_rstn) begin
        assert (PW'(wp - rp) <= PW'(D)) else $error("queue overfilled");
        assert (PW'(lp - rp) <= PW'(wp - rp)) else $error("load stage passed the push pointer");
        assert (PW'(ip - rp) <= PW'(lp - rp)) else $error("issue stage passed the load stage");
        assert (!(retire && rp == ip)) else $error("a result left the array with no job issued");
        assert (ld_req == (ld_active ? ld_oh : '0));
        assert (!(|vline) || o_a_advance);
        assert (o_tile_advance == o_a_advance);
        assert (full == (PW'(wp - rp) == PW'(D)));
        assert ($onehot0(o_is_sel) && (|o_is_sel) == is_active);
        assert (o_r_sel == (wb_we[RQ_LAT-1] ? p_wb_bufs'(1) << wb_index(wb_buf[RQ_LAT-1]) : '0));
        for (int k = 0; k < RQ_LAT; k++) begin
            assert (!wb_we[k] || is_a_buf(wb_buf[k]) || is_r_buf(wb_buf[k]))
            else $error("write-back to bank %0d, not an A or R bank", wb_buf[k]);
        end
        for (int e = 0; e < D; e++) begin
            assert (!(ld_start && older_lp[e] && q_bank[e] != cur_bank))
            else $error("weight load would overwrite a live bank");
            assert (!live[e] || is_a_buf(q[e].r_buf) || is_r_buf(q[e].r_buf))
            else $error("queue entry %0d writes back outside the A and R banks", e);
        end
        for (int b = 0; b < p_nbufs; b++) begin
            assert (older_pending(live, BW'(b)) == writes_pending(wp, BW'(b)));
            assert (older_pending(older_lp, BW'(b)) == writes_pending(lp, BW'(b)))
            else $error("older_lp disagrees with the queue scan from rp on buffer %0d", b);
            assert (older_pending(older_ip, BW'(b)) == writes_pending(ip, BW'(b)))
            else $error("older_ip disagrees with the queue scan from rp on buffer %0d", b);
        end
    end
end

logic [1:0] w_loaded_q;
always_ff @(posedge i_clk) begin
    w_loaded_q <= o_w_load;
end
always_ff @(posedge i_clk) begin
    if (i_rstn && a_valid_q) begin
        assert (!o_w_load[a_sel_q] && !w_loaded_q[a_sel_q])
        else $error("a row entered the array within 2 cycles of a load into its bank %0d", a_sel_q);
    end
end
`endif

endmodule
`default_nettype wire
