`timescale 1ns/1ps
module stage11_fault_top_tb;
    parameter FAULT_ACTIVE_HIGH=1, STOP_ACTIVE_HIGH=1;
    localparam BIT_NS=200;
    reg clk=0,reset_n=0,rx=1,key_clear_n=1;
    reg fault_active=0,stop_active=0;
    wire fault_pin=FAULT_ACTIVE_HIGH ? fault_active : ~fault_active;
    wire stop_pin=STOP_ACTIVE_HIGH ? stop_active : ~stop_active;
    wire tx,stimulus,run_monitor,injection;
    integer checks=0,lines=0,fd,events_fd,id=0,references=0,output_edges=0;
    integer expected_fault=0,expected_stop=0,saved_fault=0,saved_stop=0,before_refs;
    time reference_time=0,fault_time=0,stop_time=0;
    string incoming="",last_line="";
    reg [7:0] received_byte;
    stage11_fault_top #(.BAUD_RATE(5_000_000),.DEBOUNCE_CYCLES(3),
        .FAULT_ACTIVE_HIGH(FAULT_ACTIVE_HIGH),.STOP_ACTIVE_HIGH(STOP_ACTIVE_HIGH)) dut (
        .clk(clk),.reset_n(reset_n),.key_clear_n(key_clear_n),.uart_rx(rx),.uart_tx(tx),
        .ext_fault_in(fault_pin),.ext_stop_in(stop_pin),
        .fault_inject_out(injection),.ext_stimulus_out(stimulus),.run_monitor_out(run_monitor));
    always #10 clk=~clk;
    always @(posedge stimulus) output_edges=output_edges+1;
    always @(posedge clk) begin
        if(dut.reset_ok && dut.u_system.reference_event) begin
            reference_time=$time; references=references+1;
        end
        #1;
        if(!dut.reset_ok || !dut.capture_busy)
            if(stimulus!==0 || run_monitor!==0 || injection!==0) $fatal(1,"FAIL: output outside numbered acquisition/reset");
    end
    // Independent UART wire decoder, no DUT receiver reused in this testbench.
    initial forever begin
        @(negedge tx); #(BIT_NS/2);
        if(tx!==0) $fatal(1,"FAIL: UART start");
        for(integer b=0;b<8;b=b+1) begin #(BIT_NS); received_byte[b]=tx; end
        #(BIT_NS); if(tx!==1) $fatal(1,"FAIL: UART stop/collision");
        incoming={incoming,received_byte};
        if(received_byte==10) begin
            last_line=incoming; incoming=""; lines=lines+1;
            $fwrite(fd,"%s",last_line);
        end
    end
    task check(input bit condition,input string message);
        begin checks=checks+1; if(!condition) begin $display("LINE: %s",last_line); $fatal(1,"FAIL: %s",message); end end
    endtask
    task byte_send(input [7:0] value);
        begin
            @(negedge clk); rx=0; #(BIT_NS);
            for(integer b=0;b<8;b=b+1) begin rx=value[b]; #(BIT_NS); end
            rx=1; #(BIT_NS);
        end
    endtask
    task send(input string value);
        begin for(integer n=0;n<value.len();n=n+1) byte_send(value[n]); end
    endtask
    task exchange(input string command);
        integer previous;
        begin previous=lines; send(command); wait(lines>previous); repeat(25) @(negedge clk); end
    endtask
    function [63:0] hex_at(input integer offset,input integer count);
        reg [63:0] value; reg [7:0] c;
        begin
            value=0;
            for(integer n=0;n<count;n=n+1) begin
                c=last_line[offset+n];
                if(c>=48 && c<=57) value=(value<<4)+(c-48);
                else if(c>=65 && c<=70) value=(value<<4)+(c-65+10);
                else $fatal(1,"FAIL: invalid hex");
            end
            hex_at=value;
        end
    endfunction
    task result_check(input [7:0] op,input integer code,input integer state);
        begin
            check(last_line.len()==138,"fixed response length");
            check(last_line[0]==33 && last_line[1]==49 && last_line[2]==49,"version prefix");
            check(last_line[4]==op && hex_at(6,1)==code,"operation/code");
            check((hex_at(69,4)&15)==state,"state");
            check(hex_at(101,8)==50_000_000 && hex_at(110,4)==127,"clock/capabilities");
        end
    endtask
    task quiet;
        begin fault_active=0;stop_active=0;repeat(30) @(negedge clk);end
    endtask
    task session;
        begin exchange("!S0123456789ABCDEF\015\n");result_check("S",0,0);id=0;end
    endtask
    task cfg(input [7:0] addr,input [31:0] value);
        begin exchange($sformatf("P%02X=%08X\015\n",addr,value));
            check(last_line.len()==20 && last_line[14]=="0","configuration accepted");end
    endtask
    task arm_test(input integer deadline);
        begin
            quiet();id=id+1;
            exchange($sformatf("!A0123456789ABCDEF%08X000F4240%08X300000000000000000\015\n",id,deadline));
            result_check("A",0,1);check(stimulus==0 && run_monitor==0,"A never drives output");
        end
    endtask
    task execute_test;
        begin exchange($sformatf("!E0123456789ABCDEF%08X\015\n",id));
            check(last_line[4]=="E" && hex_at(6,1)==0,"E accepted");end
    endtask
    task query_test(input integer state);
        begin
            exchange($sformatf("!Q0123456789ABCDEF%08X\015\n",id));result_check("Q",0,state);
            check(hex_at(34,16)==64'h0123456789ABCDEF && hex_at(60,8)==id,"result identity");
            if(state>=3) check(stimulus==0 && run_monitor==0,"terminal output off");
        end
    endtask
    // Expected count comes from event timestamps and the specified sampling pipeline,
    // not the DUT count registers: first sampling edge + two consumer clock edges.
    task fault_pulse(input integer delay_ns,input integer width_ns);
        begin
            @(posedge stimulus);#(delay_ns);fault_time=$time;
            expected_fault=(($time-reference_time+19)/20)+2;
            fault_active=1;#(width_ns);fault_active=0;
        end
    endtask
    task stop_pulse(input integer delay_ns,input integer width_ns);
        begin
            @(posedge stimulus);#(delay_ns);stop_time=$time;
            expected_stop=(($time-reference_time+19)/20)+2;
            stop_active=1;#(width_ns);stop_active=0;
        end
    endtask
    task verify_pair;
        begin
            query_test(3);
            check((hex_at(69,4)&'h30)=='h30,"both channels valid");
            check(hex_at(74,8)==expected_fault && hex_at(83,8)==expected_stop,"asynchronous timestamp oracle");
            $fwrite(events_fd,"%0d,%0t,%0t,%0t,%0d,%0d\n",id,reference_time,fault_time,stop_time,expected_fault,expected_stop);
        end
    endtask
    integer injections=0,expected_mask=3,expected_ref=0,delay_setting=0,width_setting=0;
    integer before_injections,baseline_count;
    time injection_start=0,injection_end=0,pwm_sample=0;
    always @(posedge injection) begin injection_start=$time;injections=injections+1;end
    always @(negedge injection) injection_end=$time;
    task arm_config(input integer mask,refmode,delay_cycles,width_cycles,arm_deadline,response_deadline);
        begin
            id=id+1;expected_mask=mask;expected_ref=refmode;delay_setting=delay_cycles;width_setting=width_cycles;
            exchange($sformatf("!A0123456789ABCDEF%08X%08X%08X%1X%1X%08X%08X\015\n",
                id,arm_deadline,response_deadline,mask[3:0],refmode[3:0],delay_cycles,width_cycles));
            result_check("A",0,1);
            check(hex_at(115,1)==mask && hex_at(117,1)==refmode && hex_at(119,8)==delay_cycles && hex_at(128,8)==width_cycles,"frozen acquisition configuration");
            check(injection==0 && stimulus==0,"A cannot inject or stimulate");
        end
    endtask
    task fault_response(input integer delay_ns);
        begin
            @(posedge injection);#(delay_ns);fault_time=$time;
            // Injection is registered after its launch edge, sampled as reference one clock later.
            expected_fault=(($time-(injection_start+20)+19)/20)+2;
            fault_active=1;#100;fault_active=0;
        end
    endtask
    task stop_response(input integer delay_ns);
        begin
            @(posedge injection);#(delay_ns);stop_time=$time;
            expected_stop=(($time-(injection_start+20)+19)/20)+2;
            stop_active=1;#100;stop_active=0;
        end
    endtask
    task pulse_oracle(input integer delay_cycles,width_cycles);
        begin
            @(posedge stimulus);@(posedge clk);pwm_sample=$time;
            @(posedge injection);
            check(($time-pwm_sample)==20*delay_cycles,"fault launch delay from sampled PWM edge");
            @(negedge injection);
            check(($time-injection_start)==20*width_cycles,"full pulse width when still acquiring");
        end
    endtask
    task selected_result(input integer mask);
        begin
            query_test(3);
            check(((hex_at(69,4)>>4)&3)==mask,"only required endpoints valid");
            check(hex_at(115,1)==mask && hex_at(117,1)==1,"terminal configuration retained");
            check(reference_time==injection_start+20,"reference is sampled physical fault-command edge");
            check(hex_at(74,8)==((mask&1)?expected_fault:0),"fault count or unused zero");
            check(hex_at(83,8)==((mask&2)?expected_stop:0),"stop count or unused zero");
            check(injection==0,"completion removes fault command");
        end
    endtask

    initial begin
        fd=$fopen("external_transcript.txt","w");events_fd=$fopen("event_oracle.csv","w");
        if(!fd || !events_fd) $fatal(1,"FAIL: evidence file open");
        $fwrite(events_fd,"test_id,reference_ps,fault_edge_ps,stop_edge_ps,expected_fault_cycles,expected_stop_cycles\n");
        repeat(8) @(negedge clk);#3;reset_n=1;
        #1;check(stimulus==0 && run_monitor==0 && !dut.reset_ok,"asynchronous release waits for clocks");
        repeat(30) @(negedge clk);send("\n");
        exchange("!V\015\n");result_check("V",0,0);
        cfg('h10,1);cfg('h12,25);cfg('h11,100);
        // Legacy unnumbered start is kept internal; no external automatic replay.
        send("S");repeat(100) @(negedge clk);
        check(dut.run_enable && stimulus==0 && run_monitor==0,"legacy S cannot drive connector");
        send("C");repeat(100) @(negedge clk);session();
        for(integer phase=1;phase<20;phase=phase+6) begin
            arm_test(1000);before_refs=references;
            fork execute_test();fault_pulse(200+phase,100);stop_pulse(540+phase,100);join
            repeat(1000) @(negedge clk);verify_pair();
            check(references==before_refs+1,"one reference for numbered execution");
        end
        // Duplicate E, old ID, silent host interval, and inventory-only reconnect.
        saved_fault=hex_at(74,8);saved_stop=hex_at(83,8);before_refs=references;
        exchange($sformatf("!E0123456789ABCDEF%08X\015\n",id));result_check("E",9,3);
        exchange($sformatf("!Q0123456789ABCDEF%08X\015\n",id-1));
        check(hex_at(6,1)!=0,"old ID rejected");
        repeat(20000) @(negedge clk);send("\n");
        exchange("!V\015\n");exchange("!I\015\n");query_test(3);
        check(references==before_refs && hex_at(74,8)==saved_fault && hex_at(83,8)==saved_stop,"reconnect holds same result without execution");
        // Reverse order and simultaneous events, using finite double-pulse stimulus.
        cfg('h10,2);cfg('h13,40);cfg('h14,50);cfg('h15,60);
        arm_test(1000);
        fork execute_test();fault_pulse(807,100);stop_pulse(207,100);join
        verify_pair();check(expected_stop<expected_fault,"reverse endpoint order preserved");
        arm_test(1000);
        fork execute_test();fault_pulse(307,100);stop_pulse(307,100);join
        verify_pair();check(expected_stop==expected_fault,"simultaneous endpoints");
        // Capture remains alive after both pulses have finished.
        arm_test(2000);
        fork execute_test();fault_pulse(5007,100);stop_pulse(7007,100);join
        verify_pair();
        // Duplicate FAULT never replaces its first count while waiting for STOP.
        arm_test(1000);
        fork
            execute_test();
            begin fault_pulse(207,100);#100;fault_active=1;#100;fault_active=0;end
            stop_pulse(1207,100);
        join
        verify_pair();check((hex_at(69,4)&'h40)!=0,"duplicate FAULT flagged");
        arm_test(1000);
        fork execute_test();fault_pulse(207,100);join
        query_test(5);check((hex_at(69,4)&'h30)=='h10 && hex_at(74,8)==expected_fault,"partial FAULT preserved");
        arm_test(1000);
        fork execute_test();stop_pulse(207,100);join
        query_test(5);check((hex_at(69,4)&'h30)=='h20 && hex_at(83,8)==expected_stop,"partial STOP preserved");
        arm_test(1000);execute_test();query_test(5);
        check((hex_at(69,4)&'h30)==0,"no fabricated feedback");
        // Sub-clock pulse intentionally lies strictly between sampling edges.
        arm_test(1000);
        fork execute_test();fault_pulse(201,2);stop_pulse(407,100);join
        query_test(5);check((hex_at(69,4)&'h30)=='h20,"narrow unsampled pulse is invalid, not a claimed capture");
        arm_test(1000000);#3;fault_active=1;#100;fault_active=0;repeat(20) @(negedge clk);
        query_test(7);before_refs=references;
        exchange($sformatf("!E0123456789ABCDEF%08X\015\n",id));result_check("E",9,7);
        check(references==before_refs,"EARLY does not execute");
        arm_test(2000000);execute_test();
        exchange($sformatf("!C0123456789ABCDEF%08X\015\n",id));query_test(6);
        check((hex_at(69,4)>>14)==1,"UART cancel reason");
        arm_test(2000000);execute_test();
        #3;key_clear_n=0;repeat(30) @(negedge clk);key_clear_n=1;query_test(6);
        check((hex_at(69,4)>>14)==1,"S3 cancel reason");
        // Reset during active PWM must clear the actual connector immediately.
        cfg('h10,1);arm_test(2000000);execute_test();
        @(posedge stimulus);#3;reset_n=0;#1;
        check(stimulus==0 && run_monitor==0,"reset asynchronously clears connector");
        fault_active=1;repeat(8) @(negedge clk);#3;reset_n=1;
        repeat(30) @(negedge clk);send("\n");exchange("!I\015\n");
        result_check("I",0,0);check(hex_at(34,16)==0,"reset invalidates old session");
        exchange($sformatf("!E0123456789ABCDEF%08X\015\n",id));
        check(hex_at(6,1)!=0 && stimulus==0,"old execution after reset rejected");
        session();
        cfg('h10,2);cfg('h13,40);cfg('h14,50);cfg('h15,60);
        exchange("!A0123456789ABCDEF00000001000F4240000003E8300000000000000000\015\n");
        check(hex_at(6,1)==5 && stimulus==0,"held-active input after reset blocks A");
        quiet();cfg('h10,2);cfg('h13,40);cfg('h14,50);cfg('h15,60);
        arm_test(1000);
        fork execute_test();fault_pulse(207,100);stop_pulse(407,100);join
        verify_pair();check(!dut.queue_overflow,"no UART queue overflow");
        check(stimulus==0 && run_monitor==0,"final idle state");
        cfg('h10,1);cfg('h12,25);cfg('h11,100);
        // Unused input held active must neither block arm nor cause EARLY/timeout.
        quiet();stop_active=1;repeat(20) @(negedge clk);
        arm_config(1,1,0,4,1000000,2000);before_injections=injections;
        fork execute_test();fault_response(207);pulse_oracle(0,4);join
        selected_result(1);baseline_count=hex_at(74,8);
        check(injections==before_injections+1,"exactly one injection");
        quiet();fault_active=1;repeat(20) @(negedge clk);
        arm_config(2,1,27,7,1000000,2000);
        fork execute_test();stop_response(407);pulse_oracle(27,7);join
        selected_result(2);
        // Changing pre-fault delay must not change fault-relative response count.
        quiet();arm_config(1,1,43,1,1000000,2000);
        fork execute_test();fault_response(207);pulse_oracle(43,1);join
        selected_result(1);check(hex_at(74,8)==baseline_count,"latency independent of pre-fault delay; one-cycle pulse captured");
        quiet();arm_config(3,1,5,1000000,1000000,2000);
        fork execute_test();fault_response(207);stop_response(407);join
        selected_result(3);
        check(injection_end-injection_start<20*1000000,"successful completion truncates maximum pulse width");
        before_injections=injections;
        exchange($sformatf("!E0123456789ABCDEF%08X\015\n",id));result_check("E",9,3);
        exchange($sformatf("!A0123456789ABCDEF%08X000F4240000007D0100000000000000000\015\n",id));
        check(hex_at(6,1)!=0,"duplicate arm rejected");query_test(3);
        check(hex_at(115,1)==3 && hex_at(117,1)==1 && hex_at(119,8)==5 && hex_at(128,8)==1000000,"rejected A cannot mutate frozen result config");
        check(injections==before_injections,"duplicate A/E do not repeat fault command");
        // Malformed and unsupported configurations preserve held result.
        exchange($sformatf("!A0123456789ABCDEF%08X000F4240000007D0010000000000000001\015\n",id+1));
        check(hex_at(6,1)==4,"zero channel mask rejected");
        exchange($sformatf("!A0123456789ABCDEF%08X000F4240000007D0410000000000000001\015\n",id+1));
        check(hex_at(6,1)==4,"out of range channel mask rejected");
        exchange($sformatf("!A0123456789ABCDEF%08X000F4240000007D0320000000000000001\015\n",id+1));
        check(hex_at(6,1)==4,"unsupported reference rejected");
        exchange($sformatf("!A0123456789ABCDEF%08X000F4240000007D0310000000000000000\015\n",id+1));
        check(hex_at(6,1)==4,"zero fault width rejected");
        exchange($sformatf("!A0123456789ABCDEF%08X000F4240000007D0300000000000000001\015\n",id+1));
        check(hex_at(6,1)==4,"PWM reference cannot carry fault pulse");
        exchange($sformatf("!A0123456789ABCDEF%08X000F4240000007D0\015\n",id+1));
        check(hex_at(6,1)==8,"old short A rejected rather than misinterpreted");
        // Selected input arriving before fault reference is EARLY and prevents injection.
        quiet();arm_config(1,1,100000,100,1000000,2000);before_injections=injections;
        fork execute_test();fault_pulse(207,100);join
        query_test(7);check(injections==before_injections,"EARLY suppresses delayed fault output");
        // A long wait for fault reference consumes arm timeout, not response timeout.
        quiet();arm_config(1,1,100000,100,50000,2000);execute_test();
        repeat(60000) @(negedge clk);query_test(4);
        check(injections==before_injections && injection==0,"arm timeout suppresses injection");
        quiet();arm_config(1,1,5,1000000,1000000,100);execute_test();query_test(5);
        check(injection==0 && (hex_at(69,4)&'h30)==0,"required endpoint absent times out and stops fault output");
        quiet();arm_config(3,1,5,1000000,1000000,100);
        fork execute_test();fault_response(207);join
        query_test(5);check((hex_at(69,4)&'h30)=='h10 && hex_at(74,8)==expected_fault,"dual partial timeout retains selected capture");
        // Cancel while waiting for fault and while fault is asserted.
        quiet();arm_config(2,1,1000000,1000000,2000000,2000000);before_injections=injections;
        execute_test();exchange($sformatf("!C0123456789ABCDEF%08X\015\n",id));query_test(6);
        check(injections==before_injections && injection==0,"cancel while waiting prevents injection");
        quiet();arm_config(2,1,5,1000000,2000000,2000000);execute_test();
        check(injection==1,"long pulse still active before cancel");
        exchange($sformatf("!C0123456789ABCDEF%08X\015\n",id));query_test(6);
        check(injection==0,"UART cancel deasserts fault output");
        quiet();arm_config(1,1,5,1000000,2000000,2000000);execute_test();
        #3;key_clear_n=0;repeat(30) @(negedge clk);key_clear_n=1;query_test(6);
        check(injection==0,"manual clear deasserts fault output");
        quiet();arm_config(1,0,0,0,1000000,1000);before_injections=injections;
        fork execute_test();fault_pulse(207,100);join
        query_test(3);check(injections==before_injections && hex_at(115,1)==1,"single channel PWM mode has no injection");
        quiet();arm_config(1,1,5,1000000,2000000,2000000);execute_test();
        check(injection==1,"fault active before reset");#3;reset_n=0;#1;
        check(injection==0 && stimulus==0 && run_monitor==0,"asynchronous reset removes all connector outputs");
        repeat(8) @(negedge clk);reset_n=1;repeat(30) @(negedge clk);send("\n");
        exchange("!I\015\n");result_check("I",0,0);
        check(hex_at(115,1)==0 && hex_at(117,1)==0 && hex_at(128,8)==0,"reset clears frozen configuration");

        $display("PASS: stage11_fault_top fault_high=%0d stop_high=%0d checks=%0d lines=%0d",FAULT_ACTIVE_HIGH,STOP_ACTIVE_HIGH,checks,lines);
        $fclose(fd);$fclose(events_fd);$finish;
    end
    initial begin #100000000; $fatal(1,"FAIL: watchdog");end
endmodule
