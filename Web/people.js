// Pixel people and one small room, drawn into a 252 by 186 buffer.
// Terse on purpose: x, y, z are room units, u, v are positions across one face of a box.
const W=252,H=186,TW=18,TH=9,ZU=18;
const OX=117,OY=52;
const OUT_SPRITE=[27,24,48],OUT_FURN=[70,52,62];
const main=new Uint8ClampedArray(W*H*4);
let T=main;
const hex=c=>{c=c.replace('#','');return[0,2,4].map(i=>parseInt(c.slice(i,i+2),16))};
const shade=(c,f)=>{const v=hex(c).map(x=>Math.max(0,Math.min(255,Math.round(x*f))));return'#'+v.map(x=>x.toString(16).padStart(2,'0')).join('')};
const P=(x,y,z=0)=>[OX+(x-y)*TW,OY+(x+y)*TH-z*ZU];
let BB=[W,H,0,0];
function px(x,y,rgb,a=1){x=Math.round(x);y=Math.round(y);if(x<0||y<0||x>=W||y>=H)return;const i=(y*W+x)*4;
  if(T!==main){if(x<BB[0])BB[0]=x;if(y<BB[1])BB[1]=y;if(x>BB[2])BB[2]=x;if(y>BB[3])BB[3]=y}
  if(a>=1||T!==main){T[i]=rgb[0];T[i+1]=rgb[1];T[i+2]=rgb[2];T[i+3]=255;return}
  for(let k=0;k<3;k++)T[i+k]=T[i+k]*(1-a)+rgb[k]*a;T[i+3]=255}
function fill(pts,rgb,a=1){if(typeof rgb==='string')rgb=hex(rgb);let x0=1e9,x1=-1e9,y0=1e9,y1=-1e9,ar=0;
  pts.forEach(([x,y],i)=>{x0=Math.min(x0,x);x1=Math.max(x1,x);y0=Math.min(y0,y);y1=Math.max(y1,y);const[q,r]=pts[(i+1)%pts.length];ar+=x*r-q*y});
  if(Math.abs(ar)<1e-6)return;const s=Math.sign(ar);
  for(let y=Math.max(0,Math.floor(y0));y<=Math.min(H-1,Math.ceil(y1));y++)for(let x=Math.max(0,Math.floor(x0));x<=Math.min(W-1,Math.ceil(x1));x++){const cx=x+.5,cy=y+.5;let ok=true;
    for(let i=0;i<pts.length;i++){const[a1,b1]=pts[i],[a2,b2]=pts[(i+1)%pts.length];if(((a2-a1)*(cy-b1)-(b2-b1)*(cx-a1))*s<-1e-6){ok=false;break}}
    if(ok)px(x,y,rgb,a)}}
const F={y:.9,x:.78,top:1};
function box(b){const{x,y,z,w,d,h}=b;
  const ct=b.ct||b.c,cl=b.cl||shade(b.c,F.y),cr=b.cr||shade(b.c,F.x);
  fill([P(x,y+d,z+h),P(x+w,y+d,z+h),P(x+w,y+d,z),P(x,y+d,z)],cl);
  fill([P(x+w,y,z+h),P(x+w,y+d,z+h),P(x+w,y+d,z),P(x+w,y,z)],cr);
  fill([P(x,y,z+h),P(x+w,y,z+h),P(x+w,y+d,z+h),P(x,y+d,z+h)],ct);
  if(b.deco)b.deco(b)}
function fmap(b,face){const{x,y,z,w,d,h}=b;
  if(face==='y')return(u,v)=>P(x+u*w,y+d,z+h-v*h);
  if(face==='x')return(u,v)=>P(x+w,y+u*d,z+h-v*h);
  return(u,v)=>P(x+u*w,y+v*d,z+h)}
