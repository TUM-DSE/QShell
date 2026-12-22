`timescale 1ns/1ps
module helios_finite_memory_tb;
    parameter int DISTANCE = 3;
    localparam int X = DISTANCE+1;
    localparam int Z = (DISTANCE-1)/2;
    localparam int U = DISTANCE+1;
    localparam int NS = (X-1)*Z;
    localparam int HOOKS = (X-2)*Z > DISTANCE ? (X-2)*Z : DISTANCE;
    localparam int CORRECTION_BITS = NS+(NS+1)+X*Z+(NS-Z)+(NS-Z-1)+HOOKS;
    localparam int INPUT_BYTES = 2+U*((X*Z+7)/8);
    localparam int OUTPUT_BYTES = 3+U*((CORRECTION_BITS+7)/8);
    logic clk=0, reset=1;
    always #2 clk=~clk;
    logic [7:0] input_data=0;
    logic input_valid=0;
    wire input_ready;
    wire [7:0] output_data;
    wire output_valid;
    logic output_ready=1;
    wire [2:0] debug_global_stage;
    Helios_single_FPGA #(.GRID_WIDTH_X(X),.GRID_WIDTH_Z(Z),.GRID_WIDTH_U(U),.MAX_WEIGHT(2),.CIRCUIT_NOISE(1)) dut(.*);
    byte unsigned response[OUTPUT_BYTES];
    int received=0;
    int age=0;
    integer timing_fd=0;
    int accepted=0;
    longint presentation_tick, first_accept_tick, last_accept_tick;
    longint first_response_tick, last_response_tick;
    // Half-cycle ticks (2 ns): presentation is falling-edge, acceptance rising-edge.
    always @(posedge clk) if(!reset && input_valid && input_ready) begin
        if(accepted==0) first_accept_tick=$time/2;
        last_accept_tick=$time/2;
        accepted=accepted+1;
    end
    always @(posedge clk) begin
        if(!reset) begin
            age=age+1;
            if(age>10000) $fatal(1,"decoder timeout");
            if(output_valid && output_ready) begin
                if(received>=OUTPUT_BYTES) $fatal(1,"unexpected extra response");
                if($isunknown(output_data)) $fatal(1,"unknown response byte");
                if(received==0) first_response_tick=$time/2;
                last_response_tick=$time/2;
                response[received]=output_data;
                received=received+1;
            end
        end
    end
    task automatic send_byte(input byte unsigned value);
        @(negedge clk);
        if(accepted==0) presentation_tick=$time/2;
        input_data=value; input_valid=1;
        do @(posedge clk); while(!input_ready);
        @(negedge clk); input_valid=0;
    endtask
    string input_path,output_path,timing_path;
    integer input_fd,output_fd,count,rc;
    logic [INPUT_BYTES*8-1:0] request_word;
    initial begin
        if(!$value$plusargs("input=%s",input_path) || !$value$plusargs("output=%s",output_path))
            $fatal(1,"require +input=FILE +output=FILE");
        input_fd=$fopen(input_path,"r");output_fd=$fopen(output_path,"w");
        if(input_fd==0 || output_fd==0) $fatal(1,"file open failed");
        if($value$plusargs("timing=%s",timing_path)) begin
            timing_fd=$fopen(timing_path,"w");
            if(timing_fd==0) $fatal(1,"timing file open failed");
            $fwrite(timing_fd,"shot,presentation_tick,first_accept_tick,last_accept_tick,first_response_tick,last_response_tick,reuse_tick\n");
        end
        rc=$fscanf(input_fd,"%d",count);
        if(rc!=1 || count<1) $fatal(1,"invalid case count");
        repeat(12) @(negedge clk);reset=0;
        repeat(8) @(negedge clk);
        for(int shot=0;shot<count;shot++) begin
            rc=$fscanf(input_fd,"%h",request_word);
            if(rc!=1) $fatal(1,"missing request %d",shot);
            received=0;age=0;accepted=0;
            for(int i=0;i<INPUT_BYTES;i++) send_byte(request_word[i*8+:8]);
            wait(received==OUTPUT_BYTES);@(negedge clk);
            $fwrite(output_fd,"%0d ",shot);
            for(int i=0;i<OUTPUT_BYTES;i++) $fwrite(output_fd,"%02x",response[i]);
            $fwrite(output_fd,"\n");$fflush(output_fd);
            repeat(8) @(negedge clk);
            if(accepted!=INPUT_BYTES || !input_ready || output_valid)
                $fatal(1,"instance not rearmed after complete response and eight idle cycles");
            // send_byte next presents at the following falling edge, even for last shot.
            if(timing_fd!=0) begin
                $fwrite(timing_fd,"%0d,%0d,%0d,%0d,%0d,%0d,%0d\n",shot,
                    presentation_tick,first_accept_tick,last_accept_tick,
                    first_response_tick,last_response_tick,$time/2+2);
                $fflush(timing_fd);
            end
        end
        $fclose(input_fd);$fclose(output_fd);
        if(timing_fd!=0) $fclose(timing_fd);
        $display("PASS finite memory native RTL requests=%0d",count);
        $finish;
    end
endmodule
