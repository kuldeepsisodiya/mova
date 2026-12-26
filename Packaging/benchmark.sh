#!/bin/zsh
# Measures what Mova uses on a fake iPhone screen: benchmark.sh [path to Mova.app]
# Settings are passed as arguments, so your own aren't read or changed.
app="${1:-${0:A:h}/../build/mac/Build/Products/Release/Mova.app}"
for mode in still moving; do
  "$app/Contents/MacOS/Mova" -MovaBenchmark $mode -mac.source "" -mac.target en \
    -mac.keepOnTop NO -ApplePersistenceIgnoreState YES 2>/dev/null
done
