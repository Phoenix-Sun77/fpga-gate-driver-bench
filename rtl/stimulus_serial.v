`timescale 1ns/1ps
// Standalone stage9 serial subsystem. Board-level integration is a later step.
module stimulus_serial #(
    parameter integer CLK_FREQ_HZ=50_000_000, BAUD_RATE=115_200,
    parameter integer CMD_TIMEOUT_CYCLES=1_000_000
)(
    input wire clk,reset_n,rx,
    input wire fault_raw,fault_valid,
    output wire tx,signal_out,run_enable,busy,done,fault_latched,
    output wire reply_overflow
);
    wire [7:0] rx_data,addr;
    wire [31:0] value;
    wire rx_done,frame_error,start_req,clear_req,trigger_req,h_req,v_req,invalid_cmd,wr;
    wire old1,old2,oldq,oldm,oldg,oldj;
    uart_rx #(.CLK_FREQ_HZ(CLK_FREQ_HZ),.BAUD_RATE(BAUD_RATE)) receiver
        (.clk(clk),.reset_n(reset_n),.rx(rx),.rx_data(rx_data),.rx_done(rx_done),.frame_error(frame_error));
    uart_stimulus_cmd #(.CMD_TIMEOUT_CYCLES(CMD_TIMEOUT_CYCLES)) parser
        (.clk(clk),.reset_n(reset_n),.rx_data(rx_data),.rx_done(rx_done),.frame_error(frame_error),
        .start_req(start_req),.clear_req(clear_req),.trigger_req(trigger_req),
        .stimulus_query_req(h_req),.version_req(v_req),.state_query_req(oldj),.invalid_cmd(invalid_cmd),
        .cfg_write(wr),.cfg_addr(addr),.cfg_value(value),
        .short_req(old1),.long_req(old2),.query_req(oldq),.measure_req(oldm),.config_query_req(oldg));
    wire wave,cfg_done,cfg_error,aborted,rejected;
    wire [1:0] mode,err;
    wire [31:0] period_c,high_c,p1,gap,p2;
    stimulus_core core(.clk(clk),.reset_n(reset_n),.run_enable(run_enable),.trigger_req(trigger_req),
        .cfg_write(wr),.cfg_addr(addr),.cfg_value(value),
        .inhibit_config(start_req|clear_req|fault_raw|fault_valid),
        .cfg_done(cfg_done),.cfg_error(cfg_error),.error_code(err),.mode(mode),
        .period_cycles(period_c),.high_cycles(high_c),.pulse1_cycles(p1),.gap_cycles(gap),.pulse2_cycles(p2),
        .signal_out(wave),.busy(busy),.done(done),.aborted(aborted),.trigger_rejected(rejected));
    protection_ctrl protect(.clk(clk),.reset_n(reset_n),.start_req(start_req),.clear_req(clear_req),
        .fault_raw(fault_raw),.fault_valid(fault_valid),.signal_in(wave),
        .signal_out(signal_out),.run_enable(run_enable),.fault_latched(fault_latched));
    function [7:0] hex;
        input [3:0] nib;
        begin hex=(nib<10)?8'h30+nib:8'h41+nib-10; end
    endfunction
    function [63:0] hex32;
        input [31:0] num;
        integer i;
        begin for(i=0;i<8;i=i+1) hex32[63-i*8 -:8]=hex(num[31-i*4 -:4]); end
    endfunction
    // Queue whole immutable reply snapshots, not individual live register reads.
    reg push;
    reg [646:0] packet;
    reg t_d,s_d,c_d;
    task enqueue;
        input [6:0] length;
        input [639:0] text;
        begin push<=1; packet<={length,text << ((80-length)*8)}; end
    endtask
    always @(posedge clk or negedge reset_n) begin
        if(!reset_n) begin push<=0; packet<=0; t_d<=0;s_d<=0;c_d<=0; end
        else begin
            push<=0; t_d<=trigger_req; s_d<=start_req; c_d<=clear_req;
            if(cfg_done || cfg_error)
                enqueue(17,{"A",hex(addr[7:4]),hex(addr[3:0]),"=",hex32(value)," E",hex({2'b0,err}),8'h0d,8'h0a});
            else if(t_d) enqueue(8,{"K T E",hex({3'b0,rejected}),8'h0d,8'h0a});
            else if(s_d) enqueue(8,{"K S E",hex({3'b0,!run_enable}),8'h0d,8'h0a});
            else if(c_d) enqueue(8,{"K C E",hex({3'b0,fault_latched}),8'h0d,8'h0a});
            else if(v_req) enqueue(6,{"V=09",8'h0d,8'h0a});
            else if(h_req) enqueue(69,{"H M=",hex32({30'b0,mode})," P=",hex32(period_c),
                " H=",hex32(high_c)," A=",hex32(p1)," G=",hex32(gap)," B=",hex32(p2),8'h0d,8'h0a});
            else if(invalid_cmd|old1|old2|oldq|oldm|oldg|oldj) enqueue(5,{"ERR",8'h0d,8'h0a});
        end
    end
    wire [646:0] read_packet;
    wire empty,read_valid,overflow;
    reg pop;
    reg overflow_latched;
    assign reply_overflow=overflow_latched;
    always @(posedge clk or negedge reset_n)
        if(!reset_n) overflow_latched<=0;
        else if(overflow) overflow_latched<=1;
    sync_fifo #(.DATA_WIDTH(647),.ADDR_WIDTH(2)) replies(.clk(clk),.reset_n(reset_n),
        .wr_en(push),.wr_data(packet),.rd_en(pop),.rd_data(read_packet),.rd_valid(read_valid),
        .empty(empty),.overflow(overflow));
    reg [2:0] state;
    reg [639:0] line_data;
    reg [6:0] left;
    reg tx_start;
    wire tx_done;
    uart_tx #(.CLK_FREQ_HZ(CLK_FREQ_HZ),.BAUD_RATE(BAUD_RATE)) sender
        (.clk(clk),.reset_n(reset_n),.tx_start(tx_start),.tx_data(line_data[639:632]),.tx(tx),.tx_done(tx_done));
    always @(posedge clk or negedge reset_n) begin
        if(!reset_n) begin state<=0;pop<=0;tx_start<=0;line_data<=0;left<=0; end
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
                default: state<=0;
            endcase
        end
    end
endmodule
