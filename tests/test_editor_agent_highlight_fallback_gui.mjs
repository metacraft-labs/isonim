/** The agent highlight in a document without the preview's bridge: the
 * control bridge draws a fixed overlay over the element (the outline the
 * agent's `select --highlight` shows, chrome over the element rather than a
 * style on it), follows the element every frame, hides it while the element
 * is out of the document, and stops and removes it when the highlight moves
 * on. The overlay's box comes from the nondet measure seam and its frame
 * loop from the nondet frame seam.
 *
 * Cases. (1) Highlighting an element of a same-origin frame that has no
 * `__isonimAgentHighlight` puts one overlay in that frame's document, at the
 * element's box, and marks the element. (2) Moving the element moves the
 * overlay on a later frame. (3) Removing the element hides the overlay.
 * (4) Highlighting another element of the editor's own document removes the
 * overlay and the first element's mark, and no frame loop is left running
 * (the overlay is not re-added).
 *
 * The frame is a plain srcdoc iframe added to the editor's page, which is
 * the document without the bridge the fallback is for. No other mocks: the
 * editor example's shorthand host (`tests/helpers/editor_shorthand_order_workspace.nim`),
 * which installs the real control bridge, served by a plain static server
 * started here; Chromium.
 */
import {createServer} from 'node:http';
import {mkdtempSync,readFileSync,copyFileSync,existsSync} from 'node:fs';
import {chromium} from '../node_modules/playwright/index.mjs';
import assert from 'node:assert/strict';
import path from 'node:path';
import {tmpdir} from 'node:os';
import {fileURLToPath} from 'node:url';
const repo=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..');
const bundle=repo+'/build/editor-shorthand/editor.js';
assert(existsSync(bundle),'build the host first: nim js -o:build/editor-shorthand/editor.js tests/helpers/editor_shorthand_order_workspace.nim');
const pub=mkdtempSync(path.join(process.env.ISONIM_POPUP_ARTIFACTS||tmpdir(),'agent-highlight-fallback-'));
copyFileSync(bundle,pub+'/editor.js');
for(const [from,to] of [['node_modules/fabric/dist/index.min.js','fabric.min.js'],['node_modules/paper/dist/paper-core.min.js','paper-core.min.js'],['node_modules/svgo/dist/svgo.browser.js','svgo.browser.js']])copyFileSync(repo+'/'+from,pub+'/'+to);
const index=readFileSync(repo+'/src/isonim/editor/index.html','utf8');
const types={'.js':'text/javascript','.html':'text/html'};
const server=createServer((req,res)=>{const url=new URL(req.url,'http://x');const name=url.pathname==='/'?'index.html':url.pathname.slice(1);
  if(name==='index.html'){res.writeHead(200,{'content-type':'text/html'});res.end(index);return;}
  const file=path.join(pub,path.basename(name));if(!existsSync(file)){res.writeHead(404);res.end();return;}
  res.writeHead(200,{'content-type':types[path.extname(file)]||'application/octet-stream'});res.end(readFileSync(file));});
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
const origin='http://127.0.0.1:'+server.address().port;
const cases=[],errors=[];
let browser;
try {
  const env={...process.env};delete env.LD_LIBRARY_PATH;
  browser=await chromium.launch({headless:true,env,executablePath:process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE});
  const p=await browser.newPage({viewport:{width:1440,height:900}});p.setDefaultTimeout(30000);
  // Loading the editor on a loaded host can take well over 30 s.
  p.setDefaultNavigationTimeout(120000);
  p.on('pageerror',e=>errors.push(e.message));
  await p.route(url=>!url.href.startsWith(origin),route=>route.abort());
  await p.goto(origin+'/');
  await p.waitForFunction(()=>typeof globalThis.__isonimApplyAgentHighlight==='function',null,{timeout:120000});
  // A same-origin frame without the preview's bridge, holding one target.
  await p.evaluate(()=>new Promise(resolve=>{
    const f=document.createElement('iframe');f.id='fallback-frame';
    f.style.cssText='position:fixed;left:40px;top:60px;width:400px;height:300px;border:0;z-index:2147483646';
    f.srcdoc='<!doctype html><body style="margin:0"><div id="target" style="position:absolute;left:30px;top:20px;width:50px;height:40px"></div></body>';
    f.onload=()=>resolve();document.body.appendChild(f);}));
  const state=()=>p.evaluate(()=>{const d=document.getElementById('fallback-frame').contentDocument;const o=d.getElementById('isonim-editor-agent-highlight');const t=d.getElementById('target');
    return {overlays:d.querySelectorAll('#isonim-editor-agent-highlight').length,hidden:o?o.hidden:null,box:o?[o.style.left,o.style.top,o.style.width,o.style.height]:null,
      mark:t?t.getAttribute('data-editor-agent-highlight'):null};});
  async function poll(read,expected,what){const deadline=Date.now()+10000;let last;while(Date.now()<deadline){last=await read();try{assert.deepEqual(last,expected);return;}catch{}await p.waitForTimeout(50);}assert.deepEqual(last,expected,what);}

  // 1. The overlay is drawn at the element's box.
  await p.evaluate(()=>globalThis.__isonimApplyAgentHighlight(document.body,document.getElementById('fallback-frame').contentDocument.getElementById('target')));
  await poll(state,{overlays:1,hidden:false,box:['30px','20px','50px','40px'],mark:'true'},'the overlay covers the element and the element is marked');
  cases.push('a document without the bridge gets one overlay at the element\'s box');

  // 2. It follows the element on a later frame.
  await p.evaluate(()=>{const t=document.getElementById('fallback-frame').contentDocument.getElementById('target');t.style.left='90px';t.style.top='70px';t.style.width='60px';});
  await poll(state,{overlays:1,hidden:false,box:['90px','70px','60px','40px'],mark:'true'},'the overlay follows the moved element');
  cases.push('the overlay follows the element every frame');

  // 3. An element out of the document hides it.
  const detached=await p.evaluateHandle(()=>{const t=document.getElementById('fallback-frame').contentDocument.getElementById('target');t.remove();return t;});
  await poll(async()=>(await state()).hidden,true,'the overlay is hidden while the element is out of the document');
  cases.push('the overlay is hidden while the element is out of the document');

  // 4. Highlighting elsewhere removes it, and its frame loop stops.
  await p.evaluate(()=>globalThis.__isonimApplyAgentHighlight(document.body,document.body.firstElementChild||document.body));
  await poll(async()=>(await state()).overlays,0,'the overlay is removed');
  assert.equal(await detached.evaluate(t=>t.getAttribute('data-editor-agent-highlight')),null,'the first element is no longer marked');
  await p.waitForTimeout(300);
  assert.equal((await state()).overlays,0,'no frame loop re-adds the overlay');
  cases.push('highlighting elsewhere removes the overlay and its mark; no frame loop is left');

  assert.deepEqual(errors,[]);
  console.log('Agent highlight fallback GUI passed:',cases.length,'cases');
} finally {
  if(browser)await browser.close();
  await new Promise(resolve=>server.close(resolve));
}
