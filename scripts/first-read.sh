#!/bin/zsh
# Times the first read of each private screenshot (tests/private-fixtures/*.png) in a fresh process, after the app's
# launch warm-up and IDLE seconds of not capturing (default 20): "before" reads straight away, "after" first warms the
# reader again in the background for DRAG seconds (default 0.6), as ⇧⌘E does while you drag. RUNS per case (default 3).
cd "$(dirname "$0")/../Packages/SpeedateCore" || exit 1
swift build -c release --product capturecheck >/dev/null 2>&1 || { echo "build failed"; exit 1; }
B=.build/release/capturecheck
IDLE=${IDLE:-20}; DRAG=${DRAG:-0.6}; RUNS=${RUNS:-3}
for f in ../../tests/private-fixtures/*.png; do
  name=${f:t:r}
  before=(); after=()
  for i in $(seq $RUNS); do
    before+=$(FIRSTREAD=1 FILE=$f IDLE=$IDLE $B | cut -d' ' -f1)
    after+=$(FIRSTREAD=1 FILE=$f IDLE=$IDLE DRAG=$DRAG $B | cut -d' ' -f1)
  done
  echo "$name · idle ${IDLE}s · first read without: ${(j: / :)before} ms · with warm-up on ⇧⌘E: ${(j: / :)after} ms"
done
