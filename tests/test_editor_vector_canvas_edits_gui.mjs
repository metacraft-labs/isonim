/** Vector canvas edits besides drawing with a shape tool and the Select
 * tool's transforms (editor spec "Vector Tools": "Pencil | Freehand drawing,
 * auto-smoothed", "Text | Text on canvas"; "Saving": every vector edit is a
 * commit, one timeline for undo and redo).
 *
 * Cases. (1) Pencil, writable: a pointer stroke adds one smoothed path,
 * one source change, written; the editor's undo and redo write the exact
 * bytes back and take the stroke off and put it on again. (2) Pencil,
 * read-only: the stroke is refused at the act, taken off, the reason shown,
 * nothing written, no further change. (3) Text, writable: typing into the
 * title and leaving it is one written change; undo and redo at exact bytes
 * put the text back and again. (4) Text, read-only: refused, the text goes
 * back. (5) Ctrl+Z with the canvas focused is one undo of the one timeline:
 * after a node nudge and a card move, the first undo takes back only the
 * move, the second only the nudge, and Ctrl+Shift+Z redoes the nudge -- no
 * path-node undo runs beside it and no extra entry appears; with a path
 * redo available, Ctrl+Y does nothing. (6) A pointer node drag is one
 * path-history entry, so the toolbar's path undo takes it back. (7) At
 * 1440, 900 and 769px (the narrowest width the vector view is shown at)
 * the toolbars keep every action on screen -- no clipping ancestor or the
 * viewport cuts one, and nothing is drawn over it -- and clicking one does
 * not scroll the canvas away. (8) A symbol whose content is a whole
 * `<svg>` (as a sidebar SVG symbol row's "Edit" opens it, on its artboard):
 * the artboard wears the editor theme's card surface and follows a theme
 * switch, without its ground entering the export (editor spec "Built with
 * IsoNim (Dogfooding)": theme tokens); the editable path's nodes are shown
 * on the overlay, each at the point
 * where the canvas draws the symbol's path, and a node drag moves the
 * symbol's own shape, keeping its fill and adding no shape: one source
 * change, written, one path-history entry, which the path undo takes back
 * (editor spec "Path & Bezier Curve Editing", "Opening the vector editor").
 * (9) Opening a symbol whose content is a bare `<path>` (the sidebar's
 * "Edit" on it) after an `<svg>` symbol: the overlay shows that symbol's
 * path nodes and none of the previous symbol's, no path history is carried
 * over, and a node nudge moves the new symbol's path and draws no leftover
 * of the previous one (the same spec sections). (10) After that switch,
 * the editor's undo and redo of an edit of the open symbol take it back
 * and make it again on the canvas, and of the edit made on the previous
 * symbol revert and reapply that file while the canvas keeps showing the
 * open symbol: its size, its path and none of the previous symbol's
 * shapes ("Opening the vector editor"). (11) An undo or redo of an edit
 * of the open symbol made before the canvas showed it (the symbol was
 * opened again from the sidebar since) loads the symbol again from its
 * file as the step left it: after a redo the canvas shows the redone
 * nudge and the next edit writes exactly what the same edit wrote on top
 * of the nudge before; after an undo it shows the symbol as opened and
 * the next edit writes exactly what that edit wrote there, without the
 * undone nudge (the same spec section). (12) An edit of a symbol opened
 * after another symbol's edit is that symbol's: after a Pin nudge, a
 * Compass nudge, and both symbols opened again, each shows its own edit as
 * its file holds it, and the editor's undo of the Compass nudge shows the
 * Compass symbol as it was before the nudge -- none of the Pin symbol's
 * content -- and the next edit writes exactly what the same edit wrote on
 * the Compass symbol as opened (the same spec section). (13) The
 * inspector's Fill row reports the fill the canvas draws: a path with no
 * `fill` is drawn black, the SVG initial value, and the row shows that
 * colour marked as the default; `fill="none"` shows "No fill"; an explicit
 * colour shows that colour. Recolouring the selected path from the
 * toolbar is one written edit after which the row shows the new colour,
 * for each of the three paths (SVG 2 "Painting": the `fill` property,
 * https://www.w3.org/TR/SVG2/painting.html#FillProperty). (14) The Stroke
 * row likewise: a path with no `stroke` is drawn without one, SVG's
 * initial stroke being `none`, and the row shows "No stroke", as it does
 * for `stroke="none"`; an explicit colour shows that colour. The toolbar's
 * Stroke action on each is one written edit after which the row shows the
 * new colour (https://www.w3.org/TR/SVG2/painting.html#StrokeProperty;
 * editor spec "Loading a symbol": a shape's paint is the paint it renders
 * with, else SVG's initial paint, a black fill and no stroke).
 * (15) The Fill and Stroke rows report the paint drawn, as SVG resolves
 * it, and the canvas draws that paint: a `<line>` never draws a fill, so
 * one inheriting a fill reads "No fill"; a `style` declaration wins over
 * the presentation attribute (CSS beats presentation attributes,
 * https://www.w3.org/TR/SVG2/styling.html#PresentationAttributes);
 * `currentColor` is the shape's `color`, its own, inherited or the
 * initial black (https://www.w3.org/TR/css-color-4/#currentcolor-color);
 * a named colour is shown as hex, as an explicit hex is
 * (https://www.w3.org/TR/css-color-4/#named-colors). Each sample checks
 * the row's text, its swatch and the pixel the canvas draws at the shape.
 * (16) The Stroke section's Width, Cap and Join rows report the stroke's
 * `stroke-width`, `stroke-linecap` and `stroke-linejoin` -- the shape's
 * own, inherited, else SVG's initial `1`, `butt` and `miter`, marked as
 * the default -- which are what the canvas strokes the shape with
 * (https://www.w3.org/TR/SVG2/painting.html#StrokeProperties). With no
 * stroke drawn they do not apply: each row is shown disabled, with the
 * reason, and reads as a dash.
 * (17) The Layers panel lists the symbol's shapes, one row each: a
 * symbol that draws none shows no rows, only a note that it has no layers
 * and how one is added, while Fill and Stroke say nothing is drawn; a
 * symbol whose content is a bare `<path>` lists that path (editor spec
 * "Symbols": a symbol's drawn shapes are its objects).
 * (18) A symbol whose content is bare markup is drawn on its artboard with
 * its own shapes only -- none of the demo canvas's sample shapes -- and a
 * canvas edit of it writes its one path and nothing else (editor spec
 * "Symbols", "Opening the vector editor").
 *
 * Cases 1-7 act on the demo canvas's sample shapes, so they open a symbol
 * with no content (`__isonimShorthandVectorSymbolEmpty`), the only symbol
 * the demo canvas is drawn for.
 *
 * No mocks: the editor example's real vector view, fabric adapter and
 * writer (`tests/helpers/editor_shorthand_order_workspace.nim`), served by a
 * plain static server started here; Chromium and real pointer and keyboard
 * input.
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
const pub=mkdtempSync(path.join(process.env.ISONIM_POPUP_ARTIFACTS||tmpdir(),'vector-canvas-edits-'));
copyFileSync(bundle,pub+'/editor.js');
for(const [from,to] of [['node_modules/fabric/dist/index.min.js','fabric.min.js'],['node_modules/paper/dist/paper-core.min.js','paper-core.min.js'],['node_modules/svgo/dist/svgo.browser.js','svgo.browser.js']])copyFileSync(repo+'/'+from,pub+'/'+to);
const index=readFileSync(repo+'/src/isonim/editor/index.html','utf8');
let readOnly='',svgSymbol='',pinSymbol='',symbolFill='',symbolStroke='',symbolMarkup='',symbolEmpty='';
const page=()=>index.replace('<script src="editor.js"></script>','<script>window.__isonimShorthandReadOnly='+JSON.stringify(readOnly)+';window.__isonimShorthandVectorSymbols="1";window.__isonimShorthandVectorSymbolSvg='+JSON.stringify(svgSymbol)+';window.__isonimShorthandVectorPinSymbol='+JSON.stringify(pinSymbol)+';window.__isonimShorthandVectorSymbolFill='+JSON.stringify(symbolFill)+';window.__isonimShorthandVectorSymbolStroke='+JSON.stringify(symbolStroke)+';window.__isonimShorthandVectorSymbolMarkup='+JSON.stringify(symbolMarkup)+';window.__isonimShorthandVectorSymbolEmpty='+JSON.stringify(symbolEmpty)+';</script><script src="editor.js"></script>');
const types={'.js':'text/javascript','.mjs':'text/javascript','.html':'text/html'};
const server=createServer((req,res)=>{const url=new URL(req.url,'http://x');const name=url.pathname==='/'?'index.html':url.pathname.slice(1);
  if(name==='index.html'){res.writeHead(200,{'content-type':'text/html'});res.end(page());return;}
  const file=path.join(pub,path.basename(name));if(!existsSync(file)){res.writeHead(404);res.end();return;}
  res.writeHead(200,{'content-type':types[path.extname(file)]||'application/octet-stream'});res.end(readFileSync(file));});
await new Promise(resolve=>server.listen(Number(process.env.ISONIM_VECTOR_CANVAS_EDITS_PORT||0),'127.0.0.1',resolve));
const origin='http://127.0.0.1:'+server.address().port;
const cases=[],errors=[];
const readOnlyWhy=/This project is view-only, so changes cannot be saved\./;
let browser;
try {
  const env={...process.env};delete env.LD_LIBRARY_PATH;
  browser=await chromium.launch({headless:true,env,executablePath:process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE});
  const p=await browser.newPage({viewport:{width:1440,height:900}});p.setDefaultTimeout(30000);
  p.on('pageerror',e=>errors.push(e.message));
  await p.route(url=>!url.href.startsWith(origin),route=>route.abort());
  const host=()=>p.locator('[data-vector-adapter="fabric"][role="application"]');
  const count=async()=>Number(await host().getAttribute('data-vector-object-count'));
  const events=()=>p.evaluate(()=>window.__vectorEvents);
  const pending=()=>p.evaluate(()=>window.__isonimEditor.pendingSourceEdits());
  const note=()=>p.locator('[data-vector-refusal]');
  const noteShown=()=>note().isVisible();
  // The vector symbol file's written content (the demo workspace's write
  // receipt; the test host publishes its starting content at load): an edit
  // is written once this changes, not merely once nothing is pending --
  // which also holds before the edit's deferred commit has staged anything.
  const vectorFile='examples/wanderlust/design-system/vector-symbols.svg';
  const sources=()=>p.evaluate(f=>{const s=window.__isonimDemoSources;return s&&typeof s[f]==='string'?s[f]:null;},vectorFile);
  async function assertPoll(read,expected,what,ms=20000){
    const deadline=Date.now()+ms;let last;
    while(Date.now()<deadline){last=await read();try{assert.deepEqual(last,expected);return;}catch{}await p.waitForTimeout(100);}
    assert.deepEqual(last,expected,what);
  }
  // An accepted edit made after `before` was read: its source is written,
  // then nothing is left pending and the canvas marks the source saved.
  async function written(before,what){
    assert.equal(typeof before,'string',what+': the vector file held content before the edit');
    await assertPoll(async()=>(await sources())!==before,true,what+': the source is written');
    await assertPoll(pending,0,what+': nothing left pending');
    await assertPoll(()=>host().getAttribute('data-vector-source-pending'),'0',what+': the canvas marks the source saved');
    return sources();
  }
  async function openVector(ro,{empty=false}={}){
    readOnly=ro?'1':'';
    await p.goto(origin+'/?view=vector');
    await host().waitFor();
    // The loaded symbol's objects are imported asynchronously; the accepted
    // canvas is taken once they are. A symbol that draws nothing (`empty`)
    // has no objects to wait for.
    await assertPoll(async()=>(await host().getAttribute('data-vector-accepted-count'))===(await host().getAttribute('data-vector-object-count'))&&(empty||(await count())>0),true,'the symbol is loaded');
    await p.waitForTimeout(500);
    assert.match(await sources()||'',/<svg/,'the vector file\'s starting content is published');
    await p.evaluate(()=>{window.__vectorEvents=0;document.addEventListener('isonim-vector-source-change',()=>{window.__vectorEvents++;},true);});
  }

  // Where a canvas object is, in canvas coordinates: its centre (fabric 7
  // objects have a centre origin), through its full transform, so a member
  // of a multi-selection reads where it is on the canvas.
  const obj=(name)=>p.evaluate(n=>{const h=document.querySelector('[data-vector-adapter="fabric"][role="application"]');const e=h.__isonimVectorEditor;const o=e.canvas.getObjects().find(o=>o.name===n);if(!o)return null;
    const c=fabric.util.transformPoint(new fabric.Point(0,0),o.calcTransformMatrix());const d=fabric.util.qrDecompose(o.calcTransformMatrix());const r=(v)=>Math.round(v*100)/100;
    return {x:r(c.x),y:r(c.y),scaleX:r(d.scaleX),scaleY:r(d.scaleY),angle:r(d.angle),skewX:r(d.skewX)};},name);
  const active=()=>p.evaluate(()=>{const e=document.querySelector('[data-vector-adapter="fabric"][role="application"]').__isonimVectorEditor;const a=e.canvas.getActiveObject();if(!a)return [];return a instanceof fabric.ActiveSelection?a.getObjects().map(o=>o.name).sort():[a.name];});
  const control=(name,corner)=>p.evaluate(([n,k])=>{const e=document.querySelector('[data-vector-adapter="fabric"][role="application"]').__isonimVectorEditor;const o=e.canvas.getActiveObject();const c=o&&o.oCoords&&o.oCoords[k];return c?[c.x,c.y]:null;},[name,corner]);
  // Page coordinates of a canvas point. No scrolling into view first: the
  // toolbar keeps every action on screen, and a click that scrolled the
  // canvas away would put the pointer off it.
  const at=async(x,y)=>{const b=await host().locator('canvas.upper-canvas').boundingBox();return [b.x+x,b.y+y];};
  async function drag(from,dx,dy,{shift=false}={}){
    const [sx,sy]=await at(from[0],from[1]);
    if(shift)await p.keyboard.down('Shift');
    await p.mouse.move(sx,sy);await p.mouse.down();
    for(let i=1;i<=6;i++)await p.mouse.move(sx+dx*i/6,sy+dy*i/6);
    await p.mouse.up();
    if(shift)await p.keyboard.up('Shift');
  }
  async function click(x,y,{shift=false}={}){const [sx,sy]=await at(x,y);if(shift)await p.keyboard.down('Shift');await p.mouse.click(sx,sy);if(shift)await p.keyboard.up('Shift');}
  // The editor's undo and redo (one timeline), from the page rather than
  // the canvas, which has its own path-node undo keys.
  async function editorKey(combo){await p.evaluate(()=>document.activeElement&&document.activeElement.blur&&document.activeElement.blur());await p.keyboard.press(combo);}
  async function settledAt(bytes,what){await assertPoll(sources,bytes,what+': the file holds exactly these bytes');await assertPoll(pending,0,what+': nothing left pending');}
  // The card's group in the written SVG: its transform matrix.
  const cardMatrix=(svg)=>{const m=/<g transform="(matrix\([^)]*\))"\s*>\s*<rect style="stroke: rgb\(59,130,246\)/.exec(svg||'');return m?m[1]:null;};
  const badgeMatrix=(svg)=>{const m=/<g transform="(matrix\([^)]*\))"\s*>\s*<circle style="stroke: rgb\(16,185,129\)/.exec(svg||'');return m?m[1]:null;};
  const cardAt=[90,110],badgeAt=[300,124];


  const tool=(name)=>p.getByRole('button',{name:'Select '+name+' vector tool',exact:true}).click();
  const names=()=>p.evaluate(()=>document.querySelector('[data-vector-adapter="fabric"][role="application"]').__isonimVectorEditor.canvas.getObjects().map(o=>o.name));
  const textOf=(n)=>p.evaluate(n=>{const o=document.querySelector('[data-vector-adapter="fabric"][role="application"]').__isonimVectorEditor.canvas.getObjects().find(o=>o.name===n);return o?o.text:null;},n);
  const node0=()=>p.evaluate(()=>{const n=document.querySelector('[data-vector-adapter="fabric"][role="application"]').__isonimVectorEditor.pathSegments()[0];return [Math.round(n.x*100)/100,Math.round(n.y*100)/100];});
  async function stroke(points){const [sx,sy]=await at(...points[0]);await p.mouse.move(sx,sy);await p.mouse.down();for(const pt of points.slice(1)){const [x,y]=await at(...pt);await p.mouse.move(x,y);}await p.mouse.up();}
  const wave=[];for(let i=0;i<=24;i++)wave.push([420+i*6,300+Math.round(18*Math.sin(i/3))]);
  async function settleRefused(what,expect){
    await assertPoll(events,expect,what+': one source change');
    await note().waitFor({state:'visible'});
    assert.match(await note().textContent(),readOnlyWhy,what+': the reason is shown under the canvas');
    await p.waitForTimeout(2500);
    assert.equal(await events(),expect,what+': no further source change follows the refusal');
    assert.equal(await pending(),0,what+': nothing staged');
  }
  async function typeIntoTitle(suffix){
    // A double-click on the title enters text editing; End, the suffix,
    // and Escape leave it.
    const [x,y]=await at(60,28);
    await p.mouse.dblclick(x,y);
    await assertPoll(()=>p.evaluate(()=>{const o=document.querySelector('[data-vector-adapter="fabric"][role="application"]').__isonimVectorEditor.canvas.getObjects().find(o=>o.name==='title');return !!(o&&o.isEditing);}),true,'the title is being edited');
    await p.keyboard.press('End');
    await p.keyboard.type(suffix);
    await p.keyboard.press('Escape');
    await assertPoll(()=>p.evaluate(()=>{const o=document.querySelector('[data-vector-adapter="fabric"][role="application"]').__isonimVectorEditor.canvas.getObjects().find(o=>o.name==='title');return !!(o&&o.isEditing);}),false,'the title is left');
  }

  // Cases 1-7 act on the demo canvas's sample shapes (the title, the card,
  // the demo path), which only a symbol with no content is drawn with.
  symbolEmpty='1';

  // 1. Pencil, writable.
  {
    await openVector(false);
    const s0=await sources();const before=await count();
    await tool('Pencil');
    await stroke(wave);
    await assertPoll(count,before+1,'the stroke is on the canvas');
    const drawn=await p.evaluate(()=>{const o=document.querySelector('[data-vector-adapter="fabric"][role="application"]').__isonimVectorEditor.canvas.getObjects().find(o=>o.name==='drawn-pencil');return o?{commands:o.path.map(c=>c[0]).join(''),stroke:o.stroke}:null;});
    assert(drawn,'the stroke is a drawn-pencil path');
    assert.match(drawn.commands,/Q/,'the stroke is smoothed (quadratic segments): '+drawn.commands);
    const s1=await written(s0,'the stroke');
    assert.ok((s1.match(/<path/g)||[]).length>(s0.match(/<path/g)||[]).length||s1.includes('stroke: rgb(248,250,252)'),'the written source has the stroke');
    await p.waitForTimeout(800);
    assert.equal(await events(),1,'one source change per stroke');
    await editorKey('Control+z');
    await settledAt(s0,'undo of the stroke');
    assert.equal(await count(),before,'undo takes the stroke off');
    await editorKey('Control+Shift+z');
    await settledAt(s1,'redo of the stroke');
    assert.equal(await count(),before+1,'redo puts it on again');
    cases.push('Pencil, writable: a stroke is one smoothed path and one written change, undone and redone at exact bytes');
  }

  // 2. Pencil, read-only.
  {
    await openVector(true);
    const s0=await sources();const before=await count();
    await tool('Pencil');
    await stroke(wave);
    await settleRefused('a refused stroke',1);
    assert.equal(await count(),before,'the refused stroke is taken off');
    assert.ok(!(await names()).includes('drawn-pencil'),'no pencil path stays');
    assert.equal(await sources(),s0,'nothing written');
    cases.push('Pencil, read-only: a stroke is refused at the act and taken off, with the reason, once');
  }

  // 3. Text, writable.
  {
    await openVector(false);
    const s0=await sources();const t0=await textOf('title');
    await typeIntoTitle(' probe');
    assert.equal(await textOf('title'),t0+' probe','the title holds the typed text');
    const s1=await written(s0,'the text edit');
    assert.ok(s1.includes(t0+' probe')||s1.includes('probe'),'the written source has the text');
    await p.waitForTimeout(800);
    assert.equal(await events(),1,'one source change for the text edit');
    await editorKey('Control+z');
    await settledAt(s0,'undo of the text edit');
    assert.equal(await textOf('title'),t0,'undo puts the text back');
    await editorKey('Control+Shift+z');
    await settledAt(s1,'redo of the text edit');
    assert.equal(await textOf('title'),t0+' probe','redo types it again');
    cases.push('text, writable: an edit of the canvas text is one written change, undone and redone at exact bytes');
  }

  // 4. Text, read-only.
  {
    await openVector(true);
    const s0=await sources();const t0=await textOf('title');
    await typeIntoTitle(' probe');
    await settleRefused('a refused text edit',1);
    assert.equal(await textOf('title'),t0,'the refused text edit is put back');
    assert.equal(await sources(),s0,'nothing written');
    cases.push('text, read-only: a canvas text edit is refused at the act and put back, with the reason, once');
  }

  // 5. Ctrl+Z on the focused canvas: one undo of one timeline.
  {
    await openVector(false);
    const s0=await sources();const n0=await node0();
    await p.locator('[data-vector-action="path-nudge-right"]').first().click();
    const s1=await written(s0,'the nudge');
    await click(...cardAt);
    await drag(cardAt,40,30);
    const s2=await written(s1,'the card move');
    const focused=()=>p.evaluate(()=>document.activeElement===document.querySelector('[data-vector-adapter="fabric"][role="application"]'));
    assert.equal(await focused(),true,'the canvas has keyboard focus');
    const n=await events();
    await p.keyboard.press('Control+z');
    await settledAt(s1,'the first Ctrl+Z');
    const c1=await obj('card');
    assert.deepEqual([c1.x,c1.y],[72,96],'the first Ctrl+Z takes back the move');
    assert.deepEqual(await node0(),[n0[0]+4,n0[1]],'and only the move: the nudge stays');
    await p.keyboard.press('Control+z');
    await settledAt(s0,'the second Ctrl+Z');
    assert.deepEqual(await node0(),n0,'the second Ctrl+Z takes back the nudge');
    await p.keyboard.press('Control+Shift+z');
    await settledAt(s1,'Ctrl+Shift+Z');
    assert.deepEqual(await node0(),[n0[0]+4,n0[1]],'Ctrl+Shift+Z redoes the nudge');
    const c2=await obj('card');
    assert.deepEqual([c2.x,c2.y],[72,96],'and not the move');
    await p.waitForTimeout(800);
    assert.equal(await events(),n,'undo and redo record no canvas edit of their own');
    // Ctrl+Y on the canvas is nothing (it was the canvas's own path redo;
    // the editor's redo is Ctrl+Shift+Z).
    // With a path redo available (the toolbar's path undo), so that a
    // canvas path redo on Ctrl+Y would show.
    const pathDepths=async()=>[await host().getAttribute('data-vector-path-undo-depth'),await host().getAttribute('data-vector-path-redo-depth')];
    await p.locator('[data-vector-action="path-undo"]').first().click();
    const s3=await written(s1,'the toolbar path undo');
    assert.deepEqual(await node0(),n0,'the toolbar path undo takes the nudge back');
    const d0=await pathDepths();
    assert.equal(d0[1],'1','one path redo available');
    await click(650,400);
    assert.equal(await focused(),true,'the canvas has keyboard focus again');
    const nY=await events();
    await p.keyboard.press('Control+y');
    await p.waitForTimeout(1200);
    assert.equal(await sources(),s3,'Ctrl+Y writes nothing');
    assert.deepEqual(await node0(),n0,'Ctrl+Y moves no node');
    assert.deepEqual(await pathDepths(),d0,'Ctrl+Y steps no path history');
    assert.equal(await events(),nY,'Ctrl+Y records no canvas edit');

    cases.push('Ctrl+Z and Ctrl+Shift+Z on the focused canvas are one undo or redo of the one timeline each, with no path-node undo beside them; Ctrl+Y does nothing');
  }

  // 6. A pointer node drag is one path-history entry.
  {
    await openVector(false);
    const s0=await sources();const n0=await node0();
    const depth=()=>host().getAttribute('data-vector-path-undo-depth').then(v=>Number(v||0));
    assert.equal(await depth(),0,'no path history yet');
    const a=host().locator('[data-vector-anchor="node-0"]');const b=await a.boundingBox();
    await p.mouse.move(b.x+b.width/2,b.y+b.height/2);await p.mouse.down();
    for(let i=1;i<=4;i++)await p.mouse.move(b.x+b.width/2+5*i,b.y+b.height/2+3*i);
    await p.mouse.up();
    const s1=await written(s0,'the node drag');
    assert.deepEqual(await node0(),[n0[0]+20,n0[1]+12],'the node moved with the pointer');
    assert.equal(await depth(),1,'one path-history entry for the whole drag');
    await p.locator('[data-vector-action="path-undo"]').first().click();
    await assertPoll(node0,n0,'the toolbar path undo takes the drag back');
    await written(s1,'the path undo');
    cases.push('a pointer node drag is one path-history entry, which the toolbar path undo takes back');
  }

  // 7. The toolbars keep every action on screen, at a desktop width, a
  // narrow laptop width and the narrowest width the vector view is shown
  // at (769px: below it the editor shows no vector view).
  {
    // An action is on screen when no ancestor that clips (overflow other
    // than visible) and not the viewport cuts any of it, and nothing else
    // is drawn over it.
    const layout=()=>p.evaluate(()=>{
      const c=document.querySelector('[data-vector-adapter="fabric"] canvas.upper-canvas');
      const clipOf=(el)=>{let l=0,t=0,r=innerWidth,b=innerHeight;for(let e=el.parentElement;e;e=e.parentElement){const cs=getComputedStyle(e);if(cs.overflowX==='visible'&&cs.overflowY==='visible')continue;const q=e.getBoundingClientRect();const x0=q.left+e.clientLeft,y0=q.top+e.clientTop;l=Math.max(l,x0);t=Math.max(t,y0);r=Math.min(r,x0+e.clientWidth);b=Math.min(b,y0+e.clientHeight);}return {l,t,r,b};};
      // ... and nothing else is drawn over its centre.
      const covered=(btn)=>{const q=btn.getBoundingClientRect();const top=document.elementFromPoint(q.left+q.width/2,q.top+q.height/2);return !top||!(top===btn||btn.contains(top));};
      const off=[...document.querySelectorAll('[data-vector-action]')].filter(btn=>{const q=btn.getBoundingClientRect();const k=clipOf(btn);return q.width===0||q.left<k.l-0.5||q.right>k.r+0.5||q.top<k.t-0.5||q.bottom>k.b+0.5||covered(btn);}).map(b=>b.getAttribute('data-vector-action'));
      let scrolled=0;for(let e=c.parentElement;e;e=e.parentElement)scrolled+=e.scrollLeft;
      return {canvasLeft:Math.round(c.getBoundingClientRect().left),scrolled,off,count:document.querySelectorAll('[data-vector-action]').length};});
    for(const width of [1440,900,769]){
      await p.setViewportSize({width,height:900});
      await openVector(false);
      const l0=await layout();
      assert.equal(l0.count,24,width+'px: the 24 toolbar actions are there');
      assert.deepEqual(l0.off,[],width+'px: every toolbar action is on screen');
      for(const action of ['zoom-in','zoom-out','path-nudge-right','transform-selection','boolean-exclude','export']){
        await p.locator('[data-vector-action="'+action+'"]').first().click();
        const l=await layout();
        assert.equal(l.scrolled,l0.scrolled,width+'px: clicking '+action+' scrolls nothing sideways');
        assert.equal(l.canvasLeft,l0.canvasLeft,width+'px: clicking '+action+' leaves the canvas where it was');
      }
    }
    await p.setViewportSize({width:1440,height:900});
    cases.push('the toolbars keep every action on screen at 1440, 900 and 769px; clicking one leaves the canvas in place');
  }

  // From here on the symbols have content, drawn on their artboard.
  symbolEmpty='';

  // 8. A symbol whose content is a whole `<svg>`, opened on its artboard:
  // the path-node overlay is shown, at the symbol's drawn path, and a node
  // drag is one edit of that path.
  {
    svgSymbol='1';
    await openVector(false);
    // The Compass path `M12 2 l4 14 -4 -2 -4 2 4 -14 z` in a 24-unit
    // viewBox, drawn on the 288px artboard at (46, 46): 12px per unit, so
    // its first node (12, 2) is drawn at (46+12*12, 46+2*12) on the canvas.
    const shown=()=>p.evaluate(()=>{const h=document.querySelector('[data-vector-adapter="fabric"][role="application"]');const e=h.__isonimVectorEditor;
      const ov=h.querySelector('[data-vector-path-overlay]');const c=h.querySelector('canvas.upper-canvas').getBoundingClientRect();const r=(v)=>Math.round(v*100)/100;
      const anchors=[...ov.querySelectorAll('[data-vector-anchor]')].map(a=>{const q=a.getBoundingClientRect();return {id:a.getAttribute('data-vector-anchor'),w:q.width,x:r(q.left+q.width/2-c.left),y:r(q.top+q.height/2-c.top)};});
      return {display:getComputedStyle(ov).display,visible:h.dataset.vectorPathOverlayVisible,
        nodes:e.pathSegments().map(n=>({id:n.id,x:r(n.x),y:r(n.y)})),anchors,
        paths:e.canvas.getObjects().filter(o=>o instanceof fabric.Path).length,
        bound:!!e.editablePathObject&&e.canvas.getObjects().includes(e.editablePathObject),
        fill:e.editablePathObject?String(e.editablePathObject.fill):null};});
    // The artboard is editor chrome, so it takes the theme's card surface
    // and follows a theme switch; its background stays out of the export.
    const ground=()=>p.evaluate(()=>{const h=document.querySelector('[data-vector-adapter="fabric"][role="application"]');
      return {canvas:String(h.__isonimVectorEditor.canvas.backgroundColor),theme:getComputedStyle(h).getPropertyValue('--isonim-bg-card').trim(),
        exported:h.__isonimVectorEditor.rawSvg()};});
    const setTheme=(t)=>p.evaluate((t)=>{document.documentElement.setAttribute('data-theme',t);
      for(const e of document.querySelectorAll('[data-isonim-editor]'))e.setAttribute('data-theme',t);},t);
    {
      const light=await ground();
      assert.ok(light.theme.length>0,'the host sits in a theme');
      assert.equal(light.canvas,light.theme,'the artboard wears the theme\'s card surface');
      await setTheme('dark');
      await assertPoll(async()=>{const g=await ground();return g.canvas===g.theme&&g.canvas!==light.canvas;},true,'the artboard follows a switch to Dark');
      await setTheme('light');
      await assertPoll(async()=>(await ground()).canvas,light.canvas,'and back to Light');
      // fabric writes a canvas background as a full-size rect first thing.
      assert.ok(!/<rect[^>]*width="100%"[^>]*height="100%"/.test(light.exported),'the artboard\'s ground is not exported with the symbol');
    }
    const s0=await sources();const before=await shown();const objects=await count();
    assert.equal(before.display!=='none',true,'the path-node overlay is shown on the artboard');
    assert.equal(before.visible,'true','the overlay draws the path\'s nodes');
    assert.equal(before.bound,true,'the editable path is the symbol\'s shape on the canvas');
    assert.equal(before.paths,1,'the symbol\'s one path, and no other');
    assert.ok(before.nodes.length>=4,'the path\'s nodes are there: '+JSON.stringify(before.nodes));
    assert.deepEqual(before.nodes[0],{id:'node-0',x:190,y:70},'the first node is where the canvas draws it');
    assert.deepEqual(before.anchors.map(a=>a.id),before.nodes.map(n=>n.id),'one anchor per node');
    for(const [i,a] of before.anchors.entries()){
      assert.ok(a.w>0,a.id+' is drawn');
      assert.ok(Math.abs(a.x-before.nodes[i].x)<=1&&Math.abs(a.y-before.nodes[i].y)<=1,a.id+' is drawn at its node: '+JSON.stringify([a,before.nodes[i]]));
    }
    const depth=()=>host().getAttribute('data-vector-path-undo-depth').then(v=>Number(v||0));
    assert.equal(await depth(),0,'no path history yet');
    const a=host().locator('[data-vector-anchor="node-0"]');const b=await a.boundingBox();
    await p.mouse.move(b.x+b.width/2,b.y+b.height/2);await p.mouse.down();
    for(let i=1;i<=4;i++)await p.mouse.move(b.x+b.width/2+5*i,b.y+b.height/2+3*i);
    await p.mouse.up();
    const s1=await written(s0,'the artboard node drag');
    assert.equal(await events(),1,'the node drag is one source change');
    assert.deepEqual(await node0(),[210,82],'the node moved with the pointer');
    assert.equal(await depth(),1,'one path-history entry for the whole drag');
    const after=await shown();
    assert.equal(after.paths,1,'the drag edits the symbol\'s path and adds no shape');
    assert.equal(after.bound,true,'the edited shape is on the canvas');
    assert.equal(after.fill,before.fill,'the symbol\'s shape keeps its fill');
    assert.equal(await count(),objects,'the canvas holds as many shapes as before');
    assert.equal((s1.match(/<path/g)||[]).length,(s0.match(/<path/g)||[]).length,'the written symbol has as many paths as before');
    const moved=after.anchors.find(x=>x.id==='node-0');
    assert.ok(Math.abs(moved.x-210)<=1&&Math.abs(moved.y-82)<=1,'the node\'s anchor follows it: '+JSON.stringify(moved));
    await p.locator('[data-vector-action="path-undo"]').first().click();
    await assertPoll(node0,[190,70],'the toolbar path undo takes the drag back');
    await written(s1,'the path undo');
    svgSymbol='';
    cases.push('an <svg> symbol on its artboard, in the theme\'s colours, shows its path\'s nodes where they are drawn, and a node drag is one edit of its own shape');
  }

  // 9. From an `<svg>` symbol on its artboard to a bare-path symbol: the
  // editable path is the new symbol's, with no history, and a node edit
  // moves it and nothing else.
  {
    svgSymbol='1';pinSymbol='1';
    await openVector(false);
    // Where the canvas shows the editable path: its nodes, the overlay's
    // anchors (canvas coordinates), the path history's depth, and every
    // canvas path's nodes in canvas coordinates (through its transform).
    const state=()=>p.evaluate(()=>{const h=document.querySelector('[data-vector-adapter="fabric"][role="application"]');const e=h.__isonimVectorEditor;
      const ov=h.querySelector('[data-vector-path-overlay]');const c=h.querySelector('canvas.upper-canvas').getBoundingClientRect();const r=(v)=>Math.round(v*100)/100;
      const anchors=[...ov.querySelectorAll('[data-vector-anchor]')].map(a=>{const q=a.getBoundingClientRect();return {id:a.getAttribute('data-vector-anchor'),x:r(q.left+q.width/2-c.left),y:r(q.top+q.height/2-c.top)};});
      const drawn=(o)=>fabric.util.transformPath(o.path,o.calcTransformMatrix(),o.pathOffset).map(cmd=>cmd.length>=3?[r(cmd[cmd.length-2]),r(cmd[cmd.length-1])]:null).filter(Boolean);
      return {display:getComputedStyle(ov).display,width:e.canvas.getWidth(),
        nodes:e.pathSegments().map(n=>({id:n.id,x:r(n.x),y:r(n.y)})),anchors,
        undo:Number(h.dataset.vectorPathUndoDepth||0),redo:Number(h.dataset.vectorPathRedoDepth||0),
        bound:!!e.editablePathObject&&e.canvas.getObjects().includes(e.editablePathObject),
        editable:e.editablePathObject?drawn(e.editablePathObject):null,
        paths:e.canvas.getObjects().filter(o=>o instanceof fabric.Path).map(drawn)};});
    const compass=await state();
    assert.equal(compass.width,380,'the Compass symbol is on its artboard');
    assert.deepEqual(compass.nodes[0],{id:'node-0',x:190,y:70},'the editable path is the Compass symbol\'s');
    // A path-history entry on the Compass symbol, which must not carry over.
    const c0=await sources();
    await p.locator('[data-vector-action="path-nudge-right"]').first().click();
    await written(c0,'the Compass nudge');
    assert.equal((await state()).undo,1,'the Compass symbol has one path-history entry');
    // Back out of the vector view (the sidebar is hidden in it), then the
    // sidebar's "Edit" on the Pin symbol's row.
    await p.locator('[data-vector-editor-back="true"]').click();
    await p.locator('[data-vector-edit-target="Vector Symbols/Pin"]').click();
    await assertPoll(()=>host().getAttribute('data-vector-symbol-name'),'Pin','the Pin symbol is opened');
    await assertPoll(async()=>(await state()).width,380,'the Pin symbol, bare markup, is drawn on its artboard');
    const pinNodes=[{id:'node-0',x:145,y:181},{id:'node-1',x:190,y:226},{id:'node-2',x:235,y:181}];
    await assertPoll(async()=>(await state()).nodes,pinNodes,'the editable path is the Pin symbol\'s path, not the Compass symbol\'s');
    await assertPoll(async()=>(await host().getAttribute('data-vector-accepted-count'))===(await host().getAttribute('data-vector-object-count'))&&(await count())>0,true,'the Pin symbol is drawn and taken as the accepted canvas');
    await p.waitForTimeout(500);
    const pin=await state();
    assert.deepEqual(pin.nodes,pinNodes,'the editable path stays the Pin symbol\'s once it is drawn');
    assert.notEqual(pin.display,'none','the overlay is shown');
    assert.deepEqual(pin.anchors.map(a=>a.id),pinNodes.map(n=>n.id),'the overlay shows the Pin path\'s nodes and no others');
    for(const [i,a] of pin.anchors.entries())
      assert.ok(Math.abs(a.x-pinNodes[i].x)<=1&&Math.abs(a.y-pinNodes[i].y)<=1,a.id+' is drawn at its node: '+JSON.stringify([a,pinNodes[i]]));
    assert.deepEqual([pin.undo,pin.redo],[0,0],'no path history is carried over from the Compass symbol');
    assert.equal(pin.bound,true,'the editable path is drawn on the canvas');
    assert.deepEqual(pin.editable,pinNodes.map(n=>[n.x,n.y]),'the canvas draws the Pin path as the editable path');
    const leftover=(st)=>st.paths.filter(ps=>ps.some(([x,y])=>Math.abs(x-190)<=1&&Math.abs(y-70)<=1||Math.abs(x-194)<=1&&Math.abs(y-70)<=1));
    assert.deepEqual(leftover(pin),[],'no canvas path is the Compass symbol\'s');
    // A node nudge edits the Pin path.
    const s0=await sources();
    await p.locator('[data-vector-action="path-nudge-right"]').first().click();
    await written(s0,'the Pin nudge');
    const nudged=await state();
    assert.deepEqual(nudged.nodes,[{id:'node-0',x:149,y:181},pinNodes[1],pinNodes[2]],'the nudge moves the Pin path\'s selected node');
    assert.deepEqual(nudged.editable,[[149,181],[190,226],[235,181]],'the canvas draws the nudged Pin path');
    assert.equal(nudged.undo,1,'the nudge is the Pin path\'s one path-history entry');
    assert.deepEqual(leftover(nudged),[],'the nudge draws no leftover of the Compass path');
    assert.equal(nudged.paths.length,pin.paths.length,'the nudge adds no path to the canvas');
    svgSymbol='';pinSymbol='';
    cases.push('opening a bare-path symbol after an <svg> symbol shows only its own path nodes, with no carried-over history, and a node edit moves its path');
  }

  // 10. The editor's undo and redo after another symbol is opened: an edit
  // of the open symbol is taken back and made again on its canvas; an edit
  // of the symbol open before it is taken back and made again in the file,
  // and the canvas keeps showing the open symbol.
  {
    svgSymbol='1';pinSymbol='1';
    await openVector(false);
    // The canvas: its size, the editable path's nodes, the canvas path
    // drawing it, and every canvas path's nodes (canvas coordinates).
    const state=()=>p.evaluate(()=>{const h=document.querySelector('[data-vector-adapter="fabric"][role="application"]');const e=h.__isonimVectorEditor;const r=(v)=>Math.round(v*100)/100;
      const drawn=(o)=>fabric.util.transformPath(o.path,o.calcTransformMatrix(),o.pathOffset).map(cmd=>cmd.length>=3?[r(cmd[cmd.length-2]),r(cmd[cmd.length-1])]:null).filter(Boolean);
      return {width:e.canvas.getWidth(),height:e.canvas.getHeight(),name:h.dataset.vectorSymbolName,
        nodes:e.pathSegments().map(n=>[r(n.x),r(n.y)]),
        editable:e.editablePathObject&&e.canvas.getObjects().includes(e.editablePathObject)?drawn(e.editablePathObject):null,
        paths:e.canvas.getObjects().filter(o=>o instanceof fabric.Path).map(drawn)};});
    const compassAt=(st)=>st.paths.filter(ps=>ps.some(([x,y])=>Math.abs(x-190)<=1&&Math.abs(y-70)<=1||Math.abs(x-194)<=1&&Math.abs(y-70)<=1));
    // An edit of the Compass symbol (on its artboard).
    const c0=await sources();
    await p.locator('[data-vector-action="path-nudge-right"]').first().click();
    const c1=await written(c0,'the Compass nudge');
    // The Pin symbol, from the sidebar's "Edit".
    await p.locator('[data-vector-editor-back="true"]').click();
    await p.locator('[data-vector-edit-target="Vector Symbols/Pin"]').click();
    await assertPoll(()=>host().getAttribute('data-vector-symbol-name'),'Pin','the Pin symbol is opened');
    await assertPoll(async()=>(await state()).width,380,'the Pin symbol, bare markup, is drawn on its artboard');
    await assertPoll(async()=>(await host().getAttribute('data-vector-accepted-count'))===(await host().getAttribute('data-vector-object-count'))&&(await count())>0,true,'the Pin symbol is drawn and taken as the accepted canvas');
    await p.waitForTimeout(500);
    const pin=await state();
    const pinNodes=[[145,181],[190,226],[235,181]];
    assert.deepEqual(pin.nodes,pinNodes,'the editable path is the Pin symbol\'s');
    assert.deepEqual(pin.editable,pinNodes,'the canvas draws the Pin path');
    assert.deepEqual(compassAt(pin),[],'no canvas path is the Compass symbol\'s');
    // The Pin symbol's own edit: the editor's undo and redo take it back
    // and make it again on the canvas.
    const n=await events();
    await p.locator('[data-vector-action="path-nudge-right"]').first().click();
    const p1=await written(c1,'the Pin nudge');
    const nudgedNodes=[[149,181],[190,226],[235,181]];
    const nudged=await state();
    assert.deepEqual(nudged.editable,nudgedNodes,'the canvas draws the nudged Pin path');
    await editorKey('Control+z');
    await settledAt(c1,'the undo of the Pin nudge');
    await assertPoll(async()=>(await state()).editable,pinNodes,'the undo of the Pin nudge puts the Pin path back on the canvas');
    assert.deepEqual((await state()).nodes,pinNodes,'and its editable path\'s nodes');
    // The Compass symbol's edit, made before the Pin symbol was opened: the
    // undo takes it back in the file, and the canvas keeps the Pin symbol.
    await editorKey('Control+z');
    await settledAt(c0,'the undo of the Compass nudge reverts the file');
    await p.waitForTimeout(800);
    const kept=await state();
    assert.equal(kept.name,'Pin','the Pin symbol is still the open one');
    assert.deepEqual([kept.width,kept.height],[pin.width,pin.height],'the canvas keeps the Pin symbol\'s size');
    assert.deepEqual(kept.nodes,pinNodes,'the editable path stays the Pin symbol\'s');
    assert.deepEqual(kept.editable,pinNodes,'the canvas still draws the Pin path');
    assert.deepEqual(compassAt(kept),[],'no Compass shape is put back on the Pin canvas');
    assert.deepEqual(kept.paths,pin.paths,'the canvas shows the Pin symbol\'s paths as opened');
    // Redo makes the Compass edit again in the file, the canvas unchanged;
    // the next redo makes the Pin edit again on the canvas.
    await editorKey('Control+Shift+z');
    await settledAt(c1,'the redo of the Compass nudge');
    await p.waitForTimeout(800);
    const redone=await state();
    assert.deepEqual([redone.width,redone.nodes,redone.editable],[pin.width,pinNodes,pinNodes],'the redo of the Compass nudge leaves the Pin canvas as it is');
    assert.deepEqual(compassAt(redone),[],'and puts no Compass shape on it');
    await editorKey('Control+Shift+z');
    await settledAt(p1,'the redo of the Pin nudge');
    await assertPoll(async()=>(await state()).editable,nudgedNodes,'the redo of the Pin nudge draws it again');
    assert.equal(await events(),n+1,'undo and redo record no canvas edit of their own');
    svgSymbol='';pinSymbol='';
    cases.push('after another symbol is opened, undo and redo of its own edit follow on the canvas, and of the previous symbol\'s edit change only that file while the canvas keeps the open symbol');
  }

  // 11. The editor's undo and redo of an edit of the open symbol made
  // before the canvas showed it (the symbol was opened again since): the
  // canvas loads the symbol again from its file as the step left it, so
  // the next edit builds on that content -- it neither takes a redone edit
  // back nor writes an undone one back.
  {
    svgSymbol='1';pinSymbol='1';
    await openVector(false);
    const r=(v)=>Math.round(v*10)/10;
    const nodes=()=>p.evaluate(()=>document.querySelector('[data-vector-adapter="fabric"][role="application"]').__isonimVectorEditor.pathSegments().map(n=>[n.x,n.y]));
    const nodesNow=async()=>(await nodes()).map(([x,y])=>[r(x),r(y)]);
    const nudge=()=>p.locator('[data-vector-action="path-nudge-right"]').first().click();
    const stroke=()=>p.locator('[data-vector-action="set-stroke"]').first().click();
    // Reopen the Compass symbol from the sidebar, through the Pin symbol, so
    // the canvas holds no state for the edits made before.
    async function reopenCompass(what){
      await p.locator('[data-vector-editor-back="true"]').click();
      await p.locator('[data-vector-edit-target="Vector Symbols/Pin"]').click();
      await assertPoll(()=>host().getAttribute('data-vector-symbol-name'),'Pin',what+': the Pin symbol is opened');
      await p.locator('[data-vector-editor-back="true"]').click();
      await p.locator('[data-vector-edit-target="Vector Symbols/Compass"]').click();
      await assertPoll(()=>host().getAttribute('data-vector-symbol-name'),'Compass',what+': the Compass symbol is opened again');
      await assertPoll(async()=>(await host().getAttribute('data-vector-accepted-count'))===(await host().getAttribute('data-vector-object-count'))&&(await count())>0,true,what+': the Compass symbol is drawn and accepted');
      await p.waitForTimeout(500);
    }
    // References, each made on the canvas as loaded: a stroke edit on the
    // symbol as opened (wF), and the same stroke edit after one nudge (wN).
    const c0=await sources();
    const fresh=await nodesNow();
    await stroke();
    const wF=await written(c0,'the reference stroke');
    await editorKey('Control+z');
    await settledAt(c0,'the undo of the reference stroke');
    await nudge();
    const c1=await written(c0,'the Compass nudge');
    const once=await nodesNow();
    assert.notDeepEqual(once,fresh,'the nudge moves the Compass path');
    await stroke();
    const wN=await written(c1,'the reference stroke after the nudge');
    assert.notEqual(wN,wF,'the two references differ by the nudge');
    await editorKey('Control+z');
    await settledAt(c1,'the undo of the stroke after the nudge');
    await editorKey('Control+z');
    await settledAt(c0,'the undo of the nudge');
    await assertPoll(nodesNow,fresh,'the undo of the nudge puts the path back on the canvas');
    const n=await events();
    // Redo, after the symbol is opened again: the file holds the nudge
    // again, and so does the canvas.
    await reopenCompass('before the redo');
    await editorKey('Control+Shift+z');
    await settledAt(c1,'the redo of the nudge');
    await assertPoll(nodesNow,once,'the redo of the nudge shows the Compass symbol as its file holds it');
    // The next edit builds on the redone nudge: the file is the stroke
    // reference made after the nudge, exactly.
    await stroke();
    await settledAt(wN,'the stroke after the redo keeps the redone nudge');
    // Undo of the stroke, then of the nudge, after the symbol is opened
    // again: the canvas follows the file to the symbol as opened, and the
    // next edit does not write the undone nudge back.
    await editorKey('Control+z');
    await settledAt(c1,'the undo of the stroke');
    await reopenCompass('before the undo');
    await editorKey('Control+z');
    await settledAt(c0,'the undo of the nudge after the symbol is opened again');
    await assertPoll(nodesNow,fresh,'the undo shows the Compass symbol as its file holds it');
    await stroke();
    await settledAt(wF,'the stroke after the undo does not write the undone nudge back');
    assert.equal(await events(),n+2,'undo, redo and opening a symbol record no canvas edit of their own');
    svgSymbol='';pinSymbol='';
    cases.push('an undo or redo of an edit of the open symbol made before it was opened again loads the symbol from its file, and the next edit neither takes back the redone edit nor writes the undone one back');
  }

  // 12. The document a canvas edit is committed against, and the content a
  // symbol is opened with, are the open symbol's: a Pin edit made before
  // the Compass symbol is opened again does not become the Compass
  // symbol's, and each symbol opened again shows its own edit.
  {
    svgSymbol='1';pinSymbol='1';
    await openVector(false);
    const r=(v)=>Math.round(v*10)/10;
    const nodesNow=async()=>(await p.evaluate(()=>document.querySelector('[data-vector-adapter="fabric"][role="application"]').__isonimVectorEditor.pathSegments().map(n=>[n.x,n.y]))).map(([x,y])=>[r(x),r(y)]);
    const nudge=()=>p.locator('[data-vector-action="path-nudge-right"]').first().click();
    const stroke=()=>p.locator('[data-vector-action="set-stroke"]').first().click();
    // The sidebar's "Edit" on a symbol's row, out of the vector view first.
    async function open(name,what){
      await p.locator('[data-vector-editor-back="true"]').click();
      await p.locator('[data-vector-edit-target="Vector Symbols/'+name+'"]').click();
      await assertPoll(()=>host().getAttribute('data-vector-symbol-name'),name,what+': the '+name+' symbol is opened');
      await assertPoll(async()=>(await host().getAttribute('data-vector-accepted-count'))===(await host().getAttribute('data-vector-object-count'))&&(await count())>0,true,what+': the '+name+' symbol is drawn and accepted');
      await p.waitForTimeout(500);
    }
    // The Pin path's shape wherever, and at whatever scale, the canvas draws
    // it: for every three-point canvas path, each segment's width over its
    // height. As opened the Pin path, drawn on its artboard, falls 45 over
    // 45 and rises 45 over 45 ([1,1]); a nudge of its first node right by 4
    // makes the first segment 41 wide ([0.9,1]).
    const shapes=()=>p.evaluate(()=>{const e=document.querySelector('[data-vector-adapter="fabric"][role="application"]').__isonimVectorEditor;const r=(v)=>Math.round(v*10)/10;
      return e.canvas.getObjects().filter(o=>o instanceof fabric.Path).map(o=>fabric.util.transformPath(o.path,o.calcTransformMatrix(),o.pathOffset).map(c=>c.length>=3?[c[c.length-2],c[c.length-1]]:null).filter(Boolean))
        .filter(ps=>ps.length===3).map(ps=>[r((ps[1][0]-ps[0][0])/(ps[1][1]-ps[0][1])),r((ps[2][0]-ps[1][0])/(ps[1][1]-ps[2][1]))]).map(String);});
    const pinShown=async(shape)=>(await shapes()).includes(String(shape));
    // A reference: a stroke edit on the Compass symbol as opened (wF).
    const c0=await sources();
    const fresh=await nodesNow();
    await stroke();
    const wF=await written(c0,'the reference stroke');
    await editorKey('Control+z');
    await settledAt(c0,'the undo of the reference stroke');
    // An edit of the Pin symbol.
    await open('Pin','the Pin edit');
    assert.equal(await pinShown([1,1]),true,'the Pin path as opened');
    await nudge();
    const p1=await written(c0,'the Pin nudge');
    assert.equal(await pinShown([0.9,1]),true,'the nudge moves the Pin path\'s first node');
    // Then of the Compass symbol, opened again: it is drawn as its file
    // held it before the Pin edit, and the nudge moves its path.
    await open('Compass','the Compass edit');
    assert.deepEqual(await nodesNow(),fresh,'the Compass symbol is opened as its edits left it');
    await nudge();
    await written(p1,'the Compass nudge');
    const once=await nodesNow();
    assert.notDeepEqual(once,fresh,'the nudge moves the Compass path');
    // Both opened again, each through the other, so the canvas holds no
    // state for either edit: each shows its own edit.
    await open('Pin','the Pin symbol opened again');
    assert.equal(await pinShown([0.9,1]),true,'the Pin symbol opened again shows its nudge');
    await open('Compass','the Compass symbol opened again');
    assert.deepEqual(await nodesNow(),once,'the Compass symbol opened again shows its nudge');
    // The undo of the Compass nudge puts back what the file held before it
    // (the Pin edit, in this host's one vector file), and the canvas shows
    // the Compass symbol as it was before its nudge.
    const n=await events();
    await editorKey('Control+z');
    await settledAt(p1,'the undo of the Compass nudge');
    await assertPoll(nodesNow,fresh,'the undo shows the Compass symbol as it was before its nudge');
    assert.equal(await host().getAttribute('data-vector-symbol-name'),'Compass','the Compass symbol is still the open one');
    // The next edit is the Compass symbol's, on its content as opened.
    await stroke();
    await settledAt(wF,'the stroke after the undo is the Compass symbol\'s, without the undone nudge');
    assert.equal(await events(),n+1,'undo and opening a symbol record no canvas edit of their own');
    svgSymbol='';pinSymbol='';
    cases.push('an edit of a symbol opened after another symbol\'s edit is that symbol\'s, each symbol opened again shows its own edit, and an undo of it shows the symbol as it was before the edit');
  }

  // 13. The inspector's Fill row reports what the canvas draws, for a path
  // with no `fill` (drawn in the initial black), `fill="none"` (no fill) and
  // an explicit colour, and a toolbar recolour of each is shown there.
  {
    const fillRow=()=>p.evaluate(()=>{const l=document.querySelector('[data-vector-inspector-fill]');const h=document.querySelector('[data-vector-adapter="fabric"][role="application"]');
      const sw=l.previousElementSibling;const o=h.__isonimVectorEditor.editablePathObject;
      return {text:l.textContent,color:l.getAttribute('data-vector-inspector-fill'),implicit:l.getAttribute('data-vector-inspector-fill-default'),
        swatch:getComputedStyle(sw).backgroundColor,drawn:o?String(o.fill):null};});
    const black='rgb(0, 0, 0)';
    for(const [fill,drawn,expected] of [
      ['','rgb(0,0,0)',{text:'#000000 (default)',color:'#000000',implicit:'true',swatch:black}],
      ['none','',{text:'No fill',color:'',implicit:'false',swatch:'rgba(0, 0, 0, 0)'}],
      ['#2563EB','#2563EB',{text:'#2563EB',color:'#2563EB',implicit:'false',swatch:'rgb(37, 99, 235)'}]]){
      const what='a path with '+(fill?'fill="'+fill+'"':'no fill');
      svgSymbol='1';symbolFill=fill;
      await openVector(false);
      const row=await fillRow();
      assert.equal(row.drawn,drawn,what+': the canvas draws the path with this fill');
      assert.deepEqual({text:row.text,color:row.color,implicit:row.implicit,swatch:row.swatch},expected,what+': the inspector reports the fill drawn');
      // Recolour the path from the toolbar: select it on the canvas (the
      // centre of the Compass arrow's box, which the arrow covers), then
      // "Recolor Fill".
      const centre=await p.evaluate(()=>{const o=document.querySelector('[data-vector-adapter="fabric"][role="application"]').__isonimVectorEditor.editablePathObject;const c=o.getCenterPoint();return [c.x,c.y];});
      await click(...centre);
      const s0=await sources();
      await p.locator('[data-vector-action="set-fill"]').first().click();
      const s1=await written(s0,what+': the recolour');
      assert.equal(await events(),1,what+': the recolour is one source change');
      assert.match(s1,/#D97A2B|rgb\(217,\s*122,\s*43\)/i,what+': the written symbol has the new fill');
      await assertPoll(async()=>{const r=await fillRow();return {text:r.text,implicit:r.implicit,drawn:r.drawn};},{text:'#D97A2B',implicit:'false',drawn:'#D97A2B'},what+': the inspector shows the new fill');
    }
    svgSymbol='';symbolFill='';
    cases.push('the inspector\'s Fill row reports the fill drawn -- the default black for a path without one, "No fill" for fill="none", an explicit colour as given -- and a recolour of each');
  }

  // 14. The inspector's Stroke row reports what the canvas draws, for a
  // path with no `stroke` (drawn without one), `stroke="none"` and an
  // explicit colour, and a toolbar stroke recolour of each is shown there.
  {
    const strokeRow=()=>p.evaluate(()=>{const l=document.querySelector('[data-vector-inspector-stroke]');const h=document.querySelector('[data-vector-adapter="fabric"][role="application"]');
      const sw=l.previousElementSibling;const o=h.__isonimVectorEditor.editablePathObject;
      return {text:l.textContent,color:l.getAttribute('data-vector-inspector-stroke'),
        swatch:getComputedStyle(sw).backgroundColor,drawn:o?(o.stroke==null?null:String(o.stroke)):'(no path)'};});
    for(const [stroke,drawn,expected] of [
      ['',null,{text:'No stroke',color:'',swatch:'rgba(0, 0, 0, 0)'}],
      ['none','',{text:'No stroke',color:'',swatch:'rgba(0, 0, 0, 0)'}],
      ['#7C3AED','#7C3AED',{text:'#7C3AED',color:'#7C3AED',swatch:'rgb(124, 58, 237)'}]]){
      const what='a path with '+(stroke?'stroke="'+stroke+'"':'no stroke');
      svgSymbol='1';symbolStroke=stroke;
      await openVector(false);
      const row=await strokeRow();
      assert.equal(row.drawn,drawn,what+': the canvas draws the path with this stroke');
      assert.deepEqual({text:row.text,color:row.color,swatch:row.swatch},expected,what+': the inspector reports the stroke drawn');
      const centre=await p.evaluate(()=>{const o=document.querySelector('[data-vector-adapter="fabric"][role="application"]').__isonimVectorEditor.editablePathObject;const c=o.getCenterPoint();return [c.x,c.y];});
      await click(...centre);
      const s0=await sources();
      await p.locator('[data-vector-action="set-stroke"]').first().click();
      const s1=await written(s0,what+': the stroke recolour');
      assert.equal(await events(),1,what+': the stroke recolour is one source change');
      assert.match(s1,/#22C55E|rgb\(34,\s*197,\s*94\)/i,what+': the written symbol has the new stroke');
      await assertPoll(async()=>{const r=await strokeRow();return {text:r.text,drawn:r.drawn};},{text:'#22C55E',drawn:'#22C55E'},what+': the inspector shows the new stroke');
    }
    svgSymbol='';symbolStroke='';
    cases.push('the inspector\'s Stroke row reports the stroke drawn -- "No stroke" for a path without one and for stroke="none", an explicit colour as given -- and a stroke recolour of each');
  }

  // 15. The Fill and Stroke rows report the paint drawn for a line inside
  // a filled group, a style declaration over an attribute, currentColor
  // and named colours, and the canvas draws the same paint. Every sample
  // is checked before the case fails, so a failure names each one wrong.
  {
    // The rows, their swatches, and the colour the canvas draws at the
    // centre of the symbol's first shape, read from the lower canvas
    // (fabric 7 objects have a centre origin).
    const readout=()=>p.evaluate(()=>{const h=document.querySelector('[data-vector-adapter="fabric"][role="application"]');const c=h.__isonimVectorEditor.canvas;
      const fl=document.querySelector('[data-vector-inspector-fill]'),sl=document.querySelector('[data-vector-inspector-stroke]');
      const lower=h.querySelector('canvas.lower-canvas');const dpr=lower.width/lower.clientWidth;const vt=c.viewportTransform;
      const o=c.getObjects().find(o=>/^symbol-layer-/.test(o.name||''));let drawn=null;
      if(o){const cp=o.getCenterPoint();const d=lower.getContext('2d').getImageData(Math.round((cp.x*vt[0]+vt[4])*dpr),Math.round((cp.y*vt[3]+vt[5])*dpr),1,1).data;
        drawn='#'+[d[0],d[1],d[2]].map(v=>v.toString(16).padStart(2,'0')).join('').toUpperCase();}
      return {fill:fl.textContent,fillSwatch:getComputedStyle(fl.previousElementSibling).backgroundColor,
        stroke:sl.textContent,strokeSwatch:getComputedStyle(sl.previousElementSibling).backgroundColor,drawn};});
    const none='rgba(0, 0, 0, 0)';
    const square='d="M2 2h20v20H2z"';
    const samples=[
      // A line encloses no area: the fill it inherits is never drawn; its
      // stroke is, and the canvas draws the line in it.
      ['a line in a filled group','<g fill="#DC2626"><line x1="2" y1="2" x2="22" y2="22" stroke="#2563EB" stroke-width="3"/></g>',
        {fill:'No fill',fillSwatch:none,stroke:'#2563EB',strokeSwatch:'rgb(37, 99, 235)',drawn:'#2563EB'}],
      ['a style fill over the fill attribute','<path '+square+' fill="#16A34A" style="fill:#2563EB"/>',
        {fill:'#2563EB',fillSwatch:'rgb(37, 99, 235)',stroke:'No stroke',strokeSwatch:none,drawn:'#2563EB'}],
      ['a style stroke over the stroke attribute','<path '+square+' fill="none" stroke="#16A34A" stroke-width="4" style="stroke:#7C3AED"/>',
        {fill:'No fill',fillSwatch:none,stroke:'#7C3AED',strokeSwatch:'rgb(124, 58, 237)',drawn:null}],
      ['currentColor with an inherited color','<g color="#DC2626"><path '+square+' fill="currentColor"/></g>',
        {fill:'#DC2626',fillSwatch:'rgb(220, 38, 38)',stroke:'No stroke',strokeSwatch:none,drawn:'#DC2626'}],
      ['currentColor with the shape\'s own color','<g color="#DC2626"><path '+square+' color="#16A34A" fill="currentColor"/></g>',
        {fill:'#16A34A',fillSwatch:'rgb(22, 163, 74)',stroke:'No stroke',strokeSwatch:none,drawn:'#16A34A'}],
      ['currentColor with no color','<path '+square+' fill="currentColor"/>',
        {fill:'#000000',fillSwatch:'rgb(0, 0, 0)',stroke:'No stroke',strokeSwatch:none,drawn:'#000000'}],
      ['a named fill and stroke','<path '+square+' fill="rebeccapurple" stroke="orange"/>',
        {fill:'#663399',fillSwatch:'rgb(102, 51, 153)',stroke:'#FFA500',strokeSwatch:'rgb(255, 165, 0)',drawn:'#663399'}]];
    const wrong=[];
    for(const [what,markup,expected] of samples){
      svgSymbol='1';symbolMarkup=markup;
      await openVector(false);
      const row=await readout();
      // The stroke-only sample has no fill to sample at the centre.
      if(expected.drawn===null)row.drawn=null;
      try{assert.deepEqual(row,expected);}catch{wrong.push({what,row,expected});}
    }
    svgSymbol='';symbolMarkup='';
    assert.deepEqual(wrong,[],'the Fill and Stroke rows report the paint the canvas draws');
    cases.push('the Fill and Stroke rows report the paint drawn: no fill for a line, a style declaration over the attribute, currentColor as the shape\'s color, named colours as hex');
  }

  // 16. The Stroke section's Width, Cap and Join rows report the width,
  // cap and join the canvas strokes the shape with, and do not apply when
  // no stroke is drawn. Every sample is checked before the case fails.
  {
    const details=()=>p.evaluate(()=>{const h=document.querySelector('[data-vector-adapter="fabric"][role="application"]');const c=h.__isonimVectorEditor.canvas;
      const row=(attr)=>{const v=document.querySelector('['+attr+']');if(!v)return null;const r=v.parentElement.parentElement;
        return {text:v.textContent,disabled:r.getAttribute('aria-disabled'),title:r.getAttribute('title')||''};};
      const o=c.getObjects().find(o=>/^symbol-layer-/.test(o.name||''));
      return {width:row('data-vector-inspector-stroke-width'),cap:row('data-vector-inspector-stroke-linecap'),join:row('data-vector-inspector-stroke-linejoin'),
        drawn:o&&o.stroke?{width:String(o.strokeWidth),cap:o.strokeLineCap,join:o.strokeLineJoin}:null};});
    const square='d="M2 2h20v20H2z" fill="none"';
    const on=(text)=>({text,disabled:'false',title:''});
    const off={text:'\u2014',disabled:'true',title:'No stroke is drawn, so it has no width, cap or join.'};
    const samples=[
      ['its own width, cap and join','<path '+square+' stroke="#7C3AED" stroke-width="3" stroke-linecap="round" stroke-linejoin="bevel"/>',
        {width:on('3'),cap:on('Round'),join:on('Bevel'),drawn:{width:'3',cap:'round',join:'bevel'}}],
      ['inherited from its group, a style declaration among them','<g stroke="#7C3AED" stroke-width="2.5" stroke-linecap="square" style="stroke-linejoin:round"><path '+square+'/></g>',
        {width:on('2.5'),cap:on('Square'),join:on('Round'),drawn:{width:'2.5',cap:'square',join:'round'}}],
      ['SVG\'s initial values','<path '+square+' stroke="#7C3AED"/>',
        {width:on('1 (default)'),cap:on('Butt (default)'),join:on('Miter (default)'),drawn:{width:'1',cap:'butt',join:'miter'}}],
      ['no stroke drawn','<path d="M2 2h20v20H2z" stroke-width="4" stroke-linecap="round"/>',
        {width:off,cap:off,join:off,drawn:null}]];
    const wrong=[];
    for(const [what,markup,expected] of samples){
      svgSymbol='1';symbolMarkup=markup;
      await openVector(false);
      const got=await details();
      try{assert.deepEqual(got,expected);}catch{wrong.push({what,got,expected});}
    }
    svgSymbol='';symbolMarkup='';
    assert.deepEqual(wrong,[],'the Width, Cap and Join rows report the stroke the canvas draws');
    cases.push('the Width, Cap and Join rows report the stroke drawn -- own, inherited or SVG\'s initial values -- and do not apply without a stroke');
  }

  // 17. The Layers panel lists the symbol's shapes: none for a symbol that
  // draws nothing, which shows the empty note instead, and the path of a
  // bare-path symbol. Every sample is checked before the case fails.
  {
    const panel=()=>p.evaluate(()=>{const h=document.querySelector('[data-vector-adapter="fabric"][role="application"]');
      const note=document.querySelector('[data-vector-layers-empty="true"]');
      return {rows:Array.from(document.querySelectorAll('[aria-label^="Select vector layer "]')).map(n=>n.getAttribute('aria-label').slice('Select vector layer '.length)),
        note:note&&note.getClientRects().length>0?note.textContent:null,
        fill:document.querySelector('[data-vector-inspector-fill]').textContent,
        stroke:document.querySelector('[data-vector-inspector-stroke]').textContent,
        symbolObjects:h.__isonimVectorEditor.canvas.getObjects().filter(o=>/^(symbol-layer|imported)-/.test(o.name||'')).length};});
    const emptyNote='No layers. This symbol draws no shapes; draw one with a shape tool to add a layer.';
    const samples=[
      ['a symbol that draws no shapes','1','<!-- nothing drawn -->',true,
        {rows:[],note:emptyNote,fill:'No fill',stroke:'No stroke',symbolObjects:0}],
      ['a symbol whose content is a bare path','','',false,
        {rows:['Path 1'],note:null,fill:'#000000 (default)',stroke:'No stroke',symbolObjects:1}]];
    const wrong=[];
    for(const [what,whole,markup,empty,expected] of samples){
      svgSymbol=whole;symbolMarkup=markup;
      await openVector(false,{empty});
      const got=await panel();
      try{assert.deepEqual(got,expected);}catch{wrong.push({what,got,expected});}
    }
    svgSymbol='';symbolMarkup='';
    assert.deepEqual(wrong,[],'the Layers panel lists the symbol\'s shapes, and says when there are none');
    cases.push('the Layers panel lists the symbol\'s shapes: an empty note and no rows for a symbol that draws none, the path of a bare-path symbol');
  }

  // 18. A symbol whose content is bare markup (the example's Compass path,
  // as its sidebar row opens it) is drawn as its file holds it: on its
  // artboard, its one path and none of the demo canvas's sample shapes, so
  // a canvas edit writes that path and nothing else (editor spec "Symbols":
  // a symbol's file holds one SVG whose drawn shapes are its objects;
  // "Opening the vector editor": the symbol is loaded as its file holds it).
  {
    await openVector(false);
    const shown=()=>p.evaluate(()=>{const e=document.querySelector('[data-vector-adapter="fabric"][role="application"]').__isonimVectorEditor;
      return {width:e.canvas.getWidth(),height:e.canvas.getHeight(),
        objects:e.canvas.getObjects().map(o=>o.type),
        demo:e.canvas.getObjects().filter(o=>['title','card','check-path','badge'].includes(o.name)).map(o=>o.name)};});
    const before=await shown();
    assert.deepEqual(before,{width:380,height:380,objects:['path'],demo:[]},'the bare-markup symbol is drawn on its artboard with its one path and no demo shapes');
    const s0=await sources();
    await p.locator('[data-vector-action="path-nudge-right"]').first().click();
    const s1=await written(s0,'the bare-markup symbol\'s node nudge');
    // The written content: one SVG holding the symbol's one path, and no
    // sample shape, text or canvas ground.
    const written1=s1.replace(/<!--[\s\S]*?-->/g,'');
    assert.equal((written1.match(/<path\b/g)||[]).length,1,'the edit writes the symbol\'s one path: '+s1);
    for(const tag of ['rect','circle','ellipse','text','polyline','polygon','line'])
      assert.equal(new RegExp('<'+tag+'\\b').test(written1),false,'the edit writes no <'+tag+'>: '+s1);
    const after=await shown();
    assert.deepEqual(after.demo,[],'the edit leaves no demo shape on the canvas');
    assert.deepEqual(after.objects,['path'],'the canvas still holds the symbol\'s one path');
    // The Layers panel lists that path alone, as before the edit.
    assert.deepEqual(await p.evaluate(()=>Array.from(document.querySelectorAll('[aria-label^="Select vector layer "]')).map(n=>n.getAttribute('aria-label').slice('Select vector layer '.length))),['Path 1'],'the Layers panel lists the symbol\'s path alone');
    cases.push('a bare-markup symbol is drawn on its artboard with only its own shapes, and a canvas edit writes only those');
  }

  assert.deepEqual(errors,[]);
  console.log('Vector canvas edits GUI passed:',pub,cases.length);
} finally {
  if(browser)await browser.close();
  await new Promise(resolve=>server.close(resolve));
}
