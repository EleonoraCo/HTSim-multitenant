# UEC htsim — In-Network Computing (INC) Multi-Tenant Extension

`uet-htsim` is a high-performance, discrete-event network simulator based on the open-source **htsim** simulator, extended to model Ultra Ethernet Consortium (UEC) transport mechanisms (NSCC, packet trimming, multipath spraying) and **In-Network Computing (INC)** collectives (All-Reduce) for distributed Deep Neural Network (DNN) training.

## Project Status & Architecture Overview

This repository extends the single-tenant UEC INC baseline with multi-tenant capabilities for programmable switches, allowing direct comparison between static and dynamic in-network aggregation architectures via the `-inc_mode` CLI selector:

1. **Static Multi-Tenant SwitchML (`-inc_mode switchml`):**
   - **Per-Job Isolation:** Programmable switches (`IncSwitch`) maintain independent reduction trees, expected child counts, and multicast downlink fan-outs indexed by `job_id`.
   - **Deterministic Core Convergence:** Uplink port selection toward Aggregation and Core tiers uses a deterministic hash on `(job_id, block_id)` so that all branches of the same collective block meet at the exact same spine switch regardless of asymmetric queue loads across shared pods.
   - **Static SRAM Partitioning:** Each switch divides its total aggregation memory (`-sram_slots`) into fixed, exclusive partitions (`total_sram_slots / num_jobs`). Packets arriving when a job's static partition is full or experience modulo index collisions are silently dropped (`SRAM Static Drops`).
   - **Transport Accounting & RTO Consistency:** Properly tracks in-flight bytes (`_in_flight`) and registers retransmitted packets via `createSendRecord()`.
2. **Dynamic Multi-Tenant ATP (`-inc_mode atp`):**
   - **Shared Dynamic SRAM Pool:** Replaces rigid per-job partitions with a single associative hash table shared across all concurrent tenants on a first-come, first-served basis.
   - **Best-Effort Bypass & Host Fallback:** When the shared SRAM pool is temporarily saturated, excess packets are marked as bypassed and forwarded unicast toward endpoints, where `UecIncSrc` completes partial reductions in software using per-block *worker bitmaps* (`_inc_worker_mask`), eliminating SRAM packet drops (`SRAM Static Drops: 0`).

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
- `start` is expressed in **microseconds (`us`)** (e.g., `start 0` for synchronous start, `start 42` to model a $42\ \mu\text{s}$ straggler skew).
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
| `-nodes <N>` | Number of host nodes in the Fat-Tree topology ($k=4$) | `-nodes 16` |
| `-strat <mode>` | Multipath routing strategy across switch tiers | `-strat ecmp` |
| `-tm <file.cm>` | Path to the traffic/connection matrix file | `-tm vgg16_3jobs_16n_skew42.cm` |
| `-inc_mode <mode>` | Selects the INC protocol: `switchml` (static) or `atp` (dynamic + bypass) | `-inc_mode atp` |
| `-sram_slots <K>` | Total SRAM aggregation slots per switch (`32`, `64`, `128`, `256`) | `-sram_slots 128` |
| `-end <us>` | Maximum simulation duration in microseconds | `-end 1000000` |

---

### 1. Single-Tenant Baseline Test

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

### 3. Parametric VGG16 Multi-Tenant Benchmarks (SwitchML vs. ATP)

Models three concurrent distributed training jobs running **VGG16** ($\approx 138.35\text{M}$ parameters, **$553,430,000\text{ bytes}$ / $553.43\text{ MB}$** gradient tensor per worker, `135,446` packets per flow) on a 16-node Fat-Tree ($k=4$, $100\text{ Gbps}$ links, $4150\text{ B}$ MTU, $\text{min RTO} = 100.656\ \mu\text{s}$):
- **Job `#1`:** 6 workers (nodes `0..5`, straggler on node `5` / `flowId 6`)
- **Job `#2`:** 5 workers (nodes `6..10`, straggler on node `10` / `flowId 11`)
- **Job `#3`:** 5 workers (nodes `11..15`, straggler on node `15` / `flowId 16`)

#### Experimental Methodology: Power-of-Two SRAM & Normalized Packet Skew

To systematically evaluate how static and dynamic SRAM allocation respond to straggler delays, the benchmark matrix pairs **power-of-two SRAM capacities** ($S \in \{32, 64, 128, 256\}$ slots per switch) with **skew loads normalized to switch capacity**: **$0.5\times$** (half the slots), **$1.0\times$** (equal to the slots), and **$2.0\times$** (double the slots).

