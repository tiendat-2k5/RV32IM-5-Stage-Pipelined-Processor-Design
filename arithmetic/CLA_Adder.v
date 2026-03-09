module gp1(input wire a, b, output wire g, p);
   assign g = a & b;
   assign p = a | b; 
endmodule

module gp4(input wire [3:0] gin, pin, input wire cin, output wire gout, pout, output wire [2:0] cout);
   wire c1, c2, c3;
   assign c1 = gin[0] | (pin[0] & cin);
   assign c2 = gin[1] | (pin[1] & c1);
   assign c3 = gin[2] | (pin[2] & c2);
   assign cout = {c3, c2, c1};
   assign pout = &pin;
   assign gout = gin[3] | (pin[3] & gin[2]) | (pin[3] & pin[2] & gin[1]) | (pin[3] & pin[2] & pin[1] & gin[0]);
endmodule

module gp8(input wire [7:0] gin, pin, input wire cin, output wire gout, pout, output wire [6:0] cout)
   wire [6:0] c;
   assign c[0] = gin[0] | (pin[0] & cin);
   genvar i;
   generate
      for (i = 0; i < 6; i = i + 1) begin : CARRY_GEN
         assign c[i+1] = gin[i+1] | (pin[i+1] & c[i]);
      end
   endgenerate
   assign cout = c;
   assign pout = &pin;
   assign gout = gin[7] | (pin[7] & gin[6]) | (pin[7] & pin[6] & gin[5]) | (pin[7] & pin[6] & pin[5] & gin[4]) | (pin[7] & pin[6] & pin[5] & pin[4] & gin[3]) | (pin[7] & pin[6] & pin[5] & pin[4] & pin[3] & gin[2]) | (pin[7] & pin[6] & pin[5] & pin[4] & pin[3] & pin[2] & gin[1]) | (pin[7] & pin[6] & pin[5] & pin[4] & pin[3] & pin[2] & pin[1] & gin[0]);
endmodule

module cla (input wire [31:0] a, b, input wire cin, output wire [31:0] sum);
   wire [31:0] g, p;
   genvar i;
   generate
      for (i = 0; i < 32; i = i + 1) begin : GP1_GEN
         gp1 u (a[i], b[i], g[i], p[i]);
      end
   endgenerate
   wire [7:0] g4, p4;
   wire [23:0] c4;
   wire g8, p8;
   wire [6:0] c8;
   wire [7:0] block_cins;
   assign block_cins = {c8, cin};

   generate
      for (i = 0; i < 8; i = i + 1) begin : GP4_GEN
        //  wire block_cin;
        //  assign block_cin = (i == 0) ? cin : c8[i-1];
         gp4 u (g[4*i + 3 : 4*i], p[4*i + 3 : 4*i], block_cins[i], g4[i], p4[i], c4[3*i + 2 : 3*i]);
      end
   endgenerate

   gp8 U8 (g4, p4, cin, g8, p8, c8);
   
   wire [31:0] carry;
   assign carry[0] = cin;
   generate
      for (i = 0; i < 8; i = i + 1) begin : FINAL_CARRY
         assign carry[i*4 + 1] = c4[i*3 + 0];
         assign carry[i*4 + 2] = c4[i*3 + 1];
         assign carry[i*4 + 3] = c4[i*3 + 2];
         if (i < 7) assign carry[(i+1)*4] = c8[i];
      end
   endgenerate
   assign sum = a ^ b ^ carry;
endmodule