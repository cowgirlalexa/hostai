#!/usr/bin/env bash
install_benchmark() {
  local src="$HERE/bin/hostai-benchmark"
  [[ -f "$src" ]] || { warn 'Benchmark source missing'; return 1; }
  install -m 755 "$src" "$HOSTAI_BENCH"
  msg "Installed benchmark helper: $HOSTAI_BENCH"
  msg 'Backend labels do not switch inference engines. Switch via menu 3 first.'
}