function fq(b,face,u1,u2,v1,v2,col,a=1){const m=fmap(b,face);fill([m(u1,v1),m(u2,v1),m(u2,v2),m(u1,v2)],col,a)}
function floorShadow(x,y,w,d,a=.12){fill([P(x,y),P(x+w,y),P(x+w,y+d),P(x,y+d)],[60,50,110],a)}
const layer=new Uint8ClampedArray(W*H*4);
function obj(fn,outline=OUT_FURN){BB=[W,H,-1,-1];T=layer;fn();T=main;if(BB[2]<0)return;
  const x0=Math.max(0,BB[0]-1),y0=Math.max(0,BB[1]-1),x1=Math.min(W-1,BB[2]+1),y1=Math.min(H-1,BB[3]+1);
  for(let y=y0;y<=y1;y++)for(let x=x0;x<=x1;x++){const i=(y*W+x)*4;if(layer[i+3])continue;
    if(outline&&((x>0&&layer[i-1])||(x<W-1&&layer[i+7])||(y>0&&layer[i-W*4+3])||(y<H-1&&layer[i+W*4+3]))){main[i]=outline[0];main[i+1]=outline[1];main[i+2]=outline[2];main[i+3]=255}}
  for(let y=y0;y<=y1;y++)for(let x=x0;x<=x1;x++){const i=(y*W+x)*4;if(layer[i+3]){main[i]=layer[i];main[i+1]=layer[i+1];main[i+2]=layer[i+2];main[i+3]=255;layer[i+3]=0}}}
