"""The picture of the overview: phone, server with a flat lid, backup disk on top of it. Needs Blender 4.0.
   blender -b -P docs/scene/server.py -- 1440 1080 300 /tmp/server.png     (about 20 minutes on two cores; also writes /tmp/server.png.json)
   python3 docs/scene/crop.py /tmp/server.png                               writes web/ui/img/server.webp, prints LAMPS and boxes for 10-scene.js"""
import bpy,sys,json,math
from mathutils import Vector
from bpy_extras.object_utils import world_to_camera_view as w2c
a=sys.argv[sys.argv.index("--")+1:]; RX,RY,SAMP=int(a[0]),int(a[1]),int(a[2]); OUT=a[3]
bpy.ops.wm.read_factory_settings(use_empty=True)
S=bpy.context.scene
def mat(name,col,metal,rough,brush=None,aniso=0):
    m=bpy.data.materials.new(name);m.use_nodes=True;n=m.node_tree.nodes;l=m.node_tree.links;b=n["Principled BSDF"]
    b.inputs["Base Color"].default_value=(*col,1);b.inputs["Metallic"].default_value=metal;b.inputs["Roughness"].default_value=rough
    if brush:
        tc=n.new("ShaderNodeTexCoord");mp=n.new("ShaderNodeMapping");nz=n.new("ShaderNodeTexNoise");mp.inputs["Scale"].default_value=brush
        nz.inputs["Scale"].default_value=6;nz.inputs["Detail"].default_value=6
        l.new(tc.outputs["Object"],mp.inputs[0]);l.new(mp.outputs[0],nz.inputs["Vector"])
        r=n.new("ShaderNodeMapRange");r.inputs[3].default_value=rough-.07;r.inputs[4].default_value=rough+.1;l.new(nz.outputs[0],r.inputs[0]);l.new(r.outputs[0],b.inputs["Roughness"])
        bp=n.new("ShaderNodeBump");bp.inputs["Strength"].default_value=.05;bp.inputs["Distance"].default_value=.01;l.new(nz.outputs[0],bp.inputs["Height"]);l.new(bp.outputs[0],b.inputs["Normal"])
    return m
STEEL=mat("steel",(.56,.57,.59),1,.33,(.35,30,30))
STEEL2=mat("steel2",(.50,.51,.53),1,.33,(.35,30,30))
TRAY=mat("tray",(.115,.12,.13),1,.42,(.5,30,30))
DARK=mat("dark",(.006,.006,.007),0,.5); SLOT=mat("slot",(.012,.013,.015),0,.35)
def box(x0,x1,y0,y1,z0,z1,m,bev=.012,seg=3):
    bpy.ops.mesh.primitive_cube_add(size=1,location=((x0+x1)/2,(y0+y1)/2,(z0+z1)/2));o=bpy.context.object
    o.scale=(x1-x0,y1-y0,z1-z0);bpy.ops.object.transform_apply(location=False,scale=True)
    if bev:
        b=o.modifiers.new("b","BEVEL");b.width=bev;b.segments=seg;b.limit_method="ANGLE"
        o.data.use_auto_smooth=True;o.modifiers.new("n","WEIGHTED_NORMAL")
        for p in o.data.polygons:p.use_smooth=True
    o.data.materials.append(m);return o
def cut(o,*c):
    k=box(*c,DARK,0);k.hide_render=True;k.display_type="WIRE";b=o.modifiers.new("c","BOOLEAN");b.object=k;b.solver="EXACT"
    o.modifiers.move(len(o.modifiers)-1,0)
