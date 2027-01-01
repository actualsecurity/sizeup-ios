#!/bin/zsh
# The app's map reads against the hub's own code on this machine, over invented data (HubMapProofTests.swift). Not part of
# the normal tests.  Tools/map-proof.sh <sizeup checkout> [its python]
set -e
repo=${1:?a sizeup checkout}
python=${2:-$repo/.venv/bin/python}
here=${0:A:h}
home=$(mktemp -d)
PYTHONDONTWRITEBYTECODE=1 $python $here/map-proof/hub.py $repo $home > $home/address 2> $home/hub.log &
hub=$!
trap 'kill $hub 2>/dev/null; rm -rf $home' EXIT
for _ in {1..300}; do
  [ -s $home/address ] && break
  kill -0 $hub 2>/dev/null || { cat $home/hub.log; exit 1; }
  sleep 0.2
done
SIZEUP_MAP_PROOF=$(head -1 $home/address) SIZEUP_MAP_PROOF_HOME=$home swift test --package-path $here/../SizeUpKit --filter HubMapProof ||
  { echo "--- the local server's log"; tail -40 $home/hub.log; exit 1; }
