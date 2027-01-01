/* 
 * fwft.v
 * 
 * Copyright (c) 2007 Koen De Vleeschauwer. 
 * 
 * THIS SOFTWARE IS PROVIDED BY THE AUTHOR AND CONTRIBUTORS ``AS IS'' AND 
 * ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE 
 * IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE 
 * ARE DISCLAIMED. IN NO EVENT SHALL THE AUTHOR OR CONTRIBUTORS BE LIABLE 
 * FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL 
 * DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS 
 * OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) 
 * HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT 
 * LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY 
 * OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF 
 * SUCH DAMAGE.
 */

/*
 * fwft.v - convert standard fifo in first-word fall-through fifo.
 */

`include "timescale.v"

`undef DEBUG
//`define DEBUG 1

/*
 * DVD-FORK (lean FIFO, docs/logic_reclaim.md 12). Upstream's readers asked for the next word with a
 * registered fifo_rd_en, so they had to catch up to two words already on their way: three copies of the
 * word here, five in the double-width reader, with a mux in front of each. xfifo_sc's dout now HOLDS its
 * word until the next accepted read, so that register is the reader's second stage and `held` remembers
 * that it is still unused. fifo_rd_en is combinational: the word behind leaves the fifo in the cycle the
 * one in front is taken, so a reader still delivers one word per clock.
 *
 * These readers need a fifo whose dout holds (xfifo_sc). xilinx_fifo_dc's does not promise it.
 * Bench: bench/dvd/run_lean_fifo.sh, against upstream's (bench/dvd/ref/fwft_ref.v).
 */

/*
 * Converts a normal fifo to a first-word fall-through fifo.
 * Does not change data width: output data has same width as input data.
 */

module fwft_reader (rst, clk, clk_en,
                    fifo_rd_en, fifo_valid, fifo_dout,
                    valid, dout, rd_en);

  parameter [8:0]dta_width=9'd8;

  input                 rst;
  input                 clk;
  input                 clk_en;
  output                fifo_rd_en;
  input                 fifo_valid;
  input  [dta_width-1:0]fifo_dout;
  output reg            valid;
  output reg [dta_width-1:0]dout;
  input                 rd_en;

  reg  held;                                         // the fifo's dout holds a word not taken yet
  wire ready = fifo_valid | held;
  wire take  = clk_en & ready & (~valid | rd_en);

  assign fifo_rd_en = rst & (take | ~ready);

  always @(posedge clk)
    if (~rst) held <= 1'b0;
    else held <= ready & ~take;

  always @(posedge clk)
    if (~rst) valid <= 1'b0;
    else if (take) valid <= 1'b1;
    else if (clk_en & rd_en) valid <= 1'b0;

  always @(posedge clk)
    if (take) dout <= fifo_dout;

endmodule


/*
 * Converts a normal fifo to a first-word fall-through fifo.
 * Converts data width: output data is 2 times as wide as input data.
 * The first word read is the upper half.
 */

module fwft2_reader (rst, clk, clk_en,
                    fifo_rd_en, fifo_valid, fifo_dout,
                    valid, dout, rd_en);

  parameter [8:0]dta_width=9'd8;

  input                 rst;
  input                 clk;
  input                 clk_en;
  output                fifo_rd_en;
  input                 fifo_valid;
  input  [dta_width-1:0]fifo_dout;
  output                valid;
  output [2*dta_width-1:0]dout;
  input                 rd_en;

  reg    [dta_width-1:0]dta_0;
  reg    [dta_width-1:0]dta_1;
  reg                   dta_0_valid;
  reg                   dta_1_valid;                 // only ever set with dta_0_valid

  reg  held;                                         // the fifo's dout holds a word not taken yet
  wire ready  = fifo_valid | held;
  wire pop    = rd_en & dta_1_valid;                 // discard rd_en if dout not valid
  wire take_0 = clk_en & ready & (~dta_0_valid | pop);
  wire take_1 = clk_en & ready & dta_0_valid & ~dta_1_valid;
  wire take   = take_0 | take_1;

  assign valid = dta_1_valid;
  assign dout  = {dta_0, dta_1};
  assign fifo_rd_en = rst & (take | ~ready);

  always @(posedge clk)
    if (~rst) held <= 1'b0;
    else held <= ready & ~take;

  always @(posedge clk)
    if (~rst)
      begin
        dta_0_valid <= 1'b0;
        dta_1_valid <= 1'b0;
      end
    else if (clk_en)
      begin
        dta_0_valid <= take_0 | (dta_0_valid & ~pop);
        dta_1_valid <= take_1 | (dta_1_valid & ~pop);
      end

  always @(posedge clk)
    if (take_0) dta_0 <= fifo_dout;

  always @(posedge clk)
    if (take_1) dta_1 <= fifo_dout;

endmodule
