`timescale 1ns / 1ps
module capture_stimulus_system_tb;
    parameter ACTIVE_LOW=0;
    localparam BIT_NS=200; // 50 MHz / 5 Mbaud, accelerated real serial frames
    reg clk=0,reset_n=0,rx=1,manual_clear=0;
    wire signal_out;
    reg fault_active=0,stop_active=0;
    wire tx,busy,capture_busy,run_enable,overflow;
    wire [3:0] state;
    wire [31:0] test_id;
    integer checks=0,lines=0,fd,base,i;
    string incoming="",last_line="";
    reg [7:0] received_byte;
    reg [15:0] saved_flags;
    always #10 clk=~clk;
    stage10_stimulus_system #(.CLK_FREQ_HZ(50_000_000),.BAUD_RATE(5_000_000),.CMD_TIMEOUT_CYCLES(1000),
        .FAULT_ACTIVE_HIGH(!ACTIVE_LOW),.STOP_ACTIVE_HIGH(!ACTIVE_LOW),
        .DEFAULT_DELAY(2),.DEFAULT_SHORT(4),.DEFAULT_LONG(12),.DEFAULT_FILTER(5),.TIMEOUT_CYCLES(100)) dut (
        .clk(clk),.reset_n(reset_n),.rx(rx),.tx(tx),.reply_busy(busy),.queue_overflow(overflow),
        .fault_pin(ACTIVE_LOW ? ~fault_active : fault_active),
        .stop_pin(ACTIVE_LOW ? ~stop_active : stop_active),
        .external_start_req(1'b0),.external_short_req(1'b0),.external_long_req(1'b0),.external_clear_req(manual_clear),
        .capture_busy(capture_busy),.capture_state(state),.capture_test_id(test_id),.run_enable(run_enable),.signal_out(signal_out));
    // Independent wire decoder (does not instantiate the DUT UART receiver).
    initial forever begin
        @(negedge tx);
        #(BIT_NS/2);
        if(tx!==0) $fatal(1,"FAIL: TX start bit");
        for(integer b=0;b<8;b=b+1) begin #(BIT_NS); received_byte[b]=tx; end
        #(BIT_NS);
        if(tx!==1) $fatal(1,"FAIL: TX stop bit / colliding replies");
        incoming={incoming,received_byte};
        if(received_byte==10) begin
            last_line=incoming; incoming=""; lines=lines+1;
            $fwrite(fd,"%s",last_line);
        end
    end
    task check(input bit condition,input string message);
        begin checks=checks+1; if(!condition) begin $display("LINE: %s",last_line); $fatal(1,"FAIL: %s",message); end end
    endtask
    integer references=0,starts=0,triggers=0,cycles=0,ref_cycle=0;
    integer expected_fault=0,expected_stop=0;
    reg ff1=0,ff2=0,fp=0,sf1=0,sf2=0,sp=0,observing=0;
    always @(posedge clk) begin
        cycles=cycles+1;
        if(!reset_n) begin ff1<=0;ff2<=0;fp<=0;sf1<=0;sf2<=0;sp<=0;observing=0;end
        else begin
            ff1<=fault_active;ff2<=ff1;fp<=ff2;
            sf1<=stop_active;sf2<=sf1;sp<=sf2;
            if(dut.start_all) starts=starts+1;
            if(dut.link_trigger) triggers=triggers+1;
            if(dut.reference_event) begin
                references=references+1;ref_cycle=cycles;observing=1;
                expected_fault=0;expected_stop=0;
            end
            if(observing && ff2 && !fp && expected_fault==0) expected_fault=cycles-ref_cycle;
            if(observing && sf2 && !sp && expected_stop==0) expected_stop=cycles-ref_cycle;
        end
    end
    task arm_test(input integer id,input integer deadline);
        begin
            fault_active=0;stop_active=0;repeat(12) @(negedge clk);
            exchange($sformatf("!A0123456789ABCDEF%08X000F4240%08X\015\n",id,deadline));
            result_check("A",0,1);
            check(!run_enable && !signal_out,"arm alone never starts waveform");
        end
    endtask
    task query_test(input integer id,input integer expected_state);
        begin
            exchange($sformatf("!Q0123456789ABCDEF%08X\015\n",id));
            result_check("Q",0,expected_state);
            check(!run_enable && !signal_out && !dut.link_owned,"terminal releases run and ownership");
        end
    endtask
    task execute_test(input integer id);
        begin
            exchange($sformatf("!E0123456789ABCDEF%08X\015\n",id));
            check(last_line[4]=="E" && hex_at(6,1)==0,"execution accepted");
        end
    endtask
    task feedback(input integer delay1,input integer delay2);
        begin
            @(posedge dut.reference_event);
            repeat(delay1) @(negedge clk);fault_active=1;
            repeat(delay2) @(negedge clk);stop_active=1;
        end
    endtask
    task cfg(input [7:0] addr,input [31:0] value);
        begin
            exchange($sformatf("P%02X=%08X\015\n",addr,value));
            check(last_line.len()==20 && last_line[14]=="0","configuration accepted");
        end
    endtask
    initial begin
        if(ACTIVE_LOW) fd=$fopen("linked_transcript_low.txt","w");
        else fd=$fopen("linked_transcript_high.txt","w");
        if(!fd) $fatal(1,"transcript open");
        repeat(8) @(negedge clk);reset_n=1;repeat(12) @(negedge clk);send("\n");
        exchange("!V\015\n");result_check("V",0,0);
        exchange("!S0123456789ABCDEF\015\n");result_check("S",0,0);
        exchange("!A0123456789ABCDEF00000001000F424000000064\015\n");result_check("A",9,0);
        cfg('h10,1);cfg('h12,25);cfg('h11,100);
        arm_test(1,200);
        exchange("!E0123456789ABCDEF00000002\015\n");result_check("E",7,1);
        check(starts==0,"wrong id cannot launch");
        fork execute_test(1);feedback(8,11);join
        query_test(1,3);
        check(hex_at(74,8)==expected_fault && hex_at(83,8)==expected_stop,"feedback counted from actual output reference");
        check(references==1 && starts==1 && triggers==0,"one PWM reference and one start");
        exchange("!E0123456789ABCDEF00000001\015\n");result_check("E",9,3);
        check(starts==1 && hex_at(74,8)==expected_fault,"repeat execute rejected, frozen result retained");
        // A terminal can only be replaced by an explicit successful new arm.
        arm_test(2,200);
        exchange("P12=00000002\015\n");check(dut.high_c==25,"configuration blocked while armed");
        exchange("S");check(last_line=="?\015\n" && !run_enable,"legacy start rejected while armed");
        exchange("T");check(last_line=="?\015\n" && triggers==0,"legacy trigger rejected while armed");
        exchange("!C0123456789ABCDEF00000002\015\n");result_check("C",0,6);
        check((hex_at(69,4)>>14)==1,"numbered cancel reason manual");
        arm_test(3,80);execute_test(3);query_test(3,5);
        check((hex_at(69,4)&'hc030)==0 && hex_at(92,8)==80,"no feedback timeout, no invented valid samples");
        arm_test(4,1000);
        fork
            execute_test(4);
            begin @(posedge dut.reference_event);repeat(12) @(negedge clk);manual_clear=1;
                @(negedge clk);manual_clear=0;end
        join
        query_test(4,6);check((hex_at(69,4)>>14)==1,"physical/manual clear cancels capture");
        arm_test(5,1000);
        fork
            execute_test(5);
            begin @(posedge dut.reference_event);repeat(12) @(negedge clk);
                force dut.fault_valid=1;repeat(3) @(negedge clk);release dut.fault_valid;end
        join
        query_test(5,6);check((hex_at(69,4)>>14)==2 && dut.fault_latched,"protection cancellation preserves latch");
        // A repeated session declaration must not erase a terminal's reason.
        exchange("!S0123456789ABCDEF\015\n");result_check("S",0,6);
        check((hex_at(69,4)>>14)==2,"same-session query keeps cancellation reason");
        send("C");repeat(30) @(negedge clk);
        arm_test(6,1_000_000);execute_test(6);
        check(capture_busy && run_enable,"long acquisition still active");
        base=starts;
        exchange("!E0123456789ABCDEF00000006\015\n");result_check("E",9,2);
        check(starts==base && capture_busy,"duplicate active execution cannot restart waveform");
        @(negedge clk);force dut.stim_rejected=1;
        repeat(3) @(negedge clk);release dut.stim_rejected;
        query_test(6,6);check((hex_at(69,4)>>14)==3,"stimulus rejection cancels capture with retained reason");
        arm_test(7,1_000_000);execute_test(7);
        @(negedge clk);reset_n=0;repeat(8) @(negedge clk);reset_n=1;
        repeat(12) @(negedge clk);send("\n");
        exchange("!I\015\n");result_check("I",0,0);
        check(hex_at(34,16)==0 && !signal_out,"reset invalidates session and stops waveform");
        exchange("!E0123456789ABCDEF00000007\015\n");result_check("E",7,0);
        exchange("!S0123456789ABCDEF\015\n");
        cfg('h10,2);cfg('h13,40);cfg('h14,50);cfg('h15,60);
        arm_test(1,300);base=references;i=triggers;
        fork execute_test(1);feedback(200,20);join
        query_test(1,3);
        check(references==base+1 && triggers==i+1,"double pulse has one trigger and one reference");
        check(hex_at(74,8)==expected_fault && hex_at(83,8)==expected_stop && expected_fault>150,
            "feedback after normal waveform completion still captured");
        check((hex_at(69,4)>>14)==0,"normal double completion is not a cancellation");
        arm_test(2,300);
        fork execute_test(2);begin @(posedge dut.reference_event);repeat(8) @(negedge clk);fault_active=1;end join
        query_test(2,5);check((hex_at(69,4)&'h30)=='h10,"partial timeout keeps first feedback only");
        // No execute before arm deadline: no output, no execution accepted later.
        fault_active=0;stop_active=0;repeat(12) @(negedge clk);
        exchange("!A0123456789ABCDEF000000030000006400000064\015\n");
        query_test(3,4);
        exchange("!E0123456789ABCDEF00000003\015\n");result_check("E",9,4);
        check(!overflow,"serialized host commands cause no transport overflow");
        $display("PASS: capture_stimulus_system ACTIVE_LOW=%0d Checks=%0d Lines=%0d",ACTIVE_LOW,checks,lines);
        $fclose(fd);$finish;
    end
    initial begin #100000000;$fatal(1,"FAIL: watchdog");end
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
    task reply_wait(input integer previous);
        begin wait(lines>previous); repeat(25) @(negedge clk); end
    endtask
    task exchange(input string command);
        integer previous;
        begin previous=lines; send(command); reply_wait(previous); end
    endtask
    function [63:0] hex_at(input integer offset,input integer count);
        reg [63:0] value;
        reg [7:0] c;
        begin
            value=0;
            for(integer n=0;n<count;n=n+1) begin
                c=last_line[offset+n];
                if(c>=48 && c<=57) value=(value<<4)+(c-48);
                else if(c>=65 && c<=70) value=(value<<4)+(c-65+10);
                else $fatal(1,"FAIL: non-hex response");
            end
            hex_at=value;
        end
    endfunction
    task result_check(input [7:0] op,input integer code,input integer expected_state);
        begin
            check(last_line.len()==116,"fixed response length");
            check(last_line[0]==33 && last_line[1]==49 && last_line[2]==48,"capture version prefix");
            check(last_line[4]==op && hex_at(6,1)==code,"response operation and code");
            check((hex_at(69,4)&15)==expected_state,"snapshot state");
            check(hex_at(101,8)==50_000_000 && hex_at(110,4)==31,"clock and capabilities");
        end
    endtask
endmodule
