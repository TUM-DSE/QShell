"""Check complete simulation receipts and bind Figure 7 data to final images."""
import hashlib
import json
import os
from pathlib import Path
import re

BASE = Path(__file__).resolve().parent
STORE = Path('/nix/store')
CASES = [
 ('helios-u280-d3','Helios','U280',3,'7nhg03ajckil47b8pdvlv0fmraj91z6v-helios-d3-circuit-qshell-u280-app-0.1.0'),
 ('helios-v80-d3','Helios','V80',3,'jjrsjx2wlx15sain5v7xxiljff8nxz24-helios-d3-circuit-qshell-v80-app-0.1.0'),
 ('helios-v80-d9','Helios','V80',9,'71qis1clvx3c5030gyzqyg33cyfyc2k2-helios-d9-circuit-qshell-v80-app-recurrence-group-locality-nonstrict-0.1.0'),
 ('micro-u280-d3','MicroBlossom','U280',3,'clwf63gw53zprn7rahd3x7n4h90577ah-microblossom-circuit-level-d3-qshell-u280-app-0.1.0'),
 ('micro-v80-d3','MicroBlossom','V80',3,'3kdmvyrg61mmw5bzxs0cl4085p9b53bk-microblossom-circuit-level-d3-qshell-v80-app-0.1.0'),
 ('micro-v80-d9','MicroBlossom','V80',9,'5kgl11wvyh6chwmj82g3b597k5v049nm-microblossom-circuit-level-d9-qshell-v80-app-0.1.0'),
]

def digest(path):
    h = hashlib.sha256()
    with Path(path).open('rb') as f:
        for chunk in iter(lambda: f.read(1024*1024), b''):
            h.update(chunk)
    return h.hexdigest()

def tree_digest(root):
    files = {}
    for directory, _, names in os.walk(root, followlinks=True):
        for name in names:
            path = Path(directory) / name
            files[str(path.relative_to(root))] = digest(path)
    assert files
    return hashlib.sha256(json.dumps(files, sort_keys=True).encode()).hexdigest()

def values(line):
    return {k: int(v) for k,v in re.findall(r'(\w+)=(-?\d+)', line)}

def interval(sample):
    n,q=sample['native_cycles'],sample['qshell_cycles']
    assert n>0 and q>=n and q-n==sample['overhead_cycles']
    return {'native_cycles':n,'qshell_cycles':q,'native_ns':n*4,'qshell_ns':q*4,'added_ns':(q-n)*4,'ratio':q/n}

