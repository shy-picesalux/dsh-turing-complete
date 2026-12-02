import { absolutePins, blockedCells, bounds } from './route.js'
const key = p => p.join(',')
const dirs = [[1,0],[0,1],[-1,0],[0,-1]]
export class NetRouter {
  constructor(components, margin=12) { this.components=components; this.blocked=blockedCells(components); this.box=bounds(components,margin); this.used=new Map() }
  reserve(path, net) { for(let i=0;i<path.length;i++) { const k=key(path[i]); let m=this.used.get(k); if(!m)this.used.set(k,m=new Map()); let a=m.get(net);if(!a)m.set(net,a=new Set()); if(i)a.add(path[i][0]===path[i-1][0]?1:0); if(i+1<path.length)a.add(path[i][0]===path[i+1][0]?1:0) } }
  route(from,to,net,exit=[1,0],entry=[1,0]) {
    const start=key(from),goal=key(to),heap=[],dist=new Map(),prev=new Map();
    const push=n=>{heap.push(n);let i=heap.length-1;while(i){let p=(i-1)>>1;if(heap[p].f<=n.f)break;heap[i]=heap[p];i=p}heap[i]=n}
    const pop=()=>{const r=heap[0],n=heap.pop();if(heap.length){let i=0;while(i*2+1<heap.length){let c=i*2+1;if(c+1<heap.length&&heap[c+1].f<heap[c].f)c++;if(heap[c].f>=n.f)break;heap[i]=heap[c];i=c}heap[i]=n}return r}
    const state=(x,y,d)=>x+','+y+','+d;
    const foreign=(p)=>[...(this.used.get(key(p))??new Map())].filter(([n])=>n!==net).flatMap(([,s])=>[...s]);
    const h=(x,y)=>Math.abs(x-to[0])+Math.abs(y-to[1]);
    const initial=state(...from,4);dist.set(initial,0);push({x:from[0],y:from[1],d:4,k:initial,g:0,f:h(...from)});
    let found;
    while(heap.length){let n=pop();if(n.g!==dist.get(n.k))continue;if(key([n.x,n.y])===goal){found=n.k;break}
      for(let d=0;d<4;d++){const [dx,dy]=dirs[d];if(n.d===4&&(dx!==exit[0]||dy!==exit[1]))continue;
        const x=n.x+dx,y=n.y+dy,p=[x,y],k=key(p),axis=dx?0:1;
        if(x<this.box.x0||x>this.box.x1||y<this.box.y0||y>this.box.y1)continue;
        if(this.blocked.has(k)&&k!==goal)continue;
        if(k===goal&&(dx!==entry[0]||dy!==entry[1]))continue;
        const fc=foreign([n.x,n.y]),fn=foreign(p);
        if(fc.length&&(n.d!==d||fc.includes(axis)))continue;
        if(fn.length&&fn.includes(axis))continue;
        const nk=state(x,y,d),ng=n.g+1+(n.d!==4&&n.d!==d?0.3:0);
        if(ng>=(dist.get(nk)??Infinity))continue;dist.set(nk,ng);prev.set(nk,n.k);push({x,y,d,k:nk,g:ng,f:ng+h(x,y)});
      }
    }
    if(!found)throw Error('No isolated route '+net+': '+from+' -> '+to);
    const path=[];for(let k=found;k;k=prev.get(k))path.push(k.split(',').slice(0,2).map(Number));path.reverse();this.reserve(path,net);return path;
  }
}
