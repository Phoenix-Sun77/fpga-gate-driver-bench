`timescale 1ns/1ps
// ACX720-V3, existing connections only. NO external feedback ports.
// S0/S1/S2 select BOTH/FAULT_ONLY/NONE when idle; S3 cancels; S4 resets.
module stage10_loopback_top #(
    parameter integer CLK_FREQ_HZ=50_000_000, BAUD_RATE=115_200,
    parameter integer DEBOUNCE_CYCLES=1_000_000
)(
    input wire clk,reset_n,key_start_n,key_short_n,key_long_n,key_clear_n,uart_rx,
    output wire uart_tx,led_pwm,led_run,led_raw,led_valid,led_latched,led_busy
);
    (* ASYNC_REG="TRUE" *) reg [1:0] reset_sync;
    wire reset_ok=reset_sync[1];
    always @(posedge clk or negedge reset_n)
        if(!reset_n) reset_sync<=0; else reset_sync<={reset_sync[0],1'b1};
    wire select_both,select_fault,select_none,manual_clear;
    key_debounce #(.DEBOUNCE_CYCLES(DEBOUNCE_CYCLES)) k0
        (.clk(clk),.reset_n(reset_ok),.key_n(key_start_n),.key_press(select_both));
    key_debounce #(.DEBOUNCE_CYCLES(DEBOUNCE_CYCLES)) k1
        (.clk(clk),.reset_n(reset_ok),.key_n(key_short_n),.key_press(select_fault));
    key_debounce #(.DEBOUNCE_CYCLES(DEBOUNCE_CYCLES)) k2
        (.clk(clk),.reset_n(reset_ok),.key_n(key_long_n),.key_press(select_none));
    key_debounce #(.DEBOUNCE_CYCLES(DEBOUNCE_CYCLES)) k3
        (.clk(clk),.reset_n(reset_ok),.key_n(key_clear_n),.key_press(manual_clear));
    reg [1:0] profile;
    wire capture_busy,run_enable,signal_out,fault_pin,stop_pin,reference_event;
    wire reply_busy,queue_overflow;
    wire [3:0] capture_state;
    wire [31:0] capture_test_id;
    wire [7:0] fixture_elapsed;
    always @(posedge clk or negedge reset_ok)
        if(!reset_ok) profile<=0;
        else if(!capture_busy && !run_enable) begin
            if(select_both) profile<=0;
            else if(select_fault) profile<=1;
            else if(select_none) profile<=2;
        end
    loopback_fixture fixture(.clk(clk),.reset_n(reset_ok),.capture_busy(capture_busy),
        .signal_out(signal_out),.profile(profile),.fault_pin(fault_pin),.stop_pin(stop_pin),
        .reference_event(reference_event),.elapsed(fixture_elapsed));
    stage10_stimulus_system #(.CLK_FREQ_HZ(CLK_FREQ_HZ),.BAUD_RATE(BAUD_RATE)) u_system (
        .clk(clk),.reset_n(reset_ok),.rx(uart_rx),.tx(uart_tx),
        .fault_pin(fault_pin),.stop_pin(stop_pin),
        .external_start_req(1'b0),.external_short_req(1'b0),.external_long_req(1'b0),
        .external_clear_req(manual_clear),.capture_busy(capture_busy),
        .capture_state(capture_state),.capture_test_id(capture_test_id),
        .run_enable(run_enable),.signal_out(signal_out),.reply_busy(reply_busy),.queue_overflow(queue_overflow));
    assign led_pwm=signal_out;
    assign led_run=run_enable;
    assign led_raw=profile==0;
    assign led_valid=profile==1;
    assign led_latched=profile==2;
    assign led_busy=capture_busy;
    // Probe0 [0]output [1]run [2]reference [3]FAULT [4]STOP [5]busy
    // [9:6]state [11:10]profile [12]reply_busy [13]overflow [14]clear [15]reset_ok
    wire [15:0] loopback_flags={reset_ok,manual_clear,queue_overflow,reply_busy,
        profile,capture_state,capture_busy,stop_pin,fault_pin,reference_event,run_enable,signal_out};
    ila_stage10_loopback u_ila(.clk(clk),.probe0(loopback_flags),
        .probe1(capture_test_id),.probe2(fixture_elapsed));
endmodule
