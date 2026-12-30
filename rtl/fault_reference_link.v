`timescale 1ns/1ps
// Reference 0: first sampled PWM edge. Reference 1: first sampled fault-command edge.
// Delay is measured from the first sampled PWM edge. Width is a maximum: any
// acquisition terminal/cancel/reset/protection stop deasserts fault output early.
module fault_reference_link (
    input wire clk,reset_n,execute_req,ready,capture_busy,
    input wire [3:0] capture_state,
    input wire [1:0] mode,
    input wire run_enable,stim_busy,signal_out,
    input wire fault_valid,fault_latched,stim_rejected,manual_clear,cancel_active,
    input wire reference_mode,
    input wire [31:0] fault_delay_cycles,fault_width_cycles,
    output reg execute_accepted,execute_rejected,start_req,trigger_req,owned,
    output wire reference_event,external_cancel,
    output wire [1:0] cancel_reason,
    output wire stop_req,output_allowed,fault_inject_out
);
    reg triggered,reference_sent,previous_output,seen_run;
    reg waveform_seen,injected,inject_active,previous_fault;
    reg [31:0] delay_elapsed,width_left;
    wire protection_stop=owned && (fault_valid || fault_latched || (seen_run && !run_enable));
    assign external_cancel=capture_busy && (manual_clear || protection_stop || (owned && stim_rejected));
    assign cancel_reason=manual_clear ? 2'd1 : protection_stop ? 2'd2 : 2'd3;
    assign output_allowed=!owned || (capture_busy && !cancel_active);
    assign fault_inject_out=inject_active && reference_mode && owned && capture_busy && !cancel_active && !protection_stop;
    wire waveform_edge=signal_out && !previous_output;
    assign reference_event=owned && !reference_sent && !cancel_active &&
        (reference_mode ? (fault_inject_out && !previous_fault) : waveform_edge);
    assign stop_req=owned && !capture_busy && !fault_valid && !fault_latched;
    always @(posedge clk or negedge reset_n) begin
        if(!reset_n) begin
            owned<=0;triggered<=0;reference_sent<=0;previous_output<=0;seen_run<=0;
            execute_accepted<=0;execute_rejected<=0;start_req<=0;trigger_req<=0;
            waveform_seen<=0;injected<=0;inject_active<=0;previous_fault<=0;delay_elapsed<=0;width_left<=0;
        end else begin
            execute_accepted<=0;execute_rejected<=0;start_req<=0;trigger_req<=0;
            previous_output<=signal_out;previous_fault<=fault_inject_out;
            if(execute_req) begin
                if(capture_state==1 && capture_busy && !owned && ready && !cancel_active) begin
                    owned<=1;triggered<=0;reference_sent<=0;previous_output<=0;seen_run<=0;
                    waveform_seen<=0;injected<=0;inject_active<=0;previous_fault<=0;delay_elapsed<=0;width_left<=0;
                    execute_accepted<=1;start_req<=1;
                end else execute_rejected<=1;
            end
            if(owned) begin
                if(run_enable) seen_run<=1;
                if(capture_busy && run_enable && !triggered && !cancel_active) begin
                    triggered<=1;
                    if(mode==2) trigger_req<=1;
                end
                if(reference_event) reference_sent<=1;
                if(!capture_busy || cancel_active || protection_stop) inject_active<=0;
                else if(reference_mode) begin
                    if(!waveform_seen && waveform_edge) begin
                        waveform_seen<=1;delay_elapsed<=0;
                        if(fault_delay_cycles==0) begin
                            injected<=1;inject_active<=1;width_left<=fault_width_cycles;
                        end
                    end else if(waveform_seen && !injected) begin
                        if(delay_elapsed>=fault_delay_cycles-1) begin
                            injected<=1;inject_active<=1;width_left<=fault_width_cycles;
                        end else delay_elapsed<=delay_elapsed+1'b1;
                    end
                    if(inject_active) begin
                        if(width_left<=1) begin inject_active<=0;width_left<=0;end
                        else width_left<=width_left-1'b1;
                    end
                end
                if(!capture_busy && !run_enable && !stim_busy) owned<=0;
            end else inject_active<=0;
        end
    end
endmodule
