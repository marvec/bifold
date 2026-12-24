#!/bin/bash
# rebuild + relaunch the separate test app (BifoldTest) with automation hooks; the real Bifold is left alone
# and the test app stays in the background without taking the focus
pkill -x BifoldTest; sleep 0.5
cd "$(dirname "$0")/.." && ./scripts/bundle.sh test 2>&1 | grep -E "error:|Built" | sort -u
open -g -n build/BifoldTest.app --args --automation; sleep ${1:-5}