const INK='#1B1830';
function makeSprite(o){
  const GW=20,GH=34,g=Array.from({length:GH},()=>Array(GW).fill(null));
  const HX=3,HY=5,BY=HY+13;
  const set=(c,r,col)=>{c+=HX;r+=HY;if(c>=0&&c<GW&&r>=0&&r<GH&&col)g[r][c]=col};
  const sk=o.skin,skS=shade(o.skin,.86),hr=o.hair,hrS=shade(o.hair,.78),sh=o.shirt,shS=shade(o.shirt,.82);
  const hairCol=c=>c>=11?hrS:hr;
  const ins=[3,1,0,0,0,0,0,0,0,0,1,2,3];
  const style=o.style||'short';
  if(style==='long'||style==='beret'&&o.long){for(let r=4;r<=17;r++){set(-1,r,hr);set(0,r,hr);set(13,r,hrS);set(14,r,hrS)}}
  const b=r=>r+13;
  for(let r=0;r<7;r++){const a=r===0?2:1,e=r===0?11:12;for(let c=a;c<=e;c++)set(c,b(r),c>=11?shS:sh)}
  set(6,b(0),sk);set(7,b(0),skS);
  if(o.collar)[5,8].forEach(c=>set(c,b(0),o.collar));
  if(o.arms==='up'){
    for(let r=-8;r<=1;r++){set(-2,b(r),sh);set(-1,b(r),sh);set(14,b(r),shS);set(15,b(r),shS)}
    [0,1].forEach(r=>{set(0,b(r),sh);set(13,b(r),shS)});
    for(let r=-10;r<=-9;r++){set(-2,b(r),sk);set(-1,b(r),sk);set(14,b(r),skS);set(15,b(r),skS)}
  }else if(o.arms==='wave'){
    for(let r=1;r<=6;r++){set(0,b(r),sh);set(13,b(r),shS)}set(0,b(7),sk);
    for(let r=-6;r<=1;r++){set(14,b(r),shS);set(15,b(r),shS)}set(13,b(1),shS);
    for(let r=-8;r<=-7;r++){set(14,b(r),skS);set(15,b(r),skS)}
  }else if(o.arms==='waveL'){
    for(let r=1;r<=6;r++){set(13,b(r),shS)}set(13,b(7),skS);
    for(let r=-6;r<=1;r++){set(-2,b(r),sh);set(-1,b(r),sh)}set(0,b(1),sh);
    for(let r=-8;r<=-7;r++){set(-2,b(r),sk);set(-1,b(r),sk)}
  }else{for(let r=1;r<=6;r++){set(0,b(r),sh);set(13,b(r),shS)}set(0,b(7),sk);set(13,b(7),skS)}
  if(o.seated&&!o.back){const pc=o.pants||'#3B3A6B',pS=shade(pc,.85);
    for(let r=7;r<=8;r++)for(let c=2;c<=11;c++)set(c,b(r),c>=10?pS:pc);
    const sh2=o.shortLegs?12:14;for(let r=9;r<=sh2;r++)[3,4,5,8,9,10].forEach(c=>set(c,b(r),c>=9?pS:pc));
    [2,3,4,5,8,9,10,11].forEach(c=>set(c,b(sh2+1),o.shoes||'#2A2540'))}
  if(!o.seated){for(let r=7;r<=9;r++){[3,4,5,8,9,10].forEach(c=>set(c,b(r),c>=9?shade(o.pants||'#3B3A6B',.85):(o.pants||'#3B3A6B')))}
    [2,3,4,5,8,9,10,11].forEach(c=>set(c,b(10),o.shoes||'#2A2540'))}
  for(let r=0;r<13;r++)for(let c=ins[r];c<=13-ins[r];c++)set(c,r,c>=12?skS:sk);
  if(o.back){for(let r=0;r<11;r++)for(let c=ins[r];c<=13-ins[r];c++)set(c,r,hairCol(c));
    for(let c=4;c<=9;c++)set(c,11,c>=9?skS:sk);return{g,GW,GH,headTop:HY-1}}
  const m=o.mood||'neutral',E=INK,WH='#FFFFFF',BL='#F6A5BC';
  if(m==='joy'){[[3,7],[4,6],[5,7],[8,7],[9,6],[10,7]].forEach(([c,r])=>set(c,r,E))}
  else if(o.blink){[3,4,5,8,9,10].forEach(c=>set(c,7,E))}
  else{const er=m==='down'?7:6;[[4,er],[4,er+1],[9,er],[9,er+1]].forEach(([c,r])=>set(c,r,E));if(m!=='down'){set(3,er+1,WH);set(8,er+1,WH)}}
  set(2,9,BL);set(11,9,BL);
  if(m==='mad'){[[2,5],[3,5],[5,6],[11,5],[10,5],[8,6]].forEach(([c,r])=>set(c,r,E));set(4,5,E);set(9,5,E);
    [5,6,7,8].forEach(c=>set(c,9,E));set(5,10,E);set(8,10,E);set(6,10,'#E0566F');set(7,10,'#E0566F')}
  else if(m==='joy'||m==='shout'){[5,6,7,8].forEach(c=>set(c,9,E));set(6,10,'#E0566F');set(7,10,'#E0566F');set(5,10,E);set(8,10,E)}
  else if(m==='surprise'){[6,7].forEach(c=>{set(c,9,E);set(c,11,E)});set(5,10,E);set(8,10,E);set(6,10,'#E0566F');set(7,10,'#E0566F')}
  else if(m==='smile'){set(5,9,E);set(6,10,E);set(7,10,E);set(8,9,E)}
  else{set(6,10,shade(sk,.7));set(7,10,shade(sk,.7))}
  if(o.glasses){const G=o.glasses;[[2,5],[3,5],[4,5],[5,5],[2,8],[3,8],[4,8],[5,8],[2,6],[2,7],[5,6],[5,7],[8,5],[9,5],[10,5],[11,5],[8,8],[9,8],[10,8],[11,8],[8,6],[8,7],[11,6],[11,7],[6,6],[7,6]].forEach(([c,r])=>set(c,r,G))}
  const top=()=>{for(let r=0;r<4;r++)for(let c=ins[r];c<=13-ins[r];c++)set(c,r,hairCol(c))};
  if(style==='short'||style==='long'||style==='bob'||style==='bun'||style==='cap'||style==='phones'){
    top();[0,1,2,6,7,11,12,13].forEach(c=>set(c,4,hairCol(c)));[0,1,12,13].forEach(c=>set(c,5,hairCol(c)));[0,13].forEach(c=>{set(c,6,hairCol(c));set(c,7,hairCol(c))});
    if(style==='long'||style==='bob'){const end=style==='long'?12:10;for(let r=4;r<=end;r++){set(0,r,hr);set(1,r,hr);set(12,r,hrS);set(13,r,hrS)}}
    if(style==='bun'){[[5,-3],[6,-3],[7,-3],[8,-3]].forEach(([c,r])=>set(c,r,hr));for(let c=4;c<=9;c++){set(c,-2,hairCol(c));set(c,-1,hairCol(c))}}
    if(style==='cap'){const C=o.hat||'#62E1FC',CS=shade(C,.82);for(let r=-1;r<=2;r++)for(let c=r<0?3:(r<1?1:0);c<=(r<0?10:(r<1?12:13));c++)set(c,r,c>=11?CS:C);
      for(let c=7;c<=16;c++)set(c,3,CS);set(6,0,WH)}
    if(style==='phones'){const C=o.hat||'#8B7CF6';for(let c=2;c<=11;c++)set(c,-1,'#3A3557');set(1,0,'#3A3557');set(12,0,'#3A3557');
      for(let r=5;r<=8;r++){set(-1,r,C);set(0,r,C);set(13,r,shade(C,.8));set(14,r,shade(C,.8))}}
  }else if(style==='curly'){
    for(let r=-1;r<5;r++)for(let c=-1;c<=14;c++){if(r===-1&&(c%2===0||c<1||c>12))continue;set(c,r,c>=11?hrS:hr)}
    for(let r=5;r<=9;r++){set(-1,r,hr);set(0,r,hr);set(13,r,hrS);set(14,r,hrS)}
    [3,4,5,8,9,10].forEach(c=>g[HY+4][HX+c]=sk);
  }else if(style==='beret'){
    for(let r=2;r<=8;r++){set(0,r,hr);set(1,r,hr);set(12,r,hrS);set(13,r,hrS)}for(let c=0;c<=13;c++)set(c,3,hairCol(c));[2,6,7,11].forEach(c=>set(c,4,hairCol(c)));
    const C=o.hat||'#FFFFFF',CS=shade(C,.88);
    const rows={'-4':[4,9],'-3':[1,12],'-2':[-1,14],'-1':[-1,15],'0':[-1,15],'1':[0,14],'2':[1,13]};
    for(const r in rows){const[a,e]=rows[r];for(let c=a;c<=e;c++)set(c,+r,(c>=11||+r>=1)?CS:C)}
    if(o.pin){set(9,-2,o.pin);set(10,-2,o.pin);set(9,-1,shade(o.pin,.8))}
  }
  return{g,GW,GH,headTop:HY-((style==='beret')?4:(style==='bun'?3:1))};
}
function drawSprite(spr,sx,sy,seated){const{g,GW,GH}=spr;const footRow=seated?5+13+7:5+13+10;
  const ox=Math.round(sx-GW/2),oy=Math.round(sy-footRow);
  obj(()=>{for(let r=0;r<GH;r++)for(let c=0;c<GW;c++)if(g[r][c])px(ox+c,oy+r,hex(g[r][c]))},OUT_SPRITE);
  return{headX:ox+GW/2,headY:oy+spr.headTop}}
