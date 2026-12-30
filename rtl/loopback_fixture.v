`timescale 1ns/1ps
// INTERNAL synchronous fixture, never an external-device measurement.
// At reference edge R, start elapsed=0. Registered feedback rises at R+6/R+17.
// Capture synchronizer/edge detector observes those transitions at R+9/R+20.
module loopback_fixture(
    input wire clk,reset_n,capture_busy,signal_out,
    input wire [1:0] profile,
    output reg fault_pin,stop_pin,
    output wire reference_event,
    output reg [7:0] elapsed
);
    reg started,previous_output;
    reg [1:0] active_profile;
    assign reference_event=capture_busy && !started && signal_out && !previous_output;
    always @(posedge clk or negedge reset_n) begin
        if(!reset_n) begin
            started<=0; previous_output<=0; elapsed<=0;
            fault_pin<=0; stop_pin<=0; active_profile<=0;
        end else begin
            previous_output<=signal_out;
            if(!capture_busy) begin
                started<=0; elapsed<=0; fault_pin<=0; stop_pin<=0;
            end else if(reference_event) begin
                started<=1; elapsed<=0; active_profile<=profile;
            end else if(started) begin
                if(elapsed!=255) elapsed<=elapsed+1'b1;
                if(elapsed==5 && active_profile!=2) fault_pin<=1;
                if(elapsed==16 && active_profile==0) stop_pin<=1;
            end
        end
    end
endmodule
