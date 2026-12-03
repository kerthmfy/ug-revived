import sys,re
t=open(sys.argv[1]).read().split('\n')
pat=re.compile(sys.argv[2]); full=len(sys.argv)>3
on=False
for l in t:
    if l.startswith('=== '):
        on=bool(pat.search(l))
        if on: print(l)
        continue
    if on and '; ' in l:
        n=l.split('; ',1)[1]
        if full or n.startswith('@"') or n.startswith('"') or re.match(r'@sel\((initWith|connectionWith|connectToHost|URLWith|requestWith|setHTTP|setValue|stringWithFormat|isEqual|objectForKey|valueForKey|attributeForName|elementsForName|nodesForXPath|writeData|readData|sendSocket|formatRequest|searchInData|parse|initWithData|objectFromJSON)',n):
            print('   ',n)