const WOOD={top:'#E2A86C',l:'#C98A52',r:'#AE7143',line:'#B87B47'};
function plant(x,y,size=1,pot='#C98A52',z0=0){obj(()=>{box({x:x-.2*size,y:y-.2*size,z:z0,w:.4*size,d:.4*size,h:.38*size,c:pot});
  const L=[[0,0,.38,.36,'#58B04F'],[-.14,.08,.62,.28,'#86CF62'],[.12,-.1,.7,.26,'#58B04F'],[0,0,.95,.3,'#86CF62'],[-.06,.08,1.22,.22,'#58B04F']];
  L.slice(0,size>1?5:3).forEach(([dx,dy,z,s,c])=>box({x:x+dx*size-s*size/2,y:y+dy*size-s*size/2,z:z0+z*size,w:s*size,d:s*size,h:s*size,c}))})}
const tileHash=(i,j)=>{const x=Math.sin(i*12.9898+j*78.233)*43758.5453;return x-Math.floor(x)};
const PD=1.0,DZ=.76;
function desk(p){obj(()=>{box({x:p.x,y:p.y,z:0,w:p.w,d:PD,h:DZ,c:WOOD.top,ct:WOOD.top,cl:WOOD.l,cr:WOOD.r,deco:b=>{
  for(let u=.12;u<1;u+=.12)fq(b,'y',u-.004,u+.004,.12,1,WOOD.line);fq(b,'y',0,1,.1,.14,WOOD.line);fq(b,'x',0,1,.1,.14,WOOD.line);
  fq(b,'top',0,1,.48,.52,'#D39A5E')}})})}
