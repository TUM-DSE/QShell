`timescale 1ns/1ps
module tb;
 localparam int D=`DISTANCE;
 localparam int NREQ=D==3?5:47;
 localparam int NRESP=D==3?9:210;
 logic aclk=0,aresetn=0;
 always #2 aclk=~aclk;
 AXI4SR ni(.*),no(.*),qi(.*),qo(.*);
 helios_coyote_wrapper native_path(.axis_in(ni),.axis_out(no),.aclk(aclk),.aresetn(aresetn),.dbg_rx_byte_valid(),.dbg_rx_byte_ready(),.dbg_tx_byte_valid(),.dbg_tx_byte_ready(),.dbg_rx_byte(),.dbg_tx_byte(),.dbg_stage());
 helios_qshell_wrapper qshell_path(.axis_in(qi),.axis_out(qo),.aclk(aclk),.aresetn(aresetn),.dbg_rx_byte_valid(),.dbg_rx_byte_ready(),.dbg_tx_byte_valid(),.dbg_tx_byte_ready(),.dbg_rx_byte(),.dbg_tx_byte(),.dbg_stage());
 int cycle=0,ns=-1,qs=-1,ne=-1,qe=-1,ncount=0,qcount=0;
 byte unsigned nr[NRESP],qr[NRESP+48];
 always @(posedge aclk) begin
  cycle++;
  if(aresetn) begin
   if(ni.tvalid&&ni.tready&&ns<0)ns=cycle;
   if(qi.tvalid&&qi.tready&&qs<0)qs=cycle;
   if(no.tvalid&&no.tready)begin
    for(int i=0;i<64;i++)if(no.tkeep[i])begin
     if(ncount>=NRESP)$fatal(1,"native response overflow"); nr[ncount]=no.tdata[i*8+:8];ncount++;
    end
    if(no.tlast)ne=cycle;
   end
   if(qo.tvalid&&qo.tready)begin
    for(int i=0;i<64;i++)if(qo.tkeep[i])begin
     if(qcount>=NRESP+48)$fatal(1,"QSH2 response overflow");qr[qcount]=qo.tdata[i*8+:8];qcount++;
    end
    if(qo.tlast)qe=cycle;
   end
  end
 end
 task automatic trial(input int kind,input int rep);
  byte unsigned payload[NREQ],request[NREQ+48];
  int expected_counter,expected_iterations;
  logic[47:0] expected_correction;
  ncount=0;qcount=0;ns=-1;qs=-1;ne=-1;qe=-1;
  foreach(payload[i])payload[i]=0;
  foreach(request[i])request[i]=0;
  payload[0]=1;payload[1]=2;
  expected_counter=15;expected_iterations=1;expected_correction=0;
  if(D==3)begin
   case(kind)
    0:begin end
    1:begin payload[2]=1;expected_counter=31;expected_iterations=2;expected_correction=48'h020000000000;end
    2:begin payload[3]=1;expected_counter=36;expected_iterations=2;expected_correction=48'h000000200000;end
    3:begin payload[2]=1;payload[3]=1;payload[4]=1;expected_counter=43;expected_iterations=2;expected_correction=48'h020000000200;end
   endcase
  end else if(kind==1)begin payload[2]='h10;payload[7]='h20;expected_counter=24;end
  request[0]='h51;request[1]='h53;request[2]='h48;request[3]='h32;
  request[4]=2;request[5]=1;request[6]=1;request[8]=48;request[12]=NREQ;
  request[24]=1;request[26]=1;
  foreach(payload[i])request[i+48]=payload[i];
  fork
   begin
    @(negedge aclk);
    ni.tdata=0;ni.tkeep=0;
    foreach(payload[i])begin ni.tdata[i*8+:8]=payload[i];ni.tkeep[i]=1;end
    ni.tvalid=1;ni.tlast=1;
    do @(posedge aclk);while(!ni.tready);
    @(negedge aclk);ni.tvalid=0;
   end
   begin
    @(negedge aclk);
    for(int offset=0;offset<NREQ+48;offset+=64)begin
     qi.tdata=0;qi.tkeep=0;
     for(int i=0;i<64&&offset+i<NREQ+48;i++)begin qi.tdata[i*8+:8]=request[offset+i];qi.tkeep[i]=1;end
     qi.tlast=offset+64>=NREQ+48;qi.tvalid=1;
     do @(posedge aclk);while(!qi.tready);
     @(negedge aclk);qi.tvalid=0;
    end
   end
  join
  wait(ne>=0&&qe>=0);@(negedge aclk);
  if(ncount!=NRESP||qcount!=NRESP+48)$fatal(1,"incomplete response");
  foreach(nr[i])if(nr[i]!==qr[i+48])$fatal(1,"native/wrapped response mismatch byte %0d",i);
  if(nr[0]!=expected_iterations||{nr[1],nr[2]}!=expected_counter)$fatal(1,"reference counter mismatch");
  if(D==3)begin
   for(int i=0;i<6;i++)if(nr[i+3]!=expected_correction[(5-i)*8+:8])$fatal(1,"hardware correction mismatch");
  end else for(int i=3;i<NRESP;i++)if(nr[i]!=(kind==1&&i==3?1:0))$fatal(1,"d9 reference correction mismatch");
  if({qr[3],qr[2],qr[1],qr[0]}!=32'h32485351||qr[5]!=2||qr[8]!=48||qr[12]!=NRESP)$fatal(1,"bad QSH2 response");
  $display("SAMPLE distance=%0d kind=%0d repetition=%0d native_cycles=%0d qshell_cycles=%0d overhead_cycles=%0d core_cycles=%0d",D,kind,rep,ne-ns,qe-qs,(qe-qs)-(ne-ns),expected_counter);
  $write("RESPONSE distance=%0d kind=%0d repetition=%0d hex=",D,kind,rep);foreach(nr[i])$write("%02x",nr[i]);$write("\n");
  repeat(10)@(negedge aclk);
 endtask
 initial begin
  ni.tvalid=0;qi.tvalid=0;ni.tdata=0;qi.tdata=0;ni.tkeep=0;qi.tkeep=0;ni.tid=0;qi.tid=0;ni.tlast=0;qi.tlast=0;no.tready=1;qo.tready=1;
  repeat(12)@(negedge aclk);aresetn=1;repeat(20)@(negedge aclk);
  for(int k=0;k<(D==3?4:2);k++)for(int r=0;r<3;r++)trial(k,r);
  $display("MATCHED_HELIOS_BOUNDARIES_PASS clock_ns=4");$finish;
 end
 initial begin #500000;$fatal(1,"timeout");end
endmodule
