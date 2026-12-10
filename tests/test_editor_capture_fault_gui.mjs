/** A read of the preview at rest that cannot put the page back is reported
 * in the editor's own status bar, in plain words, with a Reload preview
 * action; later reads of that page are refused with the reason until the
 * preview is reloaded; and a scroll position alone that cannot be put back
 * is reported without dropping the selection (Chromium).
 *
 * isonim-pm issue 2026-11-28-a-capture-that-cannot-restore-the-page-reports-
 * it-only-on-the-preview-console (and its 2026-11-29 related case). Editor
 * spec "Planned interaction parity" (:363-366): a refused edit "restores
 * the control and preview and explains the refusal"; "Saving": a refusal
 * appears in the status bar as an alert carrying the full text in `title`;
 * "Layers": elements are named as the Layers panel names its rows.
 *
 * 1. A click on the card's title whose read leaves a rule changed: the title
 *    is not selected (the preview's selection outline stays on the card,
 *    the inspector keeps the card), the status bar names the title as its
 *    Layers row does and the rule as written, and offers Reload preview.
 * 2. The next click, with page code no longer refusing and the rule put
 *    back by hand, is still refused with the reason: the page was left
 *    changed, and only a reload is known to put it back.
 * 3. Reload preview withdraws the notice, the card is selected again on the
 *    fresh document, and a click on the title selects it.
 * 4. A scroll container (in the document, then in an open shadow root) whose
 *    position the read cannot put back: the card is still selected with its
 *    values at rest, and the status bar names the container as Layers does
 *    (the shadow root's, by the element it is inside), with no reload.
 * 5. A reload of the preview by other means (the frame's srcdoc set by other
 *    code, page code reloading itself) also withdraws a report the old
 *    document made, and the fresh page is not treated as changed: a Layers
 *    pick selects with no alert and an inspector edit is written.
 * 6-10. After a fault, a selection from Layers, the status-bar breadcrumb (7,
 *    from the title's ancestor segment) or the keyboard keeps the editor's own selection and the values the
 *    preview read; a double-click starts no text editing; an inspector edit
 *    is refused with the reason and writes nothing. Reloaded, they work.
 * 11. In comment mode a refused selection opens no comment popup.
 * 12-13. View mode, and another story and back, replace the document and
 *    withdraw the notice although no bridge announces it.
 *
 * No mocks. The host (`tests/helpers/editor_shorthand_order_workspace.nim`)
 * is the editor example with its real writer, preview document and browser
 * selection bridge. The page is served by a plain static file server started
 * here; external requests are aborted so the run is offline. What the
 * editor receives from the preview is read by a listener in the editor page
 * registered after the editor's own, which only counts the events.
 *
 * Stand-ins, which are page code the editor's bridge must survive (a page
 * may wrap CSSOM setters and scrolling), and the only way to reach the fault
 * paths from a real page; none of the code under test is replaced: in 1 the
 * preview document's `CSSStyleRule.prototype.selectorText` setter refuses,
 * during one click, to put a held state selector back; in 4
 * `Element.prototype.scrollTo` throws and the container's `scrollTop` setter
 * ignores assignments.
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
const pub=mkdtempSync(path.join(process.env.ISONIM_POPUP_ARTIFACTS||tmpdir(),'capture-fault-'));
copyFileSync(bundle,pub+'/editor.js');
for(const [from,to] of [['node_modules/fabric/dist/index.min.js','fabric.min.js'],['node_modules/paper/dist/paper-core.min.js','paper-core.min.js'],['node_modules/svgo/dist/svgo.browser.js','svgo.browser.js']])copyFileSync(repo+'/'+from,pub+'/'+to);
const index=readFileSync(repo+'/src/isonim/editor/index.html','utf8');
let rule='',extraCss='';
const page=()=>index.replace('<script src="editor.js"></script>','<script>window.__isonimShorthandCardRule='+JSON.stringify(rule)+';window.__isonimShorthandExtraCss='+JSON.stringify(extraCss)+';</script><script src="editor.js"></script>');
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
  const frame=()=>p.frameLocator('iframe[data-component-project-frame="true"]');
  const card=()=>frame().getByTestId('component-edit-preview');
  const notice=p.locator('[data-preview-capture-fault]');
  const said=()=>notice.locator('[data-preview-capture-fault-message]').textContent();
  const reload=p.getByRole('button',{name:'Reload preview'});
  const selectedRow=()=>p.locator('[data-scene-graph-row][data-selected="true"]').getAttribute('aria-label');
  const selectedInPreview=()=>frame().locator('[data-isonim-selected="true"]').evaluate(n=>n.getAttribute('data-testid')||n.className);
  const inspected=()=>p.evaluate(()=>{const v=globalThis.__isonimEditorVm.inspector.selectedElement.value;const str=(x)=>typeof x==='string'?x:String.fromCharCode(...x);return str(v.id);});
  const captures=()=>p.evaluate(()=>window.__faultSelected);
  async function assertPoll(read,expected,what){
    const deadline=Date.now()+20000;let last;
    while(Date.now()<deadline){last=await read();try{assert.deepEqual(last,expected);return;}catch{}await p.waitForTimeout(100);}
    assert.deepEqual(last,expected,what);
  }
  // A point inside ``locator``'s element that is not covered by another
  // element, in the editor page's pixels.
  async function pointOn(locator){
    const inner=await locator.evaluate(n=>{const r=n.getBoundingClientRect();for(let y=r.top+2;y<r.bottom;y+=2)for(let x=r.left+2;x<r.right;x+=2)if(document.elementFromPoint(x,y)===n)return {x,y};return null;});
    assert(inner,'no free point on the element');
    const f=await p.evaluate(()=>{const n=document.querySelector('iframe[data-component-project-frame="true"]');const r=n.getBoundingClientRect();return {x:r.x,y:r.y,s:r.width/n.contentWindow.innerWidth};});
    return {x:f.x+inner.x*f.s,y:f.y+inner.y*f.s};
  }
  async function open(startRule,css=''){
    rule=startRule;extraCss=css;await p.goto(origin+'/');
    await p.getByRole('button',{name:'Open Components section'}).click();
    await p.getByRole('button',{name:'Toggle DestinationCard stories'}).click();
    await p.getByRole('button',{name:'Select story DestinationCard / Default'}).click();
    await p.getByRole('button',{name:'Switch to edit mode'}).click();
    await card().waitFor();
    const at=await pointOn(card());
    await p.mouse.click(at.x,at.y);
    await frame().locator('[data-isonim-selected="true"]').waitFor();
    await p.waitForTimeout(300);
    await p.evaluate(()=>{window.__faultSelected=0;window.addEventListener('isonim-preview-element-selected',()=>window.__faultSelected++);});
  }
  // The card's title: the first leaf element inside it with text.
  const title=()=>card().locator('xpath=.//*[not(*) and normalize-space()][1]');

  // 1-3.
  {
    await open('padding: 16px;','.destination-card:hover { padding-top: 18px; }\n');
    assert.equal(await selectedInPreview(),'component-edit-preview','the card is selected');
    const cardId=await inspected();
    await card().evaluate(()=>{
      const d=Object.getOwnPropertyDescriptor(CSSStyleRule.prototype,'selectorText');window.__faultRefuse=false;
      Object.defineProperty(CSSStyleRule.prototype,'selectorText',{configurable:true,get(){return d.get.call(this);},set(v){
        if(window.__faultRefuse&&String(d.get.call(this)).includes('isonim-editor-at-rest-state')&&!String(v).includes('isonim-editor-at-rest-state'))return;
        d.set.call(this,v);}});
      window.addEventListener('click',()=>{window.__faultRefuse=!!window.__faultArm;},true);
      window.addEventListener('click',()=>{window.__faultRefuse=false;},false);
      window.__faultArm=true;});
    const at=await pointOn(title());
    await p.mouse.move(at.x,at.y);
    await p.mouse.click(at.x,at.y);
    await notice.waitFor();
    // The title as its Layers row names it.
    const titleLabel=await title().evaluate(n=>window.__isonimSceneGraphWalk(document,{fallbackSource:'',fallbackLine:'',editorIds:new Set()}).labelFor(n));
    await assertPoll(()=>p.locator('[data-scene-graph-row]').evaluateAll((rows,l)=>rows.some(r=>r.getAttribute('aria-label')===l),titleLabel),true,'the title has a Layers row with that name: '+titleLabel);
    assert.match(titleLabel,/“.+”/,'a leaf is named with its text');
    const first='The preview could not be put back after reading '+titleLabel+': the rule .destination-card:hover is left changed, so the preview no longer shows the page as it was. Nothing was selected. Reload the preview to select again.';
    assert.equal(await said(),first,'1: the status bar says what was left changed');
    assert.equal(await notice.getAttribute('title'),first,'1: the full text in title');
    assert.equal(await notice.getAttribute('role'),'alert');
    assert.ok(await reload.isVisible(),'1: Reload preview is offered');
    assert.equal(await p.locator('[data-save-error]').isVisible(),false,'1: not reported as a failed save');
    assert.equal(await captures(),0,'1: no selection reaches the editor');
    assert.equal(await selectedInPreview(),'component-edit-preview','1: the preview keeps the card selected');
    assert.equal(await inspected(),cardId,'1: the inspector keeps the card');
    assert.equal(await card().evaluate(()=>document.adoptedStyleSheets.length),0,'1: the rest of the hold is put back');
    cases.push('a click whose read leaves a rule changed selects nothing, keeps the earlier selection and is reported in the status bar with Reload preview');

    // 2. Page code stops refusing; the test puts the rule back by hand.
    await card().evaluate(()=>{window.__faultArm=false;window.__faultRefuse=false;
      for(const sh of document.styleSheets){try{for(const r of sh.cssRules)if(r.selectorText&&r.selectorText.includes('isonim-editor-at-rest-state'))r.selectorText='.destination-card:hover';}catch(e){}}});
    await p.mouse.click(at.x,at.y);
    await assertPoll(()=>said(),'The preview is still changed: reading '+titleLabel+' could not put back the rule .destination-card:hover. Nothing was selected. Reload the preview to select again.','2: a later click is refused with the reason');
    assert.equal(await captures(),0,'2: still no selection reaches the editor');
    assert.equal(await selectedInPreview(),'component-edit-preview','2: the preview keeps the card selected');
    assert.ok(await reload.isVisible(),'2: Reload preview is still offered');
    cases.push('a later read of the changed page is refused with the reason, even once page code stops refusing');

    // 3.
    await reload.click();
    await assertPoll(()=>notice.isVisible(),false,'3: the reload withdraws the notice');
    await frame().locator('[data-isonim-selected="true"]').waitFor();
    assert.equal(await selectedInPreview(),'component-edit-preview','3: the card is selected on the reloaded preview');
    assert.equal(await card().evaluate(()=>window.__faultArm===undefined&&window.__isonimCaptureFault===undefined),true,'3: a fresh document');
    const before=await captures();
    const again=await pointOn(title());
    await p.mouse.click(again.x,again.y);
    await assertPoll(()=>captures().then(n=>n>before),true,'3: the click reaches the editor');
    await assertPoll(()=>selectedRow(),titleLabel,'3: the title is selected');
    assert.equal(await notice.isVisible(),false,'3: no notice');
    cases.push('Reload preview withdraws the notice, restores the selection on a fresh document and the next click selects');
  }

  // 4. A scroll position the read cannot put back.
  for(const shadow of [false,true]){
    await open('padding: 16px;','.destination-card:focus-within { padding-bottom: 600px; }\n');
    const expectedName=await card().evaluate((n,shadow)=>{
      const h=document.createElement('div');h.className=shadow?'fault-host':'fault-scroller';
      n.parentElement.insertBefore(h,n);let sc;
      if(shadow){const sr=h.attachShadow({mode:'open'});sr.innerHTML='<style>.s{max-height:80px;overflow:auto}</style><div class=s><slot></slot></div>';sc=sr.querySelector('.s');}
      else{h.style.cssText='max-height:80px;overflow:auto';sc=h;}
      h.appendChild(n);
      const i=document.createElement('input');n.appendChild(i);i.focus({preventScroll:true});getComputedStyle(n).height;sc.scrollTop=300;
      window.__faultScroller=sc;
      const o=Element.prototype;o.scrollTo=function(){throw new Error('page scrollTo fails');};
      const d=Object.getOwnPropertyDescriptor(Element.prototype,'scrollTop');
      Object.defineProperty(sc,'scrollTop',{configurable:true,get(){return d.get.call(this);},set(v){}});
      return shadow?'a scroll area inside div.fault-host':'div.fault-scroller';},shadow);
    assert.equal(await card().evaluate(()=>window.__faultScroller.scrollTop),300,(shadow?'shadow: ':'')+'the container is scrolled');
    const cardLabel=await selectedRow();
    const before=await captures();
    // Captured again the way the editor does after a reload: a click would
    // take the focus out of the card first.
    const thrown=await card().evaluate(n=>{try{window.__isonimRestoreSelection(n.getAttribute('data-isonim-element-id'));return '';}catch(e){return String(e);}});
    assert.equal(thrown,'',(shadow?'shadow: ':'')+'the capture completes');
    await assertPoll(()=>captures(),before+1,(shadow?'shadow: ':'')+'the card is still selected');
    await notice.waitFor();
    assert.equal(await said(),'The preview could not scroll '+expectedName+' back to where it was after reading '+cardLabel+'. The values it read are correct, so the element is selected.',(shadow?'shadow: ':'')+'the status bar names the container');
    assert.equal(await reload.isVisible(),false,(shadow?'shadow: ':'')+'an offset alone offers no reload');
    assert.deepEqual(await card().evaluate(()=>window.__isonimCaptureFault.faults),['the scroll position of '+expectedName]);
    // The page is not left changed: the next capture is not refused.
    await card().evaluate(()=>{delete window.__faultScroller.scrollTop;window.__faultScroller.scrollTop=300;});
    await card().evaluate(n=>window.__isonimRestoreSelection(n.getAttribute('data-isonim-element-id')));
    await assertPoll(()=>captures(),before+2,(shadow?'shadow: ':'')+'the next capture is not refused');
    await p.getByRole('button',{name:'Dismiss the preview notice'}).click();
    assert.equal(await notice.isVisible(),false,(shadow?'shadow: ':'')+'Dismiss hides the notice');
    cases.push('a scroll position the read cannot put back'+(shadow?' in an open shadow root':'')+' is reported by the Layers name and the card is still selected');
  }

  // Page code that refuses, during one click, to put a held state selector
  // back (case 1's stand-in), armed until disarm().
  const refuseOnClick=()=>card().evaluate(()=>{
    const d=Object.getOwnPropertyDescriptor(CSSStyleRule.prototype,'selectorText');window.__faultRefuse=false;
    Object.defineProperty(CSSStyleRule.prototype,'selectorText',{configurable:true,get(){return d.get.call(this);},set(v){
      if(window.__faultRefuse&&String(d.get.call(this)).includes('isonim-editor-at-rest-state')&&!String(v).includes('isonim-editor-at-rest-state'))return;
      d.set.call(this,v);}});
    window.addEventListener('click',()=>{window.__faultRefuse=!!window.__faultArm;},true);
    window.addEventListener('click',()=>{window.__faultRefuse=false;},false);
    window.__faultArm=true;});
  const disarm=()=>card().evaluate(()=>{window.__faultArm=false;window.__faultRefuse=false;});
  // A fault on the card's title (as in 1): its Layers name.
  async function faultOnTitle(){
    await refuseOnClick();
    const at=await pointOn(title());
    await p.mouse.move(at.x,at.y);
    await p.mouse.click(at.x,at.y);
    await notice.waitFor();
    await disarm();
    return title().evaluate(n=>window.__isonimSceneGraphWalk(document,{fallbackSource:'',fallbackLine:'',editorIds:new Set()}).labelFor(n));
  }
  const refusedText=(earlier,what)=>'The preview is still changed: reading '+earlier+' could not put back the rule .destination-card:hover. '+what;
  const sources=()=>p.evaluate(()=>JSON.stringify(window.__isonimDemoSources||{}));
  const fieldValue=(name)=>p.getByRole('textbox',{name,exact:true}).inputValue();

  // 6-10. After a fault, a selection from every other surface keeps the
  // editor's own selection (the card, with the values the preview read),
  // and an inspector edit is refused and writes nothing; reloaded, they work.
  {
    await open('padding: 16px;','.destination-card:hover { padding-top: 18px; }\n');
    const layout=p.locator('[data-inspector-section-header="layout"]');
    if((await layout.getAttribute('aria-expanded'))!=='true')await layout.click();
    const toggle=p.getByRole('button',{name:'Show box model controls'});
    if((await toggle.getAttribute('aria-expanded'))!=='true')await toggle.click();
    const cardId=await inspected();
    const cardLabel=await selectedRow();
    const padding=await fieldValue('Padding top');
    assert.equal(padding,'16','the card\'s padding is read');
    const titleLabel=await faultOnTitle();
    const kept=async(what)=>{
      assert.equal(await inspected(),cardId,what+': the inspector keeps the card');
      assert.equal(await selectedRow(),cardLabel,what+': Layers keeps the card');
      assert.equal(await selectedInPreview(),'component-edit-preview',what+': the preview keeps the card');
      assert.equal(await fieldValue('Padding top'),padding,what+': the inspector shows the values read from the card');
      assert.equal(await captures(),0,what+': no selection reaches the editor');
    };
    // 6. Layers: the row of another element.
    const otherLabel=await p.locator('[data-scene-graph-row]').evaluateAll((rows,skip)=>rows.map(r=>r.getAttribute('aria-label')).find(l=>l&&l!==skip[0]&&l!==skip[1]&&/^(p|h\d|span|div)\b/.test(l)),[cardLabel,titleLabel]);
    assert.ok(otherLabel,'another element has a Layers row');
    await p.locator('[data-scene-graph-row][aria-label="'+otherLabel.replace(/"/g,'\\"')+'"]').first().click();
    await assertPoll(()=>said(),refusedText(titleLabel,'Nothing was selected. Reload the preview to select again.'),'6: a Layers selection is refused with the reason');
    await kept('6 Layers');
    cases.push('after a fault, a Layers row selection keeps the editor\'s selection and its values, with the reason');
    // 8. The keyboard: Alt+ArrowRight (the first child) in the editor.
    await p.evaluate(()=>document.activeElement&&document.activeElement.blur&&document.activeElement.blur());
    await p.keyboard.press('Alt+ArrowRight');
    await p.waitForTimeout(400);
    await kept('8 keyboard');
    cases.push('after a fault, a keyboard selection keeps the editor\'s selection');
    // 9. A double-click starts no text editing: on an element no click has
    // reached yet, so the double-click is not part of a repeat-click climb
    // (which leaves editing to the climb) and reaches the editing path.
    const para=card().locator('p').first();
    const at=await pointOn(para);
    await p.mouse.dblclick(at.x,at.y);
    await p.waitForTimeout(400);
    assert.equal(await frame().locator('[contenteditable], [data-isonim-inline-editing]').count(),0,'9: a refused selection starts no text editing');
    await kept('9 double-click');
    cases.push('after a fault, a double-click starts no text editing');
    // 10. An inspector edit is refused and nothing is written.
    const before=await sources();
    const f=p.getByRole('textbox',{name:'Padding top',exact:true});
    await f.click();await f.press('ControlOrMeta+A');await p.keyboard.type('24');await f.press('Enter');
    await assertPoll(()=>said(),refusedText(titleLabel,'Nothing was changed. Reload the preview to edit again.'),'10: the edit is refused with the reason');
    await p.waitForTimeout(2500);
    assert.equal(await sources(),before,'10: nothing is written');
    assert.equal(await p.evaluate(()=>window.__isonimEditor.pendingSourceEdits()),0,'10: nothing is pending');
    assert.equal(await card().evaluate(n=>getComputedStyle(n).paddingTop),'16px','10: the preview does not show it');
    cases.push('after a fault, an inspector edit is refused with the reason and writes nothing');
    // The preview's own declaration runtime, which any other edit path
    // (undo, redo, a replayed declaration) reaches, decides nothing from the
    // changed rules either: it shows nothing and refuses a local edit with
    // the reason.
    // An override rule for a condition that does not apply here, beside the
    // card's rule, so that the runtime would find a value if it looked.
    const addOverride=()=>card().evaluate(()=>{for(const sh of document.styleSheets){let rules;try{rules=sh.cssRules;}catch(e){continue;}
      for(const r of rules)if(r.selectorText==='.destination-card'){sh.insertRule('@media (min-width: 100000px) { .destination-card { padding-top: 21px; } }',sh.cssRules.length);return true;}}return false;});
    const overrideValue=()=>card().evaluate(n=>window.__isonimOverrideValue(n.getAttribute('data-isonim-element-id'),'','padding-top','(min-width: 100000px)'));
    assert.equal(await addOverride(),true,'10: the override rule is added');
    const runtime=await card().evaluate(n=>{const id=n.getAttribute('data-isonim-element-id');
      const shown=window.__isonimSetDeclaration(id,'','padding-top','30px','sskSharedClass','','','');
      return {shown,padding:getComputedStyle(n).paddingTop,refusal:window.__isonimLocalDeclarationRefusal(id,'','padding-top'),
        override:window.__isonimOverrideValue(id,'','padding-top','(min-width: 100000px)'),changed:String(window.__isonimPreviewChanged||'')};});
    assert.deepEqual(runtime,{shown:false,padding:'16px',refusal:runtime.changed,override:'',changed:runtime.changed},'10: the declaration runtime refuses: '+JSON.stringify(runtime));
    assert.equal(runtime.changed,refusedText(titleLabel,'Nothing was changed. Reload the preview to edit again.'),'10: with the reason');
    cases.push('after a fault, the preview\'s declaration runtime shows nothing and refuses a local edit with the reason');
    // Reloaded: the keyboard selects again (the control for 8).
    await reload.click();
    await frame().locator('[data-isonim-selected="true"]').waitFor();
    await assertPoll(()=>inspected(),cardId,'reloaded: the card is selected');
    await p.evaluate(()=>document.activeElement&&document.activeElement.blur&&document.activeElement.blur());
    await p.keyboard.press('Alt+ArrowRight');
    await assertPoll(()=>inspected().then(id=>id!==cardId),true,'reloaded: the keyboard selects the first child');
    cases.push('reloaded, the keyboard selects again');
    // The control for the override check: on the reloaded page the runtime
    // finds the override rule's value.
    assert.equal(await addOverride(),true,'reloaded: the override rule is added');
    assert.equal(await overrideValue(),'21px','reloaded: the runtime reads the override rule');
    cases.push('reloaded, the declaration runtime reads an override rule again (control for 10)');
  }

  // 7. The status bar breadcrumb: with the title selected, the card is its
  // ancestor's segment; a fault on another element, then that segment.
  {
    await open('padding: 16px;','.destination-card:hover { padding-top: 18px; }\n');
    const t=await pointOn(title());
    await p.mouse.click(t.x,t.y);
    const titleName=await title().evaluate(n=>window.__isonimSceneGraphWalk(document,{fallbackSource:'',fallbackLine:'',editorIds:new Set()}).labelFor(n));
    await assertPoll(()=>selectedRow(),titleName,'7: the title is selected');
    await p.waitForTimeout(500);
    const selections=await captures();
    const titleId=await inspected();
    const titleRow=await selectedRow();
    const crumb=p.locator('[data-breadcrumb-state="ancestor"][data-breadcrumb-id]').last();
    assert.ok(await crumb.count(),'7: the breadcrumb has an ancestor segment');
    await refuseOnClick();
    const other=card().locator('p').first();
    const o=await pointOn(other);
    await p.mouse.move(o.x,o.y);
    await p.mouse.click(o.x,o.y);
    await notice.waitFor();
    await disarm();
    const otherLabel=await other.evaluate(n=>window.__isonimSceneGraphWalk(document,{fallbackSource:'',fallbackLine:'',editorIds:new Set()}).labelFor(n));
    await p.getByRole('button',{name:'Dismiss the preview notice'}).click();
    await crumb.click();
    await assertPoll(()=>notice.isVisible(),true,'7: the refusal shows the dismissed notice again');
    assert.match(await said(),new RegExp('^The preview is still changed: reading '+otherLabel.replace(/[.*+?^${}()|[\]\\]/g,'\\$&')+' could not put back the rule \\.destination-card:hover\\. Nothing was selected\\.'),'7: a breadcrumb selection is refused with the reason');
    assert.equal(await inspected(),titleId,'7: the inspector keeps the title');
    assert.equal(await selectedRow(),titleRow,'7: Layers keeps the title');
    assert.equal(await captures(),selections,'7: no selection reaches the editor');
    cases.push('after a fault, a breadcrumb selection keeps the editor\'s selection, and shows a dismissed notice again');
  }

  // 11. Comment mode: a refused selection opens no comment popup.
  {
    await open('padding: 16px;','.destination-card:hover { padding-top: 18px; }\n');
    await p.getByRole('button',{name:'Switch to comment mode'}).click();
    await card().waitFor();
    await p.waitForTimeout(500);
    await p.evaluate(()=>{window.__faultSelected=0;});
    await faultOnTitle();
    const popup=frame().locator('#isonim-editor-comment-popup');
    assert.equal(await popup.count(),0,'11: the faulted click opens no comment popup');
    const at=await pointOn(title());
    await p.mouse.click(at.x,at.y);
    await assertPoll(()=>said().then(t=>t.startsWith('The preview is still changed')),true,'11: the next click is refused');
    await p.waitForTimeout(300);
    assert.equal(await popup.count(),0,'11: a refused click opens no comment popup');
    cases.push('in comment mode, a refused selection opens no comment popup');
  }

  // 12-13. The document replaced by the editor itself withdraws the notice,
  // with no bridge of its own to announce it: View mode, and another story.
  for(const how of ['view','story']){
    await open('padding: 16px;','.destination-card:hover { padding-top: 18px; }\n');
    await faultOnTitle();
    assert.ok(await reload.isVisible());
    if(how==='view'){
      await p.getByRole('button',{name:'Switch to view mode'}).click();
      await assertPoll(()=>notice.isVisible(),false,'12: View mode withdraws the notice');
      await p.getByRole('button',{name:'Switch to edit mode'}).click();
    }else{
      await p.locator('[aria-label="Select story Pages / Home / Discover"]').first().click();
      await assertPoll(()=>notice.isVisible(),false,'13: another story withdraws the notice');
      await p.getByRole('button',{name:'Select story DestinationCard / Default'}).click();
      await p.waitForTimeout(1500);
      assert.equal(await notice.isVisible(),false,'13: no notice back on returning to the story');
      cases.push('another story and back withdraws the notice');
      continue;
    }
    await card().waitFor();
    await p.waitForTimeout(800);
    assert.equal(await notice.isVisible(),false,'12: no notice back on the replaced document');
    const at=await pointOn(title());
    const before=await captures();
    await p.mouse.click(at.x,at.y);
    await assertPoll(()=>captures().then(n=>n>before),true,'12: the next click selects');
    cases.push('View mode withdraws the notice, and back in Edit mode the next click selects');
  }

  // 5. A new document in the frame that the editor did not make -- the
  // frame's srcdoc set by other code, or page code reloading itself --
  // withdraws the report the old one made, and the fresh page is not
  // treated as changed: a Layers pick selects with no alert and an
  // inspector edit is written.
  for(const how of ['srcdoc','reload']){
    await open('padding: 16px;','.destination-card:hover { padding-top: 18px; }\n');
    const layout=p.locator('[data-inspector-section-header="layout"]');
    if((await layout.getAttribute('aria-expanded'))!=='true')await layout.click();
    const toggle=p.getByRole('button',{name:'Show box model controls'});
    if((await toggle.getAttribute('aria-expanded'))!=='true')await toggle.click();
    const titleLabel=await faultOnTitle();
    assert.ok(await reload.isVisible());
    if(how==='srcdoc')await p.evaluate(()=>{const f=document.querySelector('iframe[data-component-project-frame="true"]');f.srcdoc=f.srcdoc+'<!-- reloaded -->';});
    else await card().evaluate(()=>{setTimeout(()=>location.reload(),0);});
    await assertPoll(()=>notice.isVisible(),false,'5 '+how+': the new document withdraws the notice');
    await card().waitFor();
    await assertPoll(()=>card().evaluate(()=>window.__faultArm===undefined),true,'5 '+how+': a fresh document');
    await p.waitForTimeout(800);
    // A Layers pick selects.
    await assertPoll(()=>p.locator('[data-scene-graph-row]').evaluateAll((rows,l)=>rows.some(r=>r.getAttribute('aria-label')===l),titleLabel),true,'5 '+how+': the title has a Layers row');
    await p.locator('[data-scene-graph-row][aria-label="'+titleLabel.replace(/"/g,'\\"')+'"]').first().click();
    await assertPoll(()=>selectedRow(),titleLabel,'5 '+how+': the Layers pick selects the title');
    await p.waitForTimeout(500);
    assert.equal(await notice.isVisible(),false,'5 '+how+': with no alert');
    // Back on the card, an inspector edit is written.
    const cardRow=await p.locator('[data-scene-graph-row]').evaluateAll(rows=>rows.map(r=>r.getAttribute('aria-label')).find(l=>l&&l.startsWith('article[data-testid=component-edit-preview]')));
    await p.locator('[data-scene-graph-row][aria-label="'+cardRow+'"]').first().click();
    await assertPoll(()=>selectedRow(),cardRow,'5 '+how+': the card is selected again');
    const before=await sources();
    const f=p.getByRole('textbox',{name:'Padding top',exact:true});
    await f.waitFor();
    await f.click();await f.press('ControlOrMeta+A');await p.keyboard.type('26');await f.press('Enter');
    await assertPoll(async()=>(await sources())!==before&&(await sources()).includes('padding-top: 26px'),true,'5 '+how+': the inspector edit is written');
    assert.equal(await notice.isVisible(),false,'5 '+how+': with no alert');
    cases.push('a new document the editor did not make ('+(how==='srcdoc'?'the frame\'s srcdoc set by other code':'page code reloading itself')+') withdraws the report, and on the fresh page a Layers pick selects and an inspector edit is written');
  }

  assert.deepEqual(errors,[]);
  console.log('Capture fault GUI passed:',pub,cases.length);
  for(const c of cases)console.log(' -',c);
} finally {
  if(browser)await browser.close();
  await new Promise(resolve=>server.close(resolve));
}