function monitor(x,y){obj(()=>{box({x:x-.08,y:y-.02,z:DZ,w:.16,d:.12,h:.18,c:'#3A3640'});
  box({x:x-.36,y,z:DZ+.16,w:.72,d:.06,h:.48,c:'#2F3036'});box({x:x-.3,y:y+.18,z:DZ,w:.6,d:.18,h:.03,c:'#E8E6EE'})})}
function drawSpriteScaled(sp,sx,sy,s){const{g,GW,GH}=sp;const foot=5+13+10;const w=Math.round(GW*s),h=Math.round(GH*s);const ox=Math.round(sx-w/2),oy=Math.round(sy-foot*s);
  obj(()=>{for(let r=0;r<h;r++)for(let c=0;c<w;c++){const col=g[Math.floor(r/s)][Math.floor(c/s)];if(col)px(ox+c,oy+r,hex(col))}},OUT_SPRITE);
  return{headX:ox+w/2,headY:oy+Math.round(sp.headTop*s)}}
const sprCache=new Map();
const spr=o=>{const k=JSON.stringify(o);if(!sprCache.has(k))sprCache.set(k,makeSprite(o));return sprCache.get(k)};
const GLYPH={cloud:['....XXX....','.XX.XXXXX..','XXXXXXXXXXX','XXXXXXXXXXX','.XXXXXXXXX.'],note:['...XXX','...X.X','...X..','...X..','.XXX..','XXXX..','.XX...'],
  bang:['XX','XX','XX','XX','..','XX'],ask:['XXX','..X','.XX','...','.X.']};
function glyph(k,cx,cy,col){const g=GLYPH[k];const ox=Math.round(cx-g[0].length/2),oy=Math.round(cy-g.length/2);
  obj(()=>g.forEach((r,j)=>[...r].forEach((ch,i)=>{if(ch==='X')px(ox+i,oy+j,hex(col))})),OUT_SPRITE)}
const RX=7,RY=6,WALL=2.55;
export const LOOKS=[
  {style:'beret',hair:'#6B2E24',skin:'#F2C4A8',pin:'#4FA39A',long:true,hat:'#F4F1EA'},
  {style:'phones',hair:'#1E1E26',skin:'#F2C9A0',glasses:INK,hat:'#F4F1EA'},
  {style:'curly',hair:'#2B2730',skin:'#7A4A3A',glasses:INK},
  {style:'long',hair:'#1E1E26',skin:'#F2C9A0'},
  {style:'long',hair:'#E9C46A',skin:'#F6D2B8'},
  {style:'cap',hair:'#3B2A20',skin:'#C68B5E',hat:'#F4F1EA'},
  {style:'bob',hair:'#D9774E',skin:'#E0A878'},
  {style:'short',hair:'#3B2A20',skin:'#8D5A3B',glasses:INK}];
