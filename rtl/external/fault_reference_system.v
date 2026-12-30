`timescale 1ns / 1ps

// Stage11 numbered stimulus/fault/capture integration. Stable stage9 sources are unchanged.
// reset_n must release synchronously. External button requests must be debounced.
// Reference: first sampled rising edge of final protected stimulus output.
// P04 enables the synchronized FAULT pin as an additional source for the existing protection filter.
module fault_reference_system #(
    parameter integer CLK_FREQ_HZ=50_000_000,
    parameter integer BAUD_RATE=115_200,
    parameter integer CMD_TIMEOUT_CYCLES=1_000_000,
    parameter [31:0] DEFAULT_DELAY=25_000_000,
    parameter [31:0] DEFAULT_SHORT=5_000_000,
    parameter [31:0] DEFAULT_LONG=100_000_000,
    parameter [31:0] DEFAULT_FILTER=10_000_000,
    parameter integer TIMEOUT_CYCLES=150_000_000,
    parameter FAULT_ACTIVE_HIGH=1, STOP_ACTIVE_HIGH=1
)(
    input wire clk,reset_n,rx,
    input wire fault_pin,stop_pin,
    output wire capture_busy,
    output wire [3:0] capture_state,
    output wire [31:0] capture_test_id,
    input wire external_start_req,external_short_req,external_long_req,external_clear_req,
    output wire tx,reply_busy,queue_overflow,
    output wire run_enable,signal_out,fault_raw,fault_valid,fault_latched,inject_busy,
    output wire fault_inject_out,
    output wire [31:0] delay_cycles,short_cycles,long_cycles,filter_cycles,
    output wire [31:0] width_cycles,confirm_cycles,stop_cycles,
    output wire [2:0] valid_bits,timeout_bits,
    output wire filtered,not_running,stop_cancelled,module_config_error,
    output wire [15:0] debug_flags,
    output wire [63:0] debug_pwm,debug_double,debug_limits,debug_measure
);
    wire legacy_tx,capture_tx,legacy_busy,capture_service_busy,legacy_overflow;
    wire fault_sampled;
    wire reference_event,execute_req,execute_accepted,execute_rejected;
    wire link_owned,link_start,link_trigger,link_stop,output_allowed;
    wire external_cancel,cancel_active;
    wire [1:0] external_cancel_reason;
    wire link_ready,arm_blocked;
    wire protected_wave;
    wire reference_mode;
    wire [31:0] fault_delay_cycles,fault_width_cycles;
    wire exclusive=capture_busy|link_owned;
    wire legacy_done,capture_done,legacy_error,capture_error,reserved,transport_overrun;
    wire [7:0] rx_data,cfg_addr;
    wire rx_done,frame_error;
    assign tx=legacy_tx & capture_tx;
    assign reply_busy=legacy_busy | capture_service_busy | reserved;
    assign queue_overflow=legacy_overflow | transport_overrun;
    capture_command_router u_router (
        .clk(clk),.reset_n(reset_n),.rx_data(rx_data),.rx_done(rx_done),.frame_error(frame_error),
        .legacy_busy(legacy_busy),.capture_busy(capture_service_busy),
        .legacy_done(legacy_done),.capture_done(capture_done),.legacy_error(legacy_error),.capture_error(capture_error),
        .reserved(reserved),.overrun(transport_overrun));
    fault_reference_serial #(.CLK_FREQ_HZ(CLK_FREQ_HZ),.BAUD_RATE(BAUD_RATE),
        .CMD_TIMEOUT_CYCLES(CMD_TIMEOUT_CYCLES),.FAULT_ACTIVE_HIGH(FAULT_ACTIVE_HIGH),.STOP_ACTIVE_HIGH(STOP_ACTIVE_HIGH),.LINK_STIMULUS(1)) u_capture_service (
        .clk(clk),.reset_n(reset_n),.rx_data(rx_data),.rx_done(capture_done),.frame_error(capture_error),
        .arm_blocked(arm_blocked),.link_owned(link_owned),.execute_accepted(execute_accepted),.execute_rejected(execute_rejected),
        .external_cancel(external_cancel),.external_cancel_reason(external_cancel_reason),.execute_req(execute_req),.cancel_active(cancel_active),
        .transport_overrun(transport_overrun),.reference_event(reference_event),.fault_pin(fault_pin),.stop_pin(stop_pin),
        .fault_sampled(fault_sampled),
        .tx(capture_tx),.busy(capture_service_busy),.capture_busy(capture_busy),.capture_state(capture_state),.capture_test_id(capture_test_id),
        .reference_mode(reference_mode),.fault_delay_cycles(fault_delay_cycles),.fault_width_cycles(fault_width_cycles));
    wire [31:0] cfg_value;
    wire cmd_start,cmd_short,cmd_long,cmd_clear,query_req,measure_req,config_query_req,invalid_cmd;
    wire cfg_write,cfg_done,cfg_error;
    wire [1:0] error_code;
    wire width_done,confirm_done,stop_done;
    wire trigger_req,h_req,v_req,j_req;
    wire wave,stim_busy,stim_done,stim_aborted,stim_rejected;
    wire sd,se,pd,pe;
    wire [1:0] serr,perr,mode;
    wire [31:0] period_c,high_c,p1,gap,p2;
    wire new_address=(cfg_addr>=8'h10 && cfg_addr<=8'h15);
    wire start_all=((cmd_start|external_start_req)&!exclusive) | (link_start&capture_busy&!cancel_active);
    wire trigger_all=(trigger_req&!exclusive) | (link_trigger&capture_busy&!cancel_active);
    wire manual_clear=cmd_clear|external_clear_req;
    wire clear_all=manual_clear|link_stop;
    wire short_all=(cmd_short|external_short_req)&!exclusive;
    wire long_all=(cmd_long|external_long_req)&!exclusive;
    reg blocked_write,blocked_command;
    assign cfg_done=sd|pd;
    assign cfg_error=se|pe|blocked_write;
    assign error_code=blocked_write ? 2'd1 : (se ? serr : perr);
    // Commands rejected while owned must not mutate the active test.
    always @(posedge clk or negedge reset_n) begin
        if(!reset_n) begin blocked_write<=0; blocked_command<=0; end
        else begin
            blocked_write<=cfg_write&exclusive;
            blocked_command<=exclusive&(cmd_start|cmd_short|cmd_long|trigger_req);
        end
    end
    assign link_ready=!link_owned && !run_enable && !stim_busy && !inject_busy &&
        !fault_raw && !fault_valid && !fault_latched && !manual_clear &&
        !external_start_req && !external_short_req && !external_long_req &&
        ((mode==1 && high_c!=0) || mode==2);
    assign arm_blocked=!link_ready;
    assign signal_out=protected_wave & output_allowed;
    fault_reference_link u_link (
        .clk(clk),.reset_n(reset_n),.execute_req(execute_req),.ready(link_ready),
        .capture_busy(capture_busy),.capture_state(capture_state),.mode(mode),
        .run_enable(run_enable),.stim_busy(stim_busy),.signal_out(signal_out),
        .fault_valid(fault_valid),.fault_latched(fault_latched),.stim_rejected(stim_rejected),
        .manual_clear(manual_clear),.cancel_active(cancel_active),
        .reference_mode(reference_mode),.fault_delay_cycles(fault_delay_cycles),.fault_width_cycles(fault_width_cycles),
        .fault_inject_out(fault_inject_out),
        .execute_accepted(execute_accepted),.execute_rejected(execute_rejected),
        .start_req(link_start),.trigger_req(link_trigger),.owned(link_owned),
        .reference_event(reference_event),.external_cancel(external_cancel),
        .cancel_reason(external_cancel_reason),.stop_req(link_stop),.output_allowed(output_allowed));
    reg completed,aborted;
    // Passive same-clock observation. Bit definitions are recorded in the board guide.
    assign debug_flags={mode,long_all,short_all,aborted,completed,stim_aborted,stim_done,
        stim_busy,trigger_all,inject_busy,fault_latched,fault_valid,fault_raw,run_enable,signal_out};
    assign debug_pwm={period_c,high_c};
    assign debug_double={p1,gap};
    assign debug_limits={p2,filter_cycles};
    assign debug_measure={delay_cycles,width_cycles};
    always @(posedge clk or negedge reset_n) begin
        if(!reset_n) begin completed<=0;aborted<=0;end
        else begin
            if(clear_all || (trigger_all && run_enable && mode==2 && !stim_busy)) begin completed<=0;aborted<=0;end
            if(stim_done) completed<=1;
            if(stim_aborted) begin completed<=0;aborted<=1;end
        end
    end
    stimulus_core u_stimulus(.clk(clk),.reset_n(reset_n),.run_enable(run_enable),.trigger_req(trigger_all),
        .cfg_write(cfg_write & new_address & !exclusive),.cfg_addr(cfg_addr),.cfg_value(cfg_value),
        .inhibit_config(inject_busy|fault_raw|fault_valid|start_all|clear_all|short_all|long_all),
        .cfg_done(sd),.cfg_error(se),.error_code(serr),.mode(mode),.period_cycles(period_c),.high_cycles(high_c),
        .pulse1_cycles(p1),.gap_cycles(gap),.pulse2_cycles(p2),.signal_out(wave),
        .busy(stim_busy),.done(stim_done),.aborted(stim_aborted),.trigger_rejected(stim_rejected));

    uart_rx #(.CLK_FREQ_HZ(CLK_FREQ_HZ),.BAUD_RATE(BAUD_RATE)) u_rx (
        .clk(clk),.reset_n(reset_n),.rx(rx),.rx_data(rx_data),.rx_done(rx_done),.frame_error(frame_error)
    );
    uart_stimulus_cmd #(.CMD_TIMEOUT_CYCLES(CMD_TIMEOUT_CYCLES)) u_cmd (
        .clk(clk),.reset_n(reset_n),.rx_data(rx_data),.rx_done(legacy_done),.frame_error(legacy_error),
        .trigger_req(trigger_req),.state_query_req(j_req),.stimulus_query_req(h_req),.version_req(v_req),
        .start_req(cmd_start),.short_req(cmd_short),.long_req(cmd_long),.clear_req(cmd_clear),
        .query_req(query_req),.measure_req(measure_req),.config_query_req(config_query_req),
        .cfg_write(cfg_write),.cfg_addr(cfg_addr),.cfg_value(cfg_value),.invalid_cmd(invalid_cmd)
    );
    config_protection_core #(
        .DEFAULT_DELAY(DEFAULT_DELAY),.DEFAULT_SHORT(DEFAULT_SHORT),.DEFAULT_LONG(DEFAULT_LONG),
        .DEFAULT_FILTER(DEFAULT_FILTER),.TIMEOUT_CYCLES(TIMEOUT_CYCLES)
    ) u_core (
        .clk(clk),.reset_n(reset_n),.start_req(start_all),
        .short_req(short_all),.long_req(long_all),
        .clear_req(clear_all),.signal_in(wave),.external_fault_sample(fault_sampled),
        .cfg_write(cfg_write & ~new_address & !exclusive),.cfg_addr(cfg_addr),.cfg_value(cfg_value),
        .cfg_done(pd),.cfg_error(pe),.error_code(perr),
        .delay_cycles(delay_cycles),.short_cycles(short_cycles),.long_cycles(long_cycles),.filter_cycles(filter_cycles),
        .inject_busy(inject_busy),.fault_raw(fault_raw),.fault_valid(fault_valid),
        .run_enable(run_enable),.signal_out(protected_wave),.fault_latched(fault_latched),
        .module_config_error(module_config_error),
        .width_done(width_done),.width_valid(valid_bits[0]),.width_timed_out(timeout_bits[0]),.width_cycles(width_cycles),
        .confirm_done(confirm_done),.confirm_valid(valid_bits[1]),.confirm_timed_out(timeout_bits[1]),.confirm_cycles(confirm_cycles),
        .stop_done(stop_done),.stop_valid(valid_bits[2]),.stop_timed_out(timeout_bits[2]),.stop_cycles(stop_cycles),
        .filtered(filtered),.not_running(not_running),.stop_cancelled(stop_cancelled)
    );
    stage9_reply #(.CLK_FREQ_HZ(CLK_FREQ_HZ),.BAUD_RATE(BAUD_RATE)) u_reply (
        .clk(clk),.reset_n(reset_n),.h_req(h_req),.v_req(v_req),.j_req(j_req),
        .trigger_req(trigger_req&!exclusive),.trigger_rejected(stim_rejected),
        .mode(mode),.period_c(period_c),.high_c(high_c),.p1(p1),.gap(gap),.p2(p2),
        .stim_busy(stim_busy),.completed(completed),.aborted(aborted),.query_req(query_req),.measure_req(measure_req),.invalid_cmd(invalid_cmd|blocked_command),
        .config_query_req(config_query_req),.cfg_done(cfg_done),.cfg_error(cfg_error),.error_code(error_code),
        .cfg_addr(cfg_addr),.cfg_value(cfg_value),.delay_cycles(delay_cycles),.short_cycles(short_cycles),
        .long_cycles(long_cycles),.filter_cycles(filter_cycles),
        .run_enable(run_enable),.fault_raw(fault_raw),.fault_valid(fault_valid),.fault_latched(fault_latched),
        .inject_busy(inject_busy),.width_cycles(width_cycles),.confirm_cycles(confirm_cycles),.stop_cycles(stop_cycles),
        .valid_bits(valid_bits),.timeout_bits(timeout_bits),.filtered(filtered),.not_running(not_running),
        .stop_cancelled(stop_cancelled),.tx(legacy_tx),.reply_busy(legacy_busy),.queue_overflow(legacy_overflow)
    );

endmodule