assert (BASE/'helios-suite.rc').read_text().strip()=='0'
assert (BASE/'micro-contiguous.rc').read_text().strip()=='0'
archive=json.loads((BASE/'contiguous-flake-archive.json').read_text())
points=[]
for name,family,board,distance,image_name in CASES:
    image=STORE/image_name
    metadata=json.loads((image/'metadata/app.json').read_text())
    source=Path(metadata['provenance']['hardwareSource'])
    captured=Path(archive['inputs'][name+'-source']['path'])
    original_hash=tree_digest(source)
    assert original_hash==tree_digest(captured), f'source capture mismatch: {name}'
    assert metadata['provenance']['coyoteSourceMatchesShell'] is True
    ext='bin' if board=='U280' else 'pdi'
    partial=f'bitstreams/config_0/vfpga_c0_0.{ext}'
    expected=next(a['sha256'] for a in metadata['artifacts'] if a['path']==partial)
    assert digest(image/partial)==expected
    report=(image/'reports/config_0/shell_timing_summary_c0.rpt').read_text()
    row=report.split('WNS(ns)',1)[1].splitlines()[2].split()
    assert len(row)==12
    assert all(float(row[i])>=0 for i in (0,4,8))
    assert all(float(row[i])==0 for i in (1,2,5,6,9,10))
    point={'id':name,'family':family,'board':board,'distance':distance,
           'image_store_path':str(image),'partial_image_sha256':expected,
           'shell_store_path':metadata['shell']['package'],
           'hardware_source_store_path':str(source),'hardware_tree_sha256':original_hash,
           'clock_ns':4,'selected_case':'nonzero','repetitions':3,'cases':{}}
    if family=='Helios':
        config=(source/'src/qshell/hdl/helios_config.svh').read_text()
        assert int(re.search(r'`define HELIOS_CODE_DISTANCE (\d+)',config)[1])==distance
        point['measurement_rounds']=int(re.search(r'`define HELIOS_GRID_WIDTH_U (\d+)',config)[1])
        text=(BASE/name/'samples.log').read_text()
        assert 'MATCHED_HELIOS_BOUNDARIES_PASS' in text
        samples=[values(line) for line in text.splitlines() if line.startswith('SAMPLE ')]
        expected_kinds=range(4 if distance==3 else 2)
        assert len(samples)==len(expected_kinds)*3
        responses={}
        for line in text.splitlines():
            if line.startswith('RESPONSE '):
                fields=values(line.split(' hex=')[0])
                responses[fields['kind'],fields['repetition']]=line.split(' hex=')[1]
        for kind in expected_kinds:
            group=[s for s in samples if s['kind']==kind]
            assert sorted(s['repetition'] for s in group)==[0,1,2]
            assert len({json.dumps({k:v for k,v in s.items() if k!='repetition'},sort_keys=True) for s in group})==1
            hexes=[responses[kind,r] for r in range(3)]
            assert len(set(hexes))==1 and len(hexes[0])==(9 if distance==3 else 210)*2
            case=interval(group[0])
            case.update(core_cycles=group[0]['core_cycles'],native_response_hex=hexes[0])
            point['cases'][('zero' if kind==0 else 'nonzero' if kind==1 else f'directed-{kind}')]=case
        point['simulator']='XSim '+('2023.2' if board=='U280' else '2025.1')
        point['sample_log_sha256']=digest(BASE/name/'samples.log')
        point['nonzero_input_hex']='010000' if distance==3 else '10'+'00'*4+'20'+'00'*39
    else:
        manifest=json.loads((source/'core-manifest.json').read_text())
        assert manifest['codeDistance']==distance and manifest['graphFamily']=='circuit'
        point.update(graph_sha256=manifest['graphSha256'],measurement_rounds=manifest['measurementRounds'],
                     physical_error_rate=manifest['physicalErrorRate'],accelerator_clock_ns=8,
                     simulator='Verilator',native_interface='MBQ1 frontend and accelerator')
        lane=BASE/'contiguous'/name
        point['simulator_version']=(lane/'bridge/evidence/tool-version.txt').read_text().strip()
        point['bridge_binary_sha256']=digest(lane/'bridge/bin/micro-matched-bridge')
        point['sample_logs_sha256']={}
        for kind in ('zero','nonzero'):
            receipts=[]
            for repetition in range(3):
                path=lane/f'{kind}-{repetition}.log'
                text=path.read_text()
                pass_lines=[l for l in text.splitlines() if l.startswith('MICRO_MATCHED_WORKLOAD_PASS ')]
                oracle_lines=[l for l in text.splitlines() if l.startswith('MICRO_PRIMAL_RTL_ORACLE_PASS ')]
                assert len(pass_lines)==len(oracle_lines)==1
                sample=values(pass_lines[0]);oracle=json.loads(oracle_lines[0].split(' ',1)[1])
                assert sample['responses_equal']==1 and sample['clock_ns']==4
                assert oracle['graph_sha256']==manifest['graphSha256']
                assert oracle['defects']==([] if kind=='zero' else [0])
                assert oracle['weight']==oracle['reference_weight']
                assert sample['commands']==oracle['operations']+2
                transactions=[l for l in text.splitlines() if l.startswith('TRANSACTION ')]
                sides={}
                for side in ('native','qshell'):
                    rows=[values(l) for l in transactions if f'path={side} ' in l]
                    assert [r['command'] for r in rows]==list(range(sample['commands']))
                    for i,r in enumerate(rows):
                        assert r['end_cycle']-r['start_cycle']==r['cycles'] and r['start_cycle']>=r['offer_cycle']
                        if i: assert r['offer_cycle']==rows[i-1]['end_cycle']+1
                    assert rows[-1]['end_cycle']-rows[0]['start_cycle']==sample[f'{side}_cycles']
                    sides[side]=rows
                assert [r['opcode'] for r in sides['native']]==[r['opcode'] for r in sides['qshell']]
                case=interval(sample)
                case.update(commands=sample['commands'],operations=oracle['operations'],defects=oracle['defects'],
                            correction_edges=oracle['correction_edges'],weight=oracle['weight'])
                receipts.append(case)
                point['sample_logs_sha256'][path.name]=digest(path)
            assert receipts[0]==receipts[1]==receipts[2]
            point['cases'][kind]=receipts[0]
    points.append(point)

result={'schema':'qshell.figure7-latency/1','clock_ns':4,'points':points,
 'scope':{
  'common':'Source-matched RTL cycle measurements of native versus QSH2 app adapters; directed workloads, not population averages or measured board round trips.',
  'helios':'First request handshake through last correction-response handshake on independently instantiated native and wrapped decoders.',
  'microblossom':'First BeginJob handshake through final EndJob response for the complete actual Rust-primal-driven command sequence; independent native and wrapped cycle schedules, no inserted input-idle cycles. Native baseline includes MBQ1 frontend and accelerator.',
  'excluded':['host primal CPU computation','PCIe and peer transport','Coyote slot interconnect','configured routing and scheduling','contention'],
  'micro_clock_model':'Exact final-source simulation divider at 4ns fast/8ns accelerator clock; simulation clocks do not advance during host CPU/IPC activity.',
  'validation':'Three equal repetitions; complete native/wrapped responses match. Helios directed correction/counter oracles; Micro actual RTL-driven correction syndrome and optimal weight independently checked against serial solver.'},
 'sampler_sha256':digest(BASE/'runtime/micro-bridge.cpp'),
 'micro_primal_main_sha256':digest(BASE/'runtime/micro-host.rs'),
 'helios_testbench_sha256':digest(BASE/'runtime/helios-tb.sv')}
output=BASE/'figure7_final_results.json'
output.write_text(json.dumps(result,indent=2)+'\n')
for p in points:
    s=p['cases']['nonzero']
    print(f"{p['id']}: {s['native_ns']} -> {s['qshell_ns']} ns, {s['ratio']:.9f}x")
print('FIGURE7_SIX_FINAL_SOURCE_RECEIPTS_PASS')
