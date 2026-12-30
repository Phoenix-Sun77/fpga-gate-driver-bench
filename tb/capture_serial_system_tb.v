`timescale 1ns / 1ps
module capture_serial_system_tb;
    parameter ACTIVE_LOW=0;
    localparam BIT_NS=200; // 50 MHz / 5 Mbaud, accelerated real serial frames
    reg clk=0,reset_n=0,rx=1,reference_event=0;
    reg fault_active=0,stop_active=0;
    wire tx,busy,capture_busy,run_enable,overflow;
    wire [3:0] state;
    wire [31:0] test_id;
    integer checks=0,lines=0,fd,base,i;
    string incoming="",last_line="";
    reg [7:0] received_byte;
    reg [15:0] saved_flags;
    always #10 clk=~clk;
    stage10_system #(.CLK_FREQ_HZ(50_000_000),.BAUD_RATE(5_000_000),.CMD_TIMEOUT_CYCLES(1000),
        .FAULT_ACTIVE_HIGH(!ACTIVE_LOW),.STOP_ACTIVE_HIGH(!ACTIVE_LOW),
        .DEFAULT_DELAY(2),.DEFAULT_SHORT(4),.DEFAULT_LONG(12),.DEFAULT_FILTER(5),.TIMEOUT_CYCLES(100)) dut (
        .clk(clk),.reset_n(reset_n),.rx(rx),.tx(tx),.reply_busy(busy),.queue_overflow(overflow),
        .reference_event(reference_event),.fault_pin(ACTIVE_LOW ? ~fault_active : fault_active),
        .stop_pin(ACTIVE_LOW ? ~stop_active : stop_active),
        .external_start_req(1'b0),.external_short_req(1'b0),.external_long_req(1'b0),.external_clear_req(1'b0),
        .capture_busy(capture_busy),.capture_state(state),.capture_test_id(test_id),.run_enable(run_enable));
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
            check(hex_at(101,8)==50_000_000 && hex_at(110,4)==15,"clock and capabilities");
        end
    endtask
    task reference_pulse;
        begin @(negedge clk); reference_event=1; @(negedge clk); reference_event=0; end
    endtask
    initial begin
        if (ACTIVE_LOW) fd=$fopen("serial_transcript_low.txt","w");
        else fd=$fopen("serial_transcript_high.txt","w");
        if (!fd) $fatal(1,"Cannot open UART transcript");
        repeat(8) @(negedge clk); reset_n=1; repeat(12) @(negedge clk);
        send("\n");
        exchange("!V\015\n"); result_check("V",0,0);
        check(hex_at(34,16)==0 && hex_at(51,8)==0,"reset invalidates identity");
        exchange("!A0123456789ABCDEF000000010000100000001000\015\n"); result_check("A",2,0);
        exchange("!S0000000000000000\015\n"); result_check("S",4,0);
        exchange("!S0123456789ABCDEF\015\n"); result_check("S",0,0);
        check(hex_at(34,16)==64'h0123456789abcdef,"session stored");
        exchange("!A0123456789ABCDEE000000010000100000001000\015\n"); result_check("A",7,0);
        exchange("!A0123456789ABCDEF000000020000100000001000\015\n"); result_check("A",3,0);
        exchange("!A0123456789ABCDEF000000010000000000001000\015\n"); result_check("A",4,0);
        fault_active=1; repeat(12) @(negedge clk);
        exchange("!A0123456789ABCDEF000000010000100000001000\015\n"); result_check("A",5,0);
        fault_active=0; repeat(12) @(negedge clk);
        // Missing LF must not allocate a test; a completed frame does.
        base=lines; send("!A0123456789ABCDEF00000001000F4240000003E8\015");
        check(test_id==0 && lines==base,"no action before CRLF");
        send("\n"); reply_wait(base); result_check("A",0,1);
        exchange("!S1111111111111111\015\n"); result_check("S",1,1);
        exchange("!A0123456789ABCDEF00000002000F4240000003E8\015\n"); result_check("A",1,1);
        exchange("!C0123456789ABCDEF00000002\015\n"); result_check("C",7,1);
        // Host deliberately ignores busy transitions; endpoints finish before query.
        reference_pulse(); repeat(7) @(negedge clk); fault_active=1;
        repeat(11) @(negedge clk); stop_active=1;
        repeat(20) @(negedge clk); fault_active=0; stop_active=0;
        repeat(30) @(negedge clk); check(state==3,"acquisition finishes without polling");
        exchange("!Q0123456789ABCDEF00000001\015\n"); result_check("Q",0,3);
        check(hex_at(74,8)==10 && hex_at(83,8)==21,"independent endpoint cycle counts");
        check((hex_at(69,4)&48)==48,"two valid endpoints");
        exchange("!A0123456789ABCDEF00000001000F4240000003E8\015\n"); result_check("A",3,3);
        exchange("!S0123456789ABCDEF\015\n"); result_check("S",0,3);
        check(hex_at(51,8)==1 && hex_at(60,8)==1,"idempotent session retains result");
        exchange("!Q111111111111111100000001\015\n"); result_check("Q",7,3);
        exchange("!C0123456789ABCDEF00000001\015\n"); result_check("C",0,3);
        // Arm response snapshot remains ARMED even if hardware completes during TX.
        base=lines; send("!A0123456789ABCDEF00000002000F4240000003E8\015\n");
        repeat(40) @(negedge clk); reference_pulse();
        repeat(8) @(negedge clk); fault_active=1; stop_active=1;
        repeat(12) @(negedge clk); fault_active=0; stop_active=0;
        reply_wait(base); result_check("A",0,1);
        check(hex_at(74,8)==0 && hex_at(83,8)==0,"atomic reply not mixed with later counts");
        exchange("!Q0123456789ABCDEF00000002\015\n"); result_check("Q",0,3);
        // Timeout produces a terminal record and consumes ID even without reference.
        exchange("!A0123456789ABCDEF000000030000001400000014\015\n"); result_check("A",0,1);
        exchange("!Q0123456789ABCDEF00000003\015\n"); result_check("Q",0,4);
        // Partial response timeout and cancellation preserve only observed endpoints.
        exchange("!A0123456789ABCDEF00000004000F424000000064\015\n");
        reference_pulse(); repeat(6) @(negedge clk); fault_active=1;
        repeat(120) @(negedge clk); fault_active=0;
        exchange("!Q0123456789ABCDEF00000004\015\n"); result_check("Q",0,5);
        check((hex_at(69,4)&48)==16 && hex_at(83,8)==0,"partial timeout preserves validity");
        exchange("!A0123456789ABCDEF00000005000F4240000F4240\015\n");
        reference_pulse(); repeat(6) @(negedge clk); fault_active=1;
        repeat(10) @(negedge clk); fault_active=0;
        exchange("!C0123456789ABCDEF00000005\015\n"); result_check("C",0,6);
        check((hex_at(69,4)&48)==16,"partial cancellation retains first endpoint");
        // Malformed capture contents must never reach legacy command decoder.
        exchange("!AS12CP00=00000001\015\n"); result_check("?",8,6);
        check(!run_enable && test_id==5,"malformed frame has no side effects");
        exchange("!Iextra\015\n"); result_check("?",8,6);
        exchange("!I\n"); result_check("?",8,6);
        // Timeout: send LF to release quarantine, then explicitly query.
        base=lines; send("!A0123"); reply_wait(base); result_check("?",8,6);
        send("SC12\n"); repeat(25) @(negedge clk);
        exchange("!I\015\n"); result_check("I",0,6);
        check(!run_enable && test_id==5,"timeout quarantine contains trailing commands");
        // A command arriving during reply is discarded (not acknowledged/replayed).
        base=lines; send("!I\015\n"); send("!S2222222222222222\015\n"); reply_wait(base);
        exchange("!I\015\n"); result_check("I",0,6);
        check(hex_at(34,16)==64'h0123456789abcdef && (hex_at(69,4)&16'h2000)!=0,"overlap detected without session change");
        // Legacy protocol still replies exactly, including P configuration and W/C/S.
        exchange("V"); check(last_line=="V=09I O=0\015\n","legacy version unchanged");
        exchange("Q"); check(last_line=="R0 F0 V0 L0 B0 O0\015\n","legacy Q unchanged");
        exchange("M"); check(last_line=="W=00000000 C=00000000 S=00000000 V=0 T=0 F=0 N=0 X=0 O=0\015\n","legacy M unchanged");
        exchange("P03=00000006\015\n");
        check(dut.filter_cycles==6,"legacy P still writes");
        exchange("G"); check(last_line=="G D=00000002 S=00000004 L=0000000C F=00000006 O=0\015\n","legacy G readback");
        exchange("P!S1111111111111111\015\n");
        check(last_line=="?\015\n","capture prefix inside legacy P is not intercepted");
        exchange("!I\015\n"); check(hex_at(34,16)==64'h0123456789abcdef,"legacy malformed P cannot establish session");
        // Bad UART stop bit: a capture error, quarantine, then recovery.
        base=lines; send("!S");
        @(negedge clk); rx=0; #(BIT_NS*10); rx=1; #(BIT_NS*2);
        reply_wait(base); result_check("?",8,6);
        send("\n"); exchange("!I\015\n"); result_check("I",0,6);
        // Reset in a partial frame invalidates old session and discards its tail.
        send("!S0123"); @(negedge clk); reset_n=0;
        repeat(8) @(negedge clk); reset_n=1; repeat(12) @(negedge clk);
        send("SC12\015\n"); exchange("!I\015\n"); result_check("I",0,0);
        check(hex_at(34,16)==0 && hex_at(51,8)==0 && !run_enable,"reset tail cannot execute commands");
        exchange("!Q0123456789ABCDEF00000005\015\n"); result_check("Q",7,0);
        exchange("!S1111111111111111\015\n"); result_check("S",0,0);
        exchange("!A111111111111111100000001000F4240000F4240\015\n"); result_check("A",0,1);
        exchange("!C111111111111111100000001\015\n"); result_check("C",0,6);
        $fclose(fd);
        $display("PASS: capture_serial_system active_low=%0d Checks=%0d Lines=%0d",ACTIVE_LOW,checks,lines);
        $finish;
    end
    initial begin #100_000_000; $fatal(1,"FAIL: watchdog timeout"); end
endmodule


