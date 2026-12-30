`timescale 1ns / 1ps

// One outstanding test. All command inputs and reference_event belong to clk.
// Only fault_pin and stop_pin are asynchronous. No external pin constraints here.
module fault_reference_capture #(
    parameter FAULT_ACTIVE_HIGH = 1,
    parameter STOP_ACTIVE_HIGH = 1,
    parameter [31:0] MAX_TEST_ID = 32'hffffffff
)(
    input wire clk, reset_n,
    input wire set_session,
    input wire [63:0] session_in,
    input wire arm,
    input wire [31:0] test_id_in,
    input wire [31:0] arm_timeout_in, response_timeout_in,
    input wire [3:0] required_mask_in,
    output reg [1:0] required_mask,
    input wire reference_event, cancel,
    input wire fault_pin, stop_pin,
    output wire fault_sampled,
    output reg session_valid,
    output reg [63:0] session_id,
    output reg [31:0] last_test_id, test_id,
    output reg result_present,
    output reg [3:0] state,
    output wire busy, inputs_ready,
    output reg accepted, rejected,
    output reg [3:0] reject_code,
    output reg done,
    output reg reference_seen,
    output reg [1:0] valid_bits, duplicate_bits,
    output reg [31:0] fault_cycles, stop_cycles,
    output reg [31:0] elapsed_cycles
);
    localparam EMPTY=0, ARMED=1, MEASURING=2, COMPLETE=3,
               ARM_TIMEOUT=4, RESPONSE_TIMEOUT=5, CANCELLED=6, EARLY=7;
    // Reject codes: 1 busy, 2 no session, 3 sequence/exhausted,
    // 4 bad timeout/session, 5 inputs not quiet, 6 simultaneous commands.
    wire fault_active = FAULT_ACTIVE_HIGH ? fault_pin : ~fault_pin;
    wire stop_active = STOP_ACTIVE_HIGH ? stop_pin : ~stop_pin;
    (* ASYNC_REG = "TRUE", SHREG_EXTRACT = "NO" *) reg [1:0] fault_sync;
    (* ASYNC_REG = "TRUE", SHREG_EXTRACT = "NO" *) reg [1:0] stop_sync;
    assign fault_sampled = fault_sync[1];
    reg fault_previous, stop_previous;
    reg [3:0] sync_warmup;
    reg [2:0] quiet_fault, quiet_stop;
    wire fault_edge = required_mask[0] && (&sync_warmup) && fault_sync[1] && !fault_previous;
    wire stop_edge = required_mask[1] && (&sync_warmup) && stop_sync[1] && !stop_previous;
    assign busy = state == ARMED || state == MEASURING;
    wire mask_valid=required_mask_in>=1 && required_mask_in<=3;
    assign inputs_ready = mask_valid && (&sync_warmup) &&
        (!required_mask_in[0] || (quiet_fault==4 && !fault_sync[1])) &&
        (!required_mask_in[1] || (quiet_stop==4 && !stop_sync[1]));
    reg [31:0] arm_limit, response_limit;
    wire commands_conflict = (set_session && arm) ||
                             (cancel && (set_session || arm));
    wire accept_session = set_session && !commands_conflict && !busy && session_in != 0;
    wire accept_arm = arm && !commands_conflict && !busy && session_valid &&
                      last_test_id < MAX_TEST_ID && test_id_in == last_test_id + 1 &&
                      arm_timeout_in != 0 && response_timeout_in != 0 && mask_valid && inputs_ready;

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            fault_sync <= 0; stop_sync <= 0;
            fault_previous <= 0; stop_previous <= 0;
            sync_warmup <= 0; quiet_fault <= 0; quiet_stop <= 0;
        end else begin
            fault_sync <= {fault_sync[0], fault_active};
            stop_sync <= {stop_sync[0], stop_active};
            fault_previous <= fault_sync[1]; stop_previous <= stop_sync[1];
            sync_warmup <= {sync_warmup[2:0], 1'b1};
            if (!(&sync_warmup) || fault_sync[1]) quiet_fault <= 0;
            else if (quiet_fault < 4) quiet_fault <= quiet_fault + 1'b1;
            if (!(&sync_warmup) || stop_sync[1]) quiet_stop <= 0;
            else if (quiet_stop < 4) quiet_stop <= quiet_stop + 1'b1;
        end
    end

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            session_valid <= 0; session_id <= 0; last_test_id <= 0; test_id <= 0;
            result_present <= 0; state <= EMPTY;
            accepted <= 0; rejected <= 0; reject_code <= 0; done <= 0;
            reference_seen <= 0; valid_bits <= 0; duplicate_bits <= 0;
            fault_cycles <= 0; stop_cycles <= 0; elapsed_cycles <= 0;
            arm_limit <= 0; response_limit <= 0; required_mask<=0;
        end else begin
            accepted <= 0; rejected <= 0; reject_code <= 0; done <= 0;
            if (set_session || arm) begin
                if (commands_conflict) begin rejected <= 1; reject_code <= 6; end
                else if (busy) begin rejected <= 1; reject_code <= 1; end
                else if (set_session) begin
                    if (session_in == 0) begin rejected <= 1; reject_code <= 4; end
                    else accepted <= 1;
                end else if (!session_valid) begin rejected <= 1; reject_code <= 2; end
                else if (last_test_id >= MAX_TEST_ID || test_id_in != last_test_id + 1) begin
                    rejected <= 1; reject_code <= 3;
                end else if (arm_timeout_in == 0 || response_timeout_in == 0 || !mask_valid) begin
                    rejected <= 1; reject_code <= 4;
                end else if (!inputs_ready) begin rejected <= 1; reject_code <= 5; end
                else accepted <= 1;
            end

            // Cancel always takes priority, even if another command conflicts.
            if (cancel) begin
                if (busy) begin state <= CANCELLED; done <= 1; end
            end else if (accept_session) begin
                // Re-sending the CURRENT session is idempotent: never reset IDs.
                if (!session_valid || session_id != session_in) begin
                    session_valid <= 1; session_id <= session_in;
                    last_test_id <= 0; test_id <= 0; result_present <= 0;
                    state <= EMPTY; reference_seen <= 0;
                    valid_bits <= 0; duplicate_bits <= 0;
                    fault_cycles <= 0; stop_cycles <= 0; elapsed_cycles <= 0; required_mask<=0;
                end
            end else if (accept_arm) begin
                last_test_id <= test_id_in; test_id <= test_id_in; result_present <= 1;
                arm_limit <= arm_timeout_in; response_limit <= response_timeout_in; required_mask<=required_mask_in[1:0];
                reference_seen <= reference_event;
                state <= reference_event ? MEASURING : ARMED;
                valid_bits <= 0; duplicate_bits <= 0;
                fault_cycles <= 0; stop_cycles <= 0; elapsed_cycles <= 0;
            end else if (state == ARMED) begin
                // An observed response at/before the reference is not attributed
                // to the new stimulus. No numerical delay is marked valid.
                if (fault_edge || stop_edge) begin state <= EARLY; done <= 1; end
                else if (reference_event) begin
                    reference_seen <= 1; state <= MEASURING; elapsed_cycles <= 0;
                end else if (elapsed_cycles >= arm_limit - 1) begin
                    elapsed_cycles <= arm_limit; state <= ARM_TIMEOUT; done <= 1;
                end else elapsed_cycles <= elapsed_cycles + 1'b1;
            end else if (state == MEASURING) begin
                elapsed_cycles <= elapsed_cycles + 1'b1;
                if (fault_edge) begin
                    if (!valid_bits[0]) begin fault_cycles <= elapsed_cycles + 1'b1; valid_bits[0] <= 1; end
                    else duplicate_bits[0] <= 1;
                end
                if (stop_edge) begin
                    if (!valid_bits[1]) begin stop_cycles <= elapsed_cycles + 1'b1; valid_bits[1] <= 1; end
                    else duplicate_bits[1] <= 1;
                end
                // Responses on the deadline count. First observations are frozen.
                if ((!required_mask[0] || valid_bits[0] || fault_edge) &&
                    (!required_mask[1] || valid_bits[1] || stop_edge)) begin
                    state <= COMPLETE; done <= 1;
                end else if (elapsed_cycles >= response_limit - 1) begin
                    state <= RESPONSE_TIMEOUT; done <= 1;
                end
            end
        end
    end
endmodule
