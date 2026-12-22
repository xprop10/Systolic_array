#!/usr/bin/env bash
# copy a finished run for a post-route eco, the original stays untouched
#   orfs-macros/eco_copy.sh tpu_die tpu_die_eco
# the copy holds everything up to global route, plus eco_base: the routed layout before
# fillers and its extracted wires. orfs-macros/hold_eco.tcl starts from eco_base
set -euo pipefail

die() { echo "eco_copy: $*"; exit 1; }
at() { echo "$work/$1/asap7/$design/$2"; }

check_runs() {
  for f in 5_2_route.odb 5_2_route.sdc 6_final.spef; do
    [[ -f $src/$f ]] || die "no $src/$f"
  done
  for kind in results logs reports objects; do
    [[ ! -e $(at $kind "$to") ]] || die "$(at $kind "$to") exists"
  done
}

# the copy must keep its netlist: the shared one for today's rtl has to be the run's own
check_netlist() {
  key=$($pd -d "$design" -v "$to" print-SYNTH_KEY 2>/dev/null | sed -n 's/^SYNTH_KEY: //p')
  local mapped=$work/.netlists/$design/results/asap7/$design/$key/1_2_yosys.v
  cmp -s "$mapped" "$src/1_cached.v" || die "today's rtl does not map to $from's netlist"
}

copy_results() {
  mkdir -p "$dst"
  cp -p "$src"/[1-4]_* "$src"/5_1_* "$src"/{partition,clusters}.key "$src"/{power_pins.txt,route.guide,updated_clks.sdc} "$dst"/
  cp -p "$src/5_2_route.odb" "$dst/eco_base.odb"
  cp -p "$src/5_2_route.sdc" "$dst/eco_base.sdc"
  cp -p "$src/6_final.spef" "$dst/eco_base.spef"
}

# today's key at the old key's time, so make does not start again from synthesis
stamp_key() {
  local stamp
  stamp=$(mktemp)
  touch -r "$src/1_cached.key" "$stamp"
  echo "$key" > "$dst/1_cached.key"
  touch -r "$stamp" "$dst/1_cached.key"
  rm "$stamp"
}

copy_records() {
  mkdir -p "$(at logs "$to")" "$(at reports "$to")"
  cp -p "$(at logs "$from")"/[1-4]_* "$(at logs "$from")"/5_1_* "$(at logs "$to")"/
  cp -rp "$(at objects "$from")" "$(at objects "$to")"
  cp -p "$(at reports "$from")"/{[2-4]_*,5_global_route.rpt,congestion*,pd_run.json} "$(at reports "$to")"/
}

from=$1 to=$2 design=${3:-array_top}
cd "$(dirname "$0")/.."
pd=${PD:-../pd}/pd
work=build/pd
src=$(at results "$from") dst=$(at results "$to")

check_runs
check_netlist
copy_results
stamp_key
copy_records
echo "eco_copy: $dst"
