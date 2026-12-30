"""Recompute bench results with Python's standard library. No hardware access."""
from pathlib import Path
from collections import Counter
from statistics import mean
import csv
import math

ROOT = Path(__file__).resolve().parents[1]


def read(name):
    with (ROOT/'data'/f'{name}.csv').open(encoding='ascii', newline='') as stream:
        return list(csv.DictReader(stream))


def require(ok, message):
    if not ok:
        raise ValueError(message)


def raw_error(row):
    return 20 * int(row['cycles']) - float(row['scope_ns'])


def residuals():
    fixed, sweep = read('loopback'), read('sweep')
    for batch, n in [(fixed, 40), (sweep, 120)]:
        require(len(batch) == len({r['id'] for r in batch}) == n, 'Missing or duplicate test ID')
    cal = [raw_error(r) for r in fixed if r['split'] == 'calibration']
    offset = mean(cal)
    a = [raw_error(r) - offset for r in fixed if r['split'] == 'validation']
    require((len(cal), len(a)) == (10, 30), 'Unexpected split')
    require(Counter(int(r['delay_us']) for r in sweep) == {1:30, 2:30, 5:30, 10:30}, 'Delay bins')
    # Estimate both adjacent code boundaries in the December calibration sweep.
    step = read('sweep_calibration')
    require(len(step) == 55, 'Missing sweep calibration records')
    by_code = {c: [float(r['scope_ns']) for r in step if int(r['cycles']) == c]
               for c in (257,258,259)}
    corrections = []
    for lo in (257,258):
        boundary = (max(by_code[lo]) + min(by_code[lo + 1])) / 2
        corrections.append((lo + 0.5) * 20 - boundary)
    correction = mean(corrections)
    require(abs(correction - 54.479167) < 1e-6, 'Sweep calibration')
    b = [raw_error(r) - correction for r in sweep]
    return offset, a, b


def crossing(samples, rising):
    # Zero ADC counts = 1.50 V. Interpolate between adjacent samples at 100 MS/s.
    edges = [10 * (i - a/(b-a)) for i, (a,b) in enumerate(zip(samples, samples[1:]))
             if (a < 0 <= b if rising else a >= 0 > b)]
    require(len(edges) == 1, f'Ambiguous crossing: {edges}')
    return edges[0]


def trace(number):
    rows = read(f'trace_{number}')
    require([int(r['sample']) for r in rows] == list(range(7000)), 'Trace length or ordering')
    channels = [[int(r[k+'_raw']) for r in rows] for k in ('fault','permit','stimulus')]
    t0 = crossing(channels[0], True)
    return t0, channels, [crossing(c, False)-t0 for c in channels]


if __name__ == '__main__':
    offset, a, b = residuals()
    print(f'Loopback offset from 10 calibration trials: {offset:.6f} ns')
    for name, errors, expected in [('Fixed', a, 1.93), ('Sweep', b, 8.08)]:
        mae = mean(map(abs,errors))
        peak = max(map(abs,errors))
        print(f'{name}: n={len(errors)}, MAE={mae:.4f} ns, max |error|={peak:.4f} ns')
        require(round(mae,2)==expected and peak <= 20, name)
    table = read('filter')
    require(len(table) == 25 and {int(r['id']) for r in table} == set(range(1,26)), 'Trial IDs')
    widths = [[float(r['width_ns']) for r in table if int(r['tripped'])==bit] for bit in (0,1)]
    require([len(w) for w in widths]==[7,18] and max(widths[0])==966 and min(widths[1])==984, 'Filter')
    print('25 pin trials: 7 passed through (max 966 ns), 18 tripped (min 984 ns)')
    for n in (24, 25):
        _, _, (width, permit, pulse) = trace(n)
        recorded = next(float(r['width_ns']) for r in table if int(r['id'])==n)
        require(math.isclose(width, recorded, abs_tol=0.001), 'Pulse width mismatch')
        print(f'#{n}: width {width:.3f} ns, permit falls at {permit:.3f} ns, stimulus falls at {pulse:.3f} ns')
        if n == 25:
            require((round(permit),round(pulse)) == (1040,1051), 'Cutoff delay')
        else:
            require(min(permit,pulse)>14000, 'Unexpected early cutoff')