export const KIDS=[['bob','#3B2A20','#F2C9A0'],['short','#C9A063','#C68B5E'],['cap','#1E1E26','#F6D2B8'],['curly','#2B2730','#8D5A3B'],['bun','#A0522D','#FADBC8']];
export const SPOT={edit:[2.15,1.55],run:[4.75,1.45],read:[1.25,2.45],app:[1.25,4.7],wait:[5.2,5.45],idle:[6.3,3.55]};
const seat=k=>[2.55+(k%4)*.86,2.75+Math.floor(k/4)*.98];
export const drawnHelpers=crew=>Math.min(12,crew);
export const edgeColor=(r,t,still)=>r.wait&&(still||Math.floor(t*1.6)%2)?'#E4572E':r.color;
const cacheRoom={};
function shell(tool,sky){const key=tool+sky;if(cacheRoom[key]){main.set(cacheRoom[key]);return}
  main.fill(0);T=main;
  box({x:-.2,y:-.2,z:-.36,w:RX+.2,d:RY+.2,h:.36,c:tool});
  for(let i=0;i<RX;i++)for(let j=0;j<RY;j++){const h=tileHash(i*3+1,j*5+2);fill([P(i,j),P(i+1,j),P(i+1,j+1),P(i,j+1)],h>.72?'#C98F56':h>.36?'#D49C62':'#CE955B')}
  for(let j=0;j<RY;j+=.5)fill([P(0,j),P(RX,j),P(RX,j+.05),P(0,j+.05)],'#B27F49',.55);
  box({x:-.2,y:-.2,z:0,w:.2,d:RY+.2,h:WALL,c:'#EADBC5',ct:'#FBF3E6',cr:'#E6D5BC'});
  box({x:-.2,y:-.2,z:0,w:RX+.2,d:.2,h:WALL,c:'#F1E5D3',ct:'#FBF3E6',cl:'#F1E5D3'});
  const wy={x:0,y:-.2,z:0,w:RX,d:.2,h:WALL},wx={x:-.2,y:0,z:0,w:.2,d:RY,h:WALL};
  fq(wy,'y',0,1,.95,1,'#B98A5E');fq(wx,'x',0,1,.95,1,'#A97B52');
  const S={am:['#FBD9B8','#FDE9D3'],day:['#BFE3F5','#DDF2FB'],pm:['#F5C9A8','#FBE0C0']}[sky];
  fq(wy,'y',.15,.46,.12,.5,'#3A3640');fq(wy,'y',.165,.445,.145,.475,S[0]);fq(wy,'y',.165,.445,.36,.475,S[1]);
  [[.19,.3],[.25,.24],[.3,.33],[.37,.27]].forEach(([u,v],i)=>fq(wy,'y',u,u+.04,v,.475,['#A9BEDD','#C7B8E0','#A9D4C4','#B9C7E4'][i]));fq(wy,'y',.3,.31,.13,.49,'#3A3640');
  const R=(a,b,c,d,col)=>fill([P(a,b),P(c,b),P(c,d),P(a,d)],col);R(2.05,2.35,5.75,5.75,shade(tool,.82));R(2.2,2.5,5.6,5.6,mixHex(tool,'#FFFFFF',.55));R(2.4,2.7,5.4,5.4,mixHex(tool,'#FFFFFF',.68));
  obj(()=>{box({x:0,y:1.45,z:0,w:.5,d:1.95,h:1.85,c:'#B98A5E',deco:b=>{for(let r=0;r<4;r++){fq(b,'x',.05,.95,.06+r*.235,.255+r*.235,'#6E4A2C');for(let k=0;k<11;k++){const q=tileHash(r*7+k,k*3+r);if(q>.86)continue;fq(b,'x',.07+k*.08,.125+k*.08,.075+r*.235+q*.06,.25+r*.235,['#D9774E','#F4F1EA','#4F72C4','#E2B24A','#4FA39A','#8E6FC0'][Math.floor(q*7)%6])}}}})});
  obj(()=>box({x:0,y:4.1,z:0,w:.62,d:1.15,h:.8,c:'#C98A52',deco:b=>{fq(b,'x',.08,.47,.15,.85,'#B57A45');fq(b,'x',.53,.92,.15,.85,'#B57A45')}}));
  obj(()=>{box({x:.1,y:4.42,z:.8,w:.4,d:.5,h:.16,c:'#D9483B'});box({x:.14,y:4.34,z:.98,w:.14,d:.66,h:.12,c:'#B8372C'})});
  desk({x:1.2,y:.12,w:2.05,c:0});
  [4.2,5.15].forEach(x=>obj(()=>box({x,y:0,z:0,w:.86,d:.62,h:2.0,c:'#3A3F4E',deco:b=>{for(let r=0;r<6;r++)fq(b,'y',.1,.9,.07+r*.15,.17+r*.15,'#262A36')}})));
  plant(6.5,.45,.95);
  cacheRoom[key]=main.slice()}
