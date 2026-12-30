`timescale 1ns / 1ps
// One command at a time. Reset/error recovery requires LF before another frame.
// Capture prefix ! is interpreted ONLY at a legacy-command boundary.
module capture_command_router (
    input wire clk,reset_n,
    input wire [7:0] rx_data,
    input wire rx_done,frame_error,legacy_busy,capture_busy,
    output wire legacy_done,capture_done,legacy_error,capture_error,
    output wire reserved,
    output reg overrun
);
    localparam IDLE=0, LEGACY=1, CAPTURE=2, DISCARD=3;
    reg [1:0] route;
    reg [3:0] guard_cycles;
    wire whitespace=(rx_data==10 || rx_data==13 || rx_data==32);
    wire blocked=legacy_busy || capture_busy || guard_cycles!=0;
    assign legacy_done=rx_done && !frame_error && (route==LEGACY ||
                       (route==IDLE && !blocked && !whitespace && rx_data!="!"));
    assign capture_done=rx_done && !frame_error && (route==CAPTURE || (route==DISCARD && rx_data==10) ||
                        (route==IDLE && !blocked && rx_data=="!"));
    assign legacy_error=frame_error && route==LEGACY;
    assign capture_error=frame_error && route==CAPTURE;
    assign reserved=route!=IDLE || guard_cycles!=0;
    always @(posedge clk or negedge reset_n) begin
        if(!reset_n) begin route<=DISCARD; guard_cycles<=0; overrun<=0; end
        else begin
            if(guard_cycles!=0) guard_cycles<=guard_cycles-1'b1;
            if(frame_error) route<=DISCARD;
            else if(rx_done) begin
                case(route)
                    DISCARD: if(rx_data==10) route<=IDLE;
                    CAPTURE,LEGACY: if(rx_data==10) begin route<=IDLE; guard_cycles<=8; end
                    IDLE: if(!whitespace) begin
                        if(blocked) begin route<=DISCARD; overrun<=1; end
                        else if(rx_data=="!") route<=CAPTURE;
                        else if(rx_data=="P") route<=LEGACY;
                        else guard_cycles<=8;
                    end
                endcase
            end
        end
    end
endmodule
