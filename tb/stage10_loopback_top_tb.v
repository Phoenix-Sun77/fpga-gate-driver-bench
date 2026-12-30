`timescale 1ns/1ps
module stage10_loopback_top_tb;
    localparam BIT_NS=200;
    reg clk=0,reset_n=0,rx=1;
    reg k0=1,k1=1,k2=1,k3=1;
    wire tx;
    integer checks=0,lines=0,fd;
    string incoming="",last_line="";
    reg [7:0] received_byte;
    integer references=0;
    always #10 clk=~clk;
    stage10_loopback_top #(.BAUD_RATE(5_000_000),.DEBOUNCE_CYCLES(3)) dut(
        .clk(clk),.reset_n(reset_n),.uart_rx(rx),.uart_tx(tx),
        .key_start_n(k0),.key_short_n(k1),.key_long_n(k2),.key_clear_n(k3));
    always @(posedge clk) if(dut.reference_event) references=references+1;
    task press(input integer key);
        begin
            @(negedge clk);
            case(key) 0:k0=0;1:k1=0;2:k2=0;3:k3=0;endcase
            repeat(20) @(negedge clk);
            k0=1;k1=1;k2=1;k3=1;
            repeat(20) @(negedge clk);
        end
    endtask
    task arm_test(input integer id,input integer deadline);
        begin
            exchange($sformatf("!A0123456789ABCDEF%08X000F4240%08X\015\n",id,deadline));
            result_check("A",0,1);
            check(!dut.run_enable && !dut.signal_out,"arm never starts output");
        end
    endtask
    task execute_test(input integer id);
        begin
            exchange($sformatf("!E0123456789ABCDEF%08X\015\n",id));
            check(last_line[4]=="E" && hex_at(6,1)==0,"execute accepted");
        end
    endtask
    task query_test(input integer id,input integer state);
        begin
            exchange($sformatf("!Q0123456789ABCDEF%08X\015\n",id));
            result_check("Q",0,state);
            check(!dut.run_enable && !dut.signal_out,"terminal shuts stimulus off");
        end
    endtask
    task cfg(input [7:0] addr,input [31:0] value);
        begin
            exchange($sformatf("P%02X=%08X\015\n",addr,value));
            check(last_line.len()==20 && last_line[14]=="0","configuration accepted");
        end
    endtask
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

    initial begin
        fd=$fopen("loopback_transcript.txt","w");
        if(!fd) $fatal(1,"transcript open");
        repeat(8) @(negedge clk);reset_n=1;repeat(25) @(negedge clk);send("\n");
        exchange("!V\015\n");result_check("V",0,0);
        exchange("!S0123456789ABCDEF\015\n");result_check("S",0,0);
        cfg('h10,1);cfg('h12,25);cfg('h11,100);
        arm_test(1,200);execute_test(1);
        // Serial query deliberately happens long after the short acquisition.
        repeat(10000) @(negedge clk);
        query_test(1,3);
        check((hex_at(69,4)&'h30)=='h30 && hex_at(74,8)==9 && hex_at(83,8)==20,"known internal feedback 9/20");
        check(references==1,"exactly one reference");
        exchange("!E0123456789ABCDEF00000001\015\n");result_check("E",9,3);
        check(references==1,"duplicate execute cannot retrigger");
        // Simulated host disconnect: no RX traffic; same ID remains available.
        repeat(20000) @(negedge clk);query_test(1,3);
        check(hex_at(74,8)==9 && hex_at(83,8)==20,"delayed/reconnected query retains readings");
        press(1);check(dut.profile==1,"S1 selects FAULT_ONLY");
        arm_test(2,80);execute_test(2);query_test(2,5);
        check((hex_at(69,4)&'h30)=='h10 && hex_at(74,8)==9,"partial timeout preserves FAULT");
        press(2);check(dut.profile==2,"S2 selects NONE");
        arm_test(3,80);execute_test(3);query_test(3,5);
        check((hex_at(69,4)&'h30)==0,"no-feedback timeout invalidates both");
        arm_test(4,1000000);execute_test(4);
        press(0);check(dut.profile==2,"profile cannot change during acquisition");
        press(3);query_test(4,6);
        check((hex_at(69,4)>>14)==1,"S3 manual cancellation");
        press(0);check(dut.profile==0,"S0 restores BOTH");
        cfg('h10,2);cfg('h13,40);cfg('h14,50);cfg('h15,60);
        arm_test(5,200);execute_test(5);query_test(5,3);
        check(hex_at(74,8)==9 && hex_at(83,8)==20,"double-pulse reference works");
        // Reset while armed destroys the old identity, never replays execution.
        arm_test(6,200);
        @(negedge clk);reset_n=0;repeat(8) @(negedge clk);reset_n=1;
        repeat(25) @(negedge clk);send("\n");
        exchange("!V\015\n");result_check("V",0,0);
        check(hex_at(34,16)==0 && dut.profile==0 && !dut.signal_out,"reset clears identity and output");
        check(!dut.queue_overflow,"no response overflow");
        $display("PASS: stage10_loopback_top checks=%0d",checks);
        $fclose(fd);$finish;
    end
    initial begin #100000000;$fatal(1,"watchdog");end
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