function mixHex(a,b,k){const A=hex(a),B=hex(b);return'#'+[0,1,2].map(i=>Math.round(A[i]+(B[i]-A[i])*k).toString(16).padStart(2,'0')).join('')}
const walk={};
function agentAt(id,g,wall,still){let w=walk[id];if(!w||still){w=walk[id]={x:g[0],y:g[1],last:wall};}
  const dt=Math.min(.3,Math.max(0,wall-w.last));w.last=wall;const dx=g[0]-w.x,dy=g[1]-w.y,L=Math.hypot(dx,dy),st=2.9*dt;
  if(L<=st||L<.03){w.x=g[0];w.y=g[1];return{x:w.x,y:w.y,moving:false}}
  w.x+=dx/L*st;w.y+=dy/L*st;return{x:w.x,y:w.y,moving:true,back:dx+dy<0}}
function kid(k,x,y,tool){const o=KIDS[k%5],[sx,sy]=P(x,y);floorShadow(x-.24,y-.24,.48,.48,.18);
  drawSpriteScaled(spr({style:o[0],hair:o[1],skin:o[2],shirt:shade(tool,k%2?1.12:.9),hat:'#F4F1EA',mood:'smile'}),sx,sy-3,.62);}
export const ROOM_W=W,ROOM_H=H;
export const forgetRoom=id=>{delete walk[id]};
/// r: id, look, color, wait, idle, kind, spot, crew, minutes, sky. Returns how long it can keep, in milliseconds, or 0 if nothing moves.
export function drawRoom(ctx,r,t,still){
  const tool=r.color,{wait,idle,kind:goal}=r,angry=wait&&r.minutes>=15;
  shell(edgeColor(r,t,still),r.sky);T=main;
  const a=agentAt(r.id,r.spot,t,still),here=!a.moving,tick=still?0:Math.floor(t*6),on=k=>here&&!wait&&!idle&&goal===k;
  [4.2,5.15].forEach((x,m)=>{const b={x,y:0,z:0,w:.86,d:.62,h:2.0};for(let i=0;i<6;i++)for(let k=0;k<5;k++){const q=tileHash(i*5+k+m*31+(on('run')?tick:0),i+k*3);fq(b,'y',.16+k*.14,.23+k*.14,.095+i*.15,.145+i*.15,idle?'#3A4054':on('run')?(q>.35?(q>.75?'#FFD36B':'#7CF0A9'):'#3A4054'):(q>.7?'#4C8C6B':'#3A4054'))}});
  monitor(2.2,.3);
  {const b={x:1.84,y:.3,z:DZ+.16,w:.72,d:.06,h:.48};fq(b,'y',.06,.94,.08,.9,on('edit')?'#16163A':idle?'#3E3D48':'#5A5F78');
    if(on('edit'))for(let i=0;i<4;i++){const w=.2+tileHash(tick+i,r.look)*.55;fq(b,'y',.14,.14+w,.16+i*.18,.27+i*.18,(tick+i)%3?'#DDF2FB':'#FFD36B')}}
  if(on('app')&&(still||Math.floor(t*3)%3))[0,1].forEach(i=>glyph('note',...((p)=>[p[0]+4+i*9,p[1]-8-i*7-(still?0:t*6%6)])(P(.4,4.6,1.2)),'#FFFFFF'));
  // everyone on the floor, back to front
  const L=[];for(let k=0;k<drawnHelpers(r.crew);k++){const[x,y]=seat(k);L.push([x+y,()=>kid(k,x,y,tool)])}
  L.push([9.2,()=>{obj(()=>{box({x:5.8,y:2.95,z:0,w:1.05,d:1.0,h:.34,c:'#4FA39A'});box({x:5.8,y:2.8,z:0,w:1.05,d:.32,h:.85,c:'#5DB5AB'})})}]);
  let head;L.push([a.x+a.y+(idle&&here?.3:0),()=>{const o={...LOOKS[r.look],shirt:tool},[sx,sy0]=P(a.x,a.y,idle&&here?.3:0);floorShadow(a.x-.34,a.y-.34,.68,.68,.2);
    let y=sy0,opt;if(a.moving){y-=tick%2?2:0;opt={...o,back:a.back,mood:'smile'}}
    else if(idle)opt={...o,mood:'neutral',blink:true,seated:true};
    else if(wait){y-=angry&&!still?Math.round(Math.abs(Math.sin(t*5))*4):0;opt={...o,mood:angry?'mad':'surprise',arms:still||Math.floor(t*2.4)%2?'wave':undefined,blink:!still&&(t%3.4)<.12}}
    else{y-=(goal==='edit'||goal==='run')&&tick%2?1:0;opt={...o,back:true}}
    head=drawSprite(spr(opt),sx,idle&&here?sy0+2:y,idle&&here)}]);
  L.sort((p,q)=>p[0]-q[0]).forEach(p=>p[1]());
  if(wait&&here)glyph('bang',head.headX+15,head.headY-3-(still?0:Math.floor(t*3)%2),'#E4572E');
  if(idle){ // lights out, one lamp left on
      const[lx,ly]=P(6.3,3.5,.6);for(let y=0;y<H;y++)for(let x=0;x<W;x++){const i=(y*W+x)*4;if(!main[i+3])continue;const d=Math.hypot(x-lx,(y-ly)*1.5),k=d<30?1:d<44?.74:.46;main[i]*=k*(k<.5?.86:1);main[i+1]*=k*(k<.5?.92:1);main[i+2]*=k<.5?k*1.3:k*.94}}
  ctx.putImageData(new ImageData(main,W,H),0,0);
  return still?0:a.moving?84:wait||(!idle&&goal!=='read')?166:0}
