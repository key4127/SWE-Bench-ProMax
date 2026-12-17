#!/bin/bash
set -u
WIPE="${1:-0}"
git config --global --add safe.directory '*' >/dev/null 2>&1
rm -rf /tmp/build_script.sh /tmp/evaluate.sh /tmp/clean.out /tmp/reset.out \
       /tmp/gitclean.log /tmp/warmup.log /tmp/warmup_before.txt /tmp/warmup_after.txt \
       /tmp/.warm_tmp_before /tmp/.warm_tmp_after
find /tmp -mindepth 1 -maxdepth 1 ! -name 'data-gym-cache' ! -name '.cleanup.sh' -exec rm -rf -- {} + 2>/dev/null || true
find /var/tmp -mindepth 1 -maxdepth 1 -exec rm -rf -- {} + 2>/dev/null || true
rm -f /eval.sh
mkdir -p /logs
if [ -d /testbed ]; then
  rm -rf /testbed/.pytest_cache /testbed/.mypy_cache /testbed/.ruff_cache
  find /testbed \( -name '__pycache__' -o -name 'surefire-reports' -o -name 'test-results' \) \
    -not -path '*/.git/*' -not -path '*/node_modules/*' -exec rm -rf -- {} + 2>/dev/null || true
  find /testbed -name '*.pyc' -type f -not -path '*/.git/*' -not -path '*/node_modules/*' -delete 2>/dev/null || true
  [ -f /testbed/Cargo.toml ] && [ -d /testbed/target ] && rm -rf /testbed/target
  [ -f /testbed/go.mod ] && [ -d /root/.cache/go-build ] && rm -rf /root/.cache/go-build
  if [ -d /testbed/build ]; then
    rm -rf /testbed/build/Testing
    find /testbed/build -type f \( -name '*.o' -o -name '*.a' -o -name '*.so' -o -name 'LastTest.log' -o -name '*.gcda' -o -name '*.gcno' \) -delete 2>/dev/null || true
  fi
fi
if [ "$WIPE" = "1" ] && [ -d /testbed ]; then
  cd /testbed
  find . \( -name node_modules -o -name .venv -o -name venv -o -name .git \
            -o -name site-packages -o -name vendor -o -name .pnpm-store \) -prune \
       -o -type d \( -name target -o -name build -o -name dist -o -name dist-electron \) -print 2>/dev/null \
    | sed 's|^\./||' | sort > /tmp/.cand
  while IFS= read -r d; do
    [ -d "$d" ] || continue
    if [ -n "$(git ls-files -- "$d" | head -1)" ]; then echo "KEEP_TRACKED $d"; continue; fi
    echo "WIPED $d"; rm -rf -- "$d"
  done < /tmp/.cand
  rm -f /tmp/.cand
fi
echo "CLEANUP_LOGS=$([ -d /logs ] && echo yes || echo no)"
echo "CLEANUP_TMP_INTERNAL_LEFT=$(ls /tmp/build_script.sh /tmp/evaluate.sh /tmp/clean.out /tmp/reset.out /tmp/gitclean.log /tmp/*_precreate_venv.log /tmp/*_venv_bootstrap.sh 2>/dev/null | wc -l)"
