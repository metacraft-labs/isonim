/** The editor's tooltip leaves an embedded document's title alone
 * (Chromium).
 *
 * The editor shows a control's `title` in a tooltip of its own
 * (`.isonim-tooltip`, the script at the end of `src/isonim/editor/index.html`)
 * in place of the browser's: while the pointer is on the control, the
 * attribute is taken off it, so the browser shows nothing of its own, and
 * its text appears in the editor's tooltip.
 *
 * A frame's `title` is not a tooltip. It names the frame for assistive
 * technology, and the browser does not show it: with the pointer on a
 * frame, the pointer is in the frame's own document, which shows its own
 * tooltips. Taken as a tooltip, the preview frame's name was shown over the
 * editor whenever the pointer entered the preview, and the frame lost its
 * `title` until the pointer left it, so nothing could find the preview by
 * its name while it was being edited: selecting an element in it or
 * editing its text and then looking for the result in the frame named
 * "Component preview DestinationCard / Default" found no such frame.
 *
 * Cases: the settings button's title shown in the editor's tooltip and
 * taken off the button while the pointer is on it, then put back when the
 * pointer leaves (the control: the tooltip works on this page); and the
 * pointer on the editable preview in Edit mode, then a click in it: the
 * frame keeps its title, is given no name or description by the tooltip,
 * and no tooltip shows.
 *
 * The host is the shorthand-order host
 * (`tests/helpers/editor_shorthand_order_workspace.nim`: the editor example
 * with its preview document and selection bridge), served with the editor's
 * own `index.html`. Nothing is mocked. External requests are aborted so the
 * run is offline.
 */
import {createServer} from 'node:http';
import {mkdtempSync,readFileSync,copyFileSync,existsSync,writeFileSync} from 'node:fs';
import {chromium} from '../node_modules/playwright/index.mjs';
import assert from 'node:assert/strict';
import path from 'node:path';
import {tmpdir} from 'node:os';
import {fileURLToPath} from 'node:url';
const repo=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..');
const bundle=repo+'/build/editor-shorthand/editor.js';
assert(existsSync(bundle),'build the host first: nim js -o:build/editor-shorthand/editor.js tests/helpers/editor_shorthand_order_workspace.nim');
const pub=mkdtempSync(path.join(process.env.ISONIM_POPUP_ARTIFACTS||tmpdir(),'editor-tooltip-'));
copyFileSync(bundle,pub+'/editor.js');
for(const [from,to] of [['src/isonim/editor/index.html','index.html'],['node_modules/fabric/dist/index.min.js','fabric.min.js'],['node_modules/paper/dist/paper-core.min.js','paper-core.min.js'],['node_modules/svgo/dist/svgo.browser.js','svgo.browser.js']])copyFileSync(repo+'/'+from,pub+'/'+to);
const types={'.js':'text/javascript','.html':'text/html'};
const server=createServer((req,res)=>{const url=new URL(req.url,'http://x');const name=url.pathname==='/'?'index.html':url.pathname.slice(1);
  const file=path.join(pub,path.basename(name));if(!existsSync(file)){res.writeHead(404);res.end();return;}
  res.writeHead(200,{'content-type':types[path.extname(file)]||'application/octet-stream'});res.end(readFileSync(file));});
