`timescale 1ns/1ps
// L02 external acquisition with selectable PWM/fault-command reference.
// S3 cancels; S4 resets. Starting a numbered test requires UART A then E.
// FAULT/STOP are measurement inputs, NOT a power-stage protection interlock.
module stage11_fault_top #(
    parameter integer CLK_FREQ_HZ=50_000_000, BAUD_RATE=115_200,
    parameter integer DEBOUNCE_CYCLES=1_000_000,
    parameter FAULT_ACTIVE_HIGH=1, STOP_ACTIVE_HIGH=1
)(
    input wire clk, reset_n, key_clear_n, uart_rx,
    input wire ext_fault_in, ext_stop_in,
    output wire uart_tx, ext_stimulus_out, run_monitor_out, fault_inject_out,
    output wire led_pwm, led_run, led_raw, led_valid, led_latched, led_busy
);
    (* ASYNC_REG="TRUE", SHREG_EXTRACT="NO" *) reg [1:0] reset_sync;
    wire reset_ok=reset_sync[1];
    always @(posedge clk or negedge reset_n)
        if(!reset_n) reset_sync<=2'b00;
        else reset_sync<={reset_sync[0],1'b1};

    wire manual_clear;
    key_debounce #(.DEBOUNCE_CYCLES(DEBOUNCE_CYCLES)) u_clear (
        .clk(clk),.reset_n(reset_ok),.key_n(key_clear_n),.key_press(manual_clear));

    wire capture_busy, run_enable, signal_out, reply_busy, queue_overflow;
    wire [3:0] capture_state;
    wire [31:0] capture_test_id;
    wire fault_command;
    fault_reference_system #(.CLK_FREQ_HZ(CLK_FREQ_HZ),.BAUD_RATE(BAUD_RATE),
        .FAULT_ACTIVE_HIGH(FAULT_ACTIVE_HIGH),.STOP_ACTIVE_HIGH(STOP_ACTIVE_HIGH)) u_system (
        .clk(clk),.reset_n(reset_ok),.rx(uart_rx),.tx(uart_tx),
        // The core already owns the two-stage synchronizers. Do not add another pair here.
        .fault_pin(ext_fault_in),.stop_pin(ext_stop_in),
        .external_start_req(1'b0),.external_short_req(1'b0),.external_long_req(1'b0),
        .external_clear_req(manual_clear),.capture_busy(capture_busy),
        .capture_state(capture_state),.capture_test_id(capture_test_id),
        .run_enable(run_enable),.signal_out(signal_out),
        .fault_inject_out(fault_command),
        .reply_busy(reply_busy),.queue_overflow(queue_overflow));

    // Legacy S/T commands may change the legacy core state but cannot drive the connector
    // outside an allocated acquisition. A is rejected while legacy run is active.
    // During A/E ownership this gate preserves the first signal_out edge/reference relation.
    assign ext_stimulus_out=reset_ok && capture_busy && signal_out;
    assign run_monitor_out=reset_ok && capture_busy && run_enable;
    assign fault_inject_out=reset_ok && capture_busy && fault_command;
    assign led_pwm=ext_stimulus_out;
    assign led_run=run_monitor_out;
    assign led_raw=reset_ok && capture_state==3;       // all REQUIRED endpoints acquired
    assign led_valid=reset_ok && capture_state==5;     // response timeout, may be partial
    assign led_latched=reset_ok && (capture_state==6 || capture_state==7);
    assign led_busy=reset_ok && capture_busy;
endmodule
