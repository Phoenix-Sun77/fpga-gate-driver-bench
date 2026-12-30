`timescale 1ns / 1ps
module fault_reference_capture_tb;
    parameter ACTIVE_LOW = 0;
    reg clk=0; always #10 clk=~clk;
    reg reset_n=0, set_session=0, arm=0, reference_event=0, cancel=0;
    reg [63:0] session_in=0;
    reg [31:0] test_id_in=1, arm_timeout_in=30, response_timeout_in=80;
    reg [3:0] required_mask_in=3;
    wire [1:0] required_mask;
    reg fault_active=0, stop_active=0;
    wire fault_pin=ACTIVE_LOW ? ~fault_active : fault_active;
    wire stop_pin=ACTIVE_LOW ? ~stop_active : stop_active;
    wire session_valid, result_present, busy, inputs_ready, accepted, rejected, done, reference_seen;
    wire [63:0] session_id;
    wire [31:0] last_test_id, test_id, fault_cycles, stop_cycles, elapsed_cycles;
    wire [3:0] state, reject_code;
    wire [1:0] valid_bits, duplicate_bits;
    fault_reference_capture #(.FAULT_ACTIVE_HIGH(!ACTIVE_LOW), .STOP_ACTIVE_HIGH(!ACTIVE_LOW),
                                .MAX_TEST_ID(7)) dut(.*);
    integer checks=0, ticks=0, ref_tick, expected_fault, expected_stop, phase, n;
    integer record_file;
    reg [63:0] nonce=64'h1234567800000000;
    reg [31:0] saved_fault, saved_stop;
    always @(posedge clk) ticks=ticks+1;

    task check(input bit condition, input string label);
        begin
            checks=checks+1;
            if (!condition) $fatal(1,"FAIL: %s state=%0d id=%0d valid=%b fault=%0d stop=%0d",label,state,test_id,valid_bits,fault_cycles,stop_cycles);
        end
    endtask
    task clocks(input integer count);
        repeat(count) begin @(posedge clk); #1; end
    endtask
    task quiet;
        begin @(negedge clk); fault_active=0; stop_active=0; clocks(10); check(inputs_ready,"inputs settled inactive"); end
    endtask
    task new_session;
        begin
            quiet(); nonce=nonce+1;
            @(negedge clk); session_in=nonce; set_session=1;
            @(posedge clk); #1;
            check(accepted && session_valid && state==0 && !result_present && last_test_id==0,"new session clears previous result");
            @(negedge clk); set_session=0;
        end
    endtask
    task arm_test(input integer id, input integer arm_limit, input integer response_limit, input bit with_reference);
        begin
            @(negedge clk); test_id_in=id; arm_timeout_in=arm_limit; response_timeout_in=response_limit;
            arm=1; reference_event=with_reference;
            @(posedge clk); #1; ref_tick=ticks;
            check(accepted && busy && result_present && test_id==id && valid_bits==0,"arm accepted, previous valid flags cleared");
            check(state==(with_reference?2:1),"arm state");
            @(negedge clk); arm=0; reference_event=0;
        end
    endtask
    task reference;
        begin
            @(negedge clk); reference_event=1;
            @(posedge clk); #1; ref_tick=ticks; check(state==2 && reference_seen,"reference begins measurement");
            @(negedge clk); reference_event=0;
        end
    endtask
    task stop_test;
        begin
            @(negedge clk); cancel=1;
            @(posedge clk); #1; check(state==6 && done && !busy,"cancel terminates outstanding test");
            @(negedge clk); cancel=0;
        end
    endtask
    task reject_arm(input integer id, input integer limit, input integer code);
        begin
            @(negedge clk); arm=1; test_id_in=id; response_timeout_in=limit;
            @(posedge clk); #1; check(rejected && !accepted && reject_code==code,"arm rejected with expected reason");
            @(negedge clk); arm=0;
        end
    endtask
    task write_record;
        $fdisplay(record_file,"{\"session_id\":\"%016h\",\"test_id\":%0d,\"session_valid\":%0d,\"result_present\":%0d,\"state\":%0d,\"reference_seen\":%0d,\"valid_bits\":%0d,\"fault_cycles\":%0d,\"stop_cycles\":%0d,\"elapsed_cycles\":%0d,\"required_mask\":%0d}",session_id,test_id,session_valid,result_present,state,reference_seen,valid_bits,fault_cycles,stop_cycles,elapsed_cycles,required_mask);
    endtask

    initial begin
        if (ACTIVE_LOW) record_file=$fopen("records_low.jsonl","w");
        else record_file=$fopen("records_high.jsonl","w");
        check(record_file!=0,"record output opens");
        // Exercise a real asynchronous assertion, not only power-on initialization.
        #2; reset_n=1; #2; reset_n=0; #3; reset_n=1; clocks(10);
        reject_arm(1,80,2);
        @(negedge clk); set_session=1; session_in=0;
        @(posedge clk); #1; check(rejected && reject_code==4,"zero session rejected");
        @(negedge clk); set_session=0;
        new_session(); reject_arm(2,80,3); reject_arm(1,0,4);
        @(negedge clk); arm_timeout_in=0;
        reject_arm(1,80,4); arm_timeout_in=30;
        @(negedge clk); fault_active=1; clocks(6); reject_arm(1,80,5); quiet();

        // Sweep asynchronous phases. Golden timestamps use pin transition time
        // and the specified 2 synchronizer stages + consuming register, not DUT internals.
        for (phase=1; phase<20; phase=phase+1) if (phase!=10) begin
            new_session(); arm_test(1,30,80,0); reference();
            @(negedge clk); #(phase); fault_active=1; expected_fault=ticks+3-ref_tick;
            clocks(6);
            check(valid_bits==1 && fault_cycles==expected_fault,"FAULT exact observed count over asynchronous phase sweep");
            @(negedge clk); #(20-phase); stop_active=1; expected_stop=ticks+3-ref_tick;
            clocks(4);
            check(state==3 && valid_bits==3 && stop_cycles==expected_stop,"STOP exact observed count over asynchronous phase sweep");
            saved_fault=fault_cycles; saved_stop=stop_cycles;
            clocks(3); check(!done && fault_cycles==saved_fault && stop_cycles==saved_stop,"terminal record stable; done is one cycle");
            write_record();
        end
        // Same-cycle reference and accepted arm.
        new_session(); arm_test(1,30,80,1);
        @(negedge clk); fault_active=1; stop_active=1; expected_fault=ticks+3-ref_tick;
        clocks(4); check(state==3 && fault_cycles==expected_fault && stop_cycles==expected_fault,"simultaneous responses");
        write_record();
        // Terminal state cannot be overwritten by more edges or duplicate IDs.
        saved_fault=fault_cycles; saved_stop=stop_cycles;
        quiet(); @(negedge clk); fault_active=1; stop_active=1; clocks(4);
        check(state==3 && fault_cycles==saved_fault && stop_cycles==saved_stop,"late edges cannot overwrite record");
        quiet(); reject_arm(1,80,3); check(state==3 && valid_bits==3,"duplicate ID rejection preserves record");
        @(negedge clk); set_session=1; session_in=session_id;
        @(posedge clk); #1; check(accepted && last_test_id==1 && state==3,"same session retry is idempotent");
        @(negedge clk); set_session=0;

        new_session(); arm_test(1,30,80,1);
        @(negedge clk); stop_active=1; clocks(4);
        check(valid_bits==2 && state==2,"STOP may arrive before FAULT; separate endpoints");
        @(negedge clk); fault_active=1; clocks(4);
        check(state==3 && stop_cycles<fault_cycles,"reversed endpoint ordering retained"); write_record();

        new_session(); arm_test(1,30,80,1);
        @(negedge clk); fault_active=1; clocks(4); saved_fault=fault_cycles;
        @(negedge clk); fault_active=0; clocks(4);
        @(negedge clk); fault_active=1; clocks(4);
        check(duplicate_bits==1 && fault_cycles==saved_fault && state==2,"duplicate FAULT ignored and flagged");
        reject_arm(2,1,1);
        @(negedge clk); set_session=1; session_in=64'hdead;
        @(posedge clk); #1; check(rejected && reject_code==1 && session_id==nonce,"session change rejected during acquisition");
        @(negedge clk); set_session=0; stop_active=1; clocks(4);
        check(state==3 && fault_cycles==saved_fault,"rejected commands do not stop acquisition"); write_record();

        new_session(); arm_test(1,8,15,0); clocks(8);
        check(state==4 && valid_bits==0 && elapsed_cycles==8 && !reference_seen,"waiting-for-reference timeout"); write_record();
        new_session(); arm_test(1,30,8,1); clocks(8);
        check(state==5 && valid_bits==0 && elapsed_cycles==8,"no-response timeout"); write_record();
        new_session(); arm_test(1,30,15,1);
        @(negedge clk); fault_active=1; clocks(16);
        check(state==5 && valid_bits==1 && elapsed_cycles==15,"partial response retained on timeout"); write_record();

        new_session(); arm_test(1,30,8,1);
        // Next pin transition will be consumed 3 clocks later, exactly at limit 8.
        while (ticks-ref_tick<5) clocks(1);
        @(negedge clk); fault_active=1; stop_active=1; clocks(3);
        check(state==3 && fault_cycles==8 && stop_cycles==8,"deadline responses win over timeout"); write_record();
        new_session(); arm_test(1,30,8,1);
        while (ticks-ref_tick<6) clocks(1);
        @(negedge clk); fault_active=1; stop_active=1; clocks(3);
        check(state==5 && valid_bits==0 && elapsed_cycles==8,"late response rejected after timeout"); write_record();

        new_session(); arm_test(1,30,80,0);
        @(negedge clk); fault_active=1; clocks(4);
        check(state==7 && valid_bits==0 && !reference_seen,"response before reference invalidates trial"); write_record();
        new_session(); arm_test(1,30,80,0);
        @(negedge clk); fault_active=1; clocks(2);
        @(negedge clk); reference_event=1; clocks(1);
        check(state==7 && valid_bits==0,"response observed with reference is conservatively early");
        @(negedge clk); reference_event=0;
        new_session(); arm_test(1,30,80,0); stop_test();
        check(valid_bits==0 && !reference_seen,"cancel before reference has no measurement"); write_record();
        new_session(); arm_test(1,30,80,1);
        @(negedge clk); fault_active=1; clocks(4); saved_fault=fault_cycles; stop_test();
        check(valid_bits==1 && fault_cycles==saved_fault,"cancel preserves partial evidence"); write_record();

        new_session(); arm_test(1,30,80,1);
        @(negedge clk); fault_active=1; stop_active=1; clocks(2);
        @(negedge clk); cancel=1; arm=1;
        @(posedge clk); #1;
        check(state==6 && valid_bits==0 && rejected && reject_code==6,"cancel wins simultaneous responses and command conflict");
        @(negedge clk); cancel=0; arm=0;

        new_session();
        @(negedge clk); set_session=1; arm=1;
        @(posedge clk); #1; check(rejected && reject_code==6 && last_test_id==0,"conflicting commands do not allocate ID");
        @(negedge clk); set_session=0; arm=0;
        for(n=1;n<=7;n=n+1) begin arm_test(n,30,80,0); stop_test(); end
        reject_arm(0,80,3); reject_arm(7,80,3); reject_arm(8,80,3);
        check(last_test_id==7 && test_id==7,"ID exhaustion never wraps");
        new_session(); arm_test(1,30,32'hffffffff,1); clocks(5);
        check(state==2 && elapsed_cycles==5,"full unsigned timeout accepted");
        // Parameter changes after acceptance must not alter latched deadlines.
        response_timeout_in=1; arm_timeout_in=1; clocks(3); check(state==2,"timeouts latched on acceptance");
        #3; reset_n=0; #1;
        check(!session_valid && !result_present && state==0 && valid_bits==0,"asynchronous reset invalidates identity and result");
        #3; reset_n=1; clocks(10); reject_arm(1,80,2); write_record();
        // An input active across reset must not appear as a fresh test response.
        fault_active=1; #3; reset_n=0; #3; reset_n=1; clocks(12);
        check(!inputs_ready && !result_present,"held-active reset input cannot arm");
        quiet();
        for(n=1;n<=2;n=n+1) begin
            required_mask_in=n;new_session();
            // Unselected pin held active across acceptance is irrelevant.
            @(negedge clk);fault_active=(n==2);stop_active=(n==1);clocks(8);
            check(inputs_ready,"unused held input does not block selected mask");
            arm_test(1,30,8,1);
            // Candidate configuration may change, but this trial remains frozen.
            required_mask_in=3-n;
            while(ticks-ref_tick<5) clocks(1);
            @(negedge clk);if(n==1) fault_active=1;else stop_active=1;clocks(3);
            check(state==3 && valid_bits==n && required_mask==n,"single required edge at deadline completes with frozen mask");
            check((n==1 && fault_cycles==8 && stop_cycles==0)||(n==2 && stop_cycles==8 && fault_cycles==0),"unused channel never acquires raw count");
            required_mask_in=n;new_session();arm_test(1,30,8,1);
            while(ticks-ref_tick<6) clocks(1);
            @(negedge clk);fault_active=(n==1);stop_active=(n==2);clocks(3);
            check(state==5 && valid_bits==0,"single endpoint one cycle after deadline rejected");
            new_session();arm_test(1,30,80,0);
            @(negedge clk);fault_active=(n==2);stop_active=(n==1);clocks(4);
            check(state==1 && valid_bits==0,"unused pre-reference edge ignored");
            reference();clocks(4);check(state==2 && duplicate_bits==0,"unused edge creates neither valid nor duplicate flags");
            @(negedge clk);fault_active=1;stop_active=1;clocks(2);
            @(negedge clk);cancel=1;clocks(1);
            check(state==6 && valid_bits==0,"cancel wins single endpoint on same cycle");
            @(negedge clk);cancel=0;
            new_session();
            @(negedge clk);fault_active=(n==1);stop_active=(n==2);clocks(8);
            reject_arm(1,80,5);
        end
        required_mask_in=3;new_session();
        required_mask_in=0;reject_arm(1,80,4);
        required_mask_in=4;reject_arm(1,80,4);
        required_mask_in=3;quiet();

        $fclose(record_file);
        $display("PASS: fault_reference_capture active_low=%0d checks=%0d phase_cases=18",ACTIVE_LOW,checks);
        $finish;
    end
    initial begin #400000; $fatal(1,"watchdog: test hung"); end
endmodule
