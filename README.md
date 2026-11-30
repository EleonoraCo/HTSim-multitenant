# UEC htsim — In-Network Computing (INC) Multi-Tenant Extension

`uet-htsim` is a high-performance, discrete-event network simulator based on the open-source **htsim** simulator, extended to model Ultra Ethernet Consortium (UEC) transport mechanisms (NSCC, packet trimming, multipath spraying) and **In-Network Computing (INC)** collectives (All-Reduce) for distributed Deep Neural Network (DNN) training.

## Project Status & Architecture Overview

This repository extends the single-tenant UEC INC baseline with multi-tenant capabilities for programmable switches:

1. **Static Multi-Tenant SwitchML (Implemented):**
   - **Per-Job Isolation:** Programmable switches (`IncSwitch`) maintain independent reduction trees, expected child counts, and multicast downlink fan-outs indexed by `job_id`.
   - **Deterministic Core Convergence:** Uplink port selection toward Aggregation and Core tiers uses a deterministic hash on `(job_id, block_id)` so that all branches of the same collective block meet at the exact same spine switch regardless of asymmetric queue loads across shared pods.
   - **Static SRAM Partitioning:** Each switch divides its total aggregation memory (`-sram_slots`) into fixed, exclusive partitions (`total_sram_slots / num_jobs`). Packets arriving when a job's static partition is full are dropped (`_sram_drops`) and recovered via host RTO retransmissions.
   - **RTO State Consistency:** Fixed `UecIncSrc::sendRtxPacket` to properly register retransmitted packets via `createSendRecord()`, preventing `_send_times` assertion failures under heavy congestion and SRAM saturation.
2. **Dynamic Multi-Tenant ATP (Next Milestone):**
   - Shared dynamic SRAM pooling (first-come, first-served) and best-effort unaggregated bypass fallback to eliminate SRAM drops and multi-tier head-of-line blocking.

---

## Repository Layout

- `sim/` — Core simulator engine, UEC transport (`uec.h/.cpp`), and INC host source/NIC logic (`uec_inc_src.h/.cpp`, `incpacket.h`).
- `sim/datacenter/` — Data center topologies, programmable switch models (`inc_switch.h/.cpp`), multi-tenant traffic matrix parser (`inc_connection_matrix.h/.cpp`), simulation entry point (`main_inc_uec.cpp`), and compiled binaries (`htsim_inc_uec`, `htsim_uec`).
- `sim/datacenter/connection_matrices/` — Traffic matrices (`.cm`) and Python workload generators, including `gen_allreduce_ina.py` (single-tenant) and `gen_vgg16_3jobs.py` (3-job multi-tenant VGG16).
- `sim/datacenter/topologies/` — Predefined Fat-Tree topology files.
- `sim/datacenter/validation/` — Upstream UEC validation suite.

---

## Getting Started & Building

### Prerequisites
- C++17 compatible compiler (`g++` or `clang++`) and `cmake` ($\ge 3.16$)
- Python 3 (for generating workload connection matrices)

### Build Instructions

From the `htsim/sim` directory, configure and compile the project inside `build/`:

```bash
cd ~/HTSim-multitenant/2082947/uet-htsim/htsim/sim
mkdir -p build
cd build
cmake ..
make -j4
```

To recompile only the INC executable after modifying source files:

```bash
cd ~/HTSim-multitenant/2082947/uet-htsim/htsim/sim/build
make htsim_inc_uec -j4
```

The build system automatically creates/updates the executable symlink at `sim/datacenter/htsim_inc_uec`.

---

## Multi-Tenant Traffic Matrix Format (`.cm`)

In-Network Computing All-Reduce flows are declared in `.cm` files using the `#<job_id>` destination syntax:

```text
Nodes <total_nodes>
Connections <total_connections>
Triggers 0
<src_node>-><#job_id> id <flow_id> start <start_time_us> size <bytes>
```

- `#<job_id>` assigns the worker to a specific training job (e.g., `#1`, `#2`, `#3`). A plain `#` without an integer defaults to `job_id = 1` for backward compatibility.
- `start` is expressed in **microseconds (`us`)** (e.g., `start 0` for synchronous start, `start 30` to model a $30\ \mu\text{s}$ straggler skew).
- `size` is the gradient tensor size in **bytes** transmitted by each worker.

---

## Running Experiments

All simulation commands below must be executed from `sim/datacenter`:

```bash
cd ~/HTSim-multitenant/2082947/uet-htsim/htsim/sim/datacenter
```

### Key CLI Parameters for `htsim_inc_uec`

