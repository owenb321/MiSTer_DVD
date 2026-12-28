// fw_bcd.svh -- the clock words' digits. The firmware publishes plain seconds in OUT 0..3
// (io.h OUT_SEC0..3) and makes digits only inside the status line's turn; the RTL the benches
// compare against published packed BCD. Include inside the module.
function automatic [31:0] sec_bcd(input [31:0] s);
    integer t, h, a, b, c;
    begin
        t = s & 32'h1ffff; if (t > 35999) t = 35999;
        h = t / 3600; t = t % 3600;
        a = t / 600;  t = t % 600;
        b = t / 60;   t = t % 60;
        c = t / 10;   t = t % 10;
        sec_bcd = (^s === 1'bx) ? 32'hx : {4'd0, h[3:0], a[3:0], b[3:0], c[3:0], t[3:0], 8'h00};
    end
endfunction
