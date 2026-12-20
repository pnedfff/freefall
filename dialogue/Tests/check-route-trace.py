"""Check the fictional switch never emits hidden local choice text to a chat."""
import ast,sys,re
from pathlib import Path
s=Path(sys.argv[1]).read_text()
a,b=map(int,re.search(r'ROUTE_LOCAL\s+(\d+)\s+(\d+)',s).groups())
assert b-a>=7
events=[]
for line in s.splitlines():
    if not line.startswith('DEMO '):continue
    event=line.split(' ',2)[1]
    ix=re.search(r'"line": "(\d+)"',line)
    if ix and a<=int(ix.group(1))<=b:
        assert event=='route'
        assert 'apple' not in line and 'qwen' not in line and 'demo-' not in line
        events.append(int(ix.group(1)))
assert events==list(range(a,b+1))
assert '继续说刚才的需求' in s and '没有接通不能发送' not in s
print("only routing metadata in",len(events),"private navigation turns; normal input resumed on cancel")
