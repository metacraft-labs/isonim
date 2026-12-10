/** A math function reaches the inspector as written, or as what renders,
 * never as the simplified form the browser reads back (Chromium).
 *
 * The browser simplifies a calculation when it serialises a stylesheet:
 * `padding-top: calc(2px + 3px)` reads back from the CSSOM as `calc(5px)`,
 * and `calc(10% + 1.50px)` as `calc(10% + 1.5px)`. The preview capture's
 * authored channel (the side probe in `component_edit.nim`) reported that
 * serialisation as the authored value, so the Padding top field showed
 * `calc(5px)` as if it had been written. Editor spec "Numeric Inputs" (a
 * value is kept exactly as authored) and "Visual box model" (a field shows
 * any function as written): the field shows the authored text where it can
 * be recovered, and the rendered value where it cannot.
 *
 * No mocks. The host (`tests/helpers/editor_shorthand_order_workspace.nim`)
 * is the editor example with its real writer, preview document and browser
 * selection bridge. The page is served by a plain static file server
 * started here. External requests are aborted so the run is offline.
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
const pub=mkdtempSync(path.join(process.env.ISONIM_POPUP_ARTIFACTS||tmpdir(),'calc-authored-'));
copyFileSync(bundle,pub+'/editor.js');
for(const [from,to] of [['node_modules/fabric/dist/index.min.js','fabric.min.js'],['node_modules/paper/dist/paper-core.min.js','paper-core.min.js'],['node_modules/svgo/dist/svgo.browser.js','svgo.browser.js']])copyFileSync(repo+'/'+from,pub+'/'+to);
const index=readFileSync(repo+'/src/isonim/editor/index.html','utf8');
let rule='',extraCss='',afterStyleScript='';
const page=()=>index.replace('<script src="editor.js"></script>','<script>window.__isonimShorthandCardRule='+JSON.stringify(rule)+';window.__isonimShorthandExtraCss='+JSON.stringify(extraCss)+';window.__isonimShorthandAfterStyleScript='+JSON.stringify(afterStyleScript)+';</script><script src="editor.js"></script>');
const types={'.js':'text/javascript','.html':'text/html'};
const server=createServer((req,res)=>{const url=new URL(req.url,'http://x');const name=url.pathname==='/'?'index.html':url.pathname.slice(1);
  if(name==='index.html'){res.writeHead(200,{'content-type':'text/html'});res.end(page());return;}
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
  p.on('pageerror',e=>errors.push(e.message));
  await p.route(url=>!url.href.startsWith(origin),route=>route.abort());
  const frame=()=>p.frameLocator('iframe[title="Editable component preview"]');
  const card=()=>frame().getByTestId('component-edit-preview');
  const computed=(prop)=>card().evaluate((n,prop)=>getComputedStyle(n).getPropertyValue(prop),prop);
  // What the card's rule block holds for a property, as the CSSOM reads it back.
  const cssom=(prop)=>card().evaluate((n,prop)=>{for(const s of document.styleSheets){let rs;try{rs=[...s.cssRules];}catch(e){continue;}
    for(const r of rs)if(r.selectorText==='.destination-card'&&!r.parentRule&&r.style.getPropertyValue(prop))return r.style.getPropertyValue(prop);}return '';},prop);
  const field=(name)=>p.getByRole('textbox',{name,exact:true});
  const authoredOf=(name)=>p.evaluate((name)=>{const el=window.__isonimEditorVm.inspector.selectedElement.value;
    const str=v=>typeof v==='string'?v:(Array.isArray(v)?new TextDecoder().decode(new Uint8Array(v)):v);
    for(const x of Array.from(el.properties||[]))if(str(x.name)===name)return str(x.authoredValue);return null;},name);
  async function assertPoll(read,expected,what){
    const deadline=Date.now()+20000;let last;
    while(Date.now()<deadline){last=await read();try{assert.deepEqual(last,expected);return;}catch{}await p.waitForTimeout(100);}
    assert.deepEqual(last,expected,what);
  }
  async function open(startRule,script=''){
    rule=startRule;afterStyleScript=script;await p.goto(origin+'/');
    await p.getByRole('button',{name:'Open Components section'}).click();
    await p.getByRole('button',{name:'Toggle DestinationCard stories'}).click();
    await p.getByRole('button',{name:'Select story DestinationCard / Default'}).click();
    await p.getByRole('button',{name:'Switch to edit mode'}).click();
    // A point where the card itself, not a child, is hit: a case can leave
    // the card only a few pixels of padding.
    const inFrame=await card().evaluate(n=>{const r=n.getBoundingClientRect();for(let y=r.top+1;y<r.bottom;y+=2)for(let x=r.left+1;x<r.right;x+=2)if(document.elementFromPoint(x,y)===n)return {x,y};return null;});
    assert.ok(inFrame,'a point of the card is not covered by a child');
    const f=await p.evaluate(()=>{const n=document.querySelector('iframe[title="Editable component preview"]');const r=n.getBoundingClientRect();return {x:r.x,y:r.y,s:r.width/n.contentWindow.innerWidth};});
    await p.mouse.click(f.x+inFrame.x*f.s,f.y+inFrame.y*f.s);
    await frame().locator('[data-isonim-selected="true"]').waitFor();
    const layout=p.locator('[data-inspector-section-header="layout"]');
    if((await layout.getAttribute('aria-expanded'))!=='true')await layout.click();
    const toggle=p.getByRole('button',{name:'Show box model controls'});
    if((await toggle.getAttribute('aria-expanded'))!=='true')await toggle.click();
  }

  // 1. The reproducer: an authored `calc(2px + 3px)` is shown as written,
  // not as the `calc(5px)` the browser reads back.
  await open('padding: 18px; padding-top: calc(2px + 3px);');
  assert.equal(await computed('padding-top'),'5px','the case renders the calculation');
  assert.equal(await cssom('padding-top'),'calc(5px)','the browser reads the calculation back simplified');
  await assertPoll(()=>field('Padding top').inputValue(),'calc(2px + 3px)','an authored calc() in the side\'s own declaration');
  assert.equal(await authoredOf('padding-top'),'calc(2px + 3px)');
  cases.push('a side\'s own calc() is shown as authored, not as its simplified serialisation');

  // 2. A calculation the browser keeps unsimplified but reserialises.
  await open('padding: 18px; padding-top: calc(10% + 1.50px);');
  assert.equal(await cssom('padding-top'),'calc(10% + 1.5px)','the browser reserialises the number');
  await assertPoll(()=>field('Padding top').inputValue(),'calc(10% + 1.50px)','an authored calc() with an authored precision');
  cases.push('a calc() keeps its authored precision');

  // 3. Through a single-value shorthand.
  await open('padding: calc(2px + 3px);');
  assert.equal(await cssom('padding-top'),'calc(5px)');
  await assertPoll(()=>field('Padding top').inputValue(),'calc(2px + 3px)','a side of a single-value calc() shorthand');
  cases.push('a side of a single-value calc() shorthand is shown as authored');

  // 4. Where the authored text cannot be recovered -- the block was changed
  // in place by a page script, so its stylesheet text is not what renders --
  // the field shows the rendered value, never the simplified form.
  const ruleOf='[...document.styleSheets].flatMap(s=>{try{return [...s.cssRules];}catch(e){return [];}}).find(r=>r.selectorText===\'.destination-card\'&&!r.parentRule)';
  await open('padding: 18px; padding-top: calc(2px + 3px);','('+ruleOf+').style.setProperty(\'padding-top\',\'calc(3px + 4px)\');');
  assert.equal(await computed('padding-top'),'7px','the script\'s value renders');
  assert.equal(await cssom('padding-top'),'calc(7px)');
  await assertPoll(()=>field('Padding top').inputValue(),'7','a calc() whose authored text cannot be recovered');
  assert.notEqual(await authoredOf('padding-top'),'calc(7px)','the simplified form is not taken as authored');
  assert.notEqual(await authoredOf('padding-top'),'calc(2px + 3px)','a stylesheet text the block no longer holds is not taken as authored');
  cases.push('the rendered value is shown where the authored calc() cannot be recovered');

  // 5. A side the card's inline style decides, read from its `style`
  // attribute as written.
  await open('padding: 18px;','document.addEventListener(\'DOMContentLoaded\',function(){var n=document.querySelector(\'.destination-card\');n.setAttribute(\'style\',(n.getAttribute(\'style\')||\'\')+\';padding-top: calc(2px + 3px)\');});');
  assert.equal(await computed('padding-top'),'5px','the inline calculation renders');
  assert.equal(await card().evaluate(n=>n.style.getPropertyValue('padding-top')),'calc(5px)');
  await assertPoll(()=>field('Padding top').inputValue(),'calc(2px + 3px)','an inline calc()');
  cases.push('an inline calc() is shown as authored');

  assert.deepEqual(errors,[],'page errors');
  console.log('calc authored GUI: '+cases.length+' cases passed');
  for(const c of cases)console.log('  ok - '+c);
} finally {
  if(browser)await browser.close();
  server.close();
}
