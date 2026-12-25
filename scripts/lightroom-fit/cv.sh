#!/bin/bash
# cv.sh "opts|reg|iters" ... : 4-fold scores, six runs at a time
cd "$(dirname "$0")"
for c in "$@"; do IFS='|' read -r o r i <<< "$c"; for f in 0 1 2 3; do echo "$o $r $i $f"; done; done | xargs -P 6 -L 1 sh -c 'REG=$1 ${PYTHON:-python3} fit1.py $0 $3 $2 2>/dev/null' > cv.log
${PYTHON:-python3} -c "
import re,collections,numpy as np
d=collections.defaultdict(list)
for l in open('cv.log'):
    m=re.match(r'(\S+) (\S+) \S+ (\d+) fold.*train mean ([\d.]+|nan).*test mean ([\d.]+|nan) median ([\d.]+|nan)',l)
    if m:d[m.group(1,2,3)].append([float(x) for x in m.group(4,5,6)])
for k,v in d.items():print('%-34s reg %-5s it %-4s n%d train %.2f  test mean %.2f  test median %.2f'%(*k,len(v),*np.mean(v,0)))"
