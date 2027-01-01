// Run from MinisKit/. Host-only reference workload, not measured SwiftUI latency.
import {performance} from 'node:perf_hooks';
import assert from 'node:assert/strict';
const data=Array.from({length:360},(_,i)=>({id:i,updated:(i*117)%359,title:`研究笔记 ${i}`,messages:Array.from({length:45},(_,j)=>`记录 ${i}/${j} ${'Swift 和 Linux 会话测试 '.repeat(5)}${j===44 && i%3===0?'目录交换':''}`)}));
const matches=(q)=>data.filter(c=>c.title.toLowerCase().includes(q)||c.messages.some(m=>m.toLowerCase().includes(q))).sort((a,b)=>b.updated-a.updated).map(c=>c.id);
const words=['目','目录','目录交','目录交换'];
function stats(name,fn){const times=[];let value;for(let i=0;i<11;i++){const t=performance.now();value=fn();times.push(performance.now()-t)}times.sort((a,b)=>a-b);return {name,median_ms:+times[5].toFixed(2),p90_ms:+times[9].toFixed(2),value}}
const old=stats('4 input events, synchronous search each',()=>words.map(matches).at(-1));
const latest=stats('4 rapid input events, search final only (excluding debounce)',()=>matches(words.at(-1)));
assert.deepEqual(old.value,latest.value);
const stream=Array.from({length:1200},(_,i)=>i<700?201-i*0.15:96-(i-700)*.19);
let was=false,changes=0;for(const y of stream){const visible=y>80;if(visible!==was){changes++;was=visible}}
const result={engine:process.version,platform:process.platform+'-'+process.arch,conversations:data.length,messages:data.length*45,matches:latest.value.length,search:[old,latest].map(({value,...other})=>other),scroll_offset_updates:[stream.length,changes],full_decode_MiB:4032*3024*4/1048576,thumbnail_900_MiB:900*675*4/1048576,notes:'Node reference algorithm and ARGB pixel budgets only. Not iPhone measurements.'};
console.log(JSON.stringify(result,null,2));
