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
 * 4. Values left out are read again once what kept them out has ended
 *    (editor spec "Visual box model"), with no action, no focus moved and
 *    nothing of the page changed; not while a draft or a menu is open, and
 *    not after another selection. For an animation that does not end by
 *    itself the inspector offers Read again, by keyboard too. A page that
 *    restarts its transition is read a bounded number of times. Undo and
 *    redo put back values an edit's history entry kept as not measured;
 *    they are read again as well. After the
 *    preview is gone no listener on an animation is left. A Read again that
 *    has to look the element up waits for a draft as well.
 * 5. Read again where the element of the last read is gone: the page
 *    preview, the detail view and the edit view each find the one that
 *    replaced it at one press, and end with the reason when there is none.
 * Each of cases 1 to 3 compares with the same capture with the pointer off the page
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
let extraCss='',pageCard=false;
const page=()=>index.replace('<script src="editor.js"></script>','<script>window.__isonimShorthandCardRule="padding: 16px;";window.__isonimShorthandExtraCss='+JSON.stringify(extraCss)+';window.__isonimShorthandPageCard='+(pageCard?'"1"':'""')+';</script><script src="editor.js"></script>');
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
    try{assert.deepEqual(last,expected);}catch{assert.fail(what+': '+JSON.stringify(last)+' is not '+JSON.stringify(expected));}
  }
  // A point, in the editor page's pixels, where ``node`` itself is hit.
  async function pointOn(node,titled='Editable component preview'){
    const inner=await node.evaluate(n=>{const r=n.getBoundingClientRect();for(let y=r.top+2;y<r.bottom;y+=3)for(let x=r.left+2;x<r.right;x+=3)if(document.elementFromPoint(x,y)===n)return {x,y};return null;});
    assert.ok(inner,'no point hits the element');
    const f=await p.evaluate((titled)=>{const n=document.querySelector('iframe[title^="'+titled+'"]');const r=n.getBoundingClientRect();return {x:r.x,y:r.y,s:r.width/n.contentWindow.innerWidth};},titled);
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

  // 4. Read again. `__rereadAnimationListeners` lists every listener the preview has on an
  // animation and has not removed, and counts the captures the editor got.
  await p.addInitScript(()=>{
    const top=window.top;
    top.__rereadAnimationListeners=top.__rereadAnimationListeners||[];
    const held=top.__rereadAnimationListeners;
    const add=EventTarget.prototype.addEventListener,remove=EventTarget.prototype.removeEventListener;
    const animation=(t)=>Object.prototype.toString.call(t)==='[object CSSTransition]'||Object.prototype.toString.call(t)==='[object CSSAnimation]';
    EventTarget.prototype.addEventListener=function(type,fn,...rest){if(animation(this))held.push([this,type,fn]);return add.call(this,type,fn,...rest);};
    EventTarget.prototype.removeEventListener=function(type,fn,...rest){const i=held.findIndex(h=>h[0]===this&&h[1]===type&&h[2]===fn);if(i>=0)held.splice(i,1);return remove.call(this,type,fn,...rest);};
    if(window===top){window.__rereadCaptures=0;window.addEventListener('isonim-preview-element-selected',()=>window.__rereadCaptures++);}
  });
  const captures=()=>p.evaluate(()=>window.__rereadCaptures);
  const listeners=()=>p.evaluate(()=>window.__rereadAnimationListeners.length);
  const note=p.locator('[data-inspector-reread]');
  const again=p.getByRole('button',{name:'Read again the values not measured'});
  const focused=()=>p.evaluate(()=>{const n=document.activeElement;return n?n.tagName+':'+(n.getAttribute('data-box-model-field')||n.getAttribute('title')||''):'';});
  const finish=()=>text().evaluate(n=>{for(const a of n.getAnimations())a.finish();});
  // The card selected, its description hovered while `css` animates it, and
  // the card captured then: its height is left out.
  async function withheldNow(css,what){
    await open(css,card);
    const rest=await height(card());
    const at=await pointOn(text());
    await p.mouse.move(at.x,at.y);
    await assertPoll(()=>text().evaluate(n=>n.matches(':hover')&&n.getAnimations().length>0),true,what+': the description is hovered and animates');
    await recapture(card);
    assert.equal((await captured()).height,'',what+': the height is left out');
    return rest;
  }
  const slow='.destination-card > p { transition: padding-bottom 120s linear; }\n.destination-card > p:hover { padding-bottom: 80px; }\n';
  {
    const what='a transition that ends';
    const rest=await withheldNow(slow,what);
    assert.equal(await note.isVisible(),false,what+': no action is offered while its end is awaited');
    assert.ok(await listeners()>0,what+': its end is listened for');
    const before=await captures(),focus=await focused();
    // The section last worked in, which a new selection would change.
    const section=(to)=>p.evaluate((to)=>{const s=globalThis.__isonimEditorVm.inspector.activeSection;if(to!==undefined)s.value=to;return s.value;},to);
    const worked=await section((await section())===0?1:0);
    await p.waitForTimeout(1500);
    assert.equal(await captures(),before,what+': nothing is read while it runs');
    await finish();
    await assertPoll(async()=>(await captured()).height,rest,what+': the height at rest appears without an action');
    assert.equal(await unmeasured('height'),'',what+': the reason is gone');
    assert.equal(await captures(),before+1,what+': one read');
    assert.equal(await focused(),focus,what+': the focus did not move');
    assert.equal(await section(),worked,what+': it is no new selection');
    assert.equal(await text().evaluate(n=>n.matches(':hover')&&getComputedStyle(n).paddingBottom),'80px',what+': the read changes nothing the preview renders');
    assert.equal(await listeners(),0,what+': no listener is left');
    cases.push(what+': the card is read again by itself, once');
  }
  {
    const what='a longer transition elsewhere';
    const rest=await withheldNow(slow+'.reread-bar { position: fixed; left: 0; bottom: 0; height: 4px; width: 10px; transition: width 120s linear; }\n',what);
    await card().evaluate(()=>{const b=document.createElement('div');b.className='reread-bar';document.body.appendChild(b);getComputedStyle(b).width;b.style.width='300px';getComputedStyle(b).width;});
    await recapture(card);
    assert.equal((await captured()).height,'',what+': the height is still left out');
    await finish();
    await assertPoll(async()=>(await captured()).height,rest,what+': it is not waited for');
    assert.ok(await card().evaluate(()=>document.querySelector('.reread-bar').getAnimations().length>0),what+': it still runs');
    cases.push(what+': only what keeps values out is waited for');
  }
  {
    const what='an edit made while values are left out';
    const rest=await withheldNow(slow,what);
    // Where the description is with the padding undone, not with it.
    const under=await pointOn(text());
    const pending=()=>p.evaluate(()=>window.__isonimEditor.pendingSourceEdits());
    const field=p.getByLabel('Padding left',{exact:true});
    const keep=()=>p.evaluate(()=>{window.__rereadDocument=document.querySelector('iframe[title="Editable component preview"]').contentDocument;});
    const kept=()=>p.evaluate(()=>window.__rereadDocument===document.querySelector('iframe[title="Editable component preview"]').contentDocument);
    await field.focus();await p.keyboard.press('ControlOrMeta+A');await p.keyboard.type('60');await p.keyboard.press('Enter');
    await field.evaluate(n=>n.blur());
    await p.waitForTimeout(400);await assertPoll(pending,0,what+': it is written');
    await finish();
    await assertPoll(async()=>/^[0-9.]+px$/.test((await captured()).height),true,what+': the height is read after it');
    const edited=(await captured()).height;
    // With the pointer off the page nothing is running: a step that moves the
    // description under the pointer starts its transition anew (below).
    await p.mouse.move(2,2);
    await assertPoll(()=>text().evaluate(n=>n.matches(':hover')),false,what+': the pointer left');
    await finish();
    const running=()=>text().evaluate(n=>n.getAnimations().length);
    assert.equal(await running(),0,what+': control: nothing runs before the steps');
    // A reload would read the selection anyway.
    await keep();
    for(const [step,keys,expected] of [['undone','ControlOrMeta+z',rest],['redone','ControlOrMeta+Shift+z',edited]]){
      await p.keyboard.press(keys);
      await p.waitForTimeout(400);await assertPoll(pending,0,what+', '+step+': the step is written');
      await assertPoll(()=>card().evaluate(n=>getComputedStyle(n).paddingLeft),step==='undone'?'16px':'60px',what+', '+step+': the preview shows the step');
      await assertPoll(async()=>({height:(await captured()).height,offered:await again.isVisible(),running:await running()}),{height:expected,offered:false,running:0},what+', '+step+': what the history kept out is read again');
      assert.equal(await note.isVisible(),false,what+', '+step+': nothing is left to offer');
      assert.ok(await kept(),what+', '+step+': the preview was not reloaded');
    }
    // An undo that puts the description under the resting pointer.
    await p.mouse.move(under.x,under.y);
    assert.deepEqual([await text().evaluate(n=>n.matches(':hover')),await running()],[false,0],what+': control: the description is not under the pointer');
    const before=await captures();
    await p.keyboard.press('ControlOrMeta+z');
    await assertPoll(async()=>[await text().evaluate(n=>n.matches(':hover')),await running()],[true,1],what+': the undo starts its transition');
    await assertPoll(captures,before+1,what+': the undo is followed by a read');
    assert.deepEqual([(await captured()).height,await again.isVisible(),await running()],['',false,1],what+': which waits for the transition');
    await finish();
    await assertPoll(async()=>(await captured()).height,rest,what+': the height is read when the transition the undo started has ended');
    assert.equal(await captures(),before+2,what+': by one more read');
    cases.push(what+': undo and redo read again what it kept out');
  }
  {
    const what='a scrub under way when the transition ends';
    // Not by hover: the pointer is on the inspector.
    await open('.destination-card > p { transition: padding-bottom 120s linear; }\n.destination-card > p:target { padding-bottom: 80px; }\n',card);
    const appearance=p.locator('[data-inspector-section-header="appearance"]');
    if((await appearance.getAttribute('aria-expanded'))!=='true')await appearance.click();
    const rest=await height(card());
    await text().evaluate(n=>{n.id='reread-target';location.hash='#reread-target';});
    await assertPoll(()=>text().evaluate(n=>n.matches(':target')&&n.getAnimations().length>0),true,what+': the description animates');
    await recapture(card);
    assert.equal((await captured()).height,'',what+': the height is left out');
    const label=p.locator('[data-property-row="opacity"] [data-property-row-field-label]').first();
    await label.scrollIntoViewIfNeeded();
    const box=await label.boundingBox();assert.ok(box,what+': the opacity row has a label');
    const x=box.x+box.width/2,y=box.y+box.height/2;
    const input=p.locator('[data-property-row="opacity"] [data-property-row-input]').first();
    const shown=await input.inputValue();
    await p.mouse.move(x,y);await p.mouse.down();await p.mouse.move(x-20,y,{steps:4});
    const scrubbed=await input.inputValue();
    assert.notEqual(scrubbed,shown,what+': control: the label scrubs');
    const before=await captures();
    await finish();
    await p.waitForTimeout(1000);
    assert.equal(await captures(),before,what+': nothing is read during the scrub');
    assert.equal(await input.inputValue(),scrubbed,what+': the scrubbed value stays');
    // Back where it started, so that the release writes nothing.
    await p.mouse.move(x,y,{steps:4});await p.mouse.up();
    await assertPoll(async()=>(await captured()).height,rest,what+': read once it is released');
    assert.equal(await captures(),before+1,what+': one read after the release');
    cases.push(what+': the read waits for the release');
  }
  {
    const what='a transition cancelled by the pointer leaving';
    const rest=await withheldNow(slow,what);
    await p.mouse.move(2,2);
    await assertPoll(async()=>(await captured()).height,rest,what+': the cancelled end is read after');
    cases.push(what+': counts as ended');
  }
  {
    const what='a draft open when the transition ends';
    const rest=await withheldNow(slow,what);
    // A side the hover rule does not reach stays editable.
    const field=p.getByLabel('Padding left',{exact:true});
    await field.focus();await p.keyboard.press('ControlOrMeta+A');await p.keyboard.type('37');
    const before=await captures();
    await finish();
    await p.waitForTimeout(1000);
    assert.equal(await captures(),before,what+': nothing is read under the draft');
    assert.equal(await field.inputValue(),'37',what+': the draft is kept');
    assert.equal(await focused(),'INPUT:padding-left',what+': the focus is kept');
    await p.keyboard.press('Escape');
    await p.waitForTimeout(500);
    assert.equal(await captures(),before,what+': the field is still being edited');
    await field.evaluate(n=>n.blur());
    await assertPoll(async()=>(await captured()).height,rest,what+': read once the field is left');
    cases.push(what+': the draft and the focus are kept, and the read follows');
  }
  {
    const what='the canvas menu open when the transition ends';
    const rest=await withheldNow(slow,what);
    await card().dispatchEvent('contextmenu',{bubbles:true,cancelable:true,clientX:40,clientY:40});
    const menu=frame().locator('#isonim-editor-context-menu');
    await menu.waitFor();
    await p.waitForTimeout(500);
    const before=await captures();
    await finish();
    await p.waitForTimeout(1000);
    assert.equal(await captures(),before,what+': nothing is read under the menu');
    assert.ok(await menu.isVisible(),what+': the menu stays');
    await menu.getByRole('menuitem',{name:'Copy styles'}).click({force:true});
    await assertPoll(async()=>(await captured()).height,rest,what+': read once it closes');
    cases.push(what+': the read follows its closing');
  }
  {
    const what='another selection before the transition ends';
    await withheldNow(slow+'.destination-card > h1 { height: 30px; }\n',what);
    await title().evaluate(n=>window.__isonimRestoreSelection(n.getAttribute('data-isonim-element-id')));
    await p.waitForTimeout(500);
    const id=await p.evaluate(()=>{const v=globalThis.__isonimEditorVm.inspector.selectedElement.value.id;return typeof v==='string'?v:String.fromCharCode(...v);});
    assert.equal(id,await title().getAttribute('data-isonim-element-id'),what+': the title is selected');
    // The title's own read may wait too; only one selection's wait is held.
    const before=await captures();
    await finish();
    await p.waitForTimeout(1000);
    assert.ok(await captures()<=before+1,what+': at most the new selection is read');
    assert.equal(await p.evaluate(()=>{const v=globalThis.__isonimEditorVm.inspector.selectedElement.value.id;return typeof v==='string'?v:String.fromCharCode(...v);}),id,what+': the selection stays');
    assert.equal(await listeners(),0,what+': no listener is left');
    cases.push(what+': the first selection is not read again');
  }
  const spin='@keyframes rereadspin { from { opacity: 1; } to { opacity: 0.4; } }\n.destination-card > p { animation: rereadspin 1s linear infinite; }\n.destination-card > p:hover { padding-bottom: 80px; }\n';
  {
    const what='an endless animation';
    const rest=await withheldNow(spin,what);
    await assertPoll(()=>again.isVisible(),true,what+': the endless one offers Read again');
    assert.match((await note.textContent())||'',/^Not measured: /,what+': the reason is beside the action');
    const before=await captures();
    await p.waitForTimeout(2500);
    assert.equal(await captures(),before,what+': it is not polled');
    // By keyboard, the rule still in force: the action stays, with the focus.
    await again.focus();await p.keyboard.press('Enter');
    await assertPoll(captures,before+1,what+': Enter reads again');
    assert.equal((await captured()).height,'',what+': still left out while hovered');
    assert.ok(await again.evaluate(n=>n===document.activeElement),what+': the focus stays on the action');
    // With nothing hovered the rule changes nothing: the height is read.
    await p.mouse.move(2,2);
    await assertPoll(()=>text().evaluate(n=>n.matches(':hover')),false,what+': the pointer left');
    await p.keyboard.press('Space');
    await assertPoll(async()=>(await captured()).height,rest,what+': Space reads the height');
    assert.equal(await note.isVisible(),false,what+': the action goes');
    assert.equal(await note.getByRole('status',{includeHidden:true}).textContent(),'Read again: every value is measured.',what+': the outcome is said');
    assert.ok(await p.evaluate(()=>document.activeElement?.hasAttribute('data-inspector-section-list')),what+': the focus stays in the inspector');
    assert.notEqual(await p.evaluate(()=>getComputedStyle(document.activeElement).outlineStyle),'none',what+': the focus is visible there');
    cases.push(what+': Read again is offered with the reason, and works by keyboard');
  }
  {
    const what='an endless and an ending animation';
    await withheldNow(spin.replace('.destination-card > p {','.destination-card > p { transition: padding-bottom 120s linear;'),what);
    assert.equal(await note.isVisible(),false,what+': the ending one is awaited');
    const before=await captures();
    await text().evaluate(n=>{for(const a of n.getAnimations())if(a.transitionProperty)a.finish();});
    await assertPoll(captures,before+1,what+': read when the ending one has ended');
    await again.waitFor();
    assert.equal((await captured()).height,'',what+': the endless one still keeps the height out');
    cases.push(what+': one automatic read, then Read again');
  }
  {
    const what='a paused transition';
    await withheldNow(slow,what);
    await text().evaluate(n=>{for(const a of n.getAnimations())a.pause();});
    await recapture(card);
    await assertPoll(()=>again.isVisible(),true,what+': the paused one offers Read again');
    cases.push(what+': does not end by itself, so Read again is offered');
  }
  {
    // An entrance that has finished and still applies.
    const what='an animation held at its end';
    await withheldNow('@keyframes rereadenter { from { opacity: 0.4; } to { opacity: 1; } }\n.destination-card > p { animation: rereadenter 50ms linear forwards; }\n.destination-card > p:hover { padding-bottom: 80px; }\n',what);
    assert.deepEqual(await text().evaluate(n=>n.getAnimations().map(a=>a.playState)),['finished'],what+': it has finished');
    assert.ok(await again.isVisible(),what+': the held one offers Read again at once');
    cases.push(what+': Read again is offered');
  }
  {
    const what='a page that restarts its transition';
    await open('.destination-card > p { transition: padding-bottom 120s linear; }\n.destination-card > p:hover { padding-bottom: 80px; }\n.destination-card > p.b:hover { padding-bottom: 60px; }\n',card);
    await text().evaluate(n=>n.addEventListener('transitionend',()=>{n.classList.toggle('b');window.__rereadRestarts=(window.__rereadRestarts||0)+1;}));
    const at=await pointOn(text());
    await p.mouse.move(at.x,at.y);
    await assertPoll(()=>text().evaluate(n=>n.getAnimations().length>0),true,what+': it runs');
    await recapture(card);
    const before=await captures();
    for(let i=0;i<6;i++){await finish();await p.waitForTimeout(600);}
    assert.ok(await text().evaluate(()=>window.__rereadRestarts)>=5,what+': it restarts at each end');
    assert.equal(await captures(),before+3,what+': three automatic reads, no more');
    await again.waitFor();
    assert.equal(await listeners(),0,what+': no listener is left after them');
    cases.push(what+': is read three times, then Read again is offered');
  }
  {
    const what='view mode while a read is awaited';
    await withheldNow(slow,what);
    // Not with the pointer, whose leaving would end the transition.
    await p.getByRole('button',{name:'Switch to view mode'}).evaluate(n=>n.click());
    await assertPoll(listeners,0,what+': leaving edit mode removes its listeners');
    const before=await captures();
    await p.waitForTimeout(1500);
    assert.equal(await captures(),before,what+': nothing is read');
    cases.push(what+': its listeners are gone');
  }
  {
    const what='the preview reloaded while a read is awaited';
    await withheldNow(slow,what);
    assert.ok(await listeners()>0,what+': control: its end is listened for');
    await p.evaluate(()=>{const f=document.querySelector('iframe[title="Editable component preview"]');window.__rereadOldDocument=f.contentDocument;f.srcdoc=f.srcdoc+'\n';});
    await assertPoll(()=>p.evaluate(()=>{const d=document.querySelector('iframe[title="Editable component preview"]').contentDocument;return d!==window.__rereadOldDocument&&d.readyState==='complete'&&!!d.querySelector('[data-testid="component-edit-preview"]');}),true,what+': it reloaded');
    await p.mouse.move(2,2);
    await p.waitForTimeout(1500);
    // The new document may wait for an animation of its own.
    assert.equal(await p.evaluate(()=>window.__rereadAnimationListeners.filter(([a])=>a.effect?.target?.ownerDocument===window.__rereadOldDocument).length),0,what+': none of its listeners is left');
    cases.push(what+': its listeners are gone');
  }
  {
    const what='a draft begun while a look-up waits for a write';
    await withheldNow(spin,what);
    await again.waitFor();
    await p.mouse.move(2,2);
    // Taken out and put back by the page: the read its going ends in fails,
    // so the next press has to look the element up.
    await card().evaluate(async n=>{const parent=n.parentNode,next=n.nextSibling;n.remove();await new Promise(done=>setTimeout(done,500));parent.insertBefore(n,next);});
    // Of the reads, those that select the element anew, as a look-up's does.
    await p.evaluate(()=>{window.__rereadSelections=0;window.addEventListener('isonim-preview-element-selected',e=>{if(!e.detail.again)window.__rereadSelections++;});});
    const selections=()=>p.evaluate(()=>window.__rereadSelections);
    const pending=()=>p.evaluate(()=>window.__isonimEditor.pendingSourceEdits());
    const edited=p.getByLabel('Padding left',{exact:true}),field=p.getByLabel('Padding right',{exact:true});
    await edited.focus();await p.keyboard.press('ControlOrMeta+A');await p.keyboard.type('60');await p.keyboard.press('Enter');
    await assertPoll(pending,1,what+': the edit waits to be written');
    // Written below, not by the clock.
    await p.evaluate(()=>clearTimeout(window.__isonimAutoSaveTimer));
    const before=await captures();
    await again.focus();await p.keyboard.press('Enter');
    await assertPoll(()=>note.getByRole('status').textContent(),'Reading again...',what+': the press is held by the write');
    await field.focus();await p.keyboard.press('ControlOrMeta+A');await p.keyboard.type('37');
    assert.equal(await pending(),1,what+': control: still not written');
    assert.equal(await captures(),before,what+': control: nothing is read before the write');
    assert.equal(await p.evaluate(()=>window.__isonimEditor.save()),'',what+': the write is accepted');
    await assertPoll(pending,0,what+': the edit is written');
    await p.waitForTimeout(1000);
    assert.equal(await selections(),0,what+': nothing is selected anew under the draft');
    assert.equal(await captures(),before,what+': and nothing is read');
    assert.equal(await field.inputValue(),'37',what+': the draft is intact');
    assert.equal(await focused(),'INPUT:padding-right',what+': the focus is still in it');
    // Left without an edit, whose write would be heard as well.
    await p.keyboard.press('Escape');
    await field.evaluate(n=>n.blur());
    await assertPoll(async()=>(await captured()).height,await height(card()),what+': the look-up reads once the field is left');
    assert.equal(await selections(),1,what+': control: it was a look-up');
    assert.equal(await note.isVisible(),false,what+': the action goes');
    cases.push(what+': the draft and the focus are kept, and the read follows');
  }

  // 5. Read again where the last read's element is gone, in each view that
  // shows a preview: one press finds the element that replaced it, and one
  // that finds none ends with the reason and the button.
  for(const {view,titled,reads,ends} of [
    {view:'the page preview',titled:'Project preview',reads:'one press reads it in the page preview',ends:'one press ends with the reason in the page preview'},
    {view:'the detail view',titled:'Component preview',reads:'one press reads it in the detail view',ends:'one press ends with the reason in the detail view'},
    {view:'the edit view',titled:'Editable component preview',reads:'one press reads it in the edit view',ends:'one press ends with the reason in the edit view'}]){
    const what='an element replaced in '+view;
    pageCard=view==='the page preview';
    await open(spin,title);
    // Edit mode opens a component in the edit view. Its story chosen again
    // shows it in the detail view, and a page's shows the page, still in
    // edit mode.
    if(view==='the detail view')await p.getByRole('button',{name:'Select story DestinationCard / Default'}).click();
    if(pageCard)await p.locator('[aria-label="Select story Pages / Home / Discover"]').first().click();
    // The detail view's frame title goes on with the story's.
    const inner=p.frameLocator('iframe[title^="'+titled+'"]');
    const node=inner.getByTestId('component-edit-preview'),child=node.locator(':scope > p');
    await node.waitFor();
    await assertPoll(()=>p.evaluate(t=>{const f=document.querySelector('iframe[title^="'+t+'"]');return f.getClientRects().length>0&&typeof f.contentWindow.__isonimRestoreSelection;},titled),'function',what+': the view is shown, and selects');
    await p.waitForTimeout(500);
    const rest=await height(node);
    const at=await pointOn(child,titled);
    await p.mouse.move(at.x,at.y);
    await assertPoll(()=>child.evaluate(n=>n.matches(':hover')&&n.getAnimations().length>0),true,what+': the description is hovered and animates');
    await node.evaluate(n=>window.__isonimRestoreSelection(n.getAttribute('data-isonim-element-id')));
    await assertPoll(async()=>(await captured()).height,'',what+': the height is left out');
    await again.waitFor();
    await p.mouse.move(2,2);
    // As a page that renders the element anew.
    await node.evaluate(n=>n.replaceWith(n.cloneNode(true)));
    await p.waitForTimeout(500);
    assert.equal((await captured()).height,'',what+': control: not read by itself');
    await again.focus();await p.keyboard.press('Enter');
    await assertPoll(async()=>(await captured()).height,rest,what+': '+reads);
    assert.equal(await note.isVisible(),false,what+': the action goes');
    if(pageCard){
      // A page restores no selection after a reload.
      const again2=await pointOn(child,titled);
      await p.mouse.move(again2.x,again2.y);
      await assertPoll(()=>child.evaluate(n=>n.matches(':hover')),true,what+': hovered again');
      await node.evaluate(n=>window.__isonimRestoreSelection(n.getAttribute('data-isonim-element-id')));
      await again.waitFor();
      await p.mouse.move(2,2);
      await p.evaluate(t=>{window.__rereadDocument=document.querySelector('iframe[title^="'+t+'"]').contentDocument;},titled);
      await p.getByRole('button',{name:'Switch to view mode'}).click();
      await p.getByRole('button',{name:'Switch to edit mode'}).click();
      await assertPoll(()=>p.evaluate(t=>{const f=document.querySelector('iframe[title^="'+t+'"]');return f.contentDocument!==window.__rereadDocument&&typeof f.contentWindow.__isonimRestoreSelection;},titled),'function',what+': edit mode is back, in a new document');
      await again.waitFor();
      await again.focus();await p.keyboard.press('Enter');
      await assertPoll(async()=>(await captured()).height,rest,what+': read again after view mode');
    }
    // And one that is gone for good.
    const hover=await pointOn(child,titled);
    await p.mouse.move(hover.x,hover.y);
    await assertPoll(()=>child.evaluate(n=>n.matches(':hover')),true,what+': hovered');
    await node.evaluate(n=>window.__isonimRestoreSelection(n.getAttribute('data-isonim-element-id')));
    await again.waitFor();
    await p.mouse.move(2,2);
    await node.evaluate(n=>n.remove());
    for(const press of ['first','second']){
      await p.waitForTimeout(300);
      await again.focus();await p.keyboard.press('Enter');
      await assertPoll(async()=>/^Read again\. Not measured: /.test(await note.getByRole('status').textContent()),true,what+', the '+press+' press: '+ends);
      assert.ok(await again.isVisible(),what+', the '+press+' press: the button stays');
    }
    cases.push(what+': one press reads it again; with none in its place it ends with the reason');
  }

  assert.deepEqual(errors,[]);
  console.log('Capture size at rest GUI passed:',pub,cases.length);
  for(const c of cases)console.log(' -',c);
} finally {
  if(browser)await browser.close();
  await new Promise(resolve=>server.close(resolve));
}
