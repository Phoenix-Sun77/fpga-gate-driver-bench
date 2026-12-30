`timescale 1ns/1ps
// One UART, whole-line snapshots. Legacy G/Q/M/P/? formats are byte-compatible.
module stage9_reply #(
    parameter integer CLK_FREQ_HZ=50_000_000, BAUD_RATE=115_200
)(
    input wire clk,reset_n,query_req,measure_req,invalid_cmd,config_query_req,cfg_done,cfg_error,
    input wire [1:0] error_code,
    input wire [7:0] cfg_addr,
    input wire [31:0] cfg_value,delay_cycles,short_cycles,long_cycles,filter_cycles,
    input wire run_enable,fault_raw,fault_valid,fault_latched,inject_busy,
    input wire [31:0] width_cycles,confirm_cycles,stop_cycles,
    input wire [2:0] valid_bits,timeout_bits,
    input wire filtered,not_running,stop_cancelled,
    input wire h_req,v_req,j_req,trigger_req,trigger_rejected,
    input wire [1:0] mode,
    input wire [31:0] period_c,high_c,p1,gap,p2,
    input wire stim_busy,completed,aborted,
    output wire tx,reply_busy,
    output reg queue_overflow
);
    function [7:0] hex;
        input [3:0] n;
        begin hex=n<10 ? 8'h30+n : 8'h41+n-10; end
    endfunction
    function [63:0] hex32;
        input [31:0] n; integer i;
        begin for(i=0;i<8;i=i+1) hex32[63-i*8 -:8]=hex(n[31-i*4 -:4]);end
    endfunction
    reg push,t_d;
    reg [646:0] packet;
    wire [646:0] read_packet;
    wire empty,read_valid,overflow;
    reg pop;
    wire [3:0] request_count={3'b0,(cfg_done|cfg_error)}+{3'b0,t_d}+{3'b0,invalid_cmd}+
        {3'b0,config_query_req}+{3'b0,query_req}+{3'b0,measure_req}+{3'b0,h_req}+{3'b0,v_req}+{3'b0,j_req};
    wire dropped=queue_overflow|overflow|(request_count>1);
    task enqueue;
        input [6:0] length; input [639:0] text;
        begin push<=1; packet<={length,text<<((80-length)*8)};end
    endtask
    always @(posedge clk or negedge reset_n) begin
        if(!reset_n) begin push<=0;t_d<=0;packet<=0;queue_overflow<=0;end
        else begin
            push<=0;t_d<=trigger_req;
            if(overflow || request_count>1) queue_overflow<=1;
            if(cfg_done|cfg_error)
                enqueue(20,{"A",hex(cfg_addr[7:4]),hex(cfg_addr[3:0]),"=",hex32(cfg_value),
                    " E",hex({2'b0,(cfg_error ? error_code : 2'b0)})," O",hex({3'b0,dropped}),8'h0d,8'h0a});
            else if(t_d) enqueue(11,{"K T E",hex({3'b0,trigger_rejected})," O",hex({3'b0,dropped}),8'h0d,8'h0a});
            else if(invalid_cmd) enqueue(3,{"?",8'h0d,8'h0a});
            else if(config_query_req) enqueue(51,{"G D=",hex32(delay_cycles)," S=",hex32(short_cycles),
                " L=",hex32(long_cycles)," F=",hex32(filter_cycles)," O=",hex({3'b0,dropped}),8'h0d,8'h0a});
            else if(query_req) enqueue(19,{"R",hex({3'b0,run_enable})," F",hex({3'b0,fault_raw}),
                " V",hex({3'b0,fault_valid})," L",hex({3'b0,fault_latched})," B",hex({3'b0,inject_busy}),
                " O",hex({3'b0,dropped}),8'h0d,8'h0a});
            else if(measure_req) enqueue(58,{"W=",hex32(width_cycles)," C=",hex32(confirm_cycles),
                " S=",hex32(stop_cycles)," V=",hex({1'b0,valid_bits})," T=",hex({1'b0,timeout_bits}),
                " F=",hex({3'b0,filtered})," N=",hex({3'b0,not_running})," X=",hex({3'b0,stop_cancelled}),
                " O=",hex({3'b0,dropped}),8'h0d,8'h0a});
            else if(v_req) enqueue(11,{"V=09I O=",hex({3'b0,dropped}),8'h0d,8'h0a});
            else if(h_req) enqueue(73,{"H M=",hex32({30'b0,mode})," P=",hex32(period_c)," H=",hex32(high_c),
                " A=",hex32(p1)," G=",hex32(gap)," B=",hex32(p2)," O=",hex({3'b0,dropped}),8'h0d,8'h0a});
            else if(j_req) enqueue(19,{"J B=",hex({3'b0,stim_busy})," D=",hex({3'b0,completed}),
                " X=",hex({3'b0,aborted})," O=",hex({3'b0,dropped}),8'h0d,8'h0a});
        end
    end
    // Four wide snapshots: registers avoid wasteful BRAM inference and async BRAM controls.
    sync_fifo #(.DATA_WIDTH(647),.ADDR_WIDTH(2),.RAM_STYLE("registers")) replies(.clk(clk),.reset_n(reset_n),
        .wr_en(push),.wr_data(packet),.rd_en(pop),.rd_data(read_packet),.rd_valid(read_valid),
        .empty(empty),.overflow(overflow),.full(),.data_count(),.underflow());
    reg [2:0] state;
    reg [639:0] line_data;
    reg [6:0] left;
    reg tx_start;
    wire tx_done;
    assign reply_busy=push|!empty|(state!=0);
    uart_tx #(.CLK_FREQ_HZ(CLK_FREQ_HZ),.BAUD_RATE(BAUD_RATE)) sender
        (.clk(clk),.reset_n(reset_n),.tx_start(tx_start),.tx_data(line_data[639:632]),.tx(tx),.tx_done(tx_done),.tx_busy());
    always @(posedge clk or negedge reset_n) begin
        if(!reset_n) begin state<=0;pop<=0;tx_start<=0;line_data<=0;left<=0;end
        else begin
            pop<=0;tx_start<=0;
            case(state)
                0: if(!empty) begin pop<=1;state<=1;end
                1: if(read_valid) begin line_data<=read_packet[639:0];left<=read_packet[646:640];state<=2;end
                2: begin tx_start<=1;state<=3;end
                3: if(tx_done) begin
                    if(left==1) state<=0;
                    else begin left<=left-1'b1;line_data<=line_data<<8;state<=2;end
                end
                default:state<=0;
            endcase
        end
    end
endmodule
