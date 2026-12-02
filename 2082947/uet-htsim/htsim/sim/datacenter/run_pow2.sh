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

run_pair 32 "0.5x" 5
run_pair 32 "1.0x" 11
run_pair 32 "2.0x" 21

run_pair 64 "0.5x" 11
run_pair 64 "1.0x" 21
run_pair 64 "2.0x" 42

run_pair 128 "0.5x" 21
run_pair 128 "1.0x" 42
run_pair 128 "2.0x" 85

run_pair 256 "0.5x" 42
run_pair 256 "1.0x" 85
run_pair 256 "2.0x" 170
