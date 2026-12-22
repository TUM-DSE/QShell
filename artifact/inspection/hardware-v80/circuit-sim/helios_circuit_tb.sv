`timescale 1ns/1ps
// Native circuit Helios request/response harness: same as the finite-memory
// harness, with U = DISTANCE planes and the circuit hook count of the app.
module helios_circuit_tb;
    parameter int DISTANCE = 3;
    localparam int X = DISTANCE+1;
    localparam int Z = (DISTANCE-1)/2;
    localparam int U = DISTANCE;
    localparam int NS = (X-1)*Z;
    localparam int HOOKS = (X-2)*(Z-1);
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
    always @(posedge clk) begin
        if(!reset) begin
            age=age+1;
            if(age>10000) $fatal(1,"decoder timeout");
            if(output_valid && output_ready) begin
                if(received>=OUTPUT_BYTES) $fatal(1,"unexpected extra response");
                if($isunknown(output_data)) $fatal(1,"unknown response byte");
                response[received]=output_data;
                received=received+1;
            end
        end
    end
    task automatic send_byte(input byte unsigned value);
        @(negedge clk); input_data=value; input_valid=1;
        do @(posedge clk); while(!input_ready);
        @(negedge clk); input_valid=0;
    endtask
    string input_path,output_path;
    integer input_fd,output_fd,count,rc;
    logic [INPUT_BYTES*8-1:0] request_word;
    initial begin
        if(!$value$plusargs("input=%s",input_path) || !$value$plusargs("output=%s",output_path))
            $fatal(1,"require +input=FILE +output=FILE");
        input_fd=$fopen(input_path,"r");output_fd=$fopen(output_path,"w");
        if(input_fd==0 || output_fd==0) $fatal(1,"file open failed");
        rc=$fscanf(input_fd,"%d",count);
        if(rc!=1 || count<1) $fatal(1,"invalid case count");
        repeat(12) @(negedge clk);reset=0;
        repeat(8) @(negedge clk);
        for(int shot=0;shot<count;shot++) begin
            rc=$fscanf(input_fd,"%h",request_word);
            if(rc!=1) $fatal(1,"missing request %d",shot);
            received=0;age=0;
            for(int i=0;i<INPUT_BYTES;i++) send_byte(request_word[i*8+:8]);
            wait(received==OUTPUT_BYTES);@(negedge clk);
            $fwrite(output_fd,"%0d ",shot);
            for(int i=0;i<OUTPUT_BYTES;i++) $fwrite(output_fd,"%02x",response[i]);
            $fwrite(output_fd,"\n");$fflush(output_fd);
            repeat(8) @(negedge clk);
        end
        $fclose(input_fd);$fclose(output_fd);
        $display("PASS circuit native RTL requests=%0d",count);
        $finish;
    end
endmodule
