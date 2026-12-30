// What a transmitter clocking on HDMI_TX_CLK's rising edge receives, for the three modes.
`timescale 1ns/1ps
module dv_clkfwd_tb;
reg c2=1, c1=1; integer n=0;
always #9.259 begin c2=~c2; if(c2) c1=~c1; end          // 54 MHz and an edge-aligned 27 MHz
reg dv=1, two_x=0; wire h,l;
dv_clkfwd dut(.clk_vid(c1),.clk_tx(c2),.dv(dv),.two_x(two_x),.ddio_h(h),.ddio_l(l));
// the sys_top data pipe: dv_data (clk_vid), hdmi_dv_data, d, hdmi_out_d (clk_tx)
reg [15:0] src=0,a=0,b=0,o=0; reg qh=0,ql=0;
always @(posedge c1) src<=src+1;
always @(posedge c2) begin a<=src; b<=a; o<=b; qh<=h; ql<=l; end
wire pin = c2 ? qh : ql;                                 // altddio_out, HDMI_TX_CLK
realtime tchg=0,tr=0,per=0,su=0; reg [15:0] last=0; integer rises=0,rep=0,maxrep=0,skip=0,errs=0; reg on=0;
always @(o) tchg=$realtime;
always @(posedge pin) begin per=$realtime-tr; tr=$realtime; su=$realtime-tchg;
 if(on) begin rises=rises+1;
  if(o===last) rep=rep+1; else begin if(o!==last+16'd1) skip=skip+1; if(rises>3 && rep!==(two_x?1:0)) errs=errs+1; rep=0; end end
 last=o; end
task go(input d,input t,input real p,input real s); begin dv=d;two_x=t; #400; on=0; rises=0;skip=0;errs=0;rep=0; @(posedge pin); #1 on=1; #20000; on=0;
 $display("dv=%0d 2x=%0d: period %.2f ns, data set up %.2f ns before the edge, %0d edges, skips %0d, repeat errors %0d",d,t,per,su,rises,skip,errs);
 if(rises<400||per<p-0.1||per>p+0.1||(d&&(skip!==0||errs!==0))||(d&&!t&&(su<s-0.1||su>s+0.1))) $fatal(1,"FAIL dv=%0d 2x=%0d",d,t); end endtask
initial begin go(1,0,37.036,18.518); go(1,1,18.518,9.259); go(0,0,18.518,9.259); go(0,1,18.518,9.259); $display("PASS dv_clkfwd"); $finish; end
endmodule
