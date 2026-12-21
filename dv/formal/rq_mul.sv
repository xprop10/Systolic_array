`default_nettype none
// requant multiply as lemmas, a full multiplier miter never finishes:
// digits sum to m, row k + its +1 = digit * a * 4^k + const, consts sum to 0, 3:2 keeps the sum
module rq_mul import array_pkg::*, requant_pkg::*; (
    input logic [p_rq_mult_w-1:0] m,
    input logic signed [p_ACC_W-1:0] a,
    input digits_t d,
    input logic [XW-1:0] x, y, z,
    output logic ok_digits,
    output logic ok_rows,
    output logic ok_const,
    output logic ok_csa
);

function automatic logic valid(input booth_t b);
    return !(b.one && b.two) && (!b.neg || b.one || b.two);
endfunction

function automatic logic [XW-1:0] times(input booth_t b, input logic [XW-1:0] v);
    logic [XW-1:0] mag;
    mag = b.two ? v << 1 : b.one ? v : '0;
    return b.neg ? -mag : mag;
endfunction

function automatic logic [XW-1:0] konst(input int k);
    return k == 0 ? XW'(1) << (MW + 1) : XW'(3) << (2*k + MW - 1);
endfunction

digits_t dm;
logic [XW-1:0] sum_d, sum_k;
logic [ND-1:0] row_ok;
cs_t c3;

assign dm = digits(m);
assign c3 = csa_x(x, y, z);

always_comb begin
    sum_d = '0;
    sum_k = '0;
    ok_digits = !dm[ND-1].neg;
    for (int k = 0; k < ND; k++) begin
        sum_d = sum_d + (times(dm[k], XW'(1)) << (2*k));
        sum_k = sum_k + konst(k);
        ok_digits = ok_digits && valid(dm[k]);
        row_ok[k] = !valid(d[k])
            || (row(k, a, d[k]) + (XW'(d[k].neg) << (2*k)) == (times(d[k], XW'(a)) << (2*k)) + konst(k)
                && (k == 0 || !row(k, a, d[k])[2*k-2]));
    end
    ok_digits = ok_digits && sum_d == XW'(m);
end

assign ok_rows = &row_ok;
assign ok_const = sum_k == '0;
assign ok_csa = c3.s + c3.c == x + y + z;

endmodule
`default_nettype wire
