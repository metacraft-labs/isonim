/** A mode change keeps a component story on the surface View shows it on
 * (Chromium).
 *
 * For a given story and viewport the previewed content's layout is the same
 * in View, Comment and Edit: a mode change only overlays the mode's
 * affordances (the selection bridge) on the same render. It must not move
 * the story to another preview frame, resize or re-scale that frame, or
 * change the width the content wraps at, and coming back to View must give
 * back the View it left.
 *
 * Entering Comment or Edit on a component story used to swap the component
 * detail view for the source-edit view: the visible preview iframe changed
 * (index 0 to index 1 of the editor's preview frames), and the new one was
 * laid out at the viewport chip's width and scaled down to fit the column
 * (Desktop: 1440 px at `scale(0.675)`), where View lays the same story out at
 * the column's width (about 900 px) whatever the chip says. Leaving Edit did
 * not swap back.
 *
 * Cases, each for the Desktop and the Phone chip: the story sampled in View,
 * Comment, Edit and View again. A sample lists every preview iframe the
 * editor mounts for the selected story -- which one is visible, its layout
 * width (`clientWidth`), its drawn width, every transform between it and the
 * editor's body, and whether its document carries the selection bridge. The
 * visible frame, its widths and its transforms must be the same in every
 * mode; the bridge is there in Comment and Edit only, and the story's own
 * markup is in the frame in every mode. In Comment and Edit the width the
 * editor writes edits for (`previewRenderedWidth`) is that frame's layout
 * width.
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
const pub=mkdtempSync(path.join(process.env.ISONIM_POPUP_ARTIFACTS||tmpdir(),'editor-mode-surface-'));
copyFileSync(bundle,pub+'/editor.js');
for(const [from,to] of [['src/isonim/editor/index.html','index.html'],['node_modules/fabric/dist/index.min.js','fabric.min.js'],['node_modules/paper/dist/paper-core.min.js','paper-core.min.js'],['node_modules/svgo/dist/svgo.browser.js','svgo.browser.js']])copyFileSync(repo+'/'+from,pub+'/'+to);
const types={'.js':'text/javascript','.html':'text/html'};
const server=createServer((req,res)=>{const url=new URL(req.url,'http://x');const name=url.pathname==='/'?'index.html':url.pathname.slice(1);
  const file=path.join(pub,path.basename(name));if(!existsSync(file)){res.writeHead(404);res.end();return;}
  res.writeHead(200,{'content-type':types[path.extname(file)]||'application/octet-stream'});res.end(readFileSync(file));});
await new Promise(resolve=>server.listen(Number(process.env.ISONIM_EDITOR_MODE_SURFACE_PORT||0),'127.0.0.1',resolve));
const origin='http://127.0.0.1:'+server.address().port;
const proof={head:process.env.ISONIM_TEST_HEAD||'working copy',cases:[],failures:[],errors:[]};
// The frames that preview the selected story, one per view (the list in
// `src/isonim/editor/preview_identity.nim`).
const frameSelector=['data-component-project-frame','data-component-edit-frame','data-page-project-frame','data-foundation-project-frame'].map(a=>'iframe['+a+']').join(',');
// Markup of the story itself (the example's DestinationCard), present in its
// document whatever the mode.
const storyMarkup='[data-testid="component-edit-preview"]';
let browser;
try {
  const env={...process.env};delete env.LD_LIBRARY_PATH;
  browser=await chromium.launch({headless:true,env,executablePath:process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE});
  const p=await browser.newPage({viewport:{width:1600,height:1000}});p.setDefaultTimeout(60000);
  p.on('pageerror',e=>proof.errors.push(e.message));
  await p.route(url=>!url.href.startsWith(origin),route=>route.abort());

  // Every preview frame, in document order.
  // The width the editor stamps edits and breakpoint questions with.
  const reportedWidth=()=>p.evaluate(()=>globalThis.__isonimEditorVm?.previewRenderedWidth?.value??null);
  const sample=()=>p.evaluate(({frameSelector,storyMarkup})=>[...document.querySelectorAll(frameSelector)].map((f,index)=>{
    const visible=!!f.getClientRects().length&&getComputedStyle(f).visibility!=='hidden';
    const transforms=[];
    for(let n=f;n&&n!==document.body;n=n.parentElement){const t=getComputedStyle(n).transform;if(t&&t!=='none')transforms.push(t);}
    let doc=null;try{doc=f.contentDocument;}catch{}
    return {index,visible,title:f.getAttribute('title'),clientWidth:f.clientWidth,
      drawnWidth:Math.round(f.getBoundingClientRect().width),transforms,
      ready:!!doc&&doc.readyState==='complete',
      story:!!doc&&!!doc.querySelector(storyMarkup),
      bridge:!!doc&&!!doc.getElementById('isonim-editor-selection-style')};
  }),{frameSelector,storyMarkup});
  const shown=frames=>frames.filter(f=>f.visible);
  // Waits until exactly one frame is visible, its document has loaded and
  // shows the story, and it carries the bridge exactly when `bridged`; then
  // returns the sample. A swap shows up as a different visible index, not as
  // a timeout, because the swapped-to frame also settles.
  async function settled(bridged){
    const deadline=Date.now()+30000;let last;
    while(Date.now()<deadline){
      last=await sample();const v=shown(last);
      if(v.length===1&&v[0].ready&&v[0].story&&v[0].bridge===bridged&&v[0].clientWidth>0){
        await p.waitForTimeout(250);const again=await sample();
        if(JSON.stringify(again)===JSON.stringify(last))return last;
      }
      await p.waitForTimeout(100);
    }
    throw new Error('the preview did not settle with bridge='+bridged+': '+JSON.stringify(last));
  }
  const modeButton=m=>p.locator('[aria-label="Preview mode"]').getByRole('button',{name:'Switch to '+m+' mode',exact:true});
  const viewportButton=slug=>p.locator('[data-preview-viewport="'+slug+'"]').first();
  async function caseRun(name,fn){
    const trail=[];
    try{await fn(trail);proof.cases.push({name,ok:true,trail});}
    catch(error){proof.cases.push({name,ok:false,trail,error:String(error.message)});proof.failures.push(name+': '+error.message);}
  }

  // Each case starts from a fresh editor, so no case inherits the surface an
  // earlier one left the story on.
  async function openStory(viewport){
    await p.goto(origin+'/');
    await p.getByRole('button',{name:'Open Components section'}).click();
    await p.getByRole('button',{name:'Toggle DestinationCard stories'}).click();
    await p.getByRole('button',{name:'Select story DestinationCard / Default'}).click();
    await modeButton('view').click();
    await viewportButton(viewport).click();
  }

  for(const viewport of ['desktop','phone']){
    await caseRun(viewport+': View, Comment, Edit and View again show one surface at one size',async(trail)=>{
      await openStory(viewport);
      const base=await settled(false);
      trail.push({mode:'view',frames:base});
      const before=shown(base)[0];
      for(const [mode,bridged] of [['comment',true],['edit',true],['view',false]]){
        await modeButton(mode).click();
        const frames=await settled(bridged);
        trail.push({mode,frames});
        const now=shown(frames)[0];
        assert.equal(now.index,before.index,mode+': the visible preview frame is the one View showed ('+before.title+'), not '+now.title);
        assert.equal(now.clientWidth,before.clientWidth,mode+': the frame is laid out at the width View used');
        assert.equal(now.drawnWidth,before.drawnWidth,mode+': the frame is drawn at the size View drew it');
        assert.deepEqual(now.transforms,before.transforms,mode+': the frame is scaled as View scaled it');
        // Edits made here are written for the width the story is laid out at.
        if(bridged)assert.equal(await reportedWidth(),now.clientWidth,mode+': the editor reports the frame\'s layout width');
      }
    });
  }

  writeFileSync(pub+'/proof.json',JSON.stringify(proof,null,2));
  for(const c of proof.cases){
    console.log((c.ok?'ok   ':'FAIL ')+c.name+(c.ok?'':' -- '+c.error));
    for(const step of c.trail)console.log('  '+step.mode.padEnd(8)+JSON.stringify(step.frames.map(f=>(f.visible?'VIS':'hid')+':'+f.index+':'+f.clientWidth+'/'+f.drawnWidth+':'+(f.transforms.join(' ')||'-')+':br'+(f.bridge?1:0))));
  }
  assert.deepEqual(proof.failures,[],'a mode change keeps the story on one surface at one size');
  assert.deepEqual(proof.errors,[]);
  console.log('Editor mode-switch surface GUI passed:',pub,proof.cases.length);
} finally {
  if(browser)await browser.close();
  await new Promise(resolve=>server.close(resolve));
}
