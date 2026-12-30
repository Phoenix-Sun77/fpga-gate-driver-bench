`timescale 1ns/1ps
// Public-port unit test: isolate protection/terminal gating without forcing DUT internals.
module fault_reference_link_tb;
    reg clk=0;always #10 clk=~clk;
    reg reset_n=0,execute_req=0,ready=1,capture_busy=0;
    reg [3:0] capture_state=0;
    reg [1:0] mode=1;
    reg run_enable=0,stim_busy=0,signal_out=0;
    reg fault_valid=0,fault_latched=0,stim_rejected=0,manual_clear=0,cancel_active=0;
    reg reference_mode=1;
    reg [31:0] fault_delay_cycles=0,fault_width_cycles=100;
    wire execute_accepted,execute_rejected,start_req,trigger_req,owned;
    wire reference_event,external_cancel,stop_req,output_allowed,fault_inject_out;
    wire [1:0] cancel_reason;
    integer checks=0,references=0;
    fault_reference_link dut(.*);
    always @(posedge clk) if(reset_n && reference_event) references=references+1;
    task check(input bit ok,input string label);
        begin checks=checks+1;if(!ok)$fatal(1,"FAIL: %s",label);end
    endtask
    task tick;begin @(posedge clk);#1;end endtask
    task begin_pulse(input integer delay_cycles);
        begin
            @(negedge clk);reset_n=0;execute_req=0;capture_busy=0;capture_state=0;
            run_enable=0;stim_busy=0;signal_out=0;fault_valid=0;fault_latched=0;
            stim_rejected=0;manual_clear=0;cancel_active=0;fault_delay_cycles=delay_cycles;
            tick();@(negedge clk);reset_n=1;capture_busy=1;capture_state=1;execute_req=1;
            tick();check(execute_accepted && start_req && owned,"execution establishes sole ownership");
            @(negedge clk);execute_req=0;run_enable=1;stim_busy=1;signal_out=1;tick();
            if(delay_cycles==0)check(fault_inject_out,"zero delay injection launched");
            else check(!fault_inject_out,"delayed injection pending");
        end
    endtask
    task release_trial;
        begin
            @(negedge clk);capture_busy=0;capture_state=6;run_enable=0;stim_busy=0;signal_out=0;
            repeat(3) tick();check(!owned && !fault_inject_out,"terminal releases ownership without replay");
        end
    endtask
    initial begin
        #1;reset_n=1;#1;reset_n=0;
        // Protection can arrive during the wait or during the pulse.
        for(integer phase=0;phase<2;phase=phase+1) begin
            for(integer source=0;source<3;source=source+1) begin
                begin_pulse(phase?100:0);tick();
                @(negedge clk);
                if(source==0)fault_valid=1;else if(source==1)fault_latched=1;else run_enable=0;
                #1;check(external_cancel && cancel_reason==2,"protection requests cancellation with reason 2");
                check(!fault_inject_out,"protection removes fault output without extra clock");
                tick();release_trial();
            end
        end
        begin_pulse(0);@(negedge clk);cancel_active=1;#1;
        check(!fault_inject_out && !reference_event,"cancel before reference sampling suppresses both");
        tick();release_trial();
        begin_pulse(0);tick();@(negedge clk);manual_clear=1;#1;
        check(external_cancel && cancel_reason==1,"manual clear enters common cancellation path");
        cancel_active=external_cancel;#1;check(!fault_inject_out,"propagated manual cancel gates injection");
        release_trial();
        begin_pulse(100);@(negedge clk);stim_rejected=1;#1;
        check(external_cancel && cancel_reason==3,"stimulus rejection cancels before fault");
        cancel_active=external_cancel;tick();release_trial();
        begin_pulse(0);tick();@(negedge clk);execute_req=1;tick();
        check(execute_rejected && !start_req,"duplicate E cannot restart pulse generator");
        @(negedge clk);execute_req=0;capture_busy=0;#1;
        check(!fault_inject_out && stop_req,"completion gates fault output and requests waveform stop");
        release_trial();
        begin_pulse(100);#3;reset_n=0;#1;check(!owned && !fault_inject_out,"reset aborts pending fault");
        begin_pulse(0);#3;reset_n=0;#1;check(!owned && !fault_inject_out,"reset aborts active fault");
        check(references>0,"test exercised fault references");
        $display("PASS: fault_reference_link checks=%0d",checks);$finish;
    end
    initial begin #100000;$fatal(1,"FAIL: watchdog");end
endmodule
