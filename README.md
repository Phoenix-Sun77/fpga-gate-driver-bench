# FPGA Gate-Driver Timing & Fault Injection

**How long does it take a filtered fault input to stop an FPGA output?** This project follows a numbered test from a Python client through a 50 MHz FPGA to an oscilloscope capture. You can rerun the digital tests and recompute both timing experiments without a board.

[中文说明](#中文说明) · [Bench photo](docs/bench.jpeg) · [RTL](rtl/stage11_fault_top.v) · [Measurement analysis](scripts/verify.py)

![Two measured pin waveforms with separate fixed-loopback and delay-sweep residuals](docs/results.png)

The upper plots show offset traces from the same three pins in two trials. The dashed line marks the rising fault edge. Orange points in the lower plots have absolute residuals above 10 ns. The fixed-delay and swept-delay experiments used different calibrations.

## Results

| Experiment | Evidence | Result |
|---|---|---|
| Fixed low-voltage loopback | [10 calibration + 30 validation trials](data/loopback.csv) | MAE **1.93 ns**, maximum absolute error **17.07 ns** |
| Independent delay sweep | [55 calibration points](data/sweep_calibration.csv) and [30 trials each at 1, 2, 5 and 10 µs](data/sweep.csv) | **120/120** pairs, MAE **8.08 ns**, 111 within ±10 ns |
| 50-sample interlock | [25 pin-level trials](data/filter.csv) | 7 pulses passed, 18 tripped. The longest pass measured 966 ns and the shortest trip measured 984 ns. |
| Trial 25 | [Three raw channels](data/trace_25.csv) | Fault rise to permit falling **1.040 µs**, to stimulus falling **1.051 µs**, including qualification time |

These results describe a low-voltage FPGA bench. They do not establish the short-circuit response of a live IGBT, SiC power stage or gate-driver IC. The published code is for offline review and simulation. Board programming files and hardware control applications are excluded.

## Reproduce locally

Use Python 3.10+ for data analysis and host tests. The RTL suite also needs Icarus Verilog 12 with both iverilog and vvp on PATH. Run from the repository root.

```sh
python scripts/verify.py
python -B -m unittest discover -s host
python scripts/simulate.py
```

The first command recomputes offsets, residuals, trip counts and interpolated edge times. The second exercises **46 host tests** with simulated transports. The third runs **1,444 capture checks + 3,043 L02 checks**, followed by a separate protection test covering 49, 50 and 51 samples, lockout and manual clear. Counts refer to executed assertions across configurations. They do not measure code coverage.

To regenerate the figure, install Matplotlib and run `python scripts/plot.py`. The analysis and test commands above use only the Python standard library and, for RTL, the simulator.

## Signal path

```mermaid
flowchart LR
    H["Python journal + test ID"] -->|UART| R["Command decoder"]
    R --> G["PWM / double pulse"]
    G -->|stimulus| B["Low-voltage loopback"]
    B -->|FAULT / STOP| C["Dual-channel capture"]
    C -->|ID + cycle count| H
    B -->|external fault| F["Synchronizer + 50-sample filter"]
    F -->|latched inhibit| G
    B --> S["Oscilloscope"]
    G --> S
    S --> D["Match by test ID"]
    H --> D
```

- [Host journal](host/capture_client.py) records the command before transmission. Recovery queries the stored ID to avoid repeating a stimulus after a missing reply.
- [Capture logic](rtl/fault_reference_capture.v) records the two inputs against a selected reference. [The top-level test](tb/stage11_fault_top_tb.v) checks all four active-polarity combinations.
- [External protection](rtl/external/) replaces five baseline modules. The [runner](scripts/simulate.py) selects only one version per module. The [external testbench](tb/external_protection_tb.sv) exercises this separate build. The ILA sink is a simulation stub.

## Reading the measurements

**Why can MAE be smaller than a clock period?** The FPGA reports cycles at 20 ns per count. For each matched ID, the residual in ns is `20 × cycles − scope_ns − offset_ns`. In the November fixed-delay run, the mean of the first ten raw differences was 46.196466 ns. That correction was frozen for the next 30 trials. The 1.93 ns MAE describes that narrow range of delays. The clock step remains 20 ns.

The December sweep used an independent 54.479167 ns correction. For each transition from count k to k+1, the script averages the largest scope interval at k and the smallest at k+1. It subtracts that midpoint from (k+0.5) × 20 ns and averages the two corrections. The sweep reference is the CH3 to CH1 time difference in one acquisition, with separate 1.58 V and 1.74 V thresholds. No probe deskew was subtracted.

**Why can a 984 ns pulse trip a 50-sample filter?** The [filter](rtl/fault_filter_cfg.v) counts the first high sample as one. Fifty sample instants span 49 intervals, or 980 ns. The input phase affects which samples fall within a pulse. The two observed widths bound this particular experiment. They do not define a universal threshold.

[Trial 24](data/trace_24.csv) and [trial 25](data/trace_25.csv) contain 7,000 signed ADC samples per channel at 100 MS/s. CH1 is fault (P7.14), CH2 is stimulus (P7.13) and CH3 is permit (P7.16). Convert each count with `volts = raw / 25 + 1.5`. The script interpolates crossings at 1.50 V between consecutive samples. Decimal places reflect interpolation, not certified instrument accuracy.

## 中文说明

这是我独立完成的佰维杯 FPGA 项目中可离线复现的部分。台架使用 ACX720 开发板、信号源和示波器。上位机先记下试验编号，再触发激励，最后将板端计数与同一事件的示波器读数配对。

![低压回环装置及仪器，照片为独立复现实验](docs/bench.jpeg)

上图是另一次接线复现。固定延迟验证与四档扫延迟使用各自的校正数据。前者验证固定工况下的误差，后者检验换用不同延迟后的表现。引脚保护试验单独记录了运行许可和激励输出两个下降沿。所有数字均限定在低压台架，不外推至功率器件的实际关断过程。

## Authorship and tooling

This was an individual FPGA competition project. I worked on the RTL, host protocol, bench setup and measurements. AI coding assistants helped with implementation, test scaffolding, data processing and documentation. The plots are computed from recorded samples. The repository includes selected source files and measurement columns, without instrument serial numbers, machine paths or session identifiers.
