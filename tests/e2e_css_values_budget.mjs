/** How long the editor takes to judge one CSS value in the browser: at most
 * 2 ms, the refusal's words included.
 *
 * The library is built as the editor is (`nim js`, no release switch) and runs
 * in the same browser. Each value is judged many times and the quicker quarter counts,
 * so that a pause of a busy host does not decide; the load is printed beside
 * the result. Definitions are read on first use, so the first value of a
 * property costs more once per page; that is printed and not judged.
 */
import {spawnSync} from 'node:child_process';
import {chromium} from '../node_modules/playwright/index.mjs';
import assert from 'node:assert/strict';
import path from 'node:path';
import {loadavg} from 'node:os';
import {fileURLToPath} from 'node:url';
const repo=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..');
const budget=2;
const values=[['width','12px'],['width','12'],['color','#336699'],['color','rgb(from red r g b)'],
 ['color','banana'],['padding','1px 2px 3px 4px'],['width','calc(100% - 2 * 10px)'],
 ['background','url(a.png) center / cover no-repeat, red'],
 ['background-image','linear-gradient(45deg, red 0%, blue 100%)'],
 ['background-image','linear-gradient(banana)'],
 ['box-shadow','0 1px 2px rgba(0, 0, 0, .5), 0 4px 8px red'],
 ['font','italic 12px/1.5 Arial, serif'],['transform','translate(1px, 2px) rotate(3deg)'],
 ['animation','a 1s ease-in 2s infinite both'],['transition','opacity 1s ease, color 2s'],
 ['grid-template-columns','[a] repeat(2, minmax(0, 1fr)) 10px'],['width','var(--a, 1px)'],
 ['border','1px solid red'],['filter','blur(2px) brightness(1.5)'],['top','calc(anchor(top) + 1px)']];
const out=repo+'/build/css_values_budget.js';
const built=spawnSync('nim',['js','--hints:off','--warnings:off','--path:src','-o:'+out,'tests/helpers/css_values_budget.nim'],{cwd:repo,encoding:'utf8'});
assert.equal(built.status,0,built.stdout+built.stderr);
const head=spawnSync('git',['rev-parse','--short','HEAD'],{cwd:repo,encoding:'utf8'}).stdout.trim();
const dirty=spawnSync('git',['status','--porcelain','src/isonim/css'],{cwd:repo,encoding:'utf8'}).stdout.trim();
const env={...process.env};delete env.LD_LIBRARY_PATH;
const browser=await chromium.launch({headless:true,env,executablePath:process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE});
try{
 const page=await browser.newPage();
 await page.addScriptTag({path:out});
 const rows=await page.evaluate(values=>{
  const measure=(property,value)=>{
   const start=performance.now();
   for(let k=0;k<10;k++)judgeCssValue(property,value);
   return (performance.now()-start)/10;
  };
  // The first pass reads the definitions and lets the engine compile.
  const first=values.map(([property,value])=>{const start=performance.now();judgeCssValue(property,value);return performance.now()-start;});
  for(let k=0;k<20;k++)for(const [property,value] of values)measure(property,value);
  return values.map(([property,value],index)=>{
   const times=[];for(let k=0;k<21;k++)times.push(measure(property,value));
   times.sort((a,b)=>a-b);
   return {property,value,first:first[index],quick:times[5],median:times[10],refusal:judgeCssValue(property,value)};
  });
 },values);
 for(const row of rows)console.log(row.quick.toFixed(2).padStart(6)+' ms  median '+row.median.toFixed(2).padStart(5)+'  first '+row.first.toFixed(1).padStart(5)+'  '+row.property+': '+row.value+(row.refusal?'  (refused)':''));
 console.log('measured at '+(head||'an unknown commit')+(dirty?' with local changes':'')+', load '+loadavg()[0].toFixed(1));
 assert.equal(rows.filter(row=>row.refusal).length,3,'the wrong values, and only they, are refused');
 // On a host with more work than processors half of the measurements also hold
 // the wait for one, so the quicker quarter says what the check itself takes.
 for(const row of rows)assert(row.quick<=budget,row.property+': '+row.value+' took '+row.quick.toFixed(2)+' ms');
 console.log('CSS value budget passed: '+rows.length+' values');
}finally{await browser.close();}