| Flag | Description | Example |
| :--- | :--- | :--- |
| `-nodes <N>` | Number of host nodes in the Fat-Tree topology | `-nodes 16` |
| `-strat <mode>` | Multipath routing strategy | `-strat ecmp` |
| `-tm <file.cm>` | Path to the traffic/connection matrix file | `-tm vgg16_3jobs_16n.cm` |
| `-sram_slots <K>` | Total SwitchML SRAM aggregation slots per switch (default `1024`, statically split across active jobs) | `-sram_slots 1024` |
| `-end <us>` | Maximum simulation duration in microseconds | `-end 1000000` |

---

### 1. Single-Tenant Baseline Test (Original Fraschetti INC)

Generates and runs a standard 16-node single-tenant All-Reduce (`100 KB` per worker) using the backward-compatible `#` syntax:

```bash
python3 connection_matrices/gen_allreduce_ina.py test_inc.cm 16 16 100000
./htsim_inc_uec -nodes 16 -strat ecmp -tm test_inc.cm -end 100000
```

**Expected behavior:** All 16 workers finish simultaneously at `10.124 us` with `Rtx: 0`.

---

### 2. Functional Multi-Tenant Sanity Test (2 Asymmetric Jobs)

Verifies logical isolation, independent reduction trees, and synchronized completion across two concurrent jobs of different sizes (`100 KB` for Job `#1` on nodes `0..7`, `200 KB` for Job `#2` on nodes `8..15`):

```bash
cat << 'EOF' > test_multitenant.cm
Nodes 16
Connections 16
Triggers 0
0->#1 id 1 start 0 size 100000
1->#1 id 2 start 0 size 100000
2->#1 id 3 start 0 size 100000
3->#1 id 4 start 0 size 100000
4->#1 id 5 start 0 size 100000
5->#1 id 6 start 0 size 100000
6->#1 id 7 start 0 size 100000
7->#1 id 8 start 0 size 100000
8->#2 id 9 start 0 size 200000
9->#2 id 10 start 0 size 200000
10->#2 id 11 start 0 size 200000
11->#2 id 12 start 0 size 200000
12->#2 id 13 start 0 size 200000
13->#2 id 14 start 0 size 200000
14->#2 id 15 start 0 size 200000
15->#2 id 16 start 0 size 200000
EOF

./htsim_inc_uec -nodes 16 -strat ecmp -tm test_multitenant.cm -end 100000
```

**Expected behavior:** Job `#1` completes at `10.124 us` (`25` packets/worker) and Job `#2` completes at `18.9109 us` (`49` packets/worker) with `Rtx: 0` and `SRAM Static Drops: 0`.

---

### 3. VGG16 3-Job Multi-Tenant Benchmark (Static SwitchML)

Models three concurrent distributed training jobs running **VGG16** ($\approx 138.35\text{M}$ parameters, **$553,430,000\text{ bytes}$ / $553.43\text{ MB}$** gradient tensor in FP32 per worker) on a 16-node Fat-Tree ($k=4$, $100\text{ Gbps}$ links, $4150\text{ B}$ MTU):
- **Job `#1`:** 6 workers (nodes `0..5`)
- **Job `#2`:** 5 workers (nodes `6..10`)
- **Job `#3`:** 5 workers (nodes `11..15`)

#### Step A: Generate & Run the Synchronous Workload (`start 0`)

```bash
python3 connection_matrices/gen_vgg16_3jobs.py vgg16_3jobs_16n.cm 16

# Test 1: 1024 total slots -> 341 static slots/job
./htsim_inc_uec -nodes 16 -strat ecmp -tm vgg16_3jobs_16n.cm -sram_slots 1024 -end 500000

# Test 2: 96 total slots -> 32 static slots/job
./htsim_inc_uec -nodes 16 -strat ecmp -tm vgg16_3jobs_16n.cm -sram_slots 96 -end 500000

# Test 3: 48 total slots -> 16 static slots/job
./htsim_inc_uec -nodes 16 -strat ecmp -tm vgg16_3jobs_16n.cm -sram_slots 48 -end 1000000

# Test 4: 24 total slots -> 8 static slots/job
./htsim_inc_uec -nodes 16 -strat ecmp -tm vgg16_3jobs_16n.cm -sram_slots 24 -end 1000000
```

#### Step B: Generate & Run the Straggler-Skew Workload (`30 us` jitter)

To evaluate SwitchML static partitioning under realistic computation jitter (where one worker per job starts $30\ \mu\text{s}$ later than its peers, causing in-flight blocks to accumulate in switch SRAM):

