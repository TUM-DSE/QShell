#include "Vtb.h"
#include "verilated.h"
extern "C" {
#include "provider_internal.h"
#include "service.h"
#include "qshell_abi_generated.h"
}
#include <algorithm>
#include <cstdint>
#include <cstring>
#include <unistd.h>
#include <iomanip>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>
using Bytes=std::vector<uint8_t>;
static void put(Bytes& b,size_t pos,uint64_t value,size_t n){for(size_t i=0;i<n;i++)b.at(pos+i)=uint8_t(value>>(8*i));}
static void check(enum cyt_provider_result r,const char* stage){if(r!=CYT_PROVIDER_OK)throw std::runtime_error(std::string(stage)+" provider result="+std::to_string(r));}
class Sim {
 std::unique_ptr<VerilatedContext> context=std::make_unique<VerilatedContext>();
 std::unique_ptr<Vtb> dut=std::make_unique<Vtb>(context.get());
public:
 uint64_t cycles=0,reads=0,writes=0;
 int64_t start=-1,end=-1;
 Bytes response;
 struct Events{bool aw,w,ar,b,r,in;uint8_t br,rr;uint32_t data;uint64_t cycle;};
 Events tick(){
  dut->eval();
  Events e{bool(dut->awvalid&&dut->awready),bool(dut->wvalid&&dut->wready),bool(dut->arvalid&&dut->arready),bool(dut->bvalid),bool(dut->rvalid),bool(dut->in_valid&&dut->in_ready),dut->bresp,dut->rresp,dut->rdata,cycles++};
  if(e.in&&start<0)start=e.cycle;
  if(dut->out_valid){
   for(unsigned i=0;i<64;i++)if((dut->out_keep>>i)&1)response.push_back((dut->out_data[i/4]>>(8*(i%4)))&255);
   if(dut->out_last){if(end>=0)throw std::runtime_error("duplicate response");end=e.cycle;}
  }
  dut->clk=1;context->timeInc(2);dut->eval();
  dut->clk=0;context->timeInc(2);dut->eval();
  if(dut->fault)throw std::runtime_error("RTL provider fault");
  return e;
 }
 Sim(){dut->clk=0;dut->resetn=0;dut->selected=0;dut->awvalid=0;dut->wvalid=0;dut->arvalid=0;dut->in_valid=0;
  for(int i=0;i<16;i++)tick();dut->resetn=1;for(int i=0;i<40;i++)tick();}
 void select(){dut->selected=1;for(int i=0;i<8;i++)tick();}
 bool read(uint16_t address,uint32_t* value){
  reads++;dut->araddr=address;dut->arvalid=1;bool accepted=false;
  for(int i=0;i<100000;i++){auto e=tick();if(e.ar){accepted=true;dut->arvalid=0;}if(e.r){if(!accepted||e.rr)throw std::runtime_error("AXI read failure at "+std::to_string(address));*value=e.data;return true;}}
  throw std::runtime_error("AXI read timeout at "+std::to_string(address));
 }
 bool write(uint16_t address,uint32_t value){
  writes++;dut->awaddr=address;dut->wdata=value;dut->awvalid=1;dut->wvalid=1;bool a=false,w=false;
  for(int i=0;i<100000;i++){auto e=tick();if(e.aw){a=true;dut->awvalid=0;}if(e.w){w=true;dut->wvalid=0;}if(e.b){if(!a||!w||e.br)throw std::runtime_error("AXI write failure at "+std::to_string(address));return true;}}
  throw std::runtime_error("AXI write timeout at "+std::to_string(address));
 }
 void send(const Bytes& input){
  for(size_t offset=0;offset<input.size();offset+=64){
   for(int i=0;i<16;i++)dut->in_data[i]=0;
   size_t count=std::min(size_t(64),input.size()-offset);
   for(size_t i=0;i<count;i++)dut->in_data[i/4]|=uint32_t(input[offset+i])<<(8*(i%4));
   dut->in_keep=count==64?UINT64_MAX:(uint64_t(1)<<count)-1;
   dut->in_last=offset+count==input.size();dut->in_valid=1;
   bool accepted=false;for(int i=0;i<100000;i++){if(tick().in){accepted=true;break;}}
   if(!accepted)throw std::runtime_error("input timeout");dut->in_valid=0;
  }
 }
 void finish(){for(int i=0;end<0&&i<100000;i++)tick();if(end<start||start<0)throw std::runtime_error("missing complete output");}
 static bool read_callback(void* c,uint16_t a,uint32_t* v){return static_cast<Sim*>(c)->read(a,v);}
 static bool write_callback(void* c,uint16_t a,uint32_t v){return static_cast<Sim*>(c)->write(a,v);}
};
static Bytes request(bool nonzero){
 Bytes q(MICROBLOSSOM_REQUEST_PACKET_BYTES,0);
 put(q,QSHELL_OFFSET_MAGIC,QSHELL_MAGIC,4);put(q,QSHELL_OFFSET_ABI_VERSION,QSHELL_ABI_VERSION,1);
 put(q,QSHELL_OFFSET_RECORD_CLASS,QSHELL_CLASS_SYNDROME,1);put(q,QSHELL_OFFSET_FLAGS,QSHELL_FLAG_END_OF_ROUND,2);
 put(q,QSHELL_OFFSET_HEADER_BYTES,QSHELL_HEADER_BYTES,2);put(q,QSHELL_OFFSET_PAYLOAD_BYTES,MICROBLOSSOM_REQUEST_PAYLOAD_BYTES,4);
 put(q,QSHELL_OFFSET_SCHEMA_ID,QSHELL_SCHEMA_MICROBLOSSOM_DECODE_REQUEST,4);
 put(q,QSHELL_OFFSET_SOURCE_ENDPOINT_ID,0x1234,4);put(q,QSHELL_OFFSET_DESTINATION_ENDPOINT_ID,1,4);
 put(q,QSHELL_OFFSET_ROUTE_CAPABILITY_ID,1,4);put(q,QSHELL_OFFSET_ROUTE_VERSION,1,4);
 put(q,QSHELL_HEADER_BYTES,0x314a424d,4);put(q,QSHELL_HEADER_BYTES+4,1,2);put(q,QSHELL_HEADER_BYTES+6,nonzero?1:0,2);
 std::copy(microblossom_graph_identity,microblossom_graph_identity+32,q.begin()+QSHELL_HEADER_BYTES+8);
 if(nonzero)put(q,QSHELL_HEADER_BYTES+40,MICROBLOSSOM_FIRST_NONVIRTUAL_VERTEX,2);
 return q;
}
static bool native_mode;
static Bytes canonical_request,wire_request,canonical_response,wire_response;
extern "C" void print_char(char value){std::cerr.put(value);}
extern "C" void cyt_provider_install_r5_transport(void){throw std::runtime_error("ARM direct MMIO must not execute in the hosted test");}
extern "C" enum cyt_provider_result __real_cyt_provider_receive(cyt_provider*,void*,size_t,size_t*,cyt_provider_packet_metadata*,cyt_provider_wait*);
extern "C" enum cyt_provider_result __real_cyt_provider_send(cyt_provider*,const void*,size_t,const cyt_provider_packet_metadata*,cyt_provider_wait*);
extern "C" enum cyt_provider_result __wrap_cyt_provider_receive(cyt_provider* p,void* b,size_t cap,size_t* len,cyt_provider_packet_metadata* meta,cyt_provider_wait* wait){
 auto r=__real_cyt_provider_receive(p,b,cap,len,meta,wait);if(r!=CYT_PROVIDER_OK)return r;
 auto bytes=static_cast<uint8_t*>(b);
 if(Bytes(bytes,bytes+*len)!=wire_request)throw std::runtime_error("complete ingress byte mismatch");
 // Header-elided native wire baseline only. TCM adaptation advances no PL clock.
 if(native_mode){
  if(cap<*len+QSHELL_HEADER_BYTES)throw std::runtime_error("native adaptation capacity");
  std::memmove(bytes+QSHELL_HEADER_BYTES,bytes,*len);
  std::memcpy(bytes,canonical_request.data(),QSHELL_HEADER_BYTES);*len+=QSHELL_HEADER_BYTES;
  auto id=meta->beat_id[0];meta->beat_count=MICROBLOSSOM_REQUEST_BEATS;
  for(size_t i=0;i<meta->beat_count;i++)meta->beat_id[i]=id;
 }
 return r;
}
extern "C" enum cyt_provider_result __wrap_cyt_provider_send(cyt_provider* p,const void* b,size_t len,const cyt_provider_packet_metadata* meta,cyt_provider_wait* wait){
 auto bytes=static_cast<const uint8_t*>(b);canonical_response=Bytes(bytes,bytes+len);
 if(len!=MICROBLOSSOM_RESPONSE_PACKET_BYTES)throw std::runtime_error("invalid complete service response length");
 wire_response=native_mode?Bytes(bytes+QSHELL_HEADER_BYTES,bytes+len):canonical_response;
 auto tx=*meta;
 if(native_mode){tx.beat_count=(wire_response.size()+63)/64;for(size_t i=0;i<tx.beat_count;i++)tx.beat_id[i]=meta->beat_id[0];}
 return __real_cyt_provider_send(p,wire_response.data(),wire_response.size(),&tx,wait);
}
static uint16_t get16(const Bytes& b,size_t off){return b.at(off)|(uint16_t(b.at(off+1))<<8);}
int main(int argc,char** argv){
 alarm(120);
 bool nonzero=false;for(int i=1;i<argc;i++){std::string a=argv[i];if(a=="--native")native_mode=true;else if(a=="--nonzero")nonzero=true;else return 2;}
 try{
  Sim sim;cyt_provider_transport transport{&sim,Sim::read_callback,Sim::write_callback};cyt_provider_install_transport(&transport);
  // Actual service state machine, with test identity and setup outside timing.
  cyt_provider_firmware_identity firmware{1,1,{0x53494d31,0,0,0,0,0,0,1}};
  microblossom_service_runtime runtime{};microblossom_service_runtime_init(&runtime);
  microblossom_service_step(&runtime,&firmware);
  if(runtime.connection!=MICROBLOSSOM_SERVICE_OPEN_UNBOUND)throw std::runtime_error("service open failed");
  sim.select();microblossom_service_step(&runtime,&firmware);
  if(runtime.connection!=MICROBLOSSOM_SERVICE_BOUND)throw std::runtime_error("service binding failed");
  sim.reads=0;sim.writes=0;
  canonical_request=request(nonzero);
  wire_request=native_mode?Bytes(canonical_request.begin()+QSHELL_HEADER_BYTES,canonical_request.end()):canonical_request;
  sim.send(wire_request);
  auto step=microblossom_service_step(&runtime,&firmware);
  if(step!=MICROBLOSSOM_SERVICE_RESPONSE_SENT)throw std::runtime_error("production service step failed result="+std::to_string(step));
  sim.finish();
  if(sim.response!=wire_response)throw std::runtime_error("complete egress byte mismatch");
  auto status=get16(canonical_response,QSHELL_HEADER_BYTES+6);
  auto count=get16(canonical_response,QSHELL_HEADER_BYTES+40);
  auto operations=get16(canonical_response,QSHELL_HEADER_BYTES+42);
  if(status!=MICROBLOSSOM_DECODE_OK)throw std::runtime_error("actual service decode failed status="+std::to_string(status));
  if((!nonzero&&count!=0)||(nonzero&&count==0)||count>MICROBLOSSOM_MAX_CORRECTION_EDGES)throw std::runtime_error("unexpected correction count");
  std::cout<<"R5_SERVICE_PL_PASS mode="<<(native_mode?"native":"qshell")<<" nonzero="<<nonzero<<" cycles="<<sim.end-sim.start<<" start="<<sim.start<<" end="<<sim.end<<" operations="<<operations<<" provider_reads="<<sim.reads<<" provider_writes="<<sim.writes<<" request_bytes="<<wire_request.size()<<" response_bytes="<<wire_response.size()<<" clock_ns=4\n";
  std::cout<<"CORRECTION graph="<<MICROBLOSSOM_GRAPH_SHA256<<" defects="<<(nonzero?std::to_string(MICROBLOSSOM_FIRST_NONVIRTUAL_VERTEX):"none")<<" edges=";
  for(unsigned i=0;i<count;i++){if(i)std::cout<<",";std::cout<<get16(canonical_response,QSHELL_HEADER_BYTES+44+2*i);}std::cout<<"\n";
  std::cout<<"NATIVE_RESPONSE hex=";for(size_t i=QSHELL_HEADER_BYTES;i<canonical_response.size();i++)std::cout<<std::hex<<std::setw(2)<<std::setfill('0')<<unsigned(canonical_response[i]);std::cout<<"\n";
  return 0;
 }catch(const std::exception& e){std::cerr<<"R5_SERVICE_PL_FAIL "<<e.what()<<"\n";return 1;}
}
