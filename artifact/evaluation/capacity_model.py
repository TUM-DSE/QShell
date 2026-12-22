"""Report-derived capacity and explicitly modeled slot/activity accounting."""
import itertools
import json
import math
from pathlib import Path


def add(*vectors):
    return [sum(values) for values in zip(*vectors)]


def fits(used, budget):
    return all(a <= b for a, b in zip(used, budget))


def model(data, queueing):
    """Capacity model of Fig. 6; `queueing` is the Fig. 9 result (rows with p99/backlog)."""
    budget, shared, apps = data['budget'], data['shared_qshell'], data['applications']
    quantum = data['slot_policy']['rounding_quantum']
    def rounded(v):
        return [math.ceil(a/q)*q for a, q in zip(v, quantum)]
    classes = [rounded([max(a,b) for a,b in zip(apps['Helios d3'],apps['MicroBlossom d3'])]),
               rounded(apps['Helios d9']), rounded(apps['MicroBlossom d9'])]
    counts = [data['slot_policy']['class_counts'][s] for s in ('small','medium','large')]
    limit = data['slot_policy']['count']
    assert sum(counts) == limit
    assert fits(add(data['common_static'], data['native_helios_d9']), budget)
    assert fits(add(shared,*[[counts[i]*v for v in classes[i]] for i in range(3)]),budget)
    # Separate compile-time homogeneous layouts for single-distance experiments.
    # These do not reuse the mixed layout's fixed class counts.
    single = {'Static (dedicated)': {'x':[100], 'y':[1]}}
    for family, slot in [('Helios d9',classes[1]),('MicroBlossom d9',classes[2])]:
        xs, ys = [], []
        for n in range(1,limit+1):
            reservation = add(shared,[n*v for v in slot])
            if fits(reservation,budget):
                xs.append(100*reservation[0]/budget[0]); ys.append(n)
        single['QShell ('+family.split()[0]+')'] = {'x':xs,'y':ys}
    requests = data['mixed_requests']
    # Classes are componentwise ordered in this model, so the smallest compatible
    # class minimizes every resource reservation. Ideal packing changes class
    # availability only, retaining rounding, shared infrastructure and slot cap.
    assert all(fits(a, b) for a, b in zip(classes, classes[1:]))
    ideal_slots = {name: next(size for size in classes if fits(app, size))
                   for name, app in apps.items()}
    available = list(range(10,101,10))
    ideal, fixed = [], []
    for percent in available:
        b = [v*percent/100 for v in budget]
        best = 0
        for bits in itertools.product((0,1),repeat=len(requests)):
            chosen = [ideal_slots[name] for name,yes in zip(requests,bits) if yes]
            if len(chosen)<=limit and fits(add(shared,*chosen),b):
                best=max(best,len(chosen))
        ideal.append(best)
        states={(0,0,0)} if fits(shared,b) else set()
        for name in requests:
            more=set(states)
            for state in states:
                for c, size in enumerate(classes):
                    if state[c]>=counts[c] or not fits(apps[name],size): continue
                    candidate=list(state); candidate[c]+=1
                    reservation=add(shared,*[[candidate[i]*v for v in classes[i]] for i in range(3)])
                    if fits(reservation,b): more.add(tuple(candidate))
            states=more
        fixed.append(max((sum(s) for s in states),default=0))
    activity=data['activity']
    n=len(single['QShell (Helios)']['y'])
    if queueing['p']!=activity['physical_error_rate']:
        raise ValueError('queueing result uses a different physical error rate')
    queueing_rows={policy: sorted((row for row in queueing['rows'] if row['policy']==policy),
                                  key=lambda row: row['patches'])
                   for policy in ('Static','QShell')}
    # Static's largest sampled workload without backlog establishes the capacity of one fixed
    # decoder. Slots scale this fixed assignment across the ten loaded services. The first QShell
    # workload with backlog is reported as a near-overload, rather than sustained, point.
    static_streams=max(row['patches'] for row in queueing_rows['Static']
                       if row['unfinished_jobs']==0)
    timesharing_near_overload=next((row['patches'] for row in queueing_rows['QShell']
                                    if row['unfinished_jobs']>0), None)
    stream_labels=[str(static_streams), str(static_streams*n),
                   str(timesharing_near_overload) if timesharing_near_overload else 'n/a']
    # Spatial allocation is independent of how often loaded decoders execute.
    shell=[data['common_static'][0]/budget[0],shared[0]/budget[0],shared[0]/budget[0]]
    reserved=[1, (shared[0]+n*classes[1][0])/budget[0], (shared[0]+n*classes[1][0])/budget[0]]
    decoder_space = [data['native_helios_d9'][0]/budget[0],
                     n*apps['Helios d9'][0]/budget[0],
                     n*apps['Helios d9'][0]/budget[0]]
    space_components = {
        'Decoders': decoder_space,
        'Shell': shell,
        'Unused reserved': [r-d-s for r,d,s in zip(reserved,decoder_space,shell)],
        'Free': [1-r for r in reserved],
    }
    assert all(v >= -1e-12 for values in space_components.values() for v in values)
    assert all(abs(sum(values)-1) < 1e-10 for values in zip(*space_components.values()))
    assert all(i>=f for i,f in zip(ideal,fixed))
    return {'single':single, 'available_budget_percent':available,
            'mixed':{'Ideal packing':ideal,'Fixed slots':fixed},
            'slot_classes':dict(zip(('small','medium','large'),classes)),
            'space_components':space_components,
            'stream_labels':stream_labels,
            'streams':{'static':static_streams,'slots':static_streams*n,
                       'timesharing_near_overload':timesharing_near_overload},
            'single_services':n,
            'layouts': {'single': 'Homogeneous slots, up to the slot cap',
                        'mixed': dict(zip(('small','medium','large'), counts)),
                        'activity': 'Helios d9 streams from Figure 9'},
            'ideal_policy': 'Smallest compatible slot class, unrestricted class mix within resource and slot budgets',
            'classification':'Resource-based slot projection and LUT-time activity model, not measured multi-slot placement or physical toggle utilization'}


if __name__=='__main__':
    import sys
    inputs=json.loads(Path(sys.argv[1]).read_text())
    queueing=json.loads(Path(sys.argv[2]).read_text())
    print(json.dumps(model(inputs, queueing),indent=2))
