// Orthographic STL proof. Run node render_biscuit.cjs after biscuit.py.
const fs=require('fs'), zlib=require('zlib'), path=require('path');
const root=path.join(__dirname,'biscuit');
const S=2,W=1560*S,H=1200*S,N=W*H;
const z=new Float32Array(N).fill(-9999), rgb=new Uint32Array(N), norm=new Float32Array(N);
const gold=0xe2a464, cocoa=0x694536, cream=0xffedc7;
function draw(name,cx,cy,scale,az,tilt,color,stack=false) {
  const buf=fs.readFileSync(path.join(root,'25x20x4',name+'.stl'));
  const flip=name=='lid'||name=='rst';
  const a=az*Math.PI/180,b=tilt*Math.PI/180;
  const ca=Math.cos(a), sa=Math.sin(a), cb=Math.cos(b),sb=Math.sin(b);
  const px=scale*S;
  function project(off,normal=false){
    let x=buf.readFloatLE(off),y=buf.readFloatLE(off+4),h=buf.readFloatLE(off+8);
    if(flip) {y=-y;h=-h;}
    if(name=='clothing_plate'&&stack){h=-h;y=-y+(normal?0:31);}
    if(!normal){
      x-=21.7;y-=15.5;
      h+=({lid:10.4,rst:10.75,tray:.2,clothing_plate:stack ? .2 : 0})[name];
      h-=stack?3.3:name=='clothing_plate'?2:8;
    }
    let X=x*ca+y*sa,Y=y*ca-x*sa;
    if(normal)return [X,Y*cb+h*sb,h*cb-Y*sb];
    return [cx*S+px*X, cy*S-px*(Y*cb+h*sb),px*(h*cb-Y*sb)];
  }
  for(let p=84;p<buf.length;p+=50){
    let [nx,ny,nz]=project(p,true);
    if(nz<.00001)continue;
    const [ax,ay,az]=project(p+12), [bx,by,bz]=project(p+24), [cx,cy,cz]=project(p+36);
    const ux=bx-ax,uy=by-ay,vx=cx-ax,vy=cy-ay,det=ux*vy-uy*vx;
    if(Math.abs(det)<1e-10)continue;
    const light=Math.max(0,-.50*nx+.64*ny+.58*nz);
    const bounce = color===cream ? .34 : .045;
    const value=.58+bounce+.54*light+.10*nz+.13*Math.pow(Math.max(0,-.36*nx+.41*ny+.84*nz),14);
    const x0=Math.max(0,Math.ceil(Math.min(ax,bx,cx))),x1=Math.min(W-1,Math.max(ax,bx,cx));
    const y0=Math.max(0,Math.ceil(Math.min(ay,by,cy))),y1=Math.min(H-1,Math.max(ay,by,cy));
    for(let y=y0;y<=y1;y++)for(let x=x0;x<=x1;x++){
      let u=((x-ax)*vy-(y-ay)*vx)/det,v=(ux*(y-ay)-uy*(x-ax))/det;
      if(u< -1e-6||v< -1e-6||u+v>1.000001)continue;
      const d=az+u*(bz-az)+v*(cz-az),i=y*W+x;
      if(z[i]<d){z[i]=d;rgb[i]=color;norm[i]=value;}
    }
  }
}
draw('lid',396,303,15.25,0,0,gold);
draw('rst',396,303,15.25,0,0,gold);
draw('clothing_plate',1164,303,15.25,0,0,cocoa);
for(let i=0;i<2;i++) for(let part of ['lid','tray','rst','clothing_plate']){
  draw(part,i?1150:410,866,13.5,i?-24:24,46,part=='tray'?cream:i?cocoa:gold,true);
}
const dirs=Array.from({length:12},(_,i)=>{
  const a=i*Math.PI/6;
  return [1.5,3.0,5,8,13,22,38].map(d=>[Math.round(d*Math.cos(a))+W*Math.round(d*Math.sin(a)),1/d,Math.exp(-d*.034)]);
});
const stride=W/S*3+1,raw=Buffer.alloc(stride*H/S);
const sat=x=>Math.max(0,Math.min(255,x+.5));
const shadow=Array.from({length:96},(_,i)=>{
  const t=i*2.4, r=23*Math.sqrt(-Math.log((i+.5)/96));
  return Math.round(-11+r*Math.cos(t))+Math.round(-24+r*Math.sin(t))*W;
});
for(let y=0;y<H;y+=2)for(let x=0;x<W;x+=2){
  let r=0,g=0,b=0;
  for(const k of [0,1,W,W+1]){
    const i=x+y*W+k,c=rgb[i];
    if(!c){
      let occ=0;
      for(const j of shadow)if(rgb[i+j])occ++;
      const f=(1-.168*occ/96)*(1-.022*y/H);
      r+=249*f;g+=246*f;b+=238*f;
      continue;
    }
    let ao=0,shade=0;
    for(let n=0;n<dirs.length;n++){
      let horizon=0;
      const line=dirs[n];
      for(let m=0;m<line.length;m++){
        const sample=line[m],slope=(z[i+sample[0]]-z[i]-.3)*sample[1];
        if(slope>0)horizon=Math.max(horizon,Math.min(1,slope)*sample[2]);
      }
      ao+=horizon;
      if(n>=7&&n<=9)shade+=horizon;
    }
    const gain=norm[i]*Math.max(.39,1-.052*ao-.109*shade)*(1+.014*(Math.random()-.5));
    r+=Math.min(255,(c>>16)*gain);g+=Math.min(255,((c>>8)&255)*gain);b+=Math.min(255,(c&255)*gain);
  }
  const j=y/2*stride+1+x/2*3;raw[j]=sat(r/4);raw[j+1]=sat(g/4);raw[j+2]=sat(b/4);
}
function int(n){const b=Buffer.alloc(4);b.writeUInt32BE(n);return b;}
function chunk(k,d){const data=Buffer.concat([Buffer.from(k),d]);return Buffer.concat([int(d.length),data,int(zlib.crc32(data))]);}
fs.writeFileSync(path.join(root,'preview.png'),Buffer.concat([Buffer.from('89504e470d0a1a0a','hex'),
 chunk('IHDR',Buffer.concat([int(W/2),int(H/2),Buffer.from([8,2,0,0,0])])),
 chunk('IDAT',zlib.deflateSync(raw)),chunk('IEND',Buffer.alloc(0))]));