Because `uet-htsim` uses a **`4150 B` UEC MTU** where each packet occupies $1$ SRAM slot, serializing one packet at $100\text{ Gbps}$ takes $t_{\text{pkt}} = \frac{4150 \times 8}{100 \times 10^9} = 0.332\ \mu\text{s}$ ($\approx 3.01\text{ packets/}\mu\text{s}$ per job). Consequently, target packet counts $N_{\text{pkt}} \in \{0.5S, 1.0S, 2.0S\}$ map to **6 discrete straggler start delays** ($\Delta t_{\text{skew}} = \text{round}(N_{\text{pkt}} \times 0.332\ \mu\text{s})$):

| Switch SRAM ($S$) | `0.5x` Load (Half Slots) | `1.0x` Load (Equal Slots) | `2.0x` Load (Double Slots) |
| :---: | :---: | :---: | :---: |
| **`32` slots** | $16\text{ pkts} \rightarrow \mathbf{5\ \mu\text{s}}$ | $32\text{ pkts} \rightarrow \mathbf{11\ \mu\text{s}}$ | $64\text{ pkts} \rightarrow \mathbf{21\ \mu\text{s}}$ |
| **`64` slots** | $32\text{ pkts} \rightarrow \mathbf{11\ \mu\text{s}}$ | $64\text{ pkts} \rightarrow \mathbf{21\ \mu\text{s}}$ | $128\text{ pkts} \rightarrow \mathbf{42\ \mu\text{s}}$ |
| **`128` slots** | $64\text{ pkts} \rightarrow \mathbf{21\ \mu\text{s}}$ | $128\text{ pkts} \rightarrow \mathbf{42\ \mu\text{s}}$ | $256\text{ pkts} \rightarrow \mathbf{85\ \mu\text{s}}$ |
| **`256` slots** | $128\text{ pkts} \rightarrow \mathbf{42\ \mu\text{s}}$ | $256\text{ pkts} \rightarrow \mathbf{85\ \mu\text{s}}$ | $512\text{ pkts} \rightarrow \mathbf{170\ \mu\text{s}}$ |

#### Step A: Generate the Base & Skewed Traffic Matrices (`.cm`)

First generate the synchronous matrix (`start 0`), create the $30\ \mu\text{s}$ template (`vgg16_3jobs_16n_skew.cm`), and derive all six normalized skew matrices (`5`, `11`, `21`, `42`, `85`, and `170 us`):

```bash
python3 connection_matrices/gen_vgg16_3jobs.py vgg16_3jobs_16n.cm 16

cp vgg16_3jobs_16n.cm vgg16_3jobs_16n_skew.cm
sed -i 's/^5->#1 id 6 start 0/5->#1 id 6 start 30/' vgg16_3jobs_16n_skew.cm
sed -i 's/^10->#2 id 11 start 0/10->#2 id 11 start 30/' vgg16_3jobs_16n_skew.cm
sed -i 's/^15->#3 id 16 start 0/15->#3 id 16 start 30/' vgg16_3jobs_16n_skew.cm

for SKEW in 5 11 21 42 85 170; do
  sed "s/start 30/start ${SKEW}/g" vgg16_3jobs_16n_skew.cm > "vgg16_3jobs_16n_skew${SKEW}.cm"
done
```

Verify that only the three straggler flows (`id 6`, `id 11`, `id 16`) have non-zero start times:

```bash
grep "start " vgg16_3jobs_16n_skew*.cm | grep -v "start 0"
```

#### Step B: Run Individual Pairwise Comparisons

Examples for `64` SRAM slots across the three normalized skew regimes:

```bash
# 1. 0.5x Skew (32 pkts -> 11 us)
./htsim_inc_uec -nodes 16 -strat ecmp -tm vgg16_3jobs_16n_skew11.cm -inc_mode switchml -sram_slots 64 -end 1000000
./htsim_inc_uec -nodes 16 -strat ecmp -tm vgg16_3jobs_16n_skew11.cm -inc_mode atp -sram_slots 64 -end 1000000

# 2. 1.0x Skew (64 pkts -> 21 us)
./htsim_inc_uec -nodes 16 -strat ecmp -tm vgg16_3jobs_16n_skew21.cm -inc_mode switchml -sram_slots 64 -end 1000000
./htsim_inc_uec -nodes 16 -strat ecmp -tm vgg16_3jobs_16n_skew21.cm -inc_mode atp -sram_slots 64 -end 1000000

# 3. 2.0x Skew (128 pkts -> 42 us)
./htsim_inc_uec -nodes 16 -strat ecmp -tm vgg16_3jobs_16n_skew42.cm -inc_mode switchml -sram_slots 64 -end 1000000
./htsim_inc_uec -nodes 16 -strat ecmp -tm vgg16_3jobs_16n_skew42.cm -inc_mode atp -sram_slots 64 -end 1000000
```

