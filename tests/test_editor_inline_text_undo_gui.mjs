/** Undoing an inline text edit puts the source's text back in the preview,
 * not only in the file (Chromium).
 *
 * Every edit is undoable, and undo puts back exactly what the edit replaced:
 * undoing a written edit stages a write that restores the lines it replaced,
 * and undoing a pending one withdraws it. An undone edit leaves the source
 * and the preview as they were before it, and a redone one as they were
 * after it.
 *
 * An undo or a redo shows the value it restores through the preview's
 * declaration path (`applyPreviewStyle`, the frame's `__isonimSetDeclaration`).
 * The inline text gesture's property, `text`, is not a CSS property: the
 * frame found a rule for it, `setProperty` ignored the unknown name without
 * an error, and the path reported the value shown. The editor then took the
 * preview to be current and the write skipped its reload, which is the only
 * thing that can show the source's text, so the file went back and the
 * preview kept the edited title. An undo before the write had no write, and
 * so no reload, at all.
 *
 * Cases: an inline text edit written, undone, redone and undone again, then
 * the frame rebuilt without a write (View, then Edit); an inline text edit
 * undone before its write (the editor's auto-save timer is held, so the edit
 * is still pending when it is undone, whatever the host load); the frame's
 * declaration path refusing `text` while still setting a CSS property; and,
 * as a control, a box-model field's padding written and undone, whose undo
 * the declaration path still shows without reloading the preview.
 *
 * The host is the shorthand-order host
 * (`tests/helpers/editor_shorthand_order_workspace.nim`: the editor example
 * with its real writer, preview document and selection bridge) with the
 * card's title given a source of its own (`window.__isonimShorthandTitleText`).
 * That title writer is the host's, justified: the example has no source for
 * its title, and the editor needs a project writer to write any inline text
 * edit. It holds the title file in memory, as the example's writer holds its
 * foundation source, and replaces the file with the edited text only over the
 * text the edit was made over. Everything else -- the canvas gesture, the
 * history and journal, the automatic write, the undo's restoring write, the
 * frame's runtime and the preview's reload -- is the production code, driven
 * by physical pointer and keyboard input. External requests are aborted so the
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
const pub=mkdtempSync(path.join(process.env.ISONIM_POPUP_ARTIFACTS||tmpdir(),'inline-text-undo-'));
copyFileSync(bundle,pub+'/editor.js');
for(const [from,to] of [['node_modules/fabric/dist/index.min.js','fabric.min.js'],['node_modules/paper/dist/paper-core.min.js','paper-core.min.js'],['node_modules/svgo/dist/svgo.browser.js','svgo.browser.js']])copyFileSync(repo+'/'+from,pub+'/'+to);
const index=readFileSync(repo+'/src/isonim/editor/index.html','utf8');
// The title the card's own source holds when each page starts.
const startTitle='Lisbon by tram';
const page=()=>index.replace('<script src="editor.js"></script>','<script>window.__isonimShorthandTitleText='+JSON.stringify(startTitle)+';</script><script src="editor.js"></script>');
const types={'.js':'text/javascript','.html':'text/html'};
const server=createServer((req,res)=>{const url=new URL(req.url,'http://x');const name=url.pathname==='/'?'index.html':url.pathname.slice(1);
  if(name==='index.html'){res.writeHead(200,{'content-type':'text/html'});res.end(page());return;}
  const file=path.join(pub,path.basename(name));if(!existsSync(file)){res.writeHead(404);res.end();return;}
  res.writeHead(200,{'content-type':types[path.extname(file)]||'application/octet-stream'});res.end(readFileSync(file));});
await new Promise(resolve=>server.listen(Number(process.env.ISONIM_INLINE_TEXT_UNDO_PORT||0),'127.0.0.1',resolve));
const origin='http://127.0.0.1:'+server.address().port;
const titleFile='examples/wanderlust/design-system/destination-card-title.txt';
const foundation='examples/wanderlust/design-system/foundations.css';
const proof={head:process.env.ISONIM_TEST_HEAD||'working copy',cases:[],failures:[],errors:[]};
let browser;
try {
  const env={...process.env};delete env.LD_LIBRARY_PATH;
  browser=await chromium.launch({headless:true,env,executablePath:process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE});
  const p=await browser.newPage({viewport:{width:1440,height:900}});p.setDefaultTimeout(60000);
  p.on('pageerror',e=>proof.errors.push(e.message));
  await p.route(url=>!url.href.startsWith(origin),route=>route.abort());
  const frame=()=>p.frameLocator('iframe[data-component-project-frame="true"]');
  const card=()=>frame().getByTestId('component-edit-preview');
  const titlePath='article[data-testid="component-edit-preview"] > h1';
  const title=()=>frame().locator(titlePath);
  // What the preview shows as the title, and what the title's file holds.
  const shownTitle=()=>title().evaluate(n=>n.textContent.trim());
  const fileTitle=()=>p.evaluate(f=>window.__isonimDemoSources?.[f]??null,titleFile);
  const source=()=>p.evaluate(f=>window.__isonimDemoSources?.[f]??'',foundation);
  const pending=()=>p.evaluate(()=>Number(window.__isonimEditor.pendingSourceEdits()));
  const undoCount=()=>p.evaluate(()=>window.__isonimEditorVm.inspector.undoStack.value.length);
  const reloadGeneration=()=>p.evaluate(()=>window.__isonimEditorVm.livePreviewReloadGeneration.value);
  // Deadlines wait on state: a write on a loaded host can take well over 20s.
  async function poll(read,expected,ms=60000){
    const deadline=Date.now()+ms;let last;
    while(Date.now()<deadline){last=await read();try{assert.deepEqual(last,expected);return {ok:true,last};}catch{}await p.waitForTimeout(100);}
    return {ok:false,last};
  }
  async function assertPoll(read,expected,what,ms){const r=await poll(read,expected,ms);assert.deepEqual(r.last,expected,what);}
  async function open(){
    await p.goto(origin+'/');
    await p.getByRole('button',{name:'Open Components section'}).click();
    await p.getByRole('button',{name:'Toggle DestinationCard stories'}).click();
    await p.getByRole('button',{name:'Select story DestinationCard / Default'}).click();
    await p.getByRole('button',{name:'Switch to edit mode'}).click();
    await title().waitFor();
    assert.equal(await fileTitle(),startTitle,'the case starts from the title file');
    await assertPoll(shownTitle,startTitle,'the preview starts from the title file');
  }
  // The inline text gesture: a double-click on the title opens it for
  // editing with its text selected, typing replaces it, Enter commits.
  async function editTitle(text){
    await title().dblclick();
    await frame().locator(titlePath+'[data-isonim-inline-editing="true"]').waitFor();
    await p.keyboard.type(text);
    await p.keyboard.press('Enter');
  }
  async function undoRedo(redo){await p.evaluate(()=>document.activeElement?.blur());await p.keyboard.press(redo?'ControlOrMeta+Shift+z':'ControlOrMeta+z');}
  // The write a step made has settled: nothing pending, the title file holds
  // `text`, and the history is `history` long.
  async function settled(text,history,what){
    await assertPoll(async()=>[await pending(),await fileTitle(),await undoCount()],[0,text,history],what+': written');
  }
  // The preview shows the title the file holds.
  async function shows(text,what){
    const r=await poll(shownTitle,text,20000);
    if(!r.ok)throw new Error(what+': the preview shows the title '+JSON.stringify(r.last)+' while the file holds '+JSON.stringify(await fileTitle()));
  }
  // The editor's auto-save timer, held (each timer it sets is cleared at
  // once) or let run again, as `tests/test_editor_shorthand_order_gui.mjs`
  // holds it.
  const holdAutoSave=(on)=>p.evaluate((on)=>{
    if(!window.__isonimSaveHoldInstalled){let t=null;window.__isonimSaveHoldInstalled=true;
      Object.defineProperty(window,'__isonimAutoSaveTimer',{configurable:true,get(){return t;},set(v){if(window.__isonimHoldSave&&v){clearTimeout(v);t=null;}else t=v;}});}
    window.__isonimHoldSave=on;},on);
  // A rebuild of the frame that is not a write: View, then Edit. Each switch
  // replaces the frame's document; wait for the replacement, marked on the
  // old window, not for a time.
  const modeButton=(mode)=>p.locator('[aria-label="Preview mode"]').getByRole('button',{name:'Switch to '+mode+' mode',exact:true});
  const frameWindowMarked=()=>p.evaluate(()=>{const w=document.querySelector('iframe[data-component-project-frame="true"]')?.contentWindow;if(w)w.__inlineTextMark=true;});
  const frameReplaced=()=>p.waitForFunction(()=>{const w=document.querySelector('iframe[data-component-project-frame="true"]')?.contentWindow;return !!w&&!w.__inlineTextMark&&w.document.readyState==='complete'&&!!w.document.querySelector('[data-testid="component-edit-preview"]');});
  async function rebuild(){
    await frameWindowMarked();
    await modeButton('view').click();
    await frameReplaced();
    await frameWindowMarked();
    await modeButton('edit').click();
    await frameReplaced();
  }
  async function caseRun(name,fn){
    const trail=[];
    try{await fn(trail);proof.cases.push({name,ok:true,trail});}
    catch(error){proof.cases.push({name,ok:false,trail,error:String(error.message)});proof.failures.push(name+': '+error.message);}
  }

  // Written, undone, redone and undone again, then rebuilt without a write.
  await caseRun('inline text written, undone, redone and undone again',async(trail)=>{
    await open();
    const h0=await undoCount();
    const edited='Porto by river';
    await editTitle(edited);
    await settled(edited,h0+1,'the inline text edit');
    await shows(edited,'after the inline text edit');
    trail.push({step:'edit',file:await fileTitle(),preview:await shownTitle()});
    const g1=await reloadGeneration();
    await undoRedo(false);
    await settled(startTitle,h0,'the undo');
    await shows(startTitle,'after the undo');
    trail.push({step:'undo',file:await fileTitle(),preview:await shownTitle(),reloads:await reloadGeneration()-g1});
    await undoRedo(true);
    await settled(edited,h0+1,'the redo');
    await shows(edited,'after the redo');
    trail.push({step:'redo',file:await fileTitle(),preview:await shownTitle()});
    await undoRedo(false);
    await settled(startTitle,h0,'the second undo');
    await shows(startTitle,'after the second undo');
    trail.push({step:'undo again',file:await fileTitle(),preview:await shownTitle()});
    await rebuild();
    await shows(startTitle,'after View, then Edit');
    trail.push({step:'View, then Edit',file:await fileTitle(),preview:await shownTitle()});
  });

  // Undone before the write: the edit is withdrawn and nothing is written.
  await caseRun('inline text undone before its write',async(trail)=>{
    await open();
    const h0=await undoCount();
    await holdAutoSave(true);
    try{
      const typed='Faro by sea';
      await editTitle(typed);
      await assertPoll(async()=>[await pending(),await undoCount()],[1,h0+1],'the edit is pending');
      assert.equal(await fileTitle(),startTitle,'the held edit is not written');
      await shows(typed,'the frame shows the pending edit');
      trail.push({step:'edit (pending)',file:await fileTitle(),preview:await shownTitle()});
      const g1=await reloadGeneration();
      await undoRedo(false);
      await assertPoll(async()=>[await pending(),await undoCount()],[0,h0],'the undo withdraws the edit');
      await shows(startTitle,'after the undo');
      assert.equal(await fileTitle(),startTitle,'the file never changed');
      trail.push({step:'undo',file:await fileTitle(),preview:await shownTitle(),reloads:await reloadGeneration()-g1});
    }finally{await holdAutoSave(false);}
  });

  // The frame's declaration path itself: a name that is not a CSS property
  // is not reported shown, at either scope; a CSS property still is.
  await caseRun('the declaration path refuses text and still sets CSS',async(trail)=>{
    await open();
    const answered=await title().evaluate((n,path)=>{
      const set=(property,value,scope)=>window.__isonimSetDeclaration('',path,property,value,scope,'','','');
      return {shared:set('text','Not a declaration','sskSharedClass'),
        local:set('text','Not a declaration','sskLocalInstance'),
        text:n.textContent.trim(),
        css:set('letter-spacing','3px','sskLocalInstance'),
        letterSpacing:getComputedStyle(n).letterSpacing};
    },titlePath);
    trail.push(answered);
    assert.deepEqual(answered,{shared:false,local:false,text:startTitle,css:true,letterSpacing:'3px'},
      'the declaration path answers '+JSON.stringify(answered));
  });

  // Control: a CSS property's undo is still shown by the declaration path,
  // with no reload of the preview, before the write and after it.
  await caseRun('control: a box-model padding undo is shown without a reload',async(trail)=>{
    await open();
    await card().click({force:true,position:{x:3,y:3}});
    await frame().locator('[data-isonim-selected="true"]').waitFor();
    const top=()=>card().evaluate(n=>getComputedStyle(n).paddingTop);
    assert.equal(await top(),'18px','the card starts from padding 18px');
    const layout=p.locator('[data-inspector-section-header="layout"]');
    if((await layout.getAttribute('aria-expanded'))!=='true')await layout.click();
    const toggle=p.getByRole('button',{name:'Show box model controls'});
    if((await toggle.getAttribute('aria-expanded'))!=='true')await toggle.click();
    const field=p.getByRole('textbox',{name:'Padding top',exact:true});
    await field.click();await field.press('ControlOrMeta+A');await p.keyboard.type('30');await field.press('Enter');
    await assertPoll(async()=>[await pending(),(await source()).includes('padding-top: 30px;')],[0,true],'the field write');
    await assertPoll(top,'30px','the preview shows the written padding');
    const g1=await reloadGeneration();
    await undoRedo(false);
    await assertPoll(async()=>[await pending(),(await source()).includes('padding-top: 30px;')],[0,false],'the undo write');
    await assertPoll(top,'18px','the preview shows the undone padding');
    assert.equal(await reloadGeneration(),g1,'the undo is shown by the declaration path: no reload');
    trail.push({file:'padding 18px',preview:await top()});
  });

  writeFileSync(pub+'/proof.json',JSON.stringify(proof,null,2));
  for(const c of proof.cases)console.log((c.ok?'ok   ':'FAIL ')+c.name+(c.ok?'':' -- '+c.error));
  assert.deepEqual(proof.failures,[],'every case shows the source in the preview');
  assert.deepEqual(proof.errors,[]);
  console.log('Inline text undo GUI passed:',pub,proof.cases.length);
} finally {
  if(browser)await browser.close();
  await new Promise(resolve=>server.close(resolve));
}
