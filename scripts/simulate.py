"""Run the original RTL assertions in isolated scratch directories."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import itertools
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def simulate(job):
    top, params = job
    sources = {p.name: p for p in sorted((ROOT/'rtl').glob('*.v'))}
    extra = top == 'external_protection_tb'
    if extra:
        sources.update({p.name: p for p in (ROOT/'rtl/external').glob('*.v')})
    tb = ROOT/'tb'/(top + ('.sv' if extra else '.v'))
    flags = [f'-P{top}.{key}={value}' for key, value in params.items()]
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run(['iverilog', '-g2012', '-s', top, *flags, '-o', 'test.vvp',
                        *sources.values(), tb], cwd=tmp, check=True, timeout=60)
        result = subprocess.run(['vvp', 'test.vvp'], cwd=tmp, text=True,
                                stdout=subprocess.PIPE, timeout=300)
    log = result.stdout
    passed = re.search(r'^PASS: .*?checks=(\d+)', log, re.I | re.M)
    valid = 'PASS external protection full UART and pin path' in log if extra else passed
    if result.returncode or not valid or re.search(r'^(FAIL|ERROR|FATAL)', log, re.M):
        raise RuntimeError(f'{job}: {log[-1200:]}')
    print('\n'.join(line for line in log.splitlines() if line.startswith('PASS')), flush=True)
    return 0 if extra else int(passed[1])


if __name__ == '__main__':
    jobs = [(tb, {'ACTIVE_LOW': low})
            for tb in ['external_response_capture_tb', 'capture_serial_system_tb',
                       'capture_stimulus_system_tb', 'fault_reference_capture_tb']
            for low in (0, 1)]
    jobs.insert(6, ('stage10_loopback_top_tb', {}))
    jobs += [('stage11_fault_top_tb', {'FAULT_ACTIVE_HIGH': f, 'STOP_ACTIVE_HIGH': s})
             for f, s in itertools.product(range(2), repeat=2)]
    jobs += [('fault_reference_link_tb', {}), ('external_protection_tb', {})]
    with ThreadPoolExecutor(max_workers=4) as pool:
        counts = list(pool.map(simulate, jobs))
    capture, l02 = sum(counts[:7]), sum(counts[7:])
    if (capture, l02) != (1444, 3043):
        raise RuntimeError(f'Unexpected totals: {capture}, {l02}')
    print(f'PASS: {capture} capture + {l02} L02 = {sum(counts)} checks, plus external protection')


