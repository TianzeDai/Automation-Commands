#!/usr/bin/env python3
import re, datetime, json, os, sys, time
import uia

CN_NUM = {'零':0,'一':1,'二':2,'三':3,'四':4,'五':5,'六':6,'七':7,'八':8,'九':9,'十':10,'十一':11,'十二':12}

def apply_meridiem(h, mer):
    if mer in ('下午','晚上') and h < 12: return h+12
    if mer == '中午' and h < 11: return h+12
    if mer == '凌晨' and h == 12: return 0
    if mer == '上午' and h == 12: return 0
    return h

def parse_time(text, now=None):
    if now is None: now = datetime.datetime.now()
    s = text.strip().replace('：',':').replace(' ', '')
    # Slash full date + time
    m = re.search(r'(\d{4})/(\d{1,2})/(\d{1,2})(上午|下午|晚上|中午|凌晨)?(\d{1,2}):(\d{2})', s)
    if m:
        y,mo,d,mer,h,mi = m.groups(); h=apply_meridiem(int(h),mer)
        try: return datetime.datetime(int(y),int(mo),int(d),h,int(mi))
        except: return None
    # Slash month/day + time
    m = re.search(r'(?<!\d)(\d{1,2})/(\d{1,2})(上午|下午|晚上|中午|凌晨)?(\d{1,2}):(\d{2})', s)
    if m:
        mo,d,mer,h,mi = m.groups(); h=apply_meridiem(int(h),mer)
        try:
            dt=datetime.datetime(now.year,int(mo),int(d),h,int(mi))
            if dt>now+datetime.timedelta(days=1): dt=dt.replace(year=now.year-1)
            return dt
        except: return None
    # Full date + time
    m = re.search(r'(\d{4})年(\d{1,2})月(\d{1,2})日(上午|下午|晚上|中午|凌晨)?(\d{1,2}):(\d{2})', s)
    if m:
        y,mo,d,mer,h,mi = m.groups(); h=apply_meridiem(int(h),mer)
        try: return datetime.datetime(int(y),int(mo),int(d),h,int(mi))
        except: return None
    # month/day + optional time
    m = re.search(r'(\d{1,2})月(\d{1,2})日(上午|下午|晚上|中午|凌晨)?(?:(\d{1,2}):(\d{2}))?', s)
    if m:
        mo,d,mer,h,mi = m.groups()
        h = apply_meridiem(int(h),mer) if h else 0
        mi = int(mi) if mi else 0
        try:
            dt = datetime.datetime(now.year,int(mo),int(d),h,mi)
            if dt > now + datetime.timedelta(days=1): dt = dt.replace(year=now.year-1)
            return dt
        except: return None
    # yesterday/today/day before
    m = re.search(r'(今天|昨天|前天)(上午|下午|晚上|中午|凌晨)?(\d{1,2}):(\d{2})', s)
    if m:
        day,mer,h,mi = m.groups()
        off = {'今天':0,'昨天':1,'前天':2}[day]
        dt = (now - datetime.timedelta(days=off)).replace(hour=apply_meridiem(int(h),mer), minute=int(mi), second=0, microsecond=0)
        return dt
    # weekday + time
    m = re.search(r'(星期[一二三四五六日天]|周[一二三四五六日天])(上午|下午|晚上|中午|凌晨)?(\d{1,2}):(\d{2})', s)
    if m:
        wd,mer,h,mi = m.groups()
        names = {'一':0,'二':1,'三':2,'四':3,'五':4,'六':5,'日':6,'天':6}
        target = names[wd[-1]]
        delta = (now.weekday() - target) % 7
        dt = (now - datetime.timedelta(days=delta)).replace(hour=apply_meridiem(int(h),mer), minute=int(mi), second=0, microsecond=0)
        if dt > now: dt -= datetime.timedelta(days=7)
        return dt
    # meridiem + bare time
    m = re.search(r'(上午|下午|晚上|中午|凌晨)(\d{1,2}):(\d{2})', s)
    if m:
        mer,h,mi = m.groups()
        dt = now.replace(hour=apply_meridiem(int(h),mer), minute=int(mi), second=0, microsecond=0)
        if dt > now + datetime.timedelta(minutes=5): dt -= datetime.timedelta(days=1)
        return dt
    # bare time
    m = re.search(r'(?<!\d)(\d{1,2}):(\d{2})(?!\d)', s)
    if m:
        h,mi = int(m.group(1)), int(m.group(2))
        if h <= 23 and mi <= 59:
            dt = now.replace(hour=h, minute=mi, second=0, microsecond=0)
            if dt > now + datetime.timedelta(minutes=5): dt -= datetime.timedelta(days=1)
            return dt
    # slash date only
    m = re.search(r'(?<!\d)(\d{1,2})/(\d{1,2})(?!\d)', s)
    if m:
        try: return datetime.datetime(now.year,int(m.group(1)),int(m.group(2)),0,0)
        except: return None
    # date only
    m = re.search(r'(\d{4})年(\d{1,2})月(\d{1,2})日', s)
    if m:
        y,mo,d = map(int,m.groups())
        try: return datetime.datetime(y,mo,d,0,0)
        except: return None
    m = re.search(r'(\d{1,2})月(\d{1,2})日', s)
    if m:
        try: return datetime.datetime(now.year,int(m.group(1)),int(m.group(2)),0,0)
        except: return None
    return None

def dump_window(app, outdir, owner=None):
    os.makedirs(outdir, exist_ok=True)
    focus_msg = uia.focus(app)
    win = uia.mainwin(owner or app)
    if not win:
        return {'ok':False,'error':'no main window','focus':focus_msg,'windows':uia.windows(owner or app)}
    img = os.path.join(outdir,'window.png')
    if not uia.capture(win['id'], img):
        return {'ok':False,'error':'capture failed','win':win}
    data = uia.ocr(img)
    with open(os.path.join(outdir,'ocr.json'),'w') as f: json.dump(data,f,ensure_ascii=False,indent=2)
    with open(os.path.join(outdir,'ocr.txt'),'w') as f:
        for l in data.get('lines',[]):
            f.write(f"{l['text']}\t[{l['x']:.0f},{l['y']:.0f},{l['w']:.0f},{l['h']:.0f}]\n")
    return {'ok':True,'win':win,'image':img,'ocr':data,'focus':focus_msg}

if __name__ == '__main__':
    app=sys.argv[1]; out=sys.argv[2]
    owner=sys.argv[3] if len(sys.argv)>3 else None
    r=dump_window(app,out,owner)
    if r.get('ok'):
        print(json.dumps({k:r[k] for k in ('win','image','focus')},ensure_ascii=False))
        print(f"lines={len(r['ocr'].get('lines',[]))} size={r['ocr'].get('width')}x{r['ocr'].get('height')}")
        for l in r['ocr'].get('lines',[])[:40]:
            print(l['text'])
    else:
        print(json.dumps(r,ensure_ascii=False))
