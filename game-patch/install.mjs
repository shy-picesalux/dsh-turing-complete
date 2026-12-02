import fs from 'node:fs'
import path from 'node:path'
import crypto from 'node:crypto'
import { fileURLToPath } from 'node:url'
const here=path.dirname(fileURLToPath(import.meta.url))
const game=process.argv[process.argv.indexOf('--game')+1]
if(!process.argv.includes('--game')||!game)throw Error('Usage: node install.mjs --game "game folder"')
const target=path.join(game,'Turing Complete.pck'),backup=target+'.orig'
if(!fs.existsSync(backup))fs.copyFileSync(target,backup,fs.constants.COPYFILE_EXCL)
const src=fs.readFileSync(backup)
if(src.subarray(0,4).toString()!=='GDPC'||src.readUInt32LE(4)!==1)throw Error('Expected Godot v1 pack')
let at=88;const entries=[]
for(let i=0;i<src.readUInt32LE(84);i++){const n=src.readUInt32LE(at);at+=4;const name=src.subarray(at,at+n).toString().replace(/\0.*$/s,'');at+=(n+3)&~3;const start=Number(src.readBigUInt64LE(at)),size=Number(src.readBigUInt64LE(at+8));at+=32;entries.push({name,payload:src.subarray(start,start+size)})}
const sceneEntry=entries.find(e=>e.name==='res://level scene.tscn')
if(!sceneEntry)throw Error('Unsupported game scene')
let scene=sceneEntry.payload.toString()
if(!scene.includes('[node name="TCBoot"')){
 const marker='[ext_resource path="res://components/Output 4.gd" type="Script" id=1]'
 const node='[node name="print_version" type="Node" parent="."]'
 if(!scene.includes(marker)||!scene.includes(node))throw Error('Unsupported scene layout')
 scene=scene.replace(marker,marker+'\n[ext_resource path="res://tc/tcboot.gd" type="Script" id=4096]').replace(node,'[node name="TCBoot" type="Node" parent="."]\nscript = ExtResource( 4096 )\n\n'+node).replace('load_steps=2038','load_steps=2039')
}
const replacements=new Map([['res://level scene.tscn',Buffer.from(scene)],...['tcboot.gd','tcbridge.gd'].map(n=>['res://tc/'+n,fs.readFileSync(path.join(here,'bridge',n))])])
for(const [name,payload]of replacements){const e=entries.find(e=>e.name===name);if(e)e.payload=payload;else entries.push({name,payload})}
let offset=(entries.reduce((n,e)=>n+4+((Buffer.byteLength(e.name)+4)&~3)+32,88)+15)&~15
for(const e of entries){e.start=offset;offset=(offset+e.payload.length+15)&~15}
const out=Buffer.alloc(offset);src.copy(out,0,0,88);out.writeUInt32LE(entries.length,84);at=88
for(const e of entries){const len=(Buffer.byteLength(e.name)+4)&~3;out.writeUInt32LE(len,at);at+=4;out.write(e.name,at);at+=len;out.writeBigUInt64LE(BigInt(e.start),at);out.writeBigUInt64LE(BigInt(e.payload.length),at+8);crypto.createHash('md5').update(e.payload).digest().copy(out,at+16);at+=32;e.payload.copy(out,e.start)}
fs.writeFileSync(target+'.new',out);fs.renameSync(target+'.new',target)
console.log('Installed bridge. Original backup:',backup)
