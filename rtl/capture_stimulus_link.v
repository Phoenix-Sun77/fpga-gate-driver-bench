`timescale 1ns / 1ps
// Owns one numbered execution until both capture and waveform have stopped.
// Reference is the first sampled rising edge of the final protected output.
module capture_stimulus_link (
    input wire clk, reset_n,
    input wire execute_req, ready, capture_busy,
    input wire [3:0] capture_state,
    input wire [1:0] mode,
    input wire run_enable, stim_busy, signal_out,
    input wire fault_valid, fault_latched, stim_rejected,
    input wire manual_clear, cancel_active,
    output reg execute_accepted, execute_rejected,
    output reg start_req, trigger_req,
    output reg owned,
    output wire reference_event, external_cancel,
    output wire [1:0] cancel_reason,
    output wire stop_req, output_allowed
);
    reg triggered, reference_sent, previous_output, seen_run;
    wire protection_stop=owned && (fault_valid || fault_latched || (seen_run && !run_enable));
    assign external_cancel=capture_busy && (manual_clear || protection_stop || (owned && stim_rejected));
    assign cancel_reason=manual_clear ? 2'd1 : protection_stop ? 2'd2 : 2'd3;
    assign output_allowed=!owned || (capture_busy && !cancel_active);
    assign reference_event=owned && !reference_sent && signal_out && !previous_output && !cancel_active;
    // Preserve a protection latch. Normal finish/timeout stops run using clear.
    assign stop_req=owned && !capture_busy && !fault_valid && !fault_latched;
    always @(posedge clk or negedge reset_n) begin
        if(!reset_n) begin
            owned<=0; triggered<=0; reference_sent<=0; previous_output<=0; seen_run<=0;
            execute_accepted<=0; execute_rejected<=0; start_req<=0; trigger_req<=0;
        end else begin
            execute_accepted<=0; execute_rejected<=0; start_req<=0; trigger_req<=0;
            previous_output<=signal_out;
            if(execute_req) begin
                if(capture_state==1 && capture_busy && !owned && ready && !cancel_active) begin
                    owned<=1; triggered<=0; reference_sent<=0; previous_output<=0; seen_run<=0;
                    execute_accepted<=1; start_req<=1;
                end else execute_rejected<=1;
            end
            if(owned) begin
                if(run_enable) seen_run<=1;
                if(capture_busy && run_enable && !triggered && !cancel_active) begin
                    triggered<=1;
                    if(mode==2) trigger_req<=1;
                end
                if(reference_event) reference_sent<=1;
                if(!capture_busy && !run_enable && !stim_busy) owned<=0;
            end
        end
    end
endmodule
