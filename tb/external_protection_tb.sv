`timescale 1ns/1ps
module external_protection_tb;
    reg clk=0, reset_n=0, rx=1, fault_pin=0;
    wire stimulus, permit;
    integer id=0;
    stage11_fault_top #(.BAUD_RATE(5000000)) dut (
        .clk(clk), .reset_n(reset_n), .key_clear_n(1'b1), .uart_rx(rx),
        .ext_fault_in(fault_pin), .ext_stop_in(1'b0),
        .ext_stimulus_out(stimulus), .run_monitor_out(permit));
    always #10 clk=~clk;

    task packet(input string line);
        reg [7:0] data_byte;
        for (integer i=0; i<line.len(); i++) begin
            data_byte=line[i];
            @(negedge clk); rx=0; #200;
            for (integer j=0; j<8; j++) begin rx=data_byte[j]; #200; end
            rx=1; #200;
        end
        repeat (16000) @(negedge clk);
    endtask

    task check(input logic ok, input string message);
        if (ok !== 1'b1) $fatal(1,"%s",message);
    endtask

    task test_pulse(input integer width, input bit enabled);
        bit trips;
        trips = enabled && width>=50;
        id=id+1;
        packet($sformatf("!A0123456789ABCDEF%08X000F424000000500200000000000000000\015\n",id));
        check(dut.capture_state==1,"A must arm with STOP-only capture window");
        fork
            packet($sformatf("!E0123456789ABCDEF%08X\015\n",id));
            begin
                @(posedge stimulus); repeat(23) @(negedge clk);
                fault_pin=1;
                fork
                    begin repeat(width) @(negedge clk); fault_pin=0; end
                    begin
                        @(posedge dut.u_system.fault_sampled);
                        for (integer i=1; i<=width; i++) begin
                            @(posedge clk); #1;
                            check(dut.u_system.fault_valid==(enabled && i>=50),"filter cycle index");
                            check(permit==!(trips && i>=50) && stimulus==permit,"connector cutoff cycle");
                        end
                        repeat(15) @(negedge clk);
                        check(dut.u_system.fault_latched==trips,"latch after input falls");
                        check(permit==!trips && stimulus==permit,"short passes / long remains off");
                    end
                join
            end
        join
        check(dut.capture_state==(trips ? 6 : 5),"protection cancel versus end of observation window");
        if (trips) check(dut.u_system.u_capture_service.cancel_reason==2,"protection cancellation reason");
        $display("PASS width=%0d external_mode=%0d tripped=%0d",width,enabled,trips);
    endtask

    initial begin
        repeat(8) @(negedge clk); reset_n=1;
        repeat(30) @(negedge clk);
        packet("\n");
        packet("P10=00000001\015\n");
        packet("P03=00000032\015\n");
        packet("!S0123456789ABCDEF\015\n");
        check(dut.u_system.filter_cycles==50 && !dut.u_system.u_core.use_external_fault,"default mode and threshold");
        test_pulse(60,0);
        packet("P04=00000001\015\n");
        check(dut.u_system.u_core.use_external_fault,"UART enable");
        test_pulse(49,1);
        test_pulse(50,1);
        packet("P04=00000000\015\n");
        check(dut.u_system.u_core.use_external_fault && dut.u_system.fault_latched,"mode locked after trip");
        fault_pin=1; repeat(80) @(negedge clk); packet("C");
        check(dut.u_system.fault_latched && !permit,"held fault survives manual clear");
        fault_pin=0; repeat(10) @(negedge clk); packet("C");
        check(!dut.u_system.fault_latched && !permit,"clear leaves outputs off");
        test_pulse(51,1);
        packet("C"); packet("P04=00000000\015\n");
        check(!dut.u_system.u_core.use_external_fault,"UART disable after clearing");
        test_pulse(51,0);
        $display("PASS external protection full UART and pin path");
        $finish;
    end
    initial begin #50000000; $fatal(1,"watchdog"); end
endmodule
