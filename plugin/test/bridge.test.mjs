import {test} from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'
import {Bridge} from '../lib/bridge.js'
import {NetRouter} from '../lib/net-route.js'
import {blockedCells,pinDir} from '../lib/route.js'
import {runCli} from '../../examples/tccmd.mjs'
const pause=ms=>new Promise(r=>setTimeout(r,ms))
async function serve(handler,run){const dir=await fs.mkdtemp(path.join(os.tmpdir(),'tcbridge-test-'));let live=true;const worker=(async()=>{while(live){let req;try{req=JSON.parse(await fs.readFile(path.join(dir,'cmd.json'),'utf8'));await fs.unlink(path.join(dir,'cmd.json'))}catch{await pause(5);continue}await handler(req,async r=>{await fs.writeFile(path.join(dir,'res.json'),JSON.stringify(r))})}})();try{await run(new Bridge({dir,timeoutMs:2000}))}finally{live=false;await worker;await fs.rm(dir,{recursive:true,force:true})}}
test('stale replies are ignored; component IDs and 64-bit custom IDs survive the envelope',async()=>{let calls=0;await serve(async(req,reply)=>{calls++;assert.equal(typeof req.id,'string');assert.equal(req.ops[0].id,7);assert.equal(req.ops[0].custom_id,'7992833550340325510');await reply({ok:true,id:'stale',results:[{ok:true,id:999}]});await pause(50);await reply({ok:true,id:req.id,results:[{ok:true,id:7}]})},async b=>{assert.equal((await b.cmd('configure',{id:7,custom_id:'7992833550340325510'})).id,7)});assert.equal(calls,1)})
test('nested game and expression errors reject instead of reporting success',async()=>{await serve(async(req,reply)=>reply({ok:true,id:req.id,results:[{ok:false,error:'cannot place'}]}),async b=>{await assert.rejects(b.cmd('place'),/cannot place/);await assert.rejects(b.evalOne('bad'),/cannot place/)})})
test('simultaneous requests execute in order with unique request IDs',async()=>{const seen=[];await serve(async(req,reply)=>{seen.push(req.id);await pause(10);await reply({ok:true,id:req.id,results:[{ok:true,n:req.ops[0].n}]})},async b=>{const rs=await Promise.all([1,2,3].map(n=>b.cmd('status',{n})));assert.deepEqual(rs.map(r=>r.n),[1,2,3])});assert.equal(new Set(seen).size,3)})
test('routing avoids counter body and never shares a segment with a different net',()=>{const c={id:1,pos:[0,0],rot:0,area:[[0,-1],[0,0],[0,1],[-1,1]],in:[{pos:[-1,-1]},{pos:[-1,0]}],out:[{pos:[1,0]}]};assert.equal(blockedCells([c]).has('-1,1'),true);const r=new NetRouter([c],20);r.reserve([[4,-4],[4,-3],[4,-2],[4,-1],[4,0],[4,1],[4,2],[4,3],[4,4]],'other');const p=r.route([8,0],[-1,-1],'feedback',[-1,0],[1,0]);assert.ok(p.every(([x,y],i)=>i===p.length-1||!r.blocked.has(x+','+y)));for(let i=1;i<p.length;i++)assert.ok(!(p[i][0]===4&&p[i-1][0]===4));assert.deepEqual(pinDir({pos:[0,0],rot:0,area:[[0,-3],[0,-2]],in:[],out:[{pos:[1,-3]}]},[1,-3]),[1,0])})

// Keep tool execution real while replacing only the unavailable host SDK registration wrapper.
async function registeredTools(dir){
 const entry=new URL('../index.js',import.meta.url)
 const source=(await fs.readFile(entry,'utf8'))
  .replace("import { defineTool, ToolArgsError } from '@deepseek-ai/dsh-tools'",'const defineTool = tool => tool; class ToolArgsError extends Error {}')
  .replace(/from '(\.\/lib\/[^']+)'/g,(_,file)=>'from '+JSON.stringify(new URL(file,entry).href))
 const plugin=await import('data:text/javascript;base64,'+Buffer.from(source).toString('base64'))
 const registered=new Map();plugin.apply({tools:{register:tool=>registered.set(tool.name,tool)}},{bridgeDir:dir,timeoutMs:2000})
 return registered
}
test('tc_run executes all requested sandbox clocks even when the level is already complete',async()=>{
 let ticks=0
 await serve(async(req,reply)=>{const command=req.ops[0].cmd;if(command==='tick')ticks++;await reply({id:req.id,ok:true,results:[{ok:true,status:{level:'sandbox',tick:ticks-1,complete:true}}]})},async bridge=>{
  const registered=await registeredTools(bridge.dir)
  await registered.get('tc_run').execute({ticks:6,untilComplete:false})
  assert.equal(ticks,6)
 })
})
test('tc_run still stops at campaign completion when untilComplete is requested',async()=>{
 let ticks=0
 await serve(async(req,reply)=>{if(req.ops[0].cmd==='tick')ticks++;await reply({id:req.id,ok:true,results:[{ok:true,status:{level:'not_gate',tick:0,complete:true}}]})},async bridge=>{
  const registered=await registeredTools(bridge.dir)
  await registered.get('tc_run').execute({untilComplete:true,maxTicks:20})
  assert.equal(ticks,1)
 })
})

test('standalone Node client reads JSON arguments and preserves component and custom IDs',async()=>{
 await serve(async(req,reply)=>{
  assert.equal(req.ops[0].cmd,'configure');assert.equal(req.ops[0].id,7)
  assert.equal(req.ops[0].custom_id,'7992833550340325510')
  await reply({id:req.id,ok:true,results:[{ok:true,id:7}]})
 },async b=>{
  const file=path.join(b.dir,'args.json')
  await fs.writeFile(file,'\uFEFF'+JSON.stringify({id:7,custom_id:'7992833550340325510'}))
  let output=''
  await runCli(['configure','--args-file',file,'--bridge',b.dir],{write:text=>{output=text}})
  assert.deepEqual(JSON.parse(output),{ok:true,id:7})
 })
})
test('standalone Node client propagates game errors and validates arguments',async()=>{
 await serve(async(req,reply)=>reply({id:req.id,ok:true,results:[{ok:false,error:'unknown command'}]}),async b=>{
  await assert.rejects(runCli(['unknown','--bridge',b.dir]),/unknown command/)
  await assert.rejects(runCli(['eval','--bridge',b.dir]),/requires --expr/)
  await assert.rejects(runCli(['status','--invalid']),/incomplete option/)
 })
})
