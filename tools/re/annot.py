import re,sys,struct
binp,dis,objc=sys.argv[1:4]
B=open(binp,'rb').read()
def rd(a,n=4): return B[a-0x1000:a-0x1000+n]
def u32(a): return struct.unpack('<I',rd(a))[0]
def cstr(a):
    o=a-0x1000; e=B.index(b'\0',o); return B[o:e].decode('utf8','replace')
SEC={'selref':(0x22f91c,0x22f91c+0x3d60),'classref':(0x23367c,0x23367c+0x654),'cfstr':(0x2376c8,0x2376c8+0xe8c0),
     'cstr':(0x1da7ec,0x1da7ec+0x1c6ed),'meth':(0x1c180c,0x1c180c+0x18fdf),'ivar':(0x245f88,0x245f88+0x1fec),'superref':(0x233cd0,0x233cd0+0x438)}
# class addr -> name
cls={}; ivar={}
cur=None
for l in open(objc):
    m=re.match(r'^[0-9a-f]+ 0x([0-9a-f]+) _OBJC_CLASS_\$_(\S+)',l)
    if m: cls[int(m.group(1),16)]=m.group(2)
def resolve(a):
    for k,(s,e) in SEC.items():
        if s<=a<e:
            if k=='selref': return '@sel('+cstr(u32(a))+')'
            if k in('classref','superref'):
                p=u32(a); return '@class('+cls.get(p,hex(p))+')'
            if k=='cfstr':
                base=a-((a-s)%16); p=u32(base+8); n=u32(base+12)
                return '@"'+rd(p,n).decode('utf8','replace').replace('\n','\\n')[:200]+'"'
            if k in('cstr','meth'): return '"'+cstr(a)[:200]+'"'
            if k=='ivar': return '@ivaroff'
    return None
# imp -> method name
imps={};cur=None;meta=False;mode=False;name=None
for l in open(objc):
    m=re.match(r'^[0-9a-f]+ 0x[0-9a-f]+ _OBJC_CLASS_\$_(\S+)',l)
    if m: cur=m.group(1);meta=False;continue
    s=l.strip()
    if s.startswith('Meta Class'): meta=True
    if cur and s.startswith('name ') and len(s.split())>=3: name=s.split(None,2)[2]
    if cur and s.startswith('imp ') :
        try: imps[int(s.split()[1],16)&~1]=('+' if meta else '-')+'['+cur+' '+name+']'
        except: pass
regs={}
for l in open(dis):
    p=l.rstrip('\n').split('\t')
    if len(p)<4:
        print(l,end='');continue
    try: a=int(p[0],16)
    except: print(l,end='');continue
    if a in imps: print('\n=== '+imps[a]); regs={}
    op=p[2]; args=p[3]; note=''
    m=re.match(r'(r\d+|r1[0-2]|lr), #(0x[0-9a-f]+|\d+)',args)
    if op=='movw' and m: regs[m.group(1)]=int(m.group(2),0)
    elif op=='movt' and m and regs.get(m.group(1)) is not None: regs[m.group(1)]|=int(m.group(2),0)<<16
    elif op=='add' and re.match(r'(r\d+), pc$',args):
        r=args.split(',')[0]
        if regs.get(r) is not None:
            t=regs[r]+a+4; regs[r]=None; x=resolve(t)
            if x: note=x
    m2=re.match(r'(r\d+), \[pc, #(0x[0-9a-f]+|-?\d+)\]',args)
    if op.startswith('ldr') and m2:
        lit=((a+4)&~3)+int(m2.group(2),0)
        try:
            v=u32(lit); x=resolve(v); note=x or hex(v)
        except: pass
    print(l.rstrip('\n')+('\t; '+note if note else ''))