const people=new Map();
/// A loose person, `size` screen points to a pixel, standing at x with its feet on `foot`.
export function drawPerson(ctx,x,foot,size,look,scale=1){const key=JSON.stringify([look,size,scale]);let c=people.get(key);const s=spr(look),k=size*scale,rows=look.seated?25:28;
  if(!c){c=document.createElement('canvas');c.width=Math.ceil((s.GW+2)*k);c.height=Math.ceil((rows+3)*k);const g=c.getContext('2d'),o=Math.ceil(k);
    const at=(c,r)=>r>=0&&c>=0&&r<rows+1&&c<s.GW&&s.g[r][c],dot=(c,r,q)=>{g.fillStyle=q;g.fillRect(o+Math.floor(c*k),o+Math.floor(r*k),Math.ceil(k),Math.ceil(k))};
    for(let r=-1;r<=rows;r++)for(let c=-1;c<=s.GW;c++)if(!at(c,r)&&(at(c-1,r)||at(c+1,r)||at(c,r-1)||at(c,r+1)))dot(c,r,'#211C2B');
    for(let r=0;r<=rows;r++)for(let c=0;c<s.GW;c++){const q=at(c,r);if(q)dot(c,r,q)}
    if(people.size>300)people.clear();people.set(key,c)}
  const o=Math.ceil(k);ctx.drawImage(c,Math.round(x-s.GW*k/2)-o,Math.round(foot-rows*k)-o)}
/// A tiny word-picture, straight onto a canvas.
export function drawGlyph(ctx,name,x,y,size,color){ctx.fillStyle=color;GLYPH[name].forEach((r,j)=>[...r].forEach((c,i)=>{if(c==='X')ctx.fillRect(x+i*size,y+j*size,size,size)}))}
