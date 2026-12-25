/** A canvas handle drag starts from the element's value at rest, and a
 * context command sends the element's own value at rest: a rule that applies
 * only while the element is hovered, focused or the URL fragment's target,
 * or a transition the pointer leaving the element set going, gives neither
 * a drag's start nor a command's value (Chromium).
 *
 * Editor spec "Visual box model": a drag "moves the side by whole CSS pixels
 * of the preview from its used value" and "Escape, pointer cancellation or
 * the loss of pointer capture ends the drag without an edit and puts back
 * the preview and the fields"; the overlay's spacing and resize handles
 * "follow the same drag contract"; the selection is measured at rest (the
 * capture, `holdAtRest`), so the value a field shows is the element's own.
 * A state's value is not the element's own: a drag from it writes the
 * state's value plus the distance into the element's rule.
 *
 * A state the drag leaves in place still renders: its `min-*`/`max-*`
 * clamps the resize preview but not the edit, and its `zoom` is the scale
 * the handle follows the pointer at. A read at rest that cannot put the page
 * back (page code refusing a selector's restore) starts nothing and sends
 * nothing.
 *
 * Each state case is compared with the same gesture on the same page with no
 * state applying (the control), so the expected value does not depend on the
 * preview's scale: the drag must report the same start to the editor, show
 * the same value while the pointer moves, and write the same rule.
 *
 * While the page runs an animation, a drag or a command that would start
 * from a value a state rule left in force may change is refused with the
 * reason, and a resize is refused only where a running transition could see
 * the trial size or change what it measures; the animations run on either
 * way.
 *
 * No mocks. The host (`tests/helpers/editor_shorthand_order_workspace.nim`)
 * is the editor example with its real writer, preview document and browser
 * selection bridge, with the card rule's `width` mapped. The page is served
 * by a plain static file server started here; external requests (the
 * example page's Tailwind CDN script) are aborted so the run is offline.
 * What the editor receives from the preview is read by a listener in the
 * editor page registered after the editor's own, which only copies the
 * event's detail.
 *
 * One stand-in, in case 9 only: the preview document's
 * `CSSStyleRule.prototype.selectorText` setter is wrapped so that, during
 * one press or click, it refuses to put a held state selector back. That
 * is page code the editor's bridge must survive (a page may wrap CSSOM
 * setters), and it is the only way to reach the read's fault path from a
 * real page; none of the code under test is replaced.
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
const pub=mkdtempSync(path.join(process.env.ISONIM_POPUP_ARTIFACTS||tmpdir(),'canvas-at-rest-'));
copyFileSync(bundle,pub+'/editor.js');
for(const [from,to] of [['node_modules/fabric/dist/index.min.js','fabric.min.js'],['node_modules/paper/dist/paper-core.min.js','paper-core.min.js'],['node_modules/svgo/dist/svgo.browser.js','svgo.browser.js']])copyFileSync(repo+'/'+from,pub+'/'+to);
const index=readFileSync(repo+'/src/isonim/editor/index.html','utf8');
let rule='',extraCss='';
const page=()=>index.replace('<script src="editor.js"></script>','<script>window.__isonimShorthandCardRule='+JSON.stringify(rule)+';window.__isonimShorthandExtraCss='+JSON.stringify(extraCss)+';window.__isonimShorthandMapped="width,height";</script><script src="editor.js"></script>');
const types={'.js':'text/javascript','.html':'text/html'};
const server=createServer((req,res)=>{const url=new URL(req.url,'http://x');const name=url.pathname==='/'?'index.html':url.pathname.slice(1);
  if(name==='index.html'){res.writeHead(200,{'content-type':'text/html'});res.end(page());return;}
  const file=path.join(pub,path.basename(name));if(!existsSync(file)){res.writeHead(404);res.end();return;}
  res.writeHead(200,{'content-type':types[path.extname(file)]||'application/octet-stream'});res.end(readFileSync(file));});
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
const origin='http://127.0.0.1:'+server.address().port;
const foundation='examples/wanderlust/design-system/foundations.css';
const only=(process.env.CANVAS_AT_REST_CASES||'').split(',').filter(Boolean);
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
  const source=()=>p.evaluate(f=>window.__isonimDemoSources?.[f]??'',foundation);
  const cardRule=async()=>(await source()).match(/\.destination-card \{[^}]*\}/)[0];
  const pending=()=>p.evaluate(()=>window.__isonimEditor.pendingSourceEdits());
  const field=(name)=>p.getByRole('textbox',{name,exact:true});
  const states=()=>card().evaluate(n=>[':hover',':focus',':target'].filter(s=>n.matches(s)));
  async function assertPoll(read,expected,what){
    const deadline=Date.now()+20000;let last;
    while(Date.now()<deadline){last=await read();try{assert.deepEqual(last,expected);return;}catch{}await p.waitForTimeout(100);}
    assert.deepEqual(last,expected,what);
  }
  // Waits for the automatic write, then returns the lines of the written
  // file that differ from ``before`` ("nothing" when none do).
  async function written(before){
    const deadline=Date.now()+20000;await p.waitForTimeout(400);
    while(Date.now()<deadline&&(await pending())!==0)await p.waitForTimeout(100);
    await p.waitForTimeout(1500);
    const after=await source();
    if(after===before)return 'nothing';
    const old=before.split('\n');
    return after.split('\n').filter((line,i)=>line!==old[i]).join('\n');
  }
  // The point on the card itself (not a child) the selecting click and the
  // menu's right click use, in the editor page's pixels.
  let at=null;
  async function open(startRule,css=''){
    rule=startRule;extraCss=css;await p.goto(origin+'/');
    await p.getByRole('button',{name:'Open Components section'}).click();
    await p.getByRole('button',{name:'Toggle DestinationCard stories'}).click();
    await p.getByRole('button',{name:'Select story DestinationCard / Default'}).click();
    await p.getByRole('button',{name:'Switch to edit mode'}).click();
    await card().waitFor();
    const inner=await card().evaluate(n=>{const r=n.getBoundingClientRect();for(let y=r.top+3;y<r.bottom;y+=4)for(let x=r.left+3;x<r.right;x+=4)if(document.elementFromPoint(x,y)===n)return {x,y};return null;});
    const f=await p.evaluate(()=>{const n=document.querySelector('iframe[title="Editable component preview"]');const r=n.getBoundingClientRect();return {x:r.x,y:r.y,s:r.width/n.contentWindow.innerWidth};});
    at={x:f.x+inner.x*f.s,y:f.y+inner.y*f.s};
    await p.mouse.click(at.x,at.y);
    await frame().locator('[data-isonim-selected="true"]').waitFor();
    await p.waitForTimeout(300);
    const layout=p.locator('[data-inspector-section-header="layout"]');
    if((await layout.getAttribute('aria-expanded'))!=='true')await layout.click();
    const toggle=p.getByRole('button',{name:'Show box model controls'});
    if((await toggle.getAttribute('aria-expanded'))!=='true')await toggle.click();
    await p.evaluate(()=>{window.__atRestSeen=[];for(const name of ['isonim-preview-box-drag','isonim-preview-direct-manipulation','isonim-preview-spacing-sides'])
      window.addEventListener(name,e=>{const d=e.detail||{};const o={event:name.replace('isonim-preview-','')};for(const k of ['phase','kind','command','property','value','oldValue','start'])if(d[k]!==undefined)o[k]=d[k];window.__atRestSeen.push(o);});});
  }
  const seen=()=>p.evaluate(()=>window.__atRestSeen.splice(0));
  // The state a case puts the card in after the selection, as a person
  // would: the pointer back on the card, the card focused (it is focusable;
  // the selecting click focused it, the inspector's controls took the focus
  // since), or the card made the URL fragment's target.
  async function arrange(state){
    if(state==='hover'){await p.mouse.move(at.x,at.y);await assertPoll(()=>states(),[':hover'],'the pointer is on the card');}
    if(state==='focus')assert.deepEqual(await card().evaluate(n=>{n.tabIndex=0;n.focus();return [':focus'].filter(s=>n.matches(s));}),[':focus'],'the card is focused');
    if(state==='target')assert.deepEqual(await card().evaluate(n=>{n.id='at-rest-target';location.hash='#at-rest-target';return [':target'].filter(s=>n.matches(s));}),[':target'],'the card is the target');
  }
  // A drag of the handle named ``label`` by (dx, dy) editor-page pixels,
  // ended by `up`, `escape` or `lost` (the handle's pointer capture
  // released, as the browser does when it loses it): what the editor was
  // sent, what the preview and ``fieldName`` showed while the pointer moved,
  // and after the end.
  async function drag(label,dx,dy,end,props,fieldName,beforePress,whileMoved){
    const handle=frame().getByLabel(label,{exact:true});
    const box=await handle.boundingBox();assert(box,'no box for '+label);
    const x=box.x+box.width/2,y=box.y+box.height/2;
    const before=await source();
    await p.mouse.move(x,y);
    if(beforePress)await beforePress();
    await p.mouse.down();
    await p.mouse.move(x+dx,y+dy,{steps:4});
    await p.waitForTimeout(150);
    const read=async()=>{const o={};for(const prop of props)o[prop]=await computed(prop);if(fieldName)o.field=await field(fieldName).inputValue();return o;};
    const during=await read();
    if(whileMoved)during.extra=await whileMoved();
    // Where the handle went while the pointer moved by (dx, dy), in the
    // editor page's pixels ("the handle follows the pointer").
    const now=await handle.boundingBox();
    const followed={dx:now.x+now.width/2-x,dy:now.y+now.height/2-y};
    const readout=await frame().locator('#isonim-editor-spacing-measure').evaluate(n=>n.textContent).catch(()=>'');
    if(end==='escape')await p.keyboard.press('Escape');
    if(end==='lost')await handle.evaluate(n=>{for(const id of [1,0,2])try{if(n.hasPointerCapture(id))n.releasePointerCapture(id);}catch(e){}});
    await p.mouse.up();
    await p.mouse.move(2,2);
    const rule=await written(before);
    return {sent:await seen(),during,after:await read(),rule,followed,readout};
  }
  const starts=(sent)=>sent.filter(s=>s.phase==='move').map(s=>s.start);
  const run=(name)=>!only.length||only.includes(name);

  const base='padding: 16px;';
  // 1-4. A margin or padding handle. The control: no state.
  let control=null;
  // (Case filter, CANVAS_AT_REST_CASES: `box` runs 1 and 2, `hoverleave`
  // 3, `bodyhover` 4; each with the control.)
  if(run('box')||run('hoverleave')||run('bodyhover')){
    await open(base);
    control=await drag('Adjust padding top',0,12,'up',['padding-top'],'Padding top');
    assert.ok(starts(control.sent).length>0&&starts(control.sent).every(s=>s===16),'control: the drag starts from 16px: '+JSON.stringify(control.sent));
    const dragged=control.during['padding-top'];
    assert.notEqual(dragged,'16px','control: the drag previews a new value');
    assert.equal(control.during.field+'px',dragged,'control: the field shows the dragged value');
    assert.equal(control.rule,'.destination-card { padding: 16px; padding-top: '+dragged+'; }','control: the release writes the dragged value');
    cases.push('control: a padding drag with no state applying starts from 16px and writes '+dragged);

    // 1. Focused when the drag starts (the press moves the focus to the
    // handle, so the card renders at rest while it is dragged).
    if(run('box'))for(const [state,css] of [['focus','.destination-card:focus { padding-top: 18px; }\n'],
      ['target','.destination-card:target { padding-top: 18px; }\n']]){
      await open(base,css);
      await arrange(state);
      assert.equal(await computed('padding-top'),'18px',state+': the state renders');
      const r=await drag('Adjust padding top',0,12,'up',['padding-top'],'Padding top');
      assert.deepEqual(starts(r.sent),starts(control.sent),state+': the drag starts from the value at rest');
      assert.deepEqual(r.during,control.during,state+': the preview and the field show the value dragged from rest');
      assert.equal(r.rule,control.rule,state+': the release writes the value dragged from rest');
      cases.push(state+': a padding drag starts from the value at rest, previews and writes what the control does');
    }
    // 2. Escape and a lost capture: nothing is written; the field shows the
    // committed value again and the preview what renders (the fragment
    // target's rule still applies, the focus moved to the handle).
    if(run('box'))for(const [state,css,end,after] of [['focus','.destination-card:focus { padding-top: 18px; }\n','escape','16px'],
      ['target','.destination-card:target { padding-top: 18px; }\n','lost','18px'],
      ['target','.destination-card:target { padding-top: 18px; }\n','escape','18px']]){
      await open(base,css);
      await arrange(state);
      const r=await drag('Adjust padding top',0,12,end,['padding-top'],'Padding top');
      assert.deepEqual(starts(r.sent),starts(control.sent),state+' '+end+': the drag starts from the value at rest');
      assert.deepEqual(r.during,control.during,state+' '+end+': the preview shows the value dragged from rest');
      assert.equal(r.rule,'nothing',state+' '+end+': nothing is written');
      assert.deepEqual(r.after,{'padding-top':after,field:'16'},state+' '+end+': the preview and the field are put back');
      cases.push(state+', '+end+': the drag ends without an edit and puts back the preview and the field');
    }
    // 3. The pointer leaves the hovered card for the handle: the hover's
    // leaving transition is in flight at the press, and its frame is not
    // the start (the drag's own transition hold ends it at the value at
    // rest).
    // (The transition's own rule outranks the example's later
    // `.long-tail-card { transition-duration: 0s }`.)
    if(run('hoverleave')){
      await open(base,'.destination-card[data-testid] { transition: padding-top 60s linear; }\n.destination-card:hover { padding-top: 18px; transition: none; }\n');
      await arrange('hover');
      assert.equal(await computed('padding-top'),'18px','hover: the state renders');
      const r3=await drag('Adjust padding top',0,12,'up',['padding-top'],'Padding top',async()=>{
        const flight=await card().evaluate(n=>({running:n.getAnimations().length,top:getComputedStyle(n).paddingTop}));
        assert.ok(flight.running>0&&flight.top!=='16px'&&flight.top!=='18px','hover left: the leaving transition is in flight at the press: '+JSON.stringify(flight));
      });
      assert.deepEqual(starts(r3.sent),starts(control.sent),'hover left: the drag starts from the value at rest, not the transition\'s frame');
      assert.deepEqual(r3.during,control.during,'hover left: the preview shows the value dragged from rest');
      assert.equal(r3.rule,control.rule,'hover left: the release writes the value dragged from rest');
      cases.push('the hover\'s leaving transition in flight at the press is not the start');
    }
    // 4. A hover rule of an ancestor the editor's chrome sits in (`body`)
    // applies all through the drag, the pointer being on the handle: the
    // drag starts from the value at rest, the preview shows the value
    // dragged from it, and Escape shows what renders again.
    if(run('bodyhover'))for(const end of ['up','escape']){
      await open(base,'body:hover .destination-card { padding-top: 18px; }\n');
      await p.mouse.move(at.x,at.y);
      await assertPoll(()=>computed('padding-top'),'18px','body hover: the state renders');
      const r=await drag('Adjust padding top',0,12,end,['padding-top'],'Padding top');
      assert.deepEqual(starts(r.sent),starts(control.sent),'body hover '+end+': the drag starts from the value at rest');
      assert.deepEqual(r.during,control.during,'body hover '+end+': the preview and the field show the value dragged from rest');
      assert.equal(r.rule,end==='up'?control.rule:'nothing','body hover '+end+': the release writes the value dragged from rest');
      // (`drag` moves the pointer off the preview after the end.)
      if(end==='escape')assert.deepEqual(r.after,{'padding-top':'16px',field:'16'},'body hover escape: the preview and the field are put back');
      cases.push('an ancestor\'s hover rule that applies through the drag: '+end);
    }
  }
  // 5. The spacing handle and the resize handle, with a state applying when
  // the drag starts: their handles take no focus, so a focus rule still
  // applies while they are dragged; the value dragged is still the one from
  // rest, and Escape writes nothing. At rest the card's `gap` is `normal`, so
  // the spacing handle drags uniform padding; the focus rule's `gap` must
  // not turn it into a gap drag (which the example writes in its later
  // `.long-tail-card` rule).
  for(const [name,label,dx,dy,prop,writes,css,state] of [
    ['spacing','Adjust selected spacing',0,12,'padding-top','padding','.destination-card:focus { padding: 18px; gap: 20px; }\n','focus'],
    ['resize','Resize selected element',-12,0,'width','width','.destination-card:focus { width: 300px; }\n','focus'],
    ['resize-target','Resize selected element',-12,0,'width','width','.destination-card:target { width: 300px; }\n','target']]){
    if(!run(name))continue;
    await open(base);
    const c=await drag(label,dx,dy,'up',[prop]);
    const moved=c.during[prop];
    assert.match(c.rule,new RegExp(writes+': '+moved.replace('.','\\.')+';'),name+' control: the release writes the dragged value: '+c.rule);
    await open(base,css);
    await arrange(state);
    const r=await drag(label,dx,dy,'up',[prop]);
    assert.deepEqual(r.during,c.during,name+' '+state+': the preview shows the value dragged from rest');
    assert.equal(r.rule,c.rule,name+' '+state+': the release writes what the control writes');
    await open(base,css);
    await arrange(state);
    const shown=await computed(prop);
    const e=await drag(label,dx,dy,'escape',[prop]);
    assert.deepEqual(e.during,c.during,name+' '+state+' escape: the preview shows the value dragged from rest');
    assert.equal(e.rule,'nothing',name+' '+state+' escape: nothing is written');
    if(state==='target')assert.equal(e.after[prop],shown,name+' target escape: the preview shows what renders again');
    cases.push(name+' handle, '+state+': the drag is dragged from the value at rest, and Escape writes nothing');
  }
  // 6. The context menu. Paste styles with nothing copied pastes the card's
  // own value, which is in place: nothing is written. Copy styles copies the
  // value at rest, so pasting it once the state no longer applies writes
  // nothing either; Reset reports the value at rest as what it replaces.
  // ``applies``: the padding the state gives, checked while the item is
  // pressed (the menu covers the pointer and takes the focus, so a rule of
  // the card's own `:hover` or `:focus` no longer applies there; one of an
  // ancestor the editor's chrome sits in, `body`, still does).
  async function menu(command,applies){
    await p.mouse.move(at.x,at.y);
    await p.mouse.click(at.x,at.y,{button:'right'});
    const m=frame().getByRole('menu',{name:'Canvas selection context menu'});
    await m.waitFor();
    const before=await source();
    const item=m.getByRole('menuitem',{name:command,exact:true});
    await item.hover();
    if(applies)await assertPoll(()=>computed('padding-top'),applies,'the state applies at the menu command');
    await item.click();
    const rule=await written(before);
    return {sent:(await seen()).filter(s=>s.event==='direct-manipulation'),rule};
  }
  const context=(sent)=>sent.map(s=>({command:s.command,property:s.property,value:s.value,oldValue:s.oldValue}));
  if(run('menu')){
    await open(base);
    const c=await menu('Paste styles');
    assert.deepEqual(context(c.sent),[{command:'paste-styles',property:'padding',value:'16px',oldValue:'16px'}],'control: paste sends the card\'s own padding');
    assert.equal(c.rule,'nothing','control: pasting the value in place writes nothing');
    cases.push('control: Paste styles with nothing copied sends and keeps 16px');
    for(const [state,css] of [['target','.destination-card:target { padding: 18px; }\n'],
      ['hover','body:hover .destination-card { padding: 18px; }\n'],
      ['focus','body:focus-within .destination-card { padding: 18px; }\n']]){
      await open(base,css);
      if(state==='target')await arrange(state);
      const r=await menu('Paste styles','18px');
      assert.deepEqual(context(r.sent),context(c.sent),state+': paste sends the value at rest');
      assert.equal(r.rule,c.rule,state+': nothing is written');
      cases.push(state+': Paste styles with nothing copied sends the value at rest and writes nothing');
    }
    await open(base,'.destination-card:target { padding: 18px; }\n');
    await arrange('target');
    const copy=await menu('Copy styles','18px');
    assert.deepEqual(context(copy.sent),[{command:'copy-styles',property:'padding',value:'16px',oldValue:'16px'}],'target: copy sends the value at rest');
    await card().evaluate(()=>{location.hash='';});
    await assertPoll(async()=>(await states()).includes(':target'),false,'the card is no longer the target');
    const paste=await menu('Paste styles');
    assert.deepEqual(context(paste.sent),[{command:'paste-styles',property:'padding',value:'16px',oldValue:'16px'}],'target: the copied value is the value at rest');
    assert.equal(paste.rule,'nothing','target: pasting the copy writes nothing');
    cases.push('target: Copy styles copies the value at rest');
    await open(base,'.destination-card:target { padding: 18px; }\n');
    await arrange('target');
    const reset=await menu('Reset','18px');
    assert.deepEqual(context(reset.sent),[{command:'reset',property:'padding',value:'0px',oldValue:'16px'}],'target: Reset replaces the value at rest');
    cases.push('target: Reset reports the value at rest as what it replaces');
    // Paste over another value: what it replaces is the value from before
    // the paste, not the pasted one.
    await open(base,'.destination-card:target { padding: 18px; }\n');
    await arrange('target');
    await menu('Copy styles');
    await card().evaluate((n)=>{location.hash='';n.style.setProperty('padding','20px');});
    const over=await menu('Paste styles');
    assert.deepEqual(context(over.sent),[{command:'paste-styles',property:'padding',value:'16px',oldValue:'20px'}],'paste reports what it replaces');
    cases.push('Paste styles reports the value it replaces');
  }

  // 7. A resize under a `min-*` or `max-*` that only a state sets, which
  // the drag leaves in place (the fragment target; the card's focus, which
  // the resize handle does not take): the limit clamps the preview while it
  // applies, but the edit writes the request clamped by the limits at rest,
  // as the drag with no state does.
  if(run('clamp')){
    const controls={};
    for(const dx of [-12,-60]){
      await open(base);
      controls[dx]=await drag('Resize selected element',dx,0,'up',['width']);
      assert.match(controls[dx].rule,/width: \d+px;/,'clamp control '+dx+': the release writes a width: '+controls[dx].rule);
    }
    for(const [what,css,state,dx,shown,limit] of [
      ['target min-width','.destination-card:target { min-width: 500px; }\n','target',-12,'500px','min-width'],
      ['focus min-width','.destination-card:focus { min-width: 500px; }\n','focus',-12,'500px','min-width'],
      ['target max-width !important','.destination-card:target { max-width: 300px !important; }\n','target',-60,'300px','max-width'],
      ['body hover min-width','body:hover .destination-card { min-width: 500px; }\n','pointer',-12,'500px','min-width']]){
      await open(base,css);
      if(state==='pointer')await p.mouse.move(at.x,at.y);
      else await arrange(state);
      const r=await drag('Resize selected element',dx,0,'up',['width']);
      assert.equal(r.during.width,shown,what+': the state\'s limit clamps the preview');
      assert.equal(r.rule,controls[dx].rule,what+': the release writes what the drag with no state writes');
      assert.equal(r.readout,'width: '+controls[dx].during.width+' (shown '+shown+' under a state\'s '+limit+')',what+': the readout names the value the edit writes and the state\'s limit');
      cases.push(what+': a state\'s limit clamps the preview, not the edit');
    }
    // The limits at rest clamp the edit: the card's own max-width (it is
    // held at 420px) and a min-width at rest. A state that raises the
    // max or lowers the min lets the preview past the clamp, but the edit
    // keeps it, and the readout names both. (The min-width rule is a more
    // specific one than the card rule, so the writer still writes the card
    // rule; its `:target` form outranks it. The card's max-width is inline,
    // so only an `!important` state rule raises it.)
    const atRestMin='.destination-card[data-testid] { min-width: 410px; }\n';
    for(const [what,css,state,dx,written,clamp,stateLimit,stateShown] of [
      ['at-rest max-width','','',30,'nothing','max-width',''],
      ['at-rest min-width',atRestMin,'',-30,'410px','min-width',''],
      ['target raises the max-width','.destination-card:target { max-width: 500px !important; }\n','target',30,'nothing','max-width','max-width'],
      ['target lowers the min-width',atRestMin+'.destination-card[data-testid]:target { min-width: 300px; }\n','target',-30,'410px','min-width','min-width'],
      // A state's min-width between the at-rest max clamp and the request:
      // the same sizes a raised max gives, but the state changed the
      // min-width, and the readout says so.
      ['target min-width past the at-rest max','.destination-card:target { min-width: 450px; }\n','target',30,'nothing','max-width','min-width','450'],
      // A state that changes both limits: the note names the one that
      // lets the box where it is shown -- the raised max-width when the box
      // grows between them, the lowered min-width when it shrinks.
      ['target changes both, growing','.destination-card:target { min-width: 450px; max-width: 500px !important; }\n','target',30,'nothing','max-width','max-width',''],
      ['target changes both, shrinking',atRestMin+'.destination-card[data-testid]:target { min-width: 300px; max-width: 380px !important; }\n','target',-30,'410px','min-width','min-width','']]){
      await open(base,css);
      if(state)await arrange(state);
      const r=await drag('Resize selected element',dx,0,'up',['width']);
      const m=/^width: (\d+)px \(clamped from (\d+)px by ([a-z-]+)\)(?: \(shown (\d+)px under a state's ([a-z-]+)\))?$/.exec(r.readout);
      assert.ok(m,what+': the readout names the clamp: '+r.readout);
      const [,value,requested,by,shownPx,under]=m;
      const held=written==='nothing'?'420':written.replace('px','');
      assert.equal(value,held,what+': the readout\'s value is the clamp at rest: '+r.readout);
      assert.ok(dx>0?Number(requested)>Number(held):Number(requested)<Number(held),what+': the request is past the clamp: '+r.readout);
      assert.equal(by,clamp,what+': the readout names the limit at rest');
      if(stateLimit){
        assert.equal(under,stateLimit,what+': the readout names the state\'s limit: '+r.readout);
        const expected=stateShown||requested;
        assert.equal(shownPx,expected,what+': the preview size the readout names');
        assert.equal(r.during.width,expected+'px',what+': the preview shows the state\'s size');
        assert.equal(r.readout,'width: '+held+'px (clamped from '+requested+'px by '+clamp+') (shown '+expected+'px under a state\'s '+stateLimit+')',what+': the full readout');
      }else{
        assert.equal(under,undefined,what+': no state applies: '+r.readout);
        assert.equal(r.during.width,held+'px',what+': the preview shows the clamp');
      }
      assert.equal(r.rule,written==='nothing'?'nothing':'.destination-card { padding: 16px; width: '+written+'; }',what+': the release writes the clamp at rest');
      cases.push(what+': the edit is clamped by the limit at rest'+(stateLimit?', the preview by the state':''));
    }
    // Limits in a unit that is not pixels (a percentage of the containing
    // block, the body's content box): the readout names the limit the box
    // is held at by the limits' used sizes as shown, not by the numbers
    // they are written with. 40% of the body is past the request, so the
    // state's min-width holds the box; a 25% max-width at rest whose body
    // a state narrows (with a min-width the state also sets) holds it at
    // the narrowed 25%.
    for(const [what,css,dx,limit] of [
      ['target percentage min-width','.destination-card:target { min-width: 40%; max-width: 600px !important; }\n',30,'min-width'],
      ['target narrows the parent of a percentage max-width','.destination-card[data-testid] { max-width: 25% !important; }\n'+
        'body:has(> .destination-card:target) { padding-right: 600px !important; }\n.destination-card[data-testid]:target { min-width: 100px; }\n',30,'max-width']]){
      await open(base,css);
      await arrange('target');
      const live=await card().evaluate(n=>({body:parseFloat(getComputedStyle(document.body).width)}));
      const r=await drag('Resize selected element',dx,0,'up',['width']);
      const m=/^width: (\d+)px \(clamped from (\d+)px by max-width\) \(shown (\d+)px under a state's ([a-z -]+)\)$/.exec(r.readout);
      assert.ok(m,what+': the readout: '+r.readout);
      const [,value,requested,shownPx,named]=m;
      assert.equal(String(Math.round(parseFloat(r.during.width))),shownPx,what+': the readout names the size shown ('+r.during.width+')');
      const expectShown=limit==='min-width'?Math.round(0.4*live.body):Math.round(0.25*live.body);
      assert.ok(Math.abs(Number(shownPx)-expectShown)<=1,what+': the box is held at the state\'s used '+limit+' ('+expectShown+'px): '+r.readout);
      assert.ok(Number(requested)>Number(value),what+': the request is past the clamp at rest');
      assert.equal(r.readout,'width: '+value+'px (clamped from '+requested+'px by max-width) (shown '+shownPx+'px under a state\'s '+limit+')',what+': the full readout names '+limit);
      assert.equal(named,limit);
      assert.equal(r.rule,'nothing',what+': nothing is written (the box at rest is at its clamp)');
      cases.push(what+': the readout names the '+limit+' by its used size');
    }
    // While a state's limit holds the preview, the readout measures the
    // limits as shown with trial sizes at every move; the scroll offsets
    // inside the card are not moved by them, through the drag and after it: a scrollable child, the card itself made a
    // scroller, and a scroller in an open shadow root inside the card, and
    // in a closed one, which the trial reaches through the preview's hook on
    // `attachShadow`.
    // Each scroller holds text that wraps: the 100000px trial lays it out
    // on one line, which would leave nothing to scroll and clamp the offset.
    const scrollers={
      child:(n)=>{const d=document.createElement('div');d.id='at-rest-scroller';d.style.cssText='height:24px;overflow:auto';d.textContent='lorem ipsum dolor sit amet '.repeat(30);n.appendChild(d);d.scrollTop=40;return '#at-rest-scroller';},
      self:(n)=>{const d=document.createElement('p');d.textContent='lorem ipsum dolor sit amet '.repeat(40);n.appendChild(d);n.style.setProperty('height','80px','important');n.style.setProperty('overflow','auto','important');n.scrollTop=40;return '';},
      shadow:(n)=>{const h=document.createElement('div');h.id='at-rest-host';n.appendChild(h);const r=h.attachShadow({mode:'open'});r.innerHTML='<div style="height:24px;overflow:auto">'+'lorem ipsum dolor sit amet '.repeat(30)+'</div>';r.firstChild.scrollTop=40;return 'shadow';},
      // The page keeps its own reference to the closed root, as a component would.
      closed:(n)=>{const h=document.createElement('div');h.id='at-rest-host';n.appendChild(h);const r=h.attachShadow({mode:'closed'});window.__atRestClosedRoot=r;r.innerHTML='<div style="height:24px;overflow:auto">'+'lorem ipsum dolor sit amet '.repeat(30)+'</div>';r.firstChild.scrollTop=40;return 'closed';}};
    const scrollOf=(which)=>card().evaluate((n,which)=>{const t=which==='self'?n:which==='shadow'?document.getElementById('at-rest-host').shadowRoot.firstChild:which==='closed'?window.__atRestClosedRoot.firstChild:document.getElementById('at-rest-scroller');return t.scrollTop;},which);
    for(const which of ['child','self','shadow','closed']){
      await open(base,'.destination-card:target { min-width: 500px; }\n');
      await card().evaluate(new Function('n','return ('+scrollers[which].toString()+')(n)'));
      const before=await scrollOf(which);
      assert.ok(before>0,which+': the scroller is scrolled: '+before);
      await arrange('target');
      // Ended with Escape: a release would write, and the write's reload
      // replaces the preview's document (and the scrollers added here).
      const r=await drag('Resize selected element',-12,0,'escape',['width']);
      assert.equal(r.rule,'nothing',which+': Escape writes nothing');
      assert.equal(r.during.width,'500px',which+': the state\'s limit holds the preview');
      assert.match(r.readout,/under a state's min-width\)$/,which+': the readout measured the limits as shown: '+r.readout);
      assert.equal(await scrollOf(which),before,which+': the scroll offset is unchanged after the drag');
      cases.push(which+' scroller: a state-limit drag keeps its scroll offset');
    }
    // The page is scrolled sideways, and is that wide only because a
    // state's min-width holds the card: the move's trial at the request
    // (which narrows the page) leaves the document's scroll offset where it
    // was, through the drag and after it, with or without smooth scrolling.
    for(const smooth of [false,true]){
      await open(base,(smooth?'html { scroll-behavior: smooth; }\n':'')+'.destination-card[data-testid] { margin-left: 1300px; }\n.destination-card:target { min-width: 500px; }\n');
      await arrange('target');
      const docScroll=()=>card().evaluate(()=>{const se=document.scrollingElement;return se.scrollLeft;});
      await card().evaluate(()=>{const se=document.scrollingElement;se.style.scrollBehavior='auto';se.scrollLeft=se.scrollWidth;se.style.scrollBehavior='';
        window.__atRestDocScrolls=[];window.addEventListener('scroll',()=>window.__atRestDocScrolls.push(document.scrollingElement.scrollLeft));});
      await p.waitForTimeout(400);
      await card().evaluate(()=>{window.__atRestDocScrolls.length=0;});
      const before=await docScroll();
      assert.ok(before>0,'document scroll'+(smooth?' (smooth)':'')+': the page is scrolled sideways: '+before);
      const r=await drag('Resize selected element',-10,0,'escape',['width'],undefined,undefined,docScroll);
      assert.equal(r.during.width,'500px','document scroll: the state\'s limit holds the preview');
      assert.equal(r.during.extra,before,'document scroll'+(smooth?' (smooth)':'')+': unchanged while the pointer moves');
      await p.waitForTimeout(600);
      assert.equal(await docScroll(),before,'document scroll'+(smooth?' (smooth)':'')+': unchanged after the drag');
      assert.deepEqual(await card().evaluate(()=>window.__atRestDocScrolls),[],'document scroll'+(smooth?' (smooth)':'')+': no scroll event');
      cases.push('a sideways-scrolled page'+(smooth?' with smooth scrolling':'')+' keeps its scroll offset through a state-limit drag');
    }
    // The same smooth page, a state's `!important` width wider than the
    // card at rest: the move finds the size held, and before refusing the
    // drag names the `!important` rule with a forced trial that narrows
    // the page; the document's scroll offset is kept through it too.
    {
      await open(base,'html { scroll-behavior: smooth; }\n.destination-card[data-testid] { margin-left: 1300px; }\n.destination-card:target { width: 600px !important; }\n');
      await arrange('target');
      const docScroll=()=>card().evaluate(()=>document.scrollingElement.scrollLeft);
      await card().evaluate(()=>{const se=document.scrollingElement;se.style.scrollBehavior='auto';se.scrollLeft=se.scrollWidth;se.style.scrollBehavior='';
        window.__atRestDocScrolls=[];window.addEventListener('scroll',()=>window.__atRestDocScrolls.push(document.scrollingElement.scrollLeft));});
      await p.waitForTimeout(400);
      await card().evaluate(()=>{window.__atRestDocScrolls.length=0;});
      const before=await docScroll();
      assert.ok(before>0,'refused drag: the page is scrolled sideways: '+before);
      const r=await drag('Resize selected element',-10,0,'up',['width'],undefined,undefined,docScroll);
      const message=await frame().locator('#isonim-editor-box-drag-message').evaluate(n=>n.textContent).catch(()=>'');
      assert.equal(message,'width does not follow the drag: an !important width declaration decides it.','refused drag: the reason names the !important rule');
      assert.equal(r.rule,'nothing','refused drag: nothing is written');
      assert.equal(r.during.extra,before,'refused drag: the document scroll is unchanged at the move');
      await p.waitForTimeout(600);
      assert.equal(await docScroll(),before,'refused drag: the document scroll is unchanged after the drag');
      assert.deepEqual(await card().evaluate(()=>window.__atRestDocScrolls),[],'refused drag: no scroll event');
      cases.push('a drag refused under an !important hold keeps a smooth page\'s sideways scroll');
    }
  }
  // 8. A `zoom` that only a state sets: the handle follows the pointer at
  // the scale the card is shown at while it is dragged, from the value at
  // rest. The fragment target holds through the drag (the card is shown
  // zoomed); the card's focus ends at the press of a margin or padding
  // handle, which takes the focus (shown unzoomed, as the drag with no
  // state).
  if(run('scale')){
    await open(base);
    const c=await drag('Adjust padding top',0,12,'up',['padding-top']);
    for(const [what,css,state] of [['none','',''],['target zoom','.destination-card:target { zoom: 1.5; }\n','target'],
      ['focus zoom','.destination-card:focus { zoom: 1.5; }\n','focus']]){
      if(css){await open(base,css);await arrange(state);}
      const r=css?await drag('Adjust padding top',0,12,'up',['padding-top']):c;
      // (Under the focus the card shrinks at the press, as the focus leaves
      // it, so its handle moves from where it was pressed; the value written
      // is the check there.)
      if(state!=='focus')assert.ok(Math.abs(r.followed.dy-12)<1.5&&Math.abs(r.followed.dx)<1.5,what+': the padding handle follows the pointer: '+JSON.stringify(r.followed));
      assert.deepEqual(starts(r.sent).slice(0,1),[16],what+': the drag starts from the value at rest');
      if(state==='focus')assert.equal(r.rule,c.rule,what+': the focus ends at the press, so the drag writes what the drag with no state does');
      if(state==='target')assert.notEqual(r.rule,c.rule,what+': the zoomed card moves less per pixel than the drag with no state');
      cases.push(what+': the padding handle '+(state==='focus'?'is dragged at the scale shown once the focus leaves':'follows the pointer'));
    }
    await open(base,'.destination-card:target { zoom: 1.5; }\n');
    await arrange('target');
    const z=await drag('Resize selected element',-30,0,'up',['width']);
    assert.ok(Math.abs(z.followed.dx+30)<1.5,'target zoom: the resize handle follows the pointer: '+JSON.stringify(z.followed));
    cases.push('target zoom: the resize handle follows the pointer');
  }
  // 9. A press or a command whose read at rest cannot put the page back
  // (page code refuses a held selector's restore, as the capture's own
  // fault case does): nothing is dragged, sent or written, the menu closes,
  // and the editor's status bar says so and offers to reload the preview.
  // Until the preview is reloaded every later read is refused with that
  // reason -- the page still renders the changed rule -- even after page
  // code stops refusing; reloaded, the next command works.
  if(run('fault')){
    await open(base,'.destination-card:target { padding: 18px; }\n');
    await arrange('target');
    await card().evaluate(()=>{
      const d=Object.getOwnPropertyDescriptor(CSSStyleRule.prototype,'selectorText');window.__atRestRefuse=false;
      Object.defineProperty(CSSStyleRule.prototype,'selectorText',{configurable:true,get(){return d.get.call(this);},set(v){
        if(window.__atRestRefuse&&String(d.get.call(this)).includes('isonim-editor-at-rest-state')&&!String(v).includes('isonim-editor-at-rest-state'))return;
        d.set.call(this,v);}});
      for(const type of ['click','pointerdown']){
        window.addEventListener(type,()=>{window.__atRestRefuse=!!window.__atRestArm;},true);
        window.addEventListener(type,()=>{window.__atRestRefuse=false;},false);}});
    // The fault, read and cleared, and the rule the refused restore left
    // held put back by the test (page code refused it, so the page is
    // otherwise left so).
    const fault=()=>card().evaluate(()=>{const f=window.__isonimCaptureFault;delete window.__isonimCaptureFault;
      const was=window.__atRestArm;window.__atRestArm=false;window.__atRestRefuse=false;
      for(const sh of document.styleSheets){try{for(const r of sh.cssRules)if(r.selectorText&&r.selectorText.includes('isonim-editor-at-rest-state'))r.selectorText='.destination-card:target';}catch(e){}}
      window.__atRestArm=was;return f?f.faults:null;});
    await card().evaluate(()=>{window.__atRestArm=true;});
    await p.mouse.move(at.x,at.y);
    await p.mouse.click(at.x,at.y,{button:'right'});
    const m=frame().getByRole('menu',{name:'Canvas selection context menu'});
    await m.waitFor();
    const before=await source();
    await m.getByRole('menuitem',{name:'Reset',exact:true}).click();
    assert.equal(await m.count(),0,'fault: the menu closes');
    assert.deepEqual(await fault(),['.destination-card:target'],'fault: the capture fault names the rule it could not put back');
    assert.equal(await written(before),'nothing','fault: nothing is written');
    assert.deepEqual((await seen()).filter(s=>s.event==='direct-manipulation'),[],'fault: no command is sent');
    const notice=p.locator('[data-preview-capture-fault]');
    const said=()=>notice.locator('[data-preview-capture-fault-message]').textContent();
    await notice.waitFor();
    // The card named as the Layers panel names its row.
    const layer=await p.locator('[data-scene-graph-row][data-selected="true"]').getAttribute('aria-label');
    assert.ok(layer&&!/nth-child|:root/.test(layer),'fault: the card has a Layers row: '+layer);
    assert.equal(await said(),'The preview could not be put back after reading '+layer+': the rule .destination-card:target is left changed, so the preview no longer shows the page as it was. The command was not sent. Reload the preview to use a canvas command again.','fault: the status bar says what was left changed');
    const reload=p.getByRole('button',{name:'Reload preview'});
    assert.ok(await reload.isVisible(),'fault: the status bar offers to reload the preview');
    const r=await drag('Adjust padding top',0,12,'up',['padding-top']);
    assert.equal(r.rule,'nothing','fault: the press starts no drag');
    assert.deepEqual(starts(r.sent),[],'fault: the press sends nothing');
    assert.deepEqual(await fault(),['.destination-card:target'],'fault: the press reports the fault');
    assert.equal(await said(),'The preview is still changed: reading '+layer+' could not put back the rule .destination-card:target. Nothing was dragged. Reload the preview to drag again.','fault: the press is refused with the reason');
    // Page code no longer refuses, and the rule reads as written again (the
    // test put it back by hand), but this document was left changed: the
    // read is still refused, and the menu does not open.
    await card().evaluate(()=>{window.__atRestArm=false;});
    await p.mouse.move(at.x,at.y);
    await p.mouse.click(at.x,at.y,{button:'right'});
    await p.waitForTimeout(400);
    assert.equal(await m.count(),0,'fault: a selection the preview refuses opens no menu');
    assert.equal(await said(),'The preview is still changed: reading '+layer+' could not put back the rule .destination-card:target. Nothing was selected. Reload the preview to select again.','fault: the selection is refused with the reason');
    assert.deepEqual((await seen()).filter(s=>s.event==='direct-manipulation'),[],'fault: still nothing is sent');
    await reload.click();
    await assertPoll(()=>notice.isVisible(),false,'fault: the reload withdraws the notice');
    await frame().locator('[data-isonim-selected="true"]').waitFor();
    assert.equal(await card().evaluate(()=>window.__isonimCaptureFault===undefined),true,'fault: the reloaded preview has no fault');
    const ok=await menu('Paste styles');
    assert.deepEqual(context(ok.sent),[{command:'paste-styles',property:'padding',value:'16px',oldValue:'16px'}],'fault: reloaded, the next command works');
    assert.equal(await notice.isVisible(),false,'fault: no notice after the reload');
    cases.push('a read at rest that cannot put the page back sends and writes nothing, closes the menu, is reported in the status bar with a reload, refuses later reads until the reload, and the next command works after it');
    // The faults are reported on purpose; nothing else may throw.
    // (None reaches the page as an exception any more: the gesture that
    // asked for the read catches it once it is reported.)
  }

  // 10. While the page runs an animation (editor spec "Visual box
  // model"): a state rule a running animation
  // depends on stays in force while it runs, and what it may change is not
  // measured, so a drag or a context command that would start from it is
  // refused with the reason beside the selection, and nothing is sent or
  // written. A resize is refused only where a running transition could see
  // the trial size or change what it measures (one inside the element or on
  // it, one beside it in a flex row, and any animation inside it that a
  // `@container` rule on its size runs);
  // with a progress bar elsewhere on the page and a spinner inside the card
  // it runs as with nothing running. Either way every animation of the
  // page runs on: the same object, at its own time, with the same effect,
  // and no transition or animation event.
  if(run('running')){
    const notMeasured='Not measured: an animation or transition on the page affects this value.';
    const notResized='Not resized: the page is animating something this element\'s size depends on. Try again when it has stopped.';
    // One that is endless, paused or held at its end promises no end.
    const notResizedStays='Not resized: an animation or transition on the page affects this element\'s size and does not end by itself.';
    const spin='@keyframes atrestspin { to { transform: rotate(360deg); } }\n.destination-card > :first-child { display: inline-block; animation: atrestspin 120s linear infinite; }\n';
    const watch=()=>card().evaluate(()=>{window.__atRestEvents=[];for(const t of ['transitionrun','transitionstart','transitionend','transitioncancel','animationstart','animationcancel','animationend'])window.addEventListener(t,e=>window.__atRestEvents.push(t+':'+(e.propertyName||e.animationName)),true);
      const all=document.getAnimations();window.__atRestSnap={list:all,effects:all.map(a=>a.effect),times:all.map(a=>a.currentTime),tl:document.timeline.currentTime};return all.map(a=>(a.transitionProperty||a.animationName)+':'+a.playState);});
    const ranOn=()=>card().evaluate(()=>{const s=window.__atRestSnap;const now=document.getAnimations();const moved=document.timeline.currentTime-s.tl;
      return {same:s.list.map((a,i)=>now.includes(a)&&a.playState==='running'&&a.effect===s.effects[i]&&Math.abs((a.currentTime-s.times[i])-moved)<1),events:window.__atRestEvents.slice()};});
    const allOn=(list)=>({same:list.map(()=>true),events:[]});
    const message=()=>frame().locator('#isonim-editor-box-drag-message').evaluate(n=>n.textContent).catch(()=>'');
    // The control: a resize with nothing running.
    await open(base);
    const control=await drag('Resize selected element',-12,0,'up',['width']);
    assert.notEqual(control.rule,'nothing','control: the resize writes');
    // A drag and a command against a value a rule left in force may change
    // while a state makes it match (the pointer in the preview hovers the
    // body): the card's own top padding (its rule matches the card the
    // spinner is laid out in), and the card's box as drawn (a transform).
    for(const [what,css] of [['padding','body:hover .destination-card { padding-top: 18px; }\n'],
      ['transform','body:hover .destination-card { transform: translateX(2px); }\n']]){
      await open(base,spin+css);
      const running=await watch();
      assert.deepEqual(running,['atrestspin:running'],what+': the spinner runs');
      const r=await drag('Adjust padding top',0,12,'up',['padding-top']);
      assert.deepEqual(starts(r.sent),[],what+': the press starts no drag');
      assert.equal(r.rule,'nothing',what+': nothing is written');
      assert.equal(await message(),notMeasured,what+': the reason is beside the selection');
      const m=await menu('Paste styles');
      assert.deepEqual(context(m.sent),[],what+': the command is not sent');
      assert.equal(m.rule,'nothing',what+': the command writes nothing');
      assert.equal(await message(),notMeasured,what+': the command\'s reason is beside the selection');
      assert.deepEqual(await ranOn(),allOn(running),what+': every animation runs on');
      cases.push(what+' a running animation depends on: a drag and a command are refused with the reason, and the animation runs on');
    }
    // A layout transition inside the card, and one on the card itself: the
    // resize is refused, before anything is done to the card's own
    // transitions.
    for(const [what,start,css] of [['inside',n=>{const k=n.firstElementChild;k.style.transition='width 120s linear';k.style.width='40px';getComputedStyle(k).width;k.style.width='80px';getComputedStyle(k).width;}],
      ['on the card',n=>{n.style.transition='padding-bottom 120s linear';getComputedStyle(n).paddingBottom;n.style.paddingBottom='30px';getComputedStyle(n).paddingBottom;}],
      // A flex item beside the card: its width sizes the card's.
      ['beside the card in a flex row',n=>{const s=document.createElement('div');s.className='atrest-sib';n.after(s);getComputedStyle(s).width;s.style.width='80px';getComputedStyle(s).width;},
        ':has(> .destination-card) { display: flex; }\n.atrest-sib { flex: none; width: 40px; height: 10px; transition: width 120s linear; }\n'],
      // The card a size container, and an animation inside it that a
      // `@container` rule on the card's width runs: a trial width can
      // end it and start it again.
      ['inside the card a container query runs',n=>{},
        '.destination-card { container-type: inline-size; }\n@keyframes atrestfade { to { opacity: 0.5; } }\n@container (min-width: 400px) { .destination-card > :first-child { animation: atrestspin 120s linear infinite, atrestfade 120s linear infinite; } }\n']]){
      await open(base,spin+(css||''));
      await card().evaluate(start);
      await p.waitForTimeout(300);
      const moving=await watch();
      assert.equal(moving.length,2,what+': the spinner and the transition run: '+moving);
      const refused=await drag('Resize selected element',-12,0,'up',['width']);
      assert.equal(refused.rule,'nothing',what+': the resize writes nothing');
      assert.deepEqual(starts(refused.sent),[],what+': the press starts no resize');
      assert.equal(await message(),/container query/.test(what)?notResizedStays:notResized,what+': the reason is beside the selection');
      assert.deepEqual(await ranOn(),allOn(moving),what+': every animation runs on');
      cases.push('a layout transition '+what+': the resize is refused with the reason, and it runs on');
    }
    // A transform animation on the card's parent: a transform where
    // the card is laid out scales the handle's pointer distance, so the
    // resize is refused, as for any animation there that moves more than
    // paint.
    {
      await open(base,spin+'@keyframes atrestsway { to { transform: translateX(3px); } }\n:has(> .destination-card) { animation: atrestsway 120s linear infinite; }\n');
      await p.waitForTimeout(300);
      const moving=await watch();
      assert.deepEqual(moving.slice().sort(),['atrestspin:running','atrestsway:running'],'ancestor transform: the spinner and the parent\'s animation run');
      const refused=await drag('Resize selected element',-12,0,'up',['width']);
      assert.equal(refused.rule,'nothing','ancestor transform: the resize writes nothing');
      assert.deepEqual(starts(refused.sent),[],'ancestor transform: the press starts no resize');
      assert.equal(await message(),notResizedStays,'ancestor transform: the reason is beside the selection');
      assert.deepEqual(await ranOn(),allOn(moving),'ancestor transform: every animation runs on');
      cases.push('a transform animation on the card\'s parent: the resize is refused with the reason, and it runs on');
    }
    // A paused transition on the card, and a CSS animation inside it that
    // has finished and still applies: neither ends by itself.
    for(const [what,start,css,state] of [
      ['paused',n=>{n.style.transition='padding-bottom 120s linear';getComputedStyle(n).paddingBottom;n.style.paddingBottom='30px';getComputedStyle(n).paddingBottom;for(const a of n.getAnimations())a.pause();},'','padding-bottom:paused'],
      ['held at its end',()=>{},'@keyframes atrestenter { from { height: 10px; } to { height: 24px; } }\n.destination-card > p { animation: atrestenter 50ms linear forwards; }\n','atrestenter:finished']]){
      await open(base,css);
      await card().evaluate(start);
      await p.waitForTimeout(500);
      assert.deepEqual(await watch(),[state],what+': it still applies');
      const refused=await drag('Resize selected element',-12,0,'up',['width']);
      assert.equal(refused.rule,'nothing',what+': the resize writes nothing');
      assert.equal(await message(),notResizedStays,what+': the reason promises no end');
      assert.deepEqual(await watch(),[state],what+': it is left as it was');
      cases.push('an animation '+what+': the resize is refused, and no end is promised');
    }
    // A progress bar elsewhere, and the spinner (a transform) inside the
    // card: the resize runs as the control's, and both run on while it does.
    await open(base,spin+'.atrest-bar { position: fixed; left: 0; bottom: 0; height: 4px; width: 10px; background: #333; transition: width 120s linear; }\n');
    await card().evaluate(()=>{const b=document.createElement('div');b.className='atrest-bar';document.body.appendChild(b);getComputedStyle(b).width;b.style.width='300px';getComputedStyle(b).width;});
    await p.waitForTimeout(300);
    const elsewhere=await watch();
    assert.deepEqual(elsewhere.slice().sort(),['atrestspin:running','width:running'],'elsewhere: the spinner and the bar run');
    const allowed=await drag('Resize selected element',-12,0,'up',['width'],undefined,undefined,ranOn);
    assert.deepEqual(allowed.during.extra,allOn(elsewhere),'elsewhere: every animation runs on through the press and the moves');
    assert.deepEqual(allowed.during.width,control.during.width,'elsewhere: the preview shows the control\'s size');
    assert.equal(allowed.rule,control.rule,'elsewhere: the release writes the control\'s size');
    cases.push('a progress bar elsewhere and a spinner inside the card: the resize runs as with nothing running, and they run on');
  }

  assert.deepEqual(errors,[]);
  console.log('Canvas at-rest GUI passed:',pub,cases.length);
  for(const c of cases)console.log(' -',c);
} finally {
  if(browser)await browser.close();
  await new Promise(resolve=>server.close(resolve));
}
