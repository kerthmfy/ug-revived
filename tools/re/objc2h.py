import re,sys
cls=None;out={};mode=None;meta=False
for line in open(sys.argv[1]):
    m=re.match(r'^[0-9a-f]+ 0x[0-9a-f]+ _OBJC_CLASS_\$_(\S+)',line)
    if m: cls=m.group(1);out.setdefault(cls,{'super':'','m':[],'cm':[],'iv':[]});meta=False;continue
    if cls is None: continue
    s=line.strip()
    if s.startswith('superclass') and not out[cls]['super']: out[cls]['super']=s.split('_$_')[-1] if '_$_' in s else s.split()[-1]
    if s.startswith('Meta Class'): meta=True
    if s.startswith('baseMethods'): mode='cm' if meta else 'm'
    elif s.startswith('ivars'): mode='iv'
    elif s.startswith('baseProtocols') or s.startswith('baseProperties'): mode=None
    if s.startswith('name ') and mode:
        n=s.split(None,2)[-1]
        if n and not n.startswith('0x'): out[cls][mode].append(n)
    if s.startswith('type ') and mode=='iv' and out[cls]['iv']:
        out[cls]['iv'][-1]+='  '+s.split(None,2)[-1]
for c,d in out.items():
    print(f"@interface {c} : {d['super']}")
    for i in d['iv']: print('  ivar',i)
    for x in d['cm']: print('  +',x)
    for x in d['m']: print('  -',x)
    print()
