/** The selection's captured size is its size at rest: a rule that applies
 * only while a descendant or a sibling of the selected element is hovered
 * does not change the width and height the box model shows (Chromium).
 *
 * Editor spec "Visual box model": "Each side then shows what renders" and
 * "the content box shows the element's width and height", both at rest:
 * the capture holds the page at rest (`holdAtRest`) for the element's own
 * state rules, and a state rule on another element changes the element's
 * used size just as well -- a child that grows while hovered makes the card
 * taller, a sibling that grows while hovered leaves a flex item less room.
 *
 * 1. The card (the story's card, holding a title and a description), whose
 *    description grows while hovered: with the pointer on the description
 *    (the hover rule renders, the card is taller), the card captured again
 *    shows the width and height it has with the pointer elsewhere.
 * 2. The same with the description's growth transitioned, captured while
 *    the transition runs: the hover rule the running transition depends on
 *    stays in force (holding it at rest would cancel the transition), and
 *    it sets a layout property, so the card's width and height are not
 *    measured: they are withheld, and the editor says why in words.
 * 3. The description, whose sibling (the title) grows while hovered in a
 *    flex column of fixed height: with the pointer on the title, the
 *    description captured again shows its height at rest.
 * Each case compares with the same capture with the pointer off the page
 * (the control; case 2's hovered capture withholds instead), and checks
 * that the capture changed nothing the preview renders: the hovered element
 * still renders its hover value after it.
 *
 * No mocks. The host (`tests/helpers/editor_shorthand_order_workspace.nim`)
 * is the editor example with its real writer, preview document and browser
 * selection bridge. The page is served by a plain static file server started
 * here; external requests (the example page's Tailwind CDN script) are
 * aborted so the run is offline. The element is captured again the way the
 * editor does after a reload (`__isonimRestoreSelection`).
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
const pub=mkdtempSync(path.join(process.env.ISONIM_POPUP_ARTIFACTS||tmpdir(),'capture-size-at-rest-'));
copyFileSync(bundle,pub+'/editor.js');
for(const [from,to] of [['node_modules/fabric/dist/index.min.js','fabric.min.js'],['node_modules/paper/dist/paper-core.min.js','paper-core.min.js'],['node_modules/svgo/dist/svgo.browser.js','svgo.browser.js']])copyFileSync(repo+'/'+from,pub+'/'+to);
const index=readFileSync(repo+'/src/isonim/editor/index.html','utf8');
let extraCss='';
const page=()=>index.replace('<script src="editor.js"></script>','<script>window.__isonimShorthandCardRule="padding: 16px;";window.__isonimShorthandExtraCss='+JSON.stringify(extraCss)+';</script><script src="editor.js"></script>');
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
  // The card's children: the story's title, then its description.
  const title=()=>card().locator(':scope > h1');
  const text=()=>card().locator(':scope > p');
  async function assertPoll(read,expected,what){
    const deadline=Date.now()+20000;let last;
    while(Date.now()<deadline){last=await read();try{assert.deepEqual(last,expected);return;}catch{}await p.waitForTimeout(100);}
    assert.deepEqual(last,expected,what);
  }
  // A point, in the editor page's pixels, where ``node`` itself is hit.
  async function pointOn(node){
    const inner=await node.evaluate(n=>{const r=n.getBoundingClientRect();for(let y=r.top+2;y<r.bottom;y+=3)for(let x=r.left+2;x<r.right;x+=3)if(document.elementFromPoint(x,y)===n)return {x,y};return null;});
    assert.ok(inner,'no point hits the element');
    const f=await p.evaluate(()=>{const n=document.querySelector('iframe[title="Editable component preview"]');const r=n.getBoundingClientRect();return {x:r.x,y:r.y,s:r.width/n.contentWindow.innerWidth};});
    return {x:f.x+inner.x*f.s,y:f.y+inner.y*f.s};
  }
  async function open(css,selected){
    extraCss=css;await p.goto(origin+'/');
    await p.getByRole('button',{name:'Open Components section'}).click();
    await p.getByRole('button',{name:'Toggle DestinationCard stories'}).click();
    await p.getByRole('button',{name:'Select story DestinationCard / Default'}).click();
    await p.getByRole('button',{name:'Switch to edit mode'}).click();
    await card().waitFor();
    const at=await pointOn(selected());
    await p.mouse.click(at.x,at.y);
    await assertPoll(()=>selected().getAttribute('data-isonim-selected'),'true','the element is selected');
    await p.waitForTimeout(300);
    const layout=p.locator('[data-inspector-section-header="layout"]');
    if((await layout.getAttribute('aria-expanded'))!=='true')await layout.click();
    const toggle=p.getByRole('button',{name:'Show box model controls'});
    if((await toggle.getAttribute('aria-expanded'))!=='true')await toggle.click();
    await p.mouse.move(2,2);
  }
  // What the editor shows for the selection: the box model's content size
  // and the captured `width` and `height`.
  const captured=()=>p.evaluate(()=>{
    const str=(v)=>typeof v==='string'?v:String.fromCharCode(...v);
    const props=globalThis.__isonimEditorVm.inspector.selectedElement.value.properties;
    const value=(name)=>{const q=props.find(x=>str(x.name)===name);return q?str(q.value):null;};
    const size=document.querySelector('[data-box-model-size]');
    return {size:size?size.textContent:null,width:value('width'),height:value('height')};
  });
  // Captures ``selected`` again, as the editor does after a reload, and
  // returns what the editor then shows.
  async function recapture(selected){
    const before=JSON.stringify(await captured());
    await selected().evaluate(n=>window.__isonimRestoreSelection(n.getAttribute('data-isonim-element-id')));
    await p.waitForTimeout(500);
    return {before,after:await captured()};
  }
  const height=(node)=>node.evaluate(n=>getComputedStyle(n).height);
  // Why the capture did not read ``name`` (`PropertyInfo.unmeasured`).
  const unmeasured=(name)=>p.evaluate((name)=>{const str=(v)=>typeof v==='string'?v:(v?String.fromCharCode(...v):'');const q=globalThis.__isonimEditorVm.inspector.selectedElement.value.properties.find(x=>str(x.name)===name);return q?str(q.unmeasured):null;},name);

  // 1 and 2. A child grows while hovered.
  for(const [name,css] of [
    ['a child\'s hover rule','.destination-card > p:hover { padding-bottom: 80px; }\n'],
    ['a child\'s transitioned hover rule','.destination-card > p { transition: padding-bottom 30s linear; }\n.destination-card > p:hover { padding-bottom: 80px; }\n']]){
    await open(css,card);
    const rest=await height(card());
    const control=(await recapture(card)).after;
    assert.equal(control.height,rest,name+', control: the capture reads the card\'s height with nothing hovered');
    assert.ok(control.size&&control.size.includes(control.height.replace(/px$/,'')),name+', control: the box model shows the height: '+JSON.stringify(control));
    const at=await pointOn(text());
    await p.mouse.move(at.x,at.y);
    await assertPoll(async()=>(await height(card()))!==rest,true,name+': the hover rule renders, the card is taller');
    if(css.includes('transition'))await p.waitForTimeout(400);
    const hovered=await height(card());
    const r=await recapture(card);
    if(!css.includes('transition'))assert.deepEqual(r.after,control,name+': hovered, the card is captured at its size at rest ('+rest+'), not as it renders ('+hovered+')');
    else{
      // A running transition depends on the hover rule, which sets a layout
      // property: the size is withheld, with the reason, not read at the
      // transition's end or as it renders.
      assert.deepEqual(r.after,{size:'- \u00d7 -',width:'',height:''},name+': hovered while the transition runs, the card\'s width and height are withheld (it renders '+hovered+')');
      for(const prop of ['width','height'])assert.ok(/^Not measured: /.test(await unmeasured(prop)||''),name+': the '+prop+' says why it was not measured: '+(await unmeasured(prop)));
    }
    assert.equal(await text().evaluate(n=>n.matches(':hover')),true,name+': the pointer is still on the child');
    if(!css.includes('transition'))assert.equal(await height(card()),hovered,name+': the capture changes nothing the preview renders');
    else assert.notEqual(await height(card()),rest,name+': the capture leaves the transition running');
    cases.push(name+(css.includes('transition')?': the card\'s size is withheld, with the reason':': the card is captured at its size at rest'));
  }

  // 3. A sibling grows while hovered, in a flex column of fixed height.
  {
    const name='a sibling\'s hover rule';
    await open('.destination-card { display: flex; flex-direction: column; height: 240px; }\n.destination-card > h1 { flex: none; }\n.destination-card > p { flex: 1 1 auto; min-height: 0; }\n.destination-card > h1:hover { height: 120px; }\n',text);
    const rest=await height(text());
    const control=(await recapture(text)).after;
    assert.equal(control.height,rest,name+', control: the capture reads the description\'s height with nothing hovered');
    const at=await pointOn(title());
    await p.mouse.move(at.x,at.y);
    await assertPoll(async()=>(await height(text()))!==rest,true,name+': the hover rule renders, the description is shorter');
    const hovered=await height(text());
    const r=await recapture(text);
    assert.deepEqual(r.after,control,name+': the title hovered, the description is captured at its size at rest ('+rest+'), not as it renders ('+hovered+')');
    assert.equal(await height(text()),hovered,name+': the capture changes nothing the preview renders');
    cases.push(name+': the description is captured at its size at rest');
  }

  assert.deepEqual(errors,[]);
  console.log('Capture size at rest GUI passed:',pub,cases.length);
  for(const c of cases)console.log(' -',c);
} finally {
  if(browser)await browser.close();
  await new Promise(resolve=>server.close(resolve));
}
