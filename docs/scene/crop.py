"""Second half of server.py: crop, save as WebP, print the positions."""
import json,sys
from PIL import Image
src=sys.argv[1]; J=json.load(open(src+".json")); X0,X1,Y0,Y1=7,91,13,90
i=Image.open(src); W,H=i.size; c=i.crop((round(W*X0/100),round(H*Y0/100),round(W*X1/100),round(H*Y1/100)))
c.save("web/ui/img/server.webp",quality=86,alpha_quality=80,method=6); print(c.size)
fx=lambda x:round((x-X0)/(X1-X0)*100,2); fy=lambda y:round((y-Y0)/(Y1-Y0)*100,2)
print("size",c.size)
for k,q in J["lamps"].items(): print(f"  {k}: '"+" ".join(f"{fx(x)*12.10:.1f},{fy(y)*8.32:.1f}" for x,y in q)+"',")
for k in("nas","front","box","phone"): a=J[k]; print(k,[fx(a[0]),fy(a[1]),fx(a[2]),fy(a[3])])
