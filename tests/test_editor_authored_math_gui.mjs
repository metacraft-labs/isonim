/** A math function a rule declares for a box side is shown as authored,
 * wherever the rule sits in its `<style>` element (Chromium).
 *
 * The browser keeps no authored text for a math function: the CSSOM
 * serialises `calc(2px + 3px)` as `calc(5px)` and the computed value is
 * `5px`. So the preview capture reads the declaration's text from the rule's
 * own `<style>` source. It finds the rule there by its CSSOM rule path (the
 * `@media`, `@supports`, `@layer` and style rules it is nested in, and its
 * place among rules of the same path), and takes the text only where it
 * parses to what the preview's stylesheet holds for the side. Otherwise the
 * field shows the rendered value, never a rewritten form as if authored.
 *
 * Editor spec "Numeric Inputs" and "Visual box model": a value the edit did
 * not change is kept and shown exactly as authored; where the authored text
 * cannot be recovered, the field shows the rendered value.
 *
 * 1-3. A `padding-top: calc(2px + 3px)` in a rule under `@media` (a
 *    responsive override), `@supports` and `@layer`: the field shows
 *    `calc(2px + 3px)`; the card renders 5px.
 * 4. At the top level of the sheet, the same.
 * 5. Through a single-value `padding` shorthand under `@media`.
 * 6. The path picks the right block: the same selector under a `@media`
 *    that does not hold, earlier in the sheet, with another calc; a decoy
 *    rule in a comment; braces in a string before it.
 * 7. A rule nested in another style rule, read by the capture's source
 *    reading directly (`window.__isonimAuthoredSideText`): no selection
 *    reads a nested rule, which the cascade resolver leaves undecided.
 * 8. A page script that changed the rule in place (`calc(3px + 3px)`): the
 *    source no longer holds what renders, so the field shows 6, not the
 *    source's text nor the CSSOM's `calc(6px)`.
 * 9-10. `calc(var(--gap) + 2px)`, which the CSSOM keeps as written, in a
 *    rule of a linked sheet (no source text to read) and of a `<style>`
 *    element: shown as authored.
 *
 * No mocks. The host (`tests/helpers/editor_shorthand_order_workspace.nim`)
 * is the editor example with its real writer, preview document and browser
 * selection bridge. The page is served by a plain static file server started
 * here; external requests are aborted so the run is offline.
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
const pub=mkdtempSync(path.join(process.env.ISONIM_POPUP_ARTIFACTS||tmpdir(),'authored-math-'));
copyFileSync(bundle,pub+'/editor.js');
for(const [from,to] of [['node_modules/fabric/dist/index.min.js','fabric.min.js'],['node_modules/paper/dist/paper-core.min.js','paper-core.min.js'],['node_modules/svgo/dist/svgo.browser.js','svgo.browser.js']])copyFileSync(repo+'/'+from,pub+'/'+to);
const index=readFileSync(repo+'/src/isonim/editor/index.html','utf8');
let rule='',extraCss='',afterStyleScript='',linkHref='',linkedCss='';
const page=()=>index.replace('<script src="editor.js"></script>','<script>window.__isonimShorthandCardRule='+JSON.stringify(rule)+';window.__isonimShorthandExtraCss='+JSON.stringify(extraCss)+';window.__isonimShorthandAfterStyleScript='+JSON.stringify(afterStyleScript)+';window.__isonimShorthandLink='+JSON.stringify(linkHref)+';</script><script src="editor.js"></script>');
const types={'.js':'text/javascript','.html':'text/html'};
const server=createServer((req,res)=>{const url=new URL(req.url,'http://x');const name=url.pathname==='/'?'index.html':url.pathname.slice(1);
  if(name==='index.html'){res.writeHead(200,{'content-type':'text/html'});res.end(page());return;}
  // The stylesheet the preview links, same origin, so its rules are read.
  if(name==='linked.css'){res.writeHead(200,{'content-type':'text/css'});res.end(linkedCss);return;}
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
  const field=(name)=>p.getByRole('textbox',{name,exact:true});
  async function assertPoll(read,expected,what){
    const deadline=Date.now()+20000;let last;
    while(Date.now()<deadline){last=await read();try{assert.deepEqual(last,expected);return;}catch{}await p.waitForTimeout(100);}
    assert.deepEqual(last,expected,what);
  }
  async function open(startRule,startCss='',script='',linked=''){
    rule=startRule;extraCss=startCss;afterStyleScript=script;linkedCss=linked;linkHref=linked?origin+'/linked.css':'';await p.goto(origin+'/');
    await p.getByRole('button',{name:'Open Components section'}).click();
    await p.getByRole('button',{name:'Toggle DestinationCard stories'}).click();
    await p.getByRole('button',{name:'Select story DestinationCard / Default'}).click();
    await p.getByRole('button',{name:'Switch to edit mode'}).click();
    // A point where the card itself, not a child, is hit: a rule under
    // test can leave the card little or no padding.
    const at=await card().evaluate(n=>{const r=n.getBoundingClientRect();for(let y=r.top+1;y<r.bottom;y+=2)for(let x=r.left+1;x<r.right;x+=2)if(document.elementFromPoint(x,y)===n)return {x:x-r.left,y:y-r.top};return null;});
    assert(at,'no point of the card is the card\'s own');
    await card().click({force:true,position:at});
    await frame().locator('[data-isonim-selected="true"]').waitFor();
    const layout=p.locator('[data-inspector-section-header="layout"]');
    if((await layout.getAttribute('aria-expanded'))!=='true')await layout.click();
    const toggle=p.getByRole('button',{name:'Show box model controls'});
    if((await toggle.getAttribute('aria-expanded'))!=='true')await toggle.click();
  }
  const R='.destination-card { padding-top: calc(2px + 3px); }';
  for(const [start,extra,what] of [
    ['padding: 18px;','@media (min-width: 1px) { '+R+' }\n','a rule under @media (a responsive override)'],
    ['padding: 18px;','@supports (display: block) { '+R+' }\n','a rule under @supports'],
    ['margin: 0px;','@layer base { '+R+' }\n','a rule under @layer'],
    ['padding: 18px; padding-top: calc(2px + 3px);','','a top-level rule'],
    ['padding: 18px;','@media (min-width: 1px) { .destination-card { padding: calc(2px + 3px); } }\n','a single-value shorthand under @media'],
    ['padding: 18px;','@media (max-width: 1px) { .destination-card { padding-top: calc(1px + 1px); } }\n'+
      '/* @media (min-width: 1px) { .destination-card { padding-top: calc(9px - 4px); } } */\n'+
      '.destination-card::before { content: "} @media (min-width: 1px) { .destination-card { padding-top: calc(8px - 3px); }"; }\n'+
      '@media (min-width: 1px) { '+R+' }\n','the block the rule path names, past a same-selector block, a comment and a string']]){
    await open(start,extra);
    assert.equal(await computed('padding-top'),'5px',what+': the case renders 5px');
    await assertPoll(()=>field('Padding top').inputValue(),'calc(2px + 3px)',what);
    cases.push('a calc() in '+what+' is shown as authored');
  }
  // 7. A rule nested in another style rule: the cascade resolver leaves a
  // nested rule that may style the card undecided, so no selection reads
  // one; the capture's source reading follows it all the same.
  await open('padding: 18px;','.x { color: red; }\narticle { .x & { color: red; } &.destination-card { padding-top: calc(2px + 3px); } }\n');
  assert.equal(await card().evaluate(()=>{const outer=[...document.styleSheets].flatMap(s=>{try{return [...s.cssRules];}catch(e){return [];}}).find(r=>r.selectorText==='article'&&!r.parentRule);const nested=[...outer.cssRules].find(r=>r.style&&r.style.getPropertyValue('padding-top'));return window.__isonimAuthoredSideText(nested,'padding-top','padding');}),'calc(2px + 3px)');
  cases.push('a calc() in a nested style rule is read from source as authored');
  // 8. The rule changed in place by a page script before the capture.
  const media='[...document.styleSheets].flatMap(s=>{try{return [...s.cssRules];}catch(e){return [];}}).find(r=>r.conditionText===\'(min-width: 1px)\').cssRules[0]';
  await open('padding: 18px;','@media (min-width: 1px) { '+R+' }\n',
    '('+media+').style.setProperty(\'padding-top\',\'calc(3px + 3px)\');');
  assert.equal(await computed('padding-top'),'6px','the script changed the rule');
  await assertPoll(()=>field('Padding top').inputValue(),'6','a rule a script changed in place');
  cases.push('a calc() the source no longer holds shows the rendered value');
  // 9-10. A math function holding a substitution: the CSSOM keeps it as
  // written, so it is shown as authored in a linked sheet, which has no
  // source text to read, as in a `<style>` rule.
  const V='article.destination-card { padding-top: calc(var(--gap) + 2px); }';
  for(const [extra,linked,what] of [
    ['','@media (min-width: 1px) { '+V+' }\n','a rule of a linked sheet'],
    ['@media (min-width: 1px) { '+V+' }\n','','a <style> rule']]){
    await open('padding: 18px; --gap: 3px;',extra,'',linked);
    assert.equal(await computed('padding-top'),'5px',what+': the case renders 5px');
    await assertPoll(()=>field('Padding top').inputValue(),'calc(var(--gap) + 2px)',what);
    cases.push('a calc() holding var() in '+what+' is shown as authored');
  }
  assert.deepEqual(errors,[],'page errors');
  console.log('authored math GUI: '+cases.length+' cases passed\n- '+cases.join('\n- '));
} finally {
  if(browser)await browser.close();
  server.close();
}
