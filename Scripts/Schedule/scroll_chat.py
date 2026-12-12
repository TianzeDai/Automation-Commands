#!/usr/bin/env python3
import os, sys, json, time, datetime
import uia, chatlib

def run(wid, outdir, cutoff, x=1000, y=600, dy=450, max_scrolls=40, xmin=700, keep_going=None, scroll_fn=None):
    os.makedirs(outdir, exist_ok=True)
    cutoff = datetime.datetime.fromisoformat(cutoff) if isinstance(cutoff,str) else cutoff
    frames=[]
    prev=None
    for i in range(1,max_scrolls+1):
        p=os.path.join(outdir,f'f{i:02d}.png')
        if not uia.capture(wid,p):
            frames.append({'i':i,'error':'capture'}); break
        data=uia.ocr(p)
        with open(os.path.join(outdir,f'f{i:02d}.json'),'w') as f: json.dump(data,f,ensure_ascii=False,indent=2)
        pane=[l for l in data.get('lines',[]) if l['x']>xmin and l['x']<2000]
        times=[(chatlib.parse_time(l['text']),l) for l in pane]
        times=[(t,l) for t,l in times if t]
        mn=min((t for t,_ in times), default=None)
        h=uia.digest(p)
        open(os.path.join(outdir,f'f{i:02d}.txt'),'w').write('\n'.join(l['text'] for l in pane))
        frames.append({'i':i,'hash':h,'min_time':mn.isoformat() if mn else None,'times':[t.isoformat() for t,_ in times]})
        print(f'frame {i}: min={mn} times={[t.strftime("%m-%d %H:%M") for t,_ in times]}', flush=True)
        if keep_going is not None and not keep_going():
            print('PAUSED FOR USER', flush=True); break
        if mn and mn < cutoff:
            print('CUTOFF REACHED', flush=True); break
        if prev == h:
            print('NO CHANGE / TOP', flush=True); break
        prev=h
        if scroll_fn is not None:
            scroll_fn()
        else:
            uia.scroll(x,y,dy,1)
        time.sleep(0.7)
    with open(os.path.join(outdir,'summary.json'),'w') as f: json.dump(frames,f,ensure_ascii=False,indent=2)
    return frames

if __name__=='__main__':
    wid=int(sys.argv[1]); out=sys.argv[2]; cutoff=sys.argv[3]
    maxs=int(sys.argv[4]) if len(sys.argv)>4 else 40
    xmin=float(sys.argv[5]) if len(sys.argv)>5 else 700
    run(wid,out,cutoff,max_scrolls=maxs,xmin=xmin)
