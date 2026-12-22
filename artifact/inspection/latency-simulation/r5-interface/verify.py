import hashlib
import heapq
import json
from pathlib import Path
import re
import sys

base=Path(__file__).resolve().parent
distance=int(sys.argv[1])
lane=base/f'd{distance}'
assert (lane/'run.rc').read_text().strip()=='0'
graph_roots={3:'kqwsak589x8fcx2lsnfc8gw7x43h1cph',9:'1sla3d59zjp874hvxf8m51n4g951a2yz'}
graph_path=Path(f'/nix/store/{graph_roots[distance]}-microblossom-circuit-level-d{distance}-graph-v1/share/microblossom/fixtures/circuit-level-d{distance}-v1/graph.json')
graph_sha=hashlib.sha256(graph_path.read_bytes()).hexdigest()
graph=json.loads(graph_path.read_text())
virtual=set(graph['virtual_vertices'])
adj=[[] for _ in range(graph['vertex_num'])]
for edge in graph['weighted_edges']:
    a,b,w=edge['l'],edge['r'],edge['w']
    assert w>0
    adj[a].append((b,w));adj[b].append((a,w))

def optimum(defects):
    if not defects:return 0
    assert len(defects)==1
    costs={defects[0]:0};queue=[(0,defects[0])]
    while queue:
        cost,v=heapq.heappop(queue)
        if cost!=costs[v]:continue
        if v in virtual:return cost
        for other,w in adj[v]:
            if cost+w<costs.get(other,float('inf')):
                costs[other]=cost+w;heapq.heappush(queue,(cost+w,other))
    raise AssertionError('no path to a boundary')

cases={}
for kind in ('zero','nonzero'):
    modes={}
    for mode in ('native','qshell'):
        observations=[]
        for repetition in range(3):
            path=lane/f'{kind}-{mode}-{repetition}.log'
            lines=path.read_text().splitlines()
            summary=next(l for l in lines if l.startswith('R5_SERVICE_PL_PASS '))
            sample={k:int(v) for k,v in re.findall(r'(\w+)=(\d+)',summary)}
            assert sample['cycles']==sample['end']-sample['start'] and sample['clock_ns']==4
            assert sample['nonzero']==(kind=='nonzero')
            correction=next(l for l in lines if l.startswith('CORRECTION '))
            assert f'graph={graph_sha} ' in correction
            dtext=re.search(r'defects=(\S+)',correction)[1]
            defects=[] if dtext=='none' else [int(dtext)]
            assert bool(defects)==(kind=='nonzero') and not set(defects)&virtual
            etext=correction.split('edges=')[1]
            edges=[] if not etext else [int(v) for v in etext.split(',')]
            assert edges==sorted(set(edges))
            parity=set();weight=0
            for e in edges:
                edge=graph['weighted_edges'][e]
                parity.symmetric_difference_update((edge['l'],edge['r']));weight+=edge['w']
            assert parity-virtual==set(defects)
            assert weight==optimum(defects)
            body=bytes.fromhex(next(l for l in lines if l.startswith('NATIVE_RESPONSE ')).split('hex=')[1])
            assert body[:4]==b'MBR1' and int.from_bytes(body[6:8],'little')==0
            assert body[8:40].hex()==graph_sha
            assert int.from_bytes(body[40:42],'little')==len(edges)
            assert int.from_bytes(body[42:44],'little')==sample['operations']
            assert [int.from_bytes(body[44+2*i:46+2*i],'little') for i in range(len(edges))]==edges
            observations.append((sample,body,edges,weight))
        assert observations[0]==observations[1]==observations[2]
        modes[mode]=observations[0]
    n,q=modes['native'],modes['qshell']
    assert n[1:]==q[1:] and n[0]['operations']==q[0]['operations']
    assert q[0]['request_bytes']==n[0]['request_bytes']+48
    assert q[0]['response_bytes']==n[0]['response_bytes']+48
    nc,qc=n[0]['cycles'],q[0]['cycles']
    cases[kind]={'native_cycles':nc,'qshell_cycles':qc,'native_ns':nc*4,'qshell_ns':qc*4,
                 'added_ns':(qc-nc)*4,'ratio':qc/nc,'operations':n[0]['operations'],
                 'correction_edges':n[2],'weight':n[3],'native_response_hex':n[1].hex(),
                 'native_request_bytes':n[0]['request_bytes'],'qshell_request_bytes':q[0]['request_bytes'],
                 'native_response_bytes':n[0]['response_bytes'],'qshell_response_bytes':q[0]['response_bytes']}
result={'id':f'micro-v80-r5-d{distance}','family':'MicroBlossom','board':'V80','distance':distance,
        'interface':'R5 service','cpu_execution':'hosted firmware logic, not ARM instructions',
        'clock_ns':4,'selected_case':'nonzero','repetitions':3,'graph_sha256':graph_sha,'cases':cases,
        'simulator_store_path':str((lane/'simulator').resolve()),
        'provider_source':'/nix/store/66j1qzjsn6s1yz43wmaxl5zkc1i3shpn-source',
        'hardware_source_store_path':('/nix/store/309hfc90a8ryk28qs7wpaf9d8bnilabr-microblossom-circuit-level-d3-qshell-coprocessor-app-hw-source' if distance==3 else '/nix/store/fy6zd7zknbscigmjps08ib0vy13n5cjb-microblossom-circuit-level-d9-qshell-coprocessor-app-hw-source'),
        'firmware_logic_revision':'b736bd2ad03748af18b1a046dbdb34de41922601',
        'physical_timing_claim':False}
(lane/'verified.json').write_text(json.dumps(result,indent=2)+'\n')
print(f"R5_D{distance}_ORACLE_PASS native={cases['nonzero']['native_cycles']} qshell={cases['nonzero']['qshell_cycles']} ratio={cases['nonzero']['ratio']:.9f}")
