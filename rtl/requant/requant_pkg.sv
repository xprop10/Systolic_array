// Requantization multiplier: Booth rows of mult, summed in carry-save form.
`default_nettype none
package requant_pkg;

import array_pkg::*;

localparam int ND = p_rq_mult_w / 2 + 1;
localparam int MW = p_ACC_W + 1;
localparam int XW = p_ACC_W + p_rq_mult_w;

typedef struct packed {
    logic [XW-1:0] c;
    logic [XW-1:0] s;
} cs_t;

typedef booth_t [ND-1:0] digits_t;
typedef logic [ND-1:0][XW-1:0] rows_t;

function automatic digits_t digits(input logic [p_rq_mult_w-1:0] m);
    logic [2*ND:0] b;
    digits_t d;
    b = {{(2*ND-p_rq_mult_w){1'b0}}, m, 1'b0};
    for (int k = 0; k < ND; k++) begin
        d[k].neg = b[2*k+2] & ~(b[2*k+1] & b[2*k]);
        d[k].one = b[2*k+1] ^ b[2*k];
        d[k].two = (b[2*k+2] ^ b[2*k+1]) & ~(b[2*k+1] ^ b[2*k]);
    end
    return d;
endfunction

// a times digit k without sign extension: row zero ends s s ~s; later rows end ~s 1.
function automatic logic [XW-1:0] row(input int k, input logic signed [p_ACC_W-1:0] a, input booth_t d);
    logic [XW-1:0] r;
    logic [MW-1:0] m;
    m = ({MW{d.one}} & {a[p_ACC_W-1], a}) | ({MW{d.two}} & {a, 1'b0});
    m = d.neg ? ~m : m;
    r = '0;
    r[MW-2:0] = m[MW-2:0];
    if (k == 0) begin
        r[MW+1:MW-1] = {~m[MW-1], m[MW-1], m[MW-1]};
    end else begin
        r[MW:MW-1] = {1'b1, ~m[MW-1]};
    end
    return r << (2*k);
endfunction

// Add each negative row's +1 at the bottom of the next row.
function automatic rows_t rows(input logic signed [p_ACC_W-1:0] a, input digits_t d);
    rows_t r;
    for (int k = 0; k < ND; k++) begin
        r[k] = row(k, a, d[k]);
    end
    for (int k = 1; k < ND; k++) begin
        r[k][2*k-2] = d[k-1].neg;
    end
    return r;
endfunction

function automatic cs_t csa_x(input logic [XW-1:0] x, y, z);
    cs_t r;
    r.s = x ^ y ^ z;
    r.c = ((x & y) | (y & z) | (z & x)) << 1;
    return r;
endfunction

function automatic cs_t csa_dual(input logic [XW-1:0] x, y, z);
`ifdef RQ_P2_POSITIVE
    return csa_x(x, y, z);
`else
    cs_t r;
    r = ~csa_x(~x, ~y, ~z);
    r.c[0] = 1'b0;
    return r;
`endif
endfunction

function automatic cs_t product(input logic signed [p_ACC_W-1:0] a, input digits_t d);
    rows_t r;
    cs_t l1a, l1b, l1c, l2a, l2b, l3;
    r = rows(a, d);
    l1a = csa_dual(r[0], r[1], r[2]);
    l1b = csa_dual(r[3], r[4], r[5]);
    l1c = csa_dual(r[6], r[7], r[8]);
    l2a = csa_x(l1a.s, l1a.c, l1b.c);
    l2b = csa_x(l1b.s, l1c.s, l1c.c);
    l3 = csa_dual(l2a.s, l2a.c, l2b.c);
    return csa_x(l3.s, l3.c, l2b.s);
endfunction

endpackage
`default_nettype wire