LAMP={}
def quad(n,x0,x1,z0,z1,y):LAMP[n]=[Vector((x0,y,z1)),Vector((x1,y,z1)),Vector((x1,y,z0)),Vector((x0,y,z0))]
def tray(n,x0,x1,z0,z1,y):
    t=box(x0,x1,y,y+.12,z0,z1,TRAY,.012);h=z1-z0;m=(z0+z1)/2;w=x1-x0
    cut(t,x0+.09,x0+.20,y-.1,y+.08,m-h*.30,m+h*.30)
    cx=(x0+x1)/2-.03
    for i in range(9):
        x=cx-.30+i*.075;box(x-.013,x+.013,y-.002,y+.02,m-h*.27,m+h*.27,DARK,0)
    box(x1-.155,x1-.115,y-.002,y+.02,m-h*.30,m+h*.30,SLOT,0);quad(n,x1-.155,x1-.115,m-h*.30,m+h*.30,y-.003)
# ---- server: a plain block with a flat lid
W,D,H=3.4,3.3,1.78;F=-D/2;z=.07
b=box(-W/2,W/2,F,D/2,z,z+H,STEEL,.035,4)
cut(b,-W/2+.13,W/2-.13,F-.2,F+.10,z+.13,z+H-.12)
box(-W/2+.13,W/2-.13,F+.09,F+.11,z+.13,z+H-.12,DARK,0)
tx=W/2-.17;tw=(2*tx-.05)/2;top=z+H-.30;bh=(top-(z+.17)-.05)/2
for r in(0,1):
    for c in(0,1):
        x0=-tx+c*(tw+.05);z1=top-r*(bh+.05);tray(f"bay{r*2+c+1}",x0,x0+tw,z1-bh,z1,F+.03)
box(-tx,tx,F+.05,F+.09,z+H-.235,z+H-.185,SLOT,.004);quad("nas",-tx,tx,z+H-.232,z+H-.188,F+.049)
for sx in(-1,1):
    for sy in(-1,1):box(sx*1.4-.12,sx*1.4+.12,sy*1.35-.12,sy*1.35+.12,0,z+.01,DARK,.01)
# ---- backup disk on the lid
bw,bd,bhh=2.1,2.5,.66;bz=z+H+.045;bf=F+.22;bx=0
k=box(bx-bw/2,bx+bw/2,bf,bf+bd,bz,bz+bhh,STEEL2,.03,4)
cut(k,bx-bw/2+.09,bx+bw/2-.09,bf-.2,bf+.09,bz+.08,bz+bhh-.07)
box(bx-bw/2+.09,bx+bw/2-.09,bf+.08,bf+.10,bz+.08,bz+bhh-.07,DARK,0)
tray("copy",bx-bw/2+.12,bx+bw/2-.12,bz+.105,bz+bhh-.175,bf+.03)
box(bx-bw/2+.12,bx+bw/2-.12,bf+.045,bf+.08,bz+bhh-.135,bz+bhh-.095,SLOT,.004);quad("box",bx-bw/2+.12,bx+bw/2-.12,bz+bhh-.133,bz+bhh-.097,bf+.044)
for sx in(-1,1):
    for sy in(0,1):box(bx+sx*.85-.08,bx+sx*.85+.08,bf+.15+sy*2.05,bf+.3+sy*2.05,bz-.05,bz+.01,DARK,.005)