await new Promise(resolve=>server.listen(Number(process.env.ISONIM_EDITOR_TOOLTIP_PORT||0),'127.0.0.1',resolve));
const origin='http://127.0.0.1:'+server.address().port;
const proof={head:process.env.ISONIM_TEST_HEAD||'working copy',cases:[],failures:[],errors:[]};
let browser;
try {
  const env={...process.env};delete env.LD_LIBRARY_PATH;
  browser=await chromium.launch({headless:true,env,executablePath:process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE});
  const p=await browser.newPage({viewport:{width:1440,height:900}});p.setDefaultTimeout(60000);
  p.on('pageerror',e=>proof.errors.push(e.message));
  await p.route(url=>!url.href.startsWith(origin),route=>route.abort());
  // The preview frame, found by a mark the tooltip never touches, so a
  // title it took away is reported instead of waited for.
  const previewFrame=()=>p.locator('iframe[data-component-project-frame="true"]');
  const content=()=>p.frameLocator('iframe[data-component-project-frame="true"]');
  const titlePath='article[data-testid="component-edit-preview"] > h1';
  const naming=()=>previewFrame().evaluate(f=>({title:f.getAttribute('title'),
    label:f.getAttribute('aria-label'),describedBy:f.getAttribute('aria-describedby')}));
  const settings=()=>p.locator('[data-editor-settings-button="true"]');
  // The text the editor's tooltip shows, or null while it shows nothing.
  const shownTooltip=()=>p.evaluate(()=>{const t=document.getElementById('isonim-tooltip');
    return t&&t.classList.contains('isonim-tooltip--shown')?t.textContent:null;});
  // Resolves once a timer set now in the page has run: one set earlier for
  // a shorter delay, such as the tooltip's, has run by then.
  const afterPageTimer=(ms)=>p.evaluate(ms=>new Promise(resolve=>setTimeout(resolve,ms)),ms);
  async function poll(read,expected,ms=10000){
    const deadline=Date.now()+ms;let last;
    while(Date.now()<deadline){last=await read();try{assert.deepEqual(last,expected);return last;}catch{}await p.waitForTimeout(50);}
    return last;
  }
  async function pointAt(locator){
    const box=await locator.boundingBox();
    assert(box,'the element to point at is on screen');
    await p.mouse.move(box.x+box.width/2,box.y+box.height/2,{steps:4});
    return box;
  }
  async function caseRun(name,fn){
    const trail=[];
    try{await fn(trail);proof.cases.push({name,ok:true,trail});}
    catch(error){proof.cases.push({name,ok:false,trail,error:String(error.message)});proof.failures.push(name+': '+error.message);}
  }

  await p.goto(origin+'/');
  await p.getByRole('button',{name:'Open Components section'}).click();
  await p.getByRole('button',{name:'Toggle DestinationCard stories'}).click();
  await p.getByRole('button',{name:'Select story DestinationCard / Default'}).click();
  await p.getByRole('button',{name:'Switch to edit mode'}).click();
  await content().locator(titlePath).waitFor();
  const frameTitle='Component preview DestinationCard / Default';
  const frameName={title:frameTitle,label:null,describedBy:null};
  assert.deepEqual(await naming(),frameName,'the preview frame starts named by its title alone');

  // Control: the tooltip shows a control's title on this page.
  await caseRun('a control: its title in the editor tooltip, and back on it after',async(trail)=>{
    const settingsTitle=await settings().getAttribute('title');
    assert.ok(settingsTitle,'the settings button has a title');
    await pointAt(settings());
    assert.equal(await poll(shownTooltip,settingsTitle),settingsTitle,'the tooltip shows the title');
    assert.equal(await settings().getAttribute('title'),null,'the title is off the button while the tooltip shows it');
    trail.push({hovered:{tooltip:await shownTooltip()}});
    await pointAt(content().locator(titlePath));
    assert.equal(await poll(()=>settings().getAttribute('title'),settingsTitle),settingsTitle,'the title is back on the button');
    trail.push({left:{title:await settings().getAttribute('title')}});
  });

  // The preview frame: the pointer on it, then a click in it.
  await caseRun('the preview frame keeps its title and shows no tooltip',async(trail)=>{
    await pointAt(content().locator(titlePath));
    assert.deepEqual(await naming(),frameName,'the pointer on the frame leaves its naming');
    await afterPageTimer(600);
    assert.equal(await shownTooltip(),null,'no tooltip for the frame');
    assert.deepEqual(await naming(),frameName,'the frame keeps its naming while the pointer rests');
    trail.push({hovered:{naming:await naming(),tooltip:await shownTooltip()}});
    await content().locator(titlePath).click();
    await content().locator(titlePath+'[data-isonim-selected="true"]').waitFor();
    // The preview is found by its name while the pointer is in it.
    await p.frameLocator('iframe[title="'+frameTitle+'"]').locator(titlePath+'[data-isonim-selected="true"]').waitFor({timeout:5000});
    await afterPageTimer(600);
    assert.equal(await shownTooltip(),null,'no tooltip after the click');
    assert.deepEqual(await naming(),frameName,'the frame keeps its naming after the click');
    trail.push({clicked:{naming:await naming(),tooltip:await shownTooltip()}});
  });

  writeFileSync(pub+'/proof.json',JSON.stringify(proof,null,2));
  for(const c of proof.cases)console.log((c.ok?'ok   ':'FAIL ')+c.name+(c.ok?'':' -- '+c.error));
  assert.deepEqual(proof.failures,[],'the tooltip leaves the preview frame named by its title');
  assert.deepEqual(proof.errors,[]);
  console.log('Editor tooltip GUI passed:',pub,proof.cases.length);
} finally {
  if(browser)await browser.close();
  await new Promise(resolve=>server.close(resolve));
}
