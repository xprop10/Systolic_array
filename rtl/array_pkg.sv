`default_nettype none

`ifndef ARRAY_TILE
`define ARRAY_TILE 4
`endif

package array_pkg;

localparam int p_N = 16;
localparam int p_DW = 8;
localparam int p_ACC_W = 2 * p_DW + $clog2(p_N);
localparam int p_tile = `ARRAY_TILE;
localparam int p_total_lat = 2 * p_N + 1;   // Skew, array, deskew, column adder, and a_sel lead.
localparam int p_booth_pp = (p_DW + 1) / 2;

localparam int p_sram_w = 64;
localparam int p_sram_depth = 64;
localparam int p_row_w = p_N * p_DW;
localparam int p_row_bytes = p_row_w / 8;
localparam int p_buf_rows = p_sram_depth;
localparam int p_row_addr_w = $clog2(p_buf_rows);
localparam int p_nbufs = 8;
localparam int p_buf_w = $clog2(p_nbufs);
// Fixed buffer roles: A activations and loop-back results, W weights, R results.
localparam int p_a_bufs = 4;
localparam int p_w_bufs = 2;
localparam int p_r_bufs = 2;
localparam int p_w_base = p_a_bufs;
localparam int p_r_base = p_a_bufs + p_w_bufs;
localparam int p_wb_bufs = p_a_bufs + p_r_bufs;   // write-back targets, A then R
localparam int p_wb_w = $clog2(p_wb_bufs);
localparam int p_w_slots = p_buf_rows / p_N;
localparam int p_slot_w = $clog2(p_w_slots);
localparam int p_host_addr_w = $clog2(p_row_bytes) + p_row_addr_w + p_buf_w;

localparam int p_job_queue = 4;
localparam int p_q_count_w = $clog2(p_job_queue + 1);
localparam int p_rq_mult_w = 16;
localparam int p_rq_shift_w = 5;
localparam int p_rq_w = p_ACC_W + p_rq_mult_w + 2;
localparam int p_rq_lat = 5;
localparam int p_rq_half = p_rq_mult_w / 2;
localparam int p_rq_pw = p_ACC_W + p_rq_half + 1;

localparam int p_apb_addr_w = 32;
localparam int p_apb_data_w = 32;

localparam logic [p_nbufs-1:0] p_a_mask = p_nbufs'((1 << p_a_bufs) - 1);
localparam logic [p_nbufs-1:0] p_w_mask = p_nbufs'(((1 << p_w_bufs) - 1) << p_w_base);
localparam logic [p_nbufs-1:0] p_r_mask = p_nbufs'(((1 << p_r_bufs) - 1) << p_r_base);

typedef struct packed {
    logic [p_rq_mult_w-1:0] mult;
    logic [p_rq_shift_w-1:0] shift;
    logic signed [p_DW-1:0] zp;
} rq_t;

// A partial sum in carry-save form: its value is s + c modulo 2^p_ACC_W.
typedef struct packed {
    logic [p_ACC_W-1:0] c;
    logic [p_ACC_W-1:0] s;
} psum_t;

typedef struct packed {
    logic [p_ACC_W-1:2] c;
    logic [p_ACC_W-1:0] s;
} psum_link_t;

typedef struct packed {
    logic reuse_w;
    logic [p_slot_w-1:0] w_slot;
    logic [p_buf_w-1:0] w_buf;
    logic [p_buf_w-1:0] r_buf;
    logic [p_buf_w-1:0] a_buf;
    logic [p_row_addr_w-1:0] rows_m1;
    rq_t rq;
} job_t;

function automatic logic is_a_buf(input logic [p_buf_w-1:0] b);
    return p_a_mask[b];
endfunction

function automatic logic is_w_buf(input logic [p_buf_w-1:0] b);
    return p_w_mask[b];
endfunction

function automatic logic is_r_buf(input logic [p_buf_w-1:0] b);
    return p_r_mask[b];
endfunction

// An A or R bank's index among the write-back targets, and back.
function automatic logic [p_wb_w-1:0] wb_index(input logic [p_buf_w-1:0] b);
    return is_r_buf(b) ? p_wb_w'(b - p_buf_w'(p_w_bufs)) : p_wb_w'(b);
endfunction

function automatic logic [p_buf_w-1:0] wb_bank(input int i);
    return i < p_a_bufs ? p_buf_w'(i) : p_buf_w'(i + p_w_bufs);
endfunction

// A job reads an A bank and writes another A or an R bank; it loads weights from a W bank unless
// reuse_w. In place (r_buf = a_buf) its write-back would meet its own issue on the bank.
function automatic logic job_valid(input logic [p_buf_w-1:0] a_buf, r_buf, w_buf, input logic reuse_w);
    return is_a_buf(a_buf) && (is_a_buf(r_buf) || is_r_buf(r_buf)) && r_buf != a_buf
        && (reuse_w || is_w_buf(w_buf));
endfunction

// Radix-4 Booth digit for w (-2 through 2): negate, multiply by one, or multiply by two.
typedef struct packed {
    logic neg;
    logic one;
    logic two;
} booth_t;

typedef booth_t [p_booth_pp-1:0] booth_w_t;

function automatic booth_w_t booth(input logic signed [p_DW-1:0] w);
    logic [2*p_booth_pp:0] bits;
    booth_w_t d;
    bits = {{(2*p_booth_pp-p_DW){w[p_DW-1]}}, w, 1'b0};
    for (int k = 0; k < p_booth_pp; k++) begin
        d[k].neg = bits[2*k+2] & ~(bits[2*k+1] & bits[2*k]);
        d[k].one = bits[2*k+1] ^ bits[2*k];
        d[k].two = (bits[2*k+2] ^ bits[2*k+1]) & ~(bits[2*k+1] ^ bits[2*k]);
    end
    return d;
endfunction

// Multiply a by the digit in p_DW+1 bits. Negative values use one's complement; the +1 is
// included in the next row.
function automatic logic [p_DW:0] booth_row(input booth_t d, input logic signed [p_DW-1:0] a);
    logic [p_DW:0] m;
    m = ({(p_DW+1){d.one}} & {a[p_DW-1], a}) | ({(p_DW+1){d.two}} & {a, 1'b0});
    return d.neg ? ~m : m;
endfunction

// 3:2 carry-save adder on whole words: x + y + z = s + c modulo 2^p_ACC_W.
function automatic psum_t csa(input logic [p_ACC_W-1:0] x, y, z);
    psum_t r;
    r.s = x ^ y ^ z;
    r.c = ((x & y) | (y & z) | (z & x)) << 1;
    return r;
endfunction

// Form a*w Booth rows in place without sign extension. Row zero ends in ~s s s; later rows
// begin with 1 ~s and extend with ones. Each row's +1 occupies the next row's low bit; the final
// row's +1 is handled by mac_n.
function automatic logic [p_booth_pp-1:0][p_ACC_W-1:0] booth_rows(input logic signed [p_DW-1:0] a, input booth_w_t d);
    logic [p_booth_pp-1:0][p_ACC_W-1:0] row;
    logic [p_DW:0] r;
    for (int k = 0; k < p_booth_pp; k++) begin
        r = booth_row(d[k], a);
        row[k] = '0;
        row[k][p_DW-1:0] = r[p_DW-1:0];
        if (k == 0) begin
            row[k][p_DW+2:p_DW] = {~r[p_DW], r[p_DW], r[p_DW]};
        end else begin
            row[k][p_DW+1:p_DW] = {1'b1, ~r[p_DW]};
        end
        row[k] = row[k] << (2*k);
    end
    row[p_booth_pp-1][p_ACC_W-1:p_DW+2*p_booth_pp] = '1;
    for (int k = 1; k < p_booth_pp; k++) begin
        row[k][2*k-2] = d[k-1].neg;
    end
    return row;
endfunction

function automatic psum_link_t psum_link(input psum_t p);
    return '{c: p.c[p_ACC_W-1:2], s: p.s};
endfunction

function automatic psum_t psum_unlink(input psum_link_t p);
    return '{c: {p.c, 2'b00}, s: p.s};
endfunction

function automatic logic [p_DW-1:0] requant(input logic signed [p_ACC_W-1:0] acc, input rq_t rq);
    logic signed [p_rq_pw-1:0] lo, hi;
    logic signed [p_rq_w-1:0] x;
    lo = p_rq_pw'(acc) * $signed({1'b0, rq.mult[p_rq_half-1:0]});
    hi = p_rq_pw'(acc) * $signed({1'b0, rq.mult[2*p_rq_half-1:p_rq_half]});
    x = (p_rq_w'(hi) <<< p_rq_half) + p_rq_w'(lo);
    if (rq.shift != 0) begin
        x = x + (p_rq_w'(1) <<< (rq.shift - 1'b1));
    end
    x = (x >>> rq.shift) + p_rq_w'($signed(rq.zp));
    if (x > p_rq_w'(2**(p_DW-1) - 1)) begin
        return p_DW'(2**(p_DW-1) - 1);
    end
    if (x < -p_rq_w'(2**(p_DW-1))) begin
        return p_DW'(-(2**(p_DW-1)));
    end
    return x[p_DW-1:0];
endfunction

endpackage
`default_nettype wire
