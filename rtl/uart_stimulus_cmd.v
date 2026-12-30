`timescale 1ns / 1ps

// 同 clk 域字节解析，不负责应答。新增 T 触发、H 激励读回、V 能力标记。
// 保留旧命令的解析输出；独立 stimulus_serial 尚不实现旧故障注入与查询功能。
// Paa=vvvvvvvv\r\n：地址两位、值八位十六进制，收到完整 CRLF 后才提交。
// P 帧错误或字节间超时后丢弃至 LF，帧内字符不能成为控制命令。
module uart_stimulus_cmd #(
    parameter integer CMD_TIMEOUT_CYCLES=1_000_000 // 50 MHz 下字节间隔上限 20 ms
)(
    input wire clk, reset_n,
    input wire [7:0] rx_data,
    input wire rx_done, frame_error,
    output reg start_req, short_req, long_req, clear_req,
    output reg query_req, measure_req, config_query_req,
    output reg cfg_write,
    output reg [7:0] cfg_addr,
    output reg [31:0] cfg_value,
    output reg trigger_req, stimulus_query_req, version_req, state_query_req,
    output reg invalid_cmd
);
    localparam [1:0] IDLE=0, FRAME=1, DISCARD=2;
    reg [1:0] state;
    reg [3:0] position;
    reg [7:0] address_buffer;
    reg [31:0] value_buffer;
    reg [31:0] idle_cycles;
    wire hex_valid;
    wire [3:0] hex_digit;
    assign hex_valid=((rx_data>=8'h30)&&(rx_data<=8'h39)) ||
                     ((rx_data>=8'h41)&&(rx_data<=8'h46)) ||
                     ((rx_data>=8'h61)&&(rx_data<=8'h66));
    assign hex_digit=(rx_data<=8'h39) ? rx_data-8'h30 :
                     (rx_data<=8'h46) ? rx_data-8'h41+8'd10 : rx_data-8'h61+8'd10;
    wire expected_byte;
    assign expected_byte=(position<=1 || (position>=3 && position<=10)) ? hex_valid :
                         (position==2) ? (rx_data==8'h3d) :
                         (position==11) ? (rx_data==8'h0d) :
                         (position==12) ? (rx_data==8'h0a) : 1'b0;

    always @(posedge clk or negedge reset_n) begin
        if(!reset_n) begin
            state<=IDLE; position<=0; address_buffer<=0; value_buffer<=0; idle_cycles<=0;
            start_req<=0; short_req<=0; long_req<=0; clear_req<=0;
            query_req<=0; measure_req<=0; config_query_req<=0;
            cfg_write<=0; cfg_addr<=0; cfg_value<=0; invalid_cmd<=0;
            trigger_req<=0; stimulus_query_req<=0; version_req<=0; state_query_req<=0;
        end else begin
            start_req<=0; short_req<=0; long_req<=0; clear_req<=0;
            trigger_req<=0; stimulus_query_req<=0; version_req<=0; state_query_req<=0;
            query_req<=0; measure_req<=0; config_query_req<=0; cfg_write<=0; invalid_cmd<=0;
            if(frame_error) begin
                if(state!=DISCARD) invalid_cmd<=1;
                state<=DISCARD; idle_cycles<=0;
            end else if(rx_done) begin
                idle_cycles<=0;
                case(state)
                    IDLE: case(rx_data)
                        8'h54:trigger_req<=1;
                        8'h4a:state_query_req<=1;
                        8'h48:stimulus_query_req<=1;
                        8'h56:version_req<=1;
                        8'h53:start_req<=1;
                        8'h31:short_req<=1;
                        8'h32:long_req<=1;
                        8'h43:clear_req<=1;
                        8'h51:query_req<=1;
                        8'h4d:measure_req<=1;
                        8'h47:config_query_req<=1;
                        8'h50:begin state<=FRAME; position<=0; address_buffer<=0; value_buffer<=0; end
                        8'h0d,8'h0a,8'h20:begin end
                        default:invalid_cmd<=1;
                    endcase
                    FRAME: begin
                        if(!expected_byte) begin
                            invalid_cmd<=1;
                            state<=(rx_data==8'h0a) ? IDLE : DISCARD;
                        end else if(position==12) begin
                            cfg_addr<=address_buffer; cfg_value<=value_buffer; cfg_write<=1;
                            state<=IDLE;
                        end else begin
                            if(position<=1) address_buffer<={address_buffer[3:0],hex_digit};
                            else if(position>=3 && position<=10) value_buffer<={value_buffer[27:0],hex_digit};
                            position<=position+1'b1;
                        end
                    end
                    DISCARD: if(rx_data==8'h0a) state<=IDLE;
                    default:state<=IDLE;
                endcase
            end else if(state==FRAME) begin
                if(idle_cycles>=CMD_TIMEOUT_CYCLES-1) begin
                    invalid_cmd<=1; state<=DISCARD; idle_cycles<=0;
                end else idle_cycles<=idle_cycles+1'b1;
            end else idle_cycles<=0;
        end
    end
endmodule
