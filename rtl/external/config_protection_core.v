`timescale 1ns / 1ps

// 同一 clk 域内的配置、注入、过滤、保护和测量核心；板级接口和 UART 另行接入。
module config_protection_core #(
    parameter [31:0] DEFAULT_DELAY=25_000_000,
    parameter [31:0] DEFAULT_SHORT=5_000_000,
    parameter [31:0] DEFAULT_LONG=100_000_000,
    parameter [31:0] DEFAULT_FILTER=10_000_000,
    parameter integer TIMEOUT_CYCLES=150_000_000
)(
    input wire clk, reset_n,
    input wire start_req, short_req, long_req, clear_req,
    input wire signal_in, external_fault_sample,
    input wire cfg_write,
    input wire [7:0] cfg_addr,
    input wire [31:0] cfg_value,
    output wire cfg_done, cfg_error,
    output wire [1:0] error_code,
    output wire [31:0] delay_cycles, short_cycles, long_cycles, filter_cycles,
    output wire inject_busy, fault_raw, fault_valid,
    output wire run_enable, signal_out, fault_latched,
    output wire module_config_error,
    output wire width_done, width_valid, width_timed_out,
    output wire confirm_done, confirm_valid, confirm_timed_out,
    output wire stop_done, stop_valid, stop_timed_out,
    output wire [31:0] width_cycles, confirm_cycles, stop_cycles,
    output wire filtered, not_running, stop_cancelled
);
    wire busy_short, busy_long, fault_short, fault_long;
    wire error_short, error_long, error_filter;
    assign inject_busy=busy_short | busy_long;
    wire use_external_fault;
    assign fault_raw = fault_short | fault_long | (use_external_fault & external_fault_sample);
    assign module_config_error=error_short | error_long | error_filter;

    test_config_regs #(
        .DEFAULT_DELAY(DEFAULT_DELAY),.DEFAULT_SHORT(DEFAULT_SHORT),
        .DEFAULT_LONG(DEFAULT_LONG),.DEFAULT_FILTER(DEFAULT_FILTER)
    ) u_regs (
        .clk(clk),.reset_n(reset_n),.cfg_write(cfg_write),.cfg_addr(cfg_addr),.cfg_value(cfg_value),
        .run_enable(run_enable),.inject_busy(inject_busy),.fault_raw(fault_raw),.fault_valid(fault_valid),
        .control_req(start_req | short_req | long_req),
        .mode_locked(fault_latched | external_fault_sample | clear_req),.use_external_fault(use_external_fault),
        .delay_cycles(delay_cycles),.short_cycles(short_cycles),.long_cycles(long_cycles),
        .filter_cycles(filter_cycles),.cfg_done(cfg_done),.cfg_error(cfg_error),.error_code(error_code)
    );
    // 与第五阶段一致：单次注入、同时请求长路优先，注入不受保护停止中断。
    fault_injector_cfg u_short (
        .clk(clk),.reset_n(reset_n),.enable(1'b1),.trigger(short_req & ~inject_busy & ~long_req),
        .delay_cycles(delay_cycles),.width_cycles(short_cycles),
        .fault_out(fault_short),.busy(busy_short),.done(),.config_error(error_short)
    );
    fault_injector_cfg u_long (
        .clk(clk),.reset_n(reset_n),.enable(1'b1),.trigger(long_req & ~inject_busy),
        .delay_cycles(delay_cycles),.width_cycles(long_cycles),
        .fault_out(fault_long),.busy(busy_long),.done(),.config_error(error_long)
    );
    fault_filter_cfg u_filter (
        .clk(clk),.reset_n(reset_n),.fault_in(fault_raw),.filter_cycles(filter_cycles),
        .fault_valid(fault_valid),.config_error(error_filter)
    );
    protection_ctrl u_protect (
        .clk(clk),.reset_n(reset_n),.start_req(start_req),.clear_req(clear_req),
        .fault_raw(fault_raw),.fault_valid(fault_valid),.signal_in(signal_in),
        .signal_out(signal_out),.run_enable(run_enable),.fault_latched(fault_latched)
    );
    protection_measure #(.TIMEOUT_CYCLES(TIMEOUT_CYCLES)) u_measure (
        .clk(clk),.reset_n(reset_n),.fault_raw(fault_raw),.fault_valid(fault_valid),.run_enable(run_enable),
        .width_done(width_done),.width_valid(width_valid),.width_timed_out(width_timed_out),
        .width_cycles(width_cycles),.confirm_done(confirm_done),.confirm_valid(confirm_valid),
        .confirm_timed_out(confirm_timed_out),.confirm_cycles(confirm_cycles),
        .stop_done(stop_done),.stop_valid(stop_valid),.stop_timed_out(stop_timed_out),
        .stop_cycles(stop_cycles),.filtered(filtered),.not_running(not_running),.stop_cancelled(stop_cancelled)
    );
endmodule
