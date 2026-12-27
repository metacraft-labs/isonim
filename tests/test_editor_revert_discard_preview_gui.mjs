/** Revert and Discard put what the file holds back in the preview, not only
 * in the model and the journal (Chromium).
 *
 * Revert and Discard throw away the work that is not written: every pending
 * edit, and an undo that was staged but not written. Written work stays.
 * Afterwards the preview shows what the file holds, as after undoing each
 * pending edit, and a rebuild of the frame without a write (View, then
 * Edit) shows it too.
 *
 * Every pending edit had already been shown in the preview when it was
 * made: a CSS value through the preview's declaration path
 * (`applyPreviewStyle`), which also keeps the value for a frame rebuilt
 * later; an inline text edit as the text typed into the frame. Revert and
 * Discard took none of it back. The preview kept the withdrawn padding and
 * title, and View, then Edit put the withdrawn padding back.
 *
 * Cases, each command chosen from the command palette (Mod+K): a padding
 * edit left pending by a failed write, then Discard; an inline text edit
 * left pending by a failed write, then Discard; a padding edit and an
 * inline text edit both pending within the automatic write's delay (the
 * editor's auto-save timer is held, so they are still pending whatever the
 * host load), then Revert; a padding edit pending over a written one, then
 * Discard, which leaves the written value; an undo of a written padding
 * edit, still pending, then Discard, which leaves the edit, as the file
 * does; the same undo followed by a later edit, which ends redo without
 * writing the undo, then Discard, which leaves the edit too, undoable again;
 * and, as a control, Discard with nothing pending, which is refused
 * and changes nothing, so a rebuilt frame showing a written value is the
 * rebuild's own behaviour.
 *
 * The host is the shorthand-order host
 * (`tests/helpers/editor_shorthand_order_workspace.nim`: the editor example
 * with its real writer, preview document and selection bridge) with the
 * card's title given a source of its own (`window.__isonimShorthandTitleText`).
 * That title writer is the host's, justified: the example has no source for
 * its title, and the editor needs a project writer to write any inline text
 * edit. For the failed-write cases the page also sets
 * `window.__isonimShorthandFailWrites`, which gives the host a writer that
 * refuses every write, as a full disk or a locked file would: justified,
 * since nothing else leaves an edit pending after its write while every
 * other part of the write runs. Everything else -- the box model field, the
 * canvas gesture, the command palette, the history and journal, the
 * automatic write, the frame's runtime and the preview's reload -- is the
 * production code, driven by physical pointer and keyboard input. External
 * requests are aborted so the run is offline.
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
const pub=mkdtempSync(path.join(process.env.ISONIM_POPUP_ARTIFACTS||tmpdir(),'revert-discard-preview-'));
copyFileSync(bundle,pub+'/editor.js');
for(const [from,to] of [['node_modules/fabric/dist/index.min.js','fabric.min.js'],['node_modules/paper/dist/paper-core.min.js','paper-core.min.js'],['node_modules/svgo/dist/svgo.browser.js','svgo.browser.js']])copyFileSync(repo+'/'+from,pub+'/'+to);
const index=readFileSync(repo+'/src/isonim/editor/index.html','utf8');
// The title the card's own source holds when each page starts.
const startTitle='Lisbon by tram';
// `?fail=1`: every write the host makes fails.
const page=(fail)=>index.replace('<script src="editor.js"></script>',
  '<script>window.__isonimShorthandTitleText='+JSON.stringify(startTitle)+';'+
  (fail?'window.__isonimShorthandFailWrites="1";':'')+'</script><script src="editor.js"></script>');
const types={'.js':'text/javascript','.html':'text/html'};
const server=createServer((req,res)=>{const url=new URL(req.url,'http://x');const name=url.pathname==='/'?'index.html':url.pathname.slice(1);
  if(name==='index.html'){res.writeHead(200,{'content-type':'text/html'});res.end(page(url.searchParams.get('fail')==='1'));return;}
  const file=path.join(pub,path.basename(name));if(!existsSync(file)){res.writeHead(404);res.end();return;}
  res.writeHead(200,{'content-type':types[path.extname(file)]||'application/octet-stream'});res.end(readFileSync(file));});
await new Promise(resolve=>server.listen(Number(process.env.ISONIM_REVERT_DISCARD_PORT||0),'127.0.0.1',resolve));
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
  const frame=()=>p.frameLocator('iframe[title="Editable component preview"]');
  const card=()=>frame().getByTestId('component-edit-preview');
  const titlePath='article[data-testid="component-edit-preview"] > h1';
  const title=()=>frame().locator(titlePath);
  // What the preview shows, and what the files hold.
  const shownTitle=()=>title().evaluate(n=>n.textContent.trim());
  const shownTop=()=>card().evaluate(n=>getComputedStyle(n).paddingTop);
  const fileTitle=()=>p.evaluate(f=>window.__isonimDemoSources?.[f]??null,titleFile);
  const source=()=>p.evaluate(f=>window.__isonimDemoSources?.[f]??'',foundation);
  const fileHas=async(declaration)=>(await source()).includes(declaration);
  const pending=()=>p.evaluate(()=>Number(window.__isonimEditor.pendingSourceEdits()));
  const reloadGeneration=()=>p.evaluate(()=>window.__isonimEditorVm.livePreviewReloadGeneration.value);
  // The status bar's report of a failed write, or "".
  const saveError=()=>p.evaluate(()=>{const e=document.querySelector('[data-save-error]');return e?(e.getAttribute('title')||e.textContent||'').trim():'';});
  // Deadlines wait on state: a write on a loaded host can take well over 20s.
  async function poll(read,expected,ms=60000){
    const deadline=Date.now()+ms;let last;
    while(Date.now()<deadline){last=await read();try{assert.deepEqual(last,expected);return {ok:true,last};}catch{}await p.waitForTimeout(100);}
    return {ok:false,last};
  }
  async function assertPoll(read,expected,what,ms){const r=await poll(read,expected,ms);assert.deepEqual(r.last,expected,what);}
  // The preview shows `expected` while the file holds what `file` reads.
  async function shows(read,expected,file,what){
    const r=await poll(read,expected,20000);
    if(!r.ok)throw new Error(what+': the preview shows '+JSON.stringify(r.last)+' where the file holds '+JSON.stringify(await file()));
  }
  const titleShows=(text,what)=>shows(shownTitle,text,fileTitle,what);
  const topShows=(value,what)=>shows(shownTop,value,async()=>{const m=(await source()).match(/\.destination-card \{[^}]*\}/);return m?m[0]:null;},what);
  async function open(fail=false){
    await p.goto(origin+(fail?'/?fail=1':'/'));
    await p.getByRole('button',{name:'Open Components section'}).click();
    await p.getByRole('button',{name:'Toggle DestinationCard stories'}).click();
    await p.getByRole('button',{name:'Select story DestinationCard / Default'}).click();
    await p.getByRole('button',{name:'Switch to edit mode'}).click();
    await title().waitFor();
    assert.equal(await fileTitle(),startTitle,'the case starts from the title file');
    await assertPoll(shownTitle,startTitle,'the preview starts from the title file');
    assert.equal(await fileHas('padding-top:'),false,'the case starts from the card rule without a padding-top');
  }
  // The inline text gesture: a double-click on the title opens it for
  // editing with its text selected, typing replaces it, Enter commits.
  async function editTitle(text){
    await title().dblclick();
    await frame().locator(titlePath+'[data-isonim-inline-editing="true"]').waitFor();
    await p.keyboard.type(text);
    await p.keyboard.press('Enter');
  }
  // The card's "Padding top" field in the box model, set and committed. The
  // card is clicked only when it is not selected: a click on the selected
  // element selects its parent.
  async function setPaddingTop(value){
    if(await frame().locator('[data-testid="component-edit-preview"][data-isonim-selected="true"]').count()===0){
      await card().click({force:true,position:{x:3,y:3}});
      await frame().locator('[data-testid="component-edit-preview"][data-isonim-selected="true"]').waitFor();
    }
    const layout=p.locator('[data-inspector-section-header="layout"]');
    if((await layout.getAttribute('aria-expanded'))!=='true')await layout.click();
    const toggle=p.getByRole('button',{name:'Show box model controls'});
    if((await toggle.getAttribute('aria-expanded'))!=='true')await toggle.click();
    const field=p.getByRole('textbox',{name:'Padding top',exact:true});
    await field.click();await field.press('ControlOrMeta+A');await p.keyboard.type(value);await field.press('Enter');
  }
  async function undo(){await p.evaluate(()=>document.activeElement?.blur());await p.keyboard.press('ControlOrMeta+z');}
  // The command palette's option for `kind`, the palette opened from the
  // editor's window (not from inside the frame).
  async function paletteOption(kind){
    await p.evaluate(()=>document.activeElement?.blur());
    await p.keyboard.press('ControlOrMeta+k');
    const option=p.locator('[data-editor-command-option][data-command-kind="'+kind+'"]');
    await option.waitFor();
    return option;
  }
  async function runCommand(kind){
    const option=await paletteOption(kind);
    assert.equal(await option.getAttribute('aria-disabled'),'false',kind+' is available: '+await option.getAttribute('data-command-diagnostic'));
    await option.click();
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
  const frameWindowMarked=()=>p.evaluate(()=>{const w=document.querySelector('iframe[title="Editable component preview"]')?.contentWindow;if(w)w.__revertDiscardMark=true;});
  const frameReplaced=()=>p.waitForFunction(()=>{const w=document.querySelector('iframe[title="Editable component preview"]')?.contentWindow;return !!w&&!w.__revertDiscardMark&&w.document.readyState==='complete'&&!!w.document.querySelector('[data-testid="component-edit-preview"]');});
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

  await caseRun('a padding edit left pending by a failed write, then Discard',async(trail)=>{
    await open(true);
    assert.equal(await shownTop(),'18px','the card starts from padding 18px');
    await setPaddingTop('30');
    await assertPoll(async()=>[await pending(),(await saveError()).includes('Could not write')],[1,true],'the write fails and the edit stays pending');
    assert.equal(await fileHas('padding-top: 30px;'),false,'the failed write changed nothing');
    await topShows('30px','the preview shows the pending edit');
    trail.push({step:'edit, write failed',pending:await pending(),preview:await shownTop(),status:await saveError()});
    const g1=await reloadGeneration();
    await runCommand('eckDiscard');
    await assertPoll(async()=>[await pending(),await saveError()],[0,''],'Discard withdraws the edit and its failure');
    await topShows('18px','after Discard');
    assert.equal(await reloadGeneration(),g1,'the file\'s value is shown by the declaration path: no reload');
    assert.equal(await fileHas('padding-top: 30px;'),false,'the file never changed');
    trail.push({step:'Discard',pending:await pending(),preview:await shownTop(),reloads:await reloadGeneration()-g1});
    await rebuild();
    await topShows('18px','after View, then Edit');
    trail.push({step:'View, then Edit',preview:await shownTop()});
  });

  await caseRun('an inline text edit left pending by a failed write, then Discard',async(trail)=>{
    await open(true);
    const typed='Faro by sea';
    await editTitle(typed);
    await assertPoll(async()=>[await pending(),(await saveError()).includes('Could not write')],[1,true],'the write fails and the edit stays pending');
    assert.equal(await fileTitle(),startTitle,'the failed write changed nothing');
    await titleShows(typed,'the frame shows the pending edit');
    trail.push({step:'edit, write failed',pending:await pending(),file:await fileTitle(),preview:await shownTitle()});
    const g1=await reloadGeneration();
    await runCommand('eckDiscard');
    await assertPoll(async()=>[await pending(),await saveError()],[0,''],'Discard withdraws the edit and its failure');
    await titleShows(startTitle,'after Discard');
    assert(await reloadGeneration()>g1,'the text is shown by reloading the preview from the file');
    assert.equal(await fileTitle(),startTitle,'the file never changed');
    trail.push({step:'Discard',file:await fileTitle(),preview:await shownTitle(),reloads:await reloadGeneration()-g1});
    await rebuild();
    await titleShows(startTitle,'after View, then Edit');
    trail.push({step:'View, then Edit',preview:await shownTitle()});
  });

  await caseRun('a padding edit and an inline text edit pending within the write delay, then Revert',async(trail)=>{
    await open();
    await holdAutoSave(true);
    try{
      await setPaddingTop('30');
      await assertPoll(pending,1,'the padding edit is pending');
      await topShows('30px','the preview shows the pending padding');
      const typed='Faro by sea';
      await editTitle(typed);
      await assertPoll(pending,2,'both edits are pending');
      await titleShows(typed,'the frame shows the pending text');
      trail.push({step:'two edits (pending)',preview:[await shownTop(),await shownTitle()]});
      const g1=await reloadGeneration();
      await runCommand('eckRevert');
      await assertPoll(pending,0,'Revert withdraws both edits');
      await titleShows(startTitle,'after Revert');
      await topShows('18px','after Revert');
      assert.equal(await fileTitle(),startTitle,'the title file never changed');
      assert.equal(await fileHas('padding-top: 30px;'),false,'the stylesheet never changed');
      trail.push({step:'Revert',preview:[await shownTop(),await shownTitle()],reloads:await reloadGeneration()-g1});
      await rebuild();
      await titleShows(startTitle,'after View, then Edit');
      await topShows('18px','after View, then Edit');
      trail.push({step:'View, then Edit',preview:[await shownTop(),await shownTitle()]});
    }finally{await holdAutoSave(false);}
  });

  await caseRun('a padding edit pending over a written one, then Discard',async(trail)=>{
    await open();
    await setPaddingTop('30');
    await assertPoll(async()=>[await pending(),await fileHas('padding-top: 30px;')],[0,true],'the first edit is written');
    await topShows('30px','the preview shows the written padding');
    await holdAutoSave(true);
    try{
      await setPaddingTop('40');
      await assertPoll(pending,1,'the second edit is pending');
      await topShows('40px','the preview shows the pending padding');
      trail.push({step:'30 written, 40 pending',preview:await shownTop()});
      const g1=await reloadGeneration();
      await runCommand('eckDiscard');
      await assertPoll(pending,0,'Discard withdraws the pending edit');
      await topShows('30px','after Discard: the written value');
      assert.equal(await reloadGeneration(),g1,'the file\'s value is shown by the declaration path: no reload');
      assert(await fileHas('padding-top: 30px;'),'the written edit stays in the file');
      trail.push({step:'Discard',preview:await shownTop(),reloads:await reloadGeneration()-g1});
      // The frame is rebuilt from a document that predates the written
      // edit (its write showed the value in place and reloaded nothing); the
      // value kept for it must be the file's.
      await rebuild();
      await topShows('30px','after View, then Edit');
      trail.push({step:'View, then Edit',preview:await shownTop()});
    }finally{await holdAutoSave(false);}
  });

  await caseRun('an undo of a written padding edit, still pending, then Discard',async(trail)=>{
    await open();
    await setPaddingTop('30');
    await assertPoll(async()=>[await pending(),await fileHas('padding-top: 30px;')],[0,true],'the edit is written');
    await topShows('30px','the preview shows the written padding');
    await holdAutoSave(true);
    try{
      await undo();
      await assertPoll(pending,1,'the undo is pending');
      await topShows('18px','the preview shows the pending undo');
      trail.push({step:'undo (pending)',preview:await shownTop()});
      const g1=await reloadGeneration();
      await runCommand('eckDiscard');
      await assertPoll(pending,0,'Discard withdraws the undo');
      assert(await fileHas('padding-top: 30px;'),'the file still holds the edit');
      await topShows('30px','after Discard: the edit the file holds');
      assert.equal(await reloadGeneration(),g1,'the file\'s value is shown by the declaration path: no reload');
      const field=p.getByRole('textbox',{name:'Padding top',exact:true});
      await assertPoll(async()=>(await field.inputValue()).replace(/px$/,''),'30','the inspector shows the edit the file holds');
      trail.push({step:'Discard',preview:await shownTop(),field:await field.inputValue(),reloads:await reloadGeneration()-g1});
      await rebuild();
      await topShows('30px','after View, then Edit');
      trail.push({step:'View, then Edit',preview:await shownTop()});
    }finally{await holdAutoSave(false);}
  });

  // A new edit ends redo but does not write the undo: its plan stays
  // pending, Discard drops it, and the file keeps the edit it undid. The
  // model, the field and the preview show that edit afterwards, and it is
  // in the history again: Ctrl+Z undoes it.
  await caseRun('an undo of a written padding edit, still pending, then a later edit, then Discard',async(trail)=>{
    await open();
    await setPaddingTop('30');
    await assertPoll(async()=>[await pending(),await fileHas('padding-top: 30px;')],[0,true],'the edit is written');
    await topShows('30px','the preview shows the written padding');
    await holdAutoSave(true);
    try{
      await undo();
      await assertPoll(pending,1,'the undo is pending');
      await topShows('18px','the preview shows the pending undo');
      await setPaddingTop('40');
      await assertPoll(pending,2,'the undo and the later edit are pending');
      await topShows('40px','the preview shows the later edit');
      trail.push({step:'undo, then 40 (pending)',preview:await shownTop()});
      const g1=await reloadGeneration();
      await runCommand('eckDiscard');
      await assertPoll(pending,0,'Discard withdraws the undo and the later edit');
      assert(await fileHas('padding-top: 30px;'),'the file still holds the edit');
      await topShows('30px','after Discard: the edit the file holds');
      assert.equal(await reloadGeneration(),g1,'the file\'s value is shown by the declaration path: no reload');
      const field=p.getByRole('textbox',{name:'Padding top',exact:true});
      await assertPoll(async()=>(await field.inputValue()).replace(/px$/,''),'30','the inspector shows the edit the file holds');
      trail.push({step:'Discard',preview:await shownTop(),field:await field.inputValue(),reloads:await reloadGeneration()-g1});
      await rebuild();
      await topShows('30px','after View, then Edit');
      trail.push({step:'View, then Edit',preview:await shownTop()});
      await undo();
      await assertPoll(pending,1,'Ctrl+Z undoes the edit the file holds');
      await topShows('18px','after Ctrl+Z');
      trail.push({step:'Ctrl+Z',pending:await pending(),preview:await shownTop()});
    }finally{await holdAutoSave(false);}
  });

  // Control: with nothing pending, Discard is refused and nothing moves,
  // and View, then Edit keeps a written value without any Discard.
  await caseRun('control: Discard with nothing pending is refused and changes nothing',async(trail)=>{
    await open();
    await setPaddingTop('30');
    await assertPoll(async()=>[await pending(),await fileHas('padding-top: 30px;')],[0,true],'the edit is written');
    await topShows('30px','the preview shows the written padding');
    const g1=await reloadGeneration();
    const option=await paletteOption('eckDiscard');
    assert.equal(await option.getAttribute('aria-disabled'),'true','Discard is refused with nothing pending');
    const refusal=await option.getAttribute('data-command-diagnostic');
    assert.equal(refusal,'There are no edits to discard.','the refusal says why');
    // Playwright does not click an `aria-disabled` element on its own; the
    // palette does take that click, and runs the command to show its refusal.
    await option.click({force:true});
    await p.keyboard.press('Escape');
    assert.equal(await shownTop(),'30px','the refused command changed nothing on screen');
    assert.equal(await reloadGeneration(),g1,'the refused command reloaded nothing');
    assert(await fileHas('padding-top: 30px;'),'the refused command changed no file');
    trail.push({step:'Discard (refused)',refusal,preview:await shownTop()});
    await rebuild();
    await topShows('30px','after View, then Edit');
    trail.push({step:'View, then Edit',preview:await shownTop()});
  });

  writeFileSync(pub+'/proof.json',JSON.stringify(proof,null,2));
  for(const c of proof.cases)console.log((c.ok?'ok   ':'FAIL ')+c.name+(c.ok?'':' -- '+c.error));
  assert.deepEqual(proof.failures,[],'every case shows the file in the preview');
  assert.deepEqual(proof.errors,[]);
  console.log('Revert and Discard preview GUI passed:',pub,proof.cases.length);
} finally {
  if(browser)await browser.close();
  await new Promise(resolve=>server.close(resolve));
}
