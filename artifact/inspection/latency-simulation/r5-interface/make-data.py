import hashlib
import json
from pathlib import Path

base=Path(__file__).resolve().parent
paper=base.parents[1]/'paper'
original=paper/'figures/figure7_latency.json'
raw=original.read_bytes()
assert len(json.loads(raw)['points'])==6
(base/'preserved-six.json').write_bytes(raw)
points=[]
for d in (3,9):
    assert (base/f'd{d}/verify.rc').read_text().strip()=='0'
    p=json.loads((base/f'd{d}/verified.json').read_text())
    simulator=Path(p['simulator_store_path'])
    p['simulator_sha256']=hashlib.sha256((simulator/'bin/r5-service-pl').read_bytes()).hexdigest()
    p['source_manifest_sha256']=hashlib.sha256((simulator/'evidence/source-sha256.txt').read_bytes()).hexdigest()
    p['sample_logs_sha256']={f.name:hashlib.sha256(f.read_bytes()).hexdigest() for f in sorted((base/f'd{d}').glob('*-*-?.log'))}
    points.append(p)
data={'schema':'qshell.figure7-r5-interface/1','points':points,
      'preserved_six_sha256':hashlib.sha256(raw).hexdigest(),
      'scope':{
          'measurement':'First accepted coarse request beat through the last correction response beat in real provider and accelerator RTL.',
          'firmware':'Production C service state machine, provider library and Rust primal compiled for the host and connected to real PL MMIO. No ARM instructions execute.',
          'native_baseline':'Same coarse MBJ/MBR bodies without the 48-byte QSH2 header. The harness reconstructs/removes that header only in untimed host memory to reuse production firmware logic. Same provider queues, status checks and accelerator are retained.',
          'excluded':['CPU instruction time','PS NoC and PS-to-PL bridge latency','PCIe and peer transport','management setup','configured routing and scheduling'],
          'validation':'Three equal repeats per mode/workload, complete native body equality, exact graph identity, independent correction parity and minimum boundary-path weight for zero/singleton workloads.',
          'physical_timing_claim':False}}
output=paper/'figures/figure7_r5_latency.json'
assert not output.exists(), 'preserve an existing user data file'
output.write_text(json.dumps(data,indent=2)+'\n')
assert original.read_bytes()==raw
print('R5_POINTS_READY_EXISTING_SIX_UNCHANGED')