```bash
cp vgg16_3jobs_16n.cm vgg16_3jobs_16n_skew.cm
sed -i 's/^5->#1 id 6 start 0/5->#1 id 6 start 30/' vgg16_3jobs_16n_skew.cm
sed -i 's/^10->#2 id 11 start 0/10->#2 id 11 start 30/' vgg16_3jobs_16n_skew.cm
sed -i 's/^15->#3 id 16 start 0/15->#3 id 16 start 30/' vgg16_3jobs_16n_skew.cm

# Ample SRAM (1024 total slots -> 341 static slots/job): absorbs the 30 us skew cleanly
./htsim_inc_uec -nodes 16 -strat ecmp -tm vgg16_3jobs_16n_skew.cm -sram_slots 1024 -end 1000000

# Constrained SRAM (48 total slots -> 16 static slots/job): saturates static slices and triggers SRAM drops
./htsim_inc_uec -nodes 16 -strat ecmp -tm vgg16_3jobs_16n_skew.cm -sram_slots 48 -end 1000000
```

---

### Understanding Simulation Output

At the end of each run, `htsim_inc_uec` prints per-flow completion times and global transport/switch counters:

```text
Flow Uec_0_-1 flowId 1 UecIncSrc 0 finished at 45000.4 total messages 1 total packets 135446 RTS 0 total bytes 553432356 ...
.Done
New: 2167136 Rtx: 0 RTS: 0 Bounced: 0 ACKs: 2167136 NACKs: 0 Pulls: 0 sleek_pkts: 0
SwitchML SRAM total slots: 1024 | SRAM Static Drops: 0
```

- `finished at <time>`: Job Completion Time (JCT) for that worker in **microseconds (`us`)**.
- `New` / `Rtx` / `ACKs`: Total original packets transmitted, RTO/fast retransmissions, and completed All-Reduce block acknowledgments across the network.
- `SwitchML SRAM total slots` / `SRAM Static Drops`: Configured per-switch SRAM capacity and total packets dropped across all switches due to static per-job partition exhaustion.

---

## Upstream UEC Validation & Unit Tests

### Standard UEC Transport Validation
From `sim/datacenter/validation`, the upstream UEC congestion control validation suite can be run via:

```bash
cd ~/HTSim-multitenant/2082947/uet-htsim/htsim/sim/datacenter/validation
python3 validate_all.py --config_json_file example_validate.json > out.txt
```

### Unit Tests (GoogleTest)
To compile and execute the unit test suite from `sim/`:

```bash
cd ~/HTSim-multitenant/2082947/uet-htsim/htsim/sim
mkdir -p build && cd build
cmake .. -DENABLE_TESTS=ON
make -j4
ctest
```
## 4. Running Multi-Tenant Benchmarks (ATP vs. SwitchML)

This section describes how to reproduce the comparative experimental suite between **SwitchML** (static SRAM partitioning) and **ATP** (shared dynamic SRAM pool with *best-effort bypass* and *worker bitmap* host-side fallback) on a 16-node Fat-Tree topology (`100 Gbps`, `ecmp` routing, `4150 B` MTU, `min RTO = 100.656 µs`).

### Prerequisites and Working Directory

Ensure the simulator has been compiled and navigate to the `datacenter` directory containing the `htsim_inc_uec` executable:

```bash
cd ~/HTSim-multitenant/2082947/uet-htsim/htsim/sim/datacenter
```

### Main CLI Parameters

| Flag | Values | Description |
| :--- | :--- | :--- |
| `-nodes` | `16` | Total number of hosts in the Fat-Tree topology ($k=4$). |
| `-strat` | `ecmp` | Multi-path routing strategy across switch tiers. |
| `-tm` | `<file>.cm` | Traffic Matrix file defining the concurrent All-Reduce jobs. |
| `-inc_mode` | `switchml` \| `atp` | Selects the In-Network Computing protocol to evaluate. |
| `-sram_slots` | `24`, `48`, `96`, `256` | Total number of SRAM aggregation slots available per switch. |
| `-end` | `500000` \| `1000000` | Maximum simulation duration in microseconds ($\mu\text{s}$). |

### Available Multi-Tenant Workloads

All workloads simulate **3 concurrent VGG-16 All-Reduce jobs** (`553.43 MB` per worker, `135,446` packets per flow) under different *straggler skew* regimes on the delayed nodes (`5`, `10`, `15`):