#### Step C: Run the Full 24-Run Matrix (`run_pow2.sh`) & Parse Results

Create and execute `run_pow2.sh` to run all `24` configurations (`4` SRAM sizes $\times$ `3` skew ratios $\times$ `2` protocols) and store logs in `results_pow2/`:

```bash
cat << 'EOF' > run_pow2.sh
#!/bin/bash
mkdir -p results_pow2

run_pair() {
  local SLOTS=$1
  local RATIO=$2
  local SKEW=$3
  for MODE in switchml atp; do
    echo "Running: mode=$MODE slots=$SLOTS ratio=$RATIO skew=${SKEW}us"
    ./htsim_inc_uec -nodes 16 -strat ecmp -tm "vgg16_3jobs_16n_skew${SKEW}.cm" \
      -inc_mode "$MODE" -sram_slots "$SLOTS" -end 1000000 \
      > "results_pow2/${MODE}_${SLOTS}slots_${RATIO}_skew${SKEW}.log"
  done
}

# 32 slots -> 16, 32, 64 pkts (5, 11, 21 us)
run_pair 32 "0.5x" 5
run_pair 32 "1.0x" 11
run_pair 32 "2.0x" 21

# 64 slots -> 32, 64, 128 pkts (11, 21, 42 us)
run_pair 64 "0.5x" 11
run_pair 64 "1.0x" 21
run_pair 64 "2.0x" 42

# 128 slots -> 64, 128, 256 pkts (21, 42, 85 us)
run_pair 128 "0.5x" 21
run_pair 128 "1.0x" 42
run_pair 128 "2.0x" 85

# 256 slots -> 128, 256, 512 pkts (42, 85, 170 us)
run_pair 256 "0.5x" 42
run_pair 256 "1.0x" 85
run_pair 256 "2.0x" 170
EOF

bash run_pow2.sh
```

Extract a consolidated summary table (completed flows, `MaxJCT`, `Rtx`, `SRAM Static Drops`, and `ATP Bypassed Packets`) across all 24 log files:

```bash
for SLOTS in 32 64 128 256; do
  for RATIO in 0.5x 1.0x 2.0x; do
    for MODE in switchml atp; do
      f=$(ls results_pow2/${MODE}_${SLOTS}slots_${RATIO}_skew*.log)
      done_cnt=$(grep -c "finished at" "$f")
      max_jct=$(grep "finished at" "$f" | awk '{print $9}' | sort -n | tail -1)
      rtx=$(grep "New:" "$f" | awk '{print $4}')
      inc=$(grep "INC Mode:" "$f")
      printf "%-38s | Flows: %2s/16 | MaxJCT: %-10s | Rtx: %-6s | %s\n" \
        "$(basename "$f")" "$done_cnt" "${max_jct:-STALL}" "$rtx" "$inc"
    done
  done
  echo "----------------------------------------------------------------------------------------------------------------------------------"
done
```

---

### Understanding Simulation Output

At the end of each run, `htsim_inc_uec` prints per-flow completion times and global transport/switch counters:

```text
Flow Uec_0_-1 flowId 1 UecIncSrc 0 finished at 403900 total messages 1 total packets 135446 RTS 0 total bytes 553432356 in_flight now 0 ...
.Done
New: 2167136 Rtx: 0 RTS: 0 Bounced: 0 ACKs: 2167136 NACKs: 0 Pulls: 0 sleek_pkts: 0
INC Mode: ATP | SRAM total slots: 64 | SRAM Static Drops: 0 | ATP Bypassed Packets: 0
```

- `finished at <time>` (`in_flight now 0`): Job Completion Time (JCT) for that worker in **microseconds (`us`)**; the absence of `finished` lines indicates a job stall before `-end`.
- `New` / `Rtx` / `ACKs`: Total original packets transmitted, transport retransmissions, and completed All-Reduce block acknowledgments across the network.
- `INC Mode` / `SRAM total slots` / `SRAM Static Drops` / `ATP Bypassed Packets`: Active INC protocol mode, per-switch SRAM capacity, packets dropped due to static partition saturation/collisions (always `0` in `atp` mode), and packets forwarded unicast via *best-effort bypass* for host-side reduction.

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