# ---- phone on its stand, left of the server
px,py=-2.45,F-.05;pw,ph=.78,1.62
E0=bpy.data.objects.new("ph",None);S.collection.objects.link(E0);E0.location=(px,py,.14);E0.rotation_euler=(math.radians(-11),0,math.radians(9))
P=box(-pw/2,pw/2,-.035,.035,0,ph,STEEL2,.03,4);P.parent=E0
sm=bpy.data.materials.new("scr");sm.use_nodes=True;n=sm.node_tree.nodes;t=n.new("ShaderNodeTexImage");t.image=bpy.data.images.load(__import__("os").path.join(__import__("os").path.dirname(__import__("os").path.abspath(__file__)),"screen.png"));t.interpolation="Cubic"
bs=n["Principled BSDF"];bs.inputs["Base Color"].default_value=(0,0,0,1);bs.inputs["Roughness"].default_value=.12;sm.node_tree.links.new(t.outputs[0],bs.inputs["Emission Color"]);bs.inputs["Emission Strength"].default_value=.8
me=bpy.data.meshes.new("s");e=.022;x=pw/2-e;me.from_pydata([(-x,-.0365,e),(x,-.0365,e),(x,-.0365,ph-e),(-x,-.0365,ph-e)],[],[(0,1,2,3)]);u=me.uv_layers.new()
for i,c in enumerate([(0,0),(1,0),(1,1),(0,1)]):u.data[i].uv=c
so=bpy.data.objects.new("s",me);S.collection.objects.link(so);me.materials.append(sm);so.parent=E0
E1=bpy.data.objects.new("st",None);S.collection.objects.link(E1);E1.location=(px,py,0);E1.rotation_euler=(0,0,math.radians(9))
box(-.5,.5,-.28,.5,0,.15,STEEL,.02).parent=E1
# ---- floor that only takes the shadow
bpy.ops.mesh.primitive_plane_add(size=60);g=bpy.context.object;g.is_shadow_catcher=True
# ---- light
def area(loc,to,sx,sy,p,c=(1,1,1)):
    L=bpy.data.lights.new("a","AREA");L.shape="RECTANGLE";L.size=sx;L.size_y=sy;L.energy=p;L.color=c;o=bpy.data.objects.new("a",L);S.collection.objects.link(o);o.location=loc;o.rotation_euler=(Vector(to)-Vector(loc)).to_track_quat("-Z","Y").to_euler();return o
area((-1.0,2.2,6.5),(0,.4,1.6),4.5,2.6,520)
area((-6,-4,4.5),(-.5,-1,1),2.5,2.5,170)
area((6.5,-3.5,2.2),(1.7,-.6,.9),1,2.4,70,(.93,.96,1))
area((0,-9,2.6),(0,0,1),6,.6,55)
wd=bpy.data.worlds.new("w");S.world=wd;wd.use_nodes=True;wd.node_tree.nodes["Background"].inputs[0].default_value=(.05,.055,.065,1)
# ---- camera
C=bpy.data.cameras.new("c");co=bpy.data.objects.new("c",C);S.collection.objects.link(co);S.camera=co
C.lens=85;tgt=Vector((-.52,-.35,1.13));az=math.radians(24);el=math.radians(19);d=17.5
co.location=tgt+d*Vector((math.sin(az)*math.cos(el),-math.cos(az)*math.cos(el),math.sin(el)));co.rotation_euler=(tgt-co.location).to_track_quat("-Z","Y").to_euler()
S.render.engine="CYCLES";S.cycles.samples=SAMP;S.cycles.use_denoising=False;S.cycles.device="CPU";S.render.resolution_x=RX;S.render.resolution_y=RY
S.render.film_transparent=True;S.view_settings.view_transform="AgX";S.view_settings.look="AgX - Medium High Contrast";S.render.image_settings.color_mode="RGBA";S.render.filepath=OUT
bpy.context.view_layer.update()
pr=lambda v:(lambda q:[round(q.x*100,3),round((1-q.y)*100,3)])(w2c(S,co,v))
bb=lambda pts:(lambda q:[min(a[0]for a in q),min(a[1]for a in q),max(a[0]for a in q),max(a[1]for a in q)])([pr(p)for p in pts])
cor=lambda x0,x1,y0,y1,z0,z1:[Vector((x,y,zz))for x in(x0,x1)for y in(y0,y1)for zz in(z0,z1)]
json.dump({"lamps":{k:[pr(v)for v in q]for k,q in LAMP.items()},"nas":bb(cor(-W/2,W/2,F,D/2,0,z+H)),"front":bb(cor(-W/2,W/2,F,F,z,z+H)),"box":bb(cor(bx-bw/2,bx+bw/2,bf,bf+bd,bz,bz+bhh)),
 "phone":bb([E0.matrix_world@v for v in cor(-pw/2,pw/2,-.04,.04,0,ph)]+cor(px-.5,px+.5,py-.28,py+.5,0,.15))},open(OUT+".json","w"),indent=1)
bpy.ops.render.render(write_still=True)