* **`vgg16_3jobs_16n.cm` (No Skew, $\Delta t = 0\ \mu\text{s}$):** All `16` workers start transmitting simultaneously at $t = 0\ \mu\text{s}$.
* **`vgg16_3jobs_16n_skew.cm` (Moderate Skew, $\Delta t = 30\ \mu\text{s}$):** Straggler workers start transmitting at $t = 30\ \mu\text{s}$ ($\Delta t < \text{min RTO}$).
* **`vgg16_3jobs_16n_skew200.cm` (Severe Skew, $\Delta t = 200\ \mu\text{s}$):** Straggler workers start transmitting at $t = 200\ \mu\text{s}$ ($\Delta t > \text{min RTO}$).

*(Note: If `vgg16_3jobs_16n_skew200.cm` is not yet present in `datacenter/`, generate it from the $30\ \mu\text{s}$ skew matrix via `sed 's/start 30/start 200/' vgg16_3jobs_16n_skew.cm > vgg16_3jobs_16n_skew200.cm`.)*

---

### Running Individual Tests

#### 1. Synchronous Regime — No Skew ($0\ \mu\text{s}$)
```bash
# SwitchML
./htsim_inc_uec -nodes 16 -strat ecmp -tm vgg16_3jobs_16n.cm -inc_mode switchml -sram_slots 48 -end 500000

# ATP
./htsim_inc_uec -nodes 16 -strat ecmp -tm vgg16_3jobs_16n.cm -inc_mode atp -sram_slots 48 -end 500000
```

#### 2. Moderate Skew Regime ($30\ \mu\text{s} < \text{min RTO}$)
```bash
# SwitchML
./htsim_inc_uec -nodes 16 -strat ecmp -tm vgg16_3jobs_16n_skew.cm -inc_mode switchml -sram_slots 48 -end 1000000

# ATP
./htsim_inc_uec -nodes 16 -strat ecmp -tm vgg16_3jobs_16n_skew.cm -inc_mode atp -sram_slots 48 -end 1000000
```

#### 3. Severe Skew Regime ($200\ \mu\text{s} > \text{min RTO}$)
```bash
# SwitchML
./htsim_inc_uec -nodes 16 -strat ecmp -tm vgg16_3jobs_16n_skew200.cm -inc_mode switchml -sram_slots 48 -end 1000000

# ATP
./htsim_inc_uec -nodes 16 -strat ecmp -tm vgg16_3jobs_16n_skew200.cm -inc_mode atp -sram_slots 48 -end 1000000
```

*(Replace `-sram_slots 48` with `24`, `96`, or `256` to evaluate scalability across different switch SRAM capacities.)*

---

### Running the Full Experimental Matrix (`24`, `48`, `96`, `256` Slots)

To automatically run all `24` experiments (4 SRAM capacities $\times$ 3 skew regimes $\times$ 2 protocols) and store the logs in a dedicated folder:

```bash
mkdir -p results_multitenant

for SLOTS in 24 48 96 256; do
  for MODE in switchml atp; do
    ./htsim_inc_uec -nodes 16 -strat ecmp -tm vgg16_3jobs_16n.cm -inc_mode $MODE -sram_slots $SLOTS -end 500000 \
      > "results_multitenant/${MODE}_noskew_${SLOTS}slots.log"

    ./htsim_inc_uec -nodes 16 -strat ecmp -tm vgg16_3jobs_16n_skew.cm -inc_mode $MODE -sram_slots $SLOTS -end 1000000 \
      > "results_multitenant/${MODE}_skew30_${SLOTS}slots.log"

    ./htsim_inc_uec -nodes 16 -strat ecmp -tm vgg16_3jobs_16n_skew200.cm -inc_mode $MODE -sram_slots $SLOTS -end 1000000 \
      > "results_multitenant/${MODE}_skew200_${SLOTS}slots.log"
  done
done
```

### Interpreting Simulation Output

At the end of each simulation run, the final summary lines report the key transport and in-network aggregation metrics:

* **`finished at <t>` (`in_flight now 0`):** Reports the *Job Completion Time* (JCT) in microseconds for each completed worker flow; the absence of `finished` lines indicates a job stall before `-end`.
* **`Rtx`:** Total number of retransmitted packets at the UEC/NSCC transport layer.
* **`SRAM Static Drops`:** Packets dropped by switches due to SRAM slot exhaustion or hash collisions (always `0` in `atp` mode due to the *best-effort bypass* fallback).
* **`ATP Bypassed Packets`:** Packets forwarded unicast in *best-effort bypass* mode toward endpoints for host-side reduction when the switch's shared SRAM pool is temporarily full.