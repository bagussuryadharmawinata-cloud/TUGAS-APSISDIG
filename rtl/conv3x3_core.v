module conv3x3_core (
    input  wire               clk,
    input  wire               rst_n,
    input  wire               start,
    input  wire        [71:0] pixels,
    input  wire        [71:0] weights,
    input  wire        [15:0] bias,
    input  wire        [4:0]  shamt,
    output wire               busy,
    output wire               done,
    output reg         [7:0]  result
);
    localparam [2:0] S_IDLE  = 3'd0,
                     S_MAC   = 3'd1,
                     S_FLUSH = 3'd2,
                     S_SCALE = 3'd3,
                     S_DONE  = 3'd4;
    reg  [2:0]         state, state_next;
    reg  [3:0]         idx;
    reg  signed [19:0] acc;
    reg  signed [19:0] prod_q;
    wire [6:0]          bit_pos  = {idx, 3'b000};
    wire [7:0]          cur_px   = pixels [bit_pos +: 8];
    wire [7:0]          cur_w    = weights[bit_pos +: 8];
    wire signed [8:0]   px_ext   = {1'b0, cur_px};
    wire signed [8:0]   w_ext    = {cur_w[7], cur_w};
    wire signed [17:0]  prod     = px_ext * w_ext;
    wire signed [19:0]  prod_ext = {{2{prod[17]}}, prod};
    wire signed [19:0]  bias_ext = {{4{bias[15]}}, bias};
    wire signed [19:0]  shifted  = acc >>> shamt;
    assign busy = (state != S_IDLE);
    assign done = (state == S_DONE);
    always @(*) begin
        state_next = state;
        case (state)
            S_IDLE:  if (start)       state_next = S_MAC;
            S_MAC:   if (idx == 4'd8) state_next = S_FLUSH;
            S_FLUSH:                  state_next = S_SCALE;
            S_SCALE:                  state_next = S_DONE;
            S_DONE:                   state_next = S_IDLE;
            default:                  state_next = S_IDLE;
        endcase
    end
    always @(posedge clk) begin
        if (!rst_n) state <= S_IDLE;
        else        state <= state_next;
    end
    always @(posedge clk) begin
        if (!rst_n) begin
            idx    <= 4'd0;
            acc    <= 20'sd0;
            prod_q <= 20'sd0;
            result <= 8'd0;
        end else begin
            case (state)
                S_IDLE: if (start) begin
                    idx    <= 4'd0;
                    acc    <= bias_ext;
                    prod_q <= 20'sd0;
                end
                S_MAC: begin
                    prod_q <= prod_ext;
                    acc    <= acc + prod_q;
                    if (idx != 4'd8) idx <= idx + 4'd1;
                end
                S_FLUSH: acc <= acc + prod_q;
                S_SCALE: begin
                    if (acc[19])              result <= 8'd0;
                    else if (|shifted[18:8])  result <= 8'd255;
                    else                      result <= shifted[7:0];
                end
                default: ;
            endcase
        end
    end
endmodule
