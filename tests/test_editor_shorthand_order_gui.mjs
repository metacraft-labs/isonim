/** Shorthand sides follow the card rule's real declaration order, in the
 * inspector and in the rendered preview (Chromium), before and after the
 * automatic write, and through undo and redo.
 *
 * Editor spec "Native project source capabilities" (sides "respect
 * declaration order"), "Visual box model" (an all-sides field is `Mixed`
 * when the sides differ) and the UX-M3 control/preview/history parity
 * requirement; CSS cascade within one rule
 * (https://www.w3.org/TR/css-cascade-4/#cascade-sort).
 *
 * Cases 33 onwards: a preview edit lands on the declaration the cascade
 * uses (importance, layers, specificity, order, conditions that hold), or,
 * where the writer says which rule it writes, on that rule, so the preview
 * renders what the written file will; where neither can be told soundly the
 * preview is left alone and the write's reload shows the result. Editor spec
 * "Saving" (an edit changes the one declaration that owns the property) and
 * "Visual box model" (the preview shows the same values before the write and
 * after it); https://www.w3.org/TR/css-cascade-5/#cascade-sort.
 *
 * Cases 46, 49 and 50 pause the editor's 900ms auto-save while they stage
 * edits (`holdAutoSave`: the timer the editor sets is cleared as it is set)
 * and then save with Mod+S, as a person can, so that what they exercise --
 * several edits in one write, an edit before the write -- does not depend on
 * how fast the host runs. Nothing is replaced: the save that follows is the
 * editor's own.
 *
 * Cases 13, 33, 34, 43 and 56 onwards (61 and 62: a `:hover` rule never
 * grounds a refusal): an edit the writer puts in a rule
 * another declaration decides for the card (a more specific, more important
 * or later rule, the inline style) would change nothing the card renders, so
 * the rule's scope is shown disabled with the reason and a commit is refused
 * at the act, naming the deciding rule; where the rule decides, or a
 * declaration inserted into it would, or the deciding rule applies only
 * under a condition, the edit is written. Editor spec "Saving".
 *
 * Cases 86 onwards (93: review round 1): which declaration decides a property at rest, longhand
 * by longhand -- a flow-relative property mapped by the card's writing mode
 * and direction, `all`, an animation that holds at rest, a rule that applies
 * only while the card is not hovered -- shown on the class scope's chip and
 * proved by what a step writes and renders.
 *
 * Case 96: a math function is shown as the rule's source text where that
 * is what renders, and otherwise as the rendered value, never as the
 * stylesheet's simplified serialisation (`calc(5px)` for `calc(2px + 3px)`).
 * Editor spec "Numeric Inputs" (a value is kept exactly as authored) and
 * "Visual box model" (a field shows any function as written).
 *
 * Case 97: the content box's size is read at rest while another element's
 * state applies -- a child's hover rule (in the page's sheet or an adopted
 * one), a sibling's, a hover rule in a child's open or closed shadow tree --
 * and the capture leaves every running transition and animation of the page
 * the same object on the same timeline, with no event dispatched, runs no
 * page code and makes no request; a value a state rule left in force (one a
 * running animation depends on) may change is withheld, with the reason.
 * Editor spec "Visual box model" (each side shows what renders; the content
 * box shows the element's width and height, read at rest as the capture
 * reads every value; measured "without changing what the preview
 * renders").
 *
 * No mocks. The host (`tests/helpers/editor_shorthand_order_workspace.nim`)
 * is the editor example with its real writer, preview document and browser
 * selection bridge, plus schema entries for the card's sides. The page is
 * served by a plain static file server started here. External requests (the
 * example page's Tailwind CDN script) are aborted so the run is offline.
 */
import {createServer} from 'node:http';
import {mkdtempSync,readFileSync,writeFileSync,copyFileSync,existsSync} from 'node:fs';
import {chromium} from '../node_modules/playwright/index.mjs';
import assert from 'node:assert/strict';
import path from 'node:path';
import {tmpdir} from 'node:os';
import {fileURLToPath} from 'node:url';
const repo=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..');
const bundle=repo+'/build/editor-shorthand/editor.js';
assert(existsSync(bundle),'build the host first: nim js -o:build/editor-shorthand/editor.js tests/helpers/editor_shorthand_order_workspace.nim');
const pub=mkdtempSync(path.join(process.env.ISONIM_POPUP_ARTIFACTS||tmpdir(),'shorthand-order-'));
copyFileSync(bundle,pub+'/editor.js');
for(const [from,to] of [['node_modules/fabric/dist/index.min.js','fabric.min.js'],['node_modules/paper/dist/paper-core.min.js','paper-core.min.js'],['node_modules/svgo/dist/svgo.browser.js','svgo.browser.js']])copyFileSync(repo+'/'+from,pub+'/'+to);
const index=readFileSync(repo+'/src/isonim/editor/index.html','utf8');
const page=(rule)=>index.replace('<script src="editor.js"></script>','<script>window.__isonimShorthandCardRule='+JSON.stringify(rule)+';window.__isonimShorthandExtraCss='+JSON.stringify(extraCss)+';window.__isonimShorthandKeepInlineRadius='+JSON.stringify(keepInline)+';window.__isonimShorthandOrderless='+JSON.stringify(orderlessHost)+';window.__isonimShorthandPrefixCss='+JSON.stringify(prefixCss)+';window.__isonimShorthandLink='+JSON.stringify(linkHref)+';window.__isonimShorthandAfterStyleScript='+JSON.stringify(afterStyleScript)+';window.__isonimShorthandCardId='+JSON.stringify(cardId)+';window.__isonimShorthandCardClass='+JSON.stringify(cardClass)+';window.__isonimShorthandStagingOnly='+JSON.stringify(stagingOnly)+';window.__isonimShorthandFailWrites='+JSON.stringify(failWrites)+';window.__isonimShorthandSilentDeclares='+JSON.stringify(silentDeclares)+';window.__isonimShorthandMapped='+JSON.stringify(mappedExtra)+';</script><script src="editor.js"></script>');
const types={'.js':'text/javascript','.html':'text/html'};
let rule='',extraCss='',keepInline=false,orderlessHost=false,prefixCss='',linkHref='',afterStyleScript='',cardId='',cardClass='',stagingOnly='',failWrites='',silentDeclares='',mappedExtra='';
const c2pings=[];
const server=createServer((req,res)=>{const url=new URL(req.url,'http://x');const name=url.pathname==='/'?'index.html':url.pathname.slice(1);
  if(name==='index.html'){res.writeHead(200,{'content-type':'text/html'});res.end(page(rule));return;}
  // A stylesheet served without CORS, linked from the other host name, so
  // the preview can apply it but not read its rules.
  if(name==='xorigin.css'){res.writeHead(200,{'content-type':'text/css'});res.end('.destination-card { padding-right: 40px !important; }');return;}
  // The same, deciding every side; and a web font's stylesheet (only
  // `@font-face`), linked without `crossorigin` as such sheets often are.
  if(name==='xfull.css'){res.writeHead(200,{'content-type':'text/css'});res.end('.destination-card { padding: 40px !important; }');return;}
  // A same-origin stylesheet: the preview reads its rules, but it has no
  // source text in the document (case 96).
  // Requests a page makes for these (case 97's inert-capture row) are
  // counted.
  if(name.startsWith('c2ping')){c2pings.push(name);res.writeHead(404);res.end();return;}
  if(name==='c2calc.css'){res.writeHead(200,{'content-type':'text/css'});res.end('.destination-card.c2-link { padding-top: calc(2px + 3px); }\n.destination-card.c2-linkvar { padding-top: calc(var(--wl-space-card) + 2px); }');return;}
  // A same-origin sheet that imports one from the other host name:
  // the import applies, its rules cannot be read. Every keyframes rule of
  // its page is in the imported sheet.
  if(name==='c2imp.css'){res.writeHead(200,{'content-type':'text/css'});res.end('@import url('+otherOrigin+'/xkeys.css);');return;}
  if(name==='xkeys.css'){res.writeHead(200,{'content-type':'text/css'});res.end('@keyframes c2xblink { to { opacity: 0.5; } }\n@keyframes c2xvar { from { --c2pad: 10px; } to { --c2pad: 30px; } }');return;}
  if(name==='xfont.css'){res.writeHead(200,{'content-type':'text/css'});res.end('@font-face { font-family: WlFont; src: local(Arial); }');return;}
  const file=path.join(pub,path.basename(name));if(!existsSync(file)){res.writeHead(404);res.end();return;}
  res.writeHead(200,{'content-type':types[path.extname(file)]||'application/octet-stream'});res.end(readFileSync(file));});
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
const origin='http://127.0.0.1:'+server.address().port;
const otherOrigin='http://localhost:'+server.address().port;
const foundation='examples/wanderlust/design-system/foundations.css';
const cases=[],errors=[];
let browser;
try {
  const env={...process.env};delete env.LD_LIBRARY_PATH;
  browser=await chromium.launch({headless:true,env,executablePath:process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE});
  const p=await browser.newPage({viewport:{width:1440,height:900}});p.setDefaultTimeout(30000);
  p.on('pageerror',e=>errors.push(e.message));
  await p.route(url=>!url.href.startsWith(origin)&&!url.href.startsWith(otherOrigin),route=>route.abort());
  const card=()=>p.frameLocator('iframe[title="Editable component preview"]').getByTestId('component-edit-preview');
  const computed=(prop)=>card().evaluate((n,prop)=>getComputedStyle(n).getPropertyValue(prop),prop);
  const rendered=async(prefix)=>{const out=[];for(const side of ['top','right','bottom','left'])out.push(await computed(prefix+side));return out;};
  const source=()=>p.evaluate(f=>window.__isonimDemoSources?.[f]??'',foundation);
  const cardRule=async()=>(await source()).match(/\.destination-card \{[^}]*\}/)[0];
  const pending=()=>p.evaluate(()=>window.__isonimEditor.pendingSourceEdits());
  const field=(name)=>p.getByRole('textbox',{name,exact:true});
  async function open(startRule,startCss='',inline=false,noOrder=false,prefix='',link='',script='',id='',cls='',host={}){
    rule=startRule;extraCss=startCss;keepInline=inline;orderlessHost=noOrder;prefixCss=prefix;linkHref=link;afterStyleScript=script;cardId=id;cardClass=cls;stagingOnly=host.stagingOnly?'1':'';failWrites=host.failWrites?'1':'';silentDeclares=host.silentDeclares?'1':'';mappedExtra=host.mapped||'';await p.goto(origin+'/');
    await p.getByRole('button',{name:'Open Components section'}).click();
    await p.getByRole('button',{name:'Toggle DestinationCard stories'}).click();
    await p.getByRole('button',{name:'Select story DestinationCard / Default'}).click();
    await p.getByRole('button',{name:'Switch to edit mode'}).click();
    // ``host.onCard``: click a point where the card itself, not a child,
    // is hit (a rule under test can leave the card no padding).
    let at=null;
    if(host.onCard){
      const inFrame=await card().evaluate(n=>{const r=n.getBoundingClientRect();for(let y=r.top+1;y<r.bottom;y+=2)for(let x=r.left+1;x<r.right;x+=2)if(document.elementFromPoint(x,y)===n)return {x,y};return null;});
      const f=await p.evaluate(()=>{const n=document.querySelector('iframe[title="Editable component preview"]');const r=n.getBoundingClientRect();return {x:r.x,y:r.y,s:r.width/n.contentWindow.innerWidth};});
      if(inFrame)at={page:true,x:f.x+inFrame.x*f.s,y:f.y+inFrame.y*f.s};
    }
    await selectExactly(!!host.hover,!!host.moving,at||undefined);
    const layout=p.locator('[data-inspector-section-header="layout"]');
    if((await layout.getAttribute('aria-expanded'))!=='true')await layout.click();
    const toggle=p.getByRole('button',{name:'Show box model controls'});
    if((await toggle.getAttribute('aria-expanded'))!=='true')await toggle.click();
  }
  // The selection's measurement must not change what the preview renders:
  // every rule block (cssText, and each longhand's value and priority) and
  // the card's inline style are compared before and after a selection, and
  // no MutationObserver record touches the card's `style` attribute.
  const frame=()=>p.frameLocator('iframe[title="Editable component preview"]');
  async function blocks(){return card().evaluate((n)=>{const out=[];const visit=(rules)=>{for(const r of rules){if(r.style)out.push((r.selectorText||'')+'{'+window.__isonimShorthandBlockSnapshot(r.style)+'}');if(r.cssRules)visit(r.cssRules);}};for(const sh of document.styleSheets){if(sh.ownerNode&&sh.ownerNode.id==='isonim-editor-selection-paint-style')continue;try{visit(sh.cssRules);}catch(e){}}return {rules:out,inline:n.getAttribute('style'),sides:['top','right','bottom','left'].map(s=>getComputedStyle(n).getPropertyValue('padding-'+s)).concat(['top-left','top-right','bottom-right','bottom-left'].map(c=>getComputedStyle(n).getPropertyValue('border-'+c+'-radius'))),animations:n.getAnimations().length};});}
  // ``hovered``: the case has a `:hover` rule, so the click that selects the
  // card hovers it and its rendered sides change by the hover itself; the
  // rules and inline style are still compared, the rendered sides are not.
  // ``moving``: the selecting click itself starts the card's hover
  // transition or animation, so the card's animations are not compared.
  async function selectExactly(hovered=false,moving=false,at={x:3,y:3}){
    const before=await blocks();
    await card().evaluate((n)=>{window.__isonimStyleRecords=0;const o=new MutationObserver(rs=>{for(const r of rs)if(r.attributeName==='style')window.__isonimStyleRecords++;});o.observe(n,{attributes:true});window.__isonimStyleObserver=o;});
    if(at.page)await p.mouse.click(at.x,at.y);
    else await card().click({force:true,position:at});
    await frame().locator('[data-isonim-selected="true"]').waitFor();
    await p.waitForTimeout(300);
    const records=await card().evaluate(()=>{window.__isonimStyleObserver.disconnect();return window.__isonimStyleRecords;});
    const after=await blocks();
    if(hovered){delete after.sides;delete before.sides;}
    if(moving){delete after.animations;delete before.animations;}
    assert.deepEqual(after,before,'the selection measurement changed the preview');
    assert.equal(records,0,'the selection measurement wrote the card\'s style attribute');
  }
  async function commit(name,value){const f=field(name);await f.click();await f.press('ControlOrMeta+A');await p.keyboard.type(value);await f.press('Enter');}
  async function settle(expectedRule){
    await assertPoll(async()=>[await pending(),await cardRule()],[0,expectedRule],'written rule');
  }
  async function assertPoll(read,expected,what){
    const deadline=Date.now()+20000;let last;
    while(Date.now()<deadline){last=await read();try{assert.deepEqual(last,expected);return;}catch{}await p.waitForTimeout(100);}
    assert.deepEqual(last,expected,what);
  }
  async function undoRedo(redo){await p.evaluate(()=>document.activeElement?.blur());await p.keyboard.press(redo?'ControlOrMeta+Shift+z':'ControlOrMeta+z');}
  // Every rule of the preview's stylesheets, named as the capture names a
  // rule, and the card's inline style; and the check that only one rule changed.
  const styleState=()=>card().evaluate((n)=>{const out=[];const visit=(rs)=>{for(const r of rs){if(r.style&&r.selectorText!==undefined)out.push(window.__isonimRuleIdentity(r)+' {'+r.style.cssText+'}');if(r.cssRules)visit(r.cssRules);}};for(const sh of document.styleSheets){const o=sh.ownerNode;if(o&&o.id&&o.id.startsWith('isonim-editor'))continue;try{visit(sh.cssRules);}catch(e){}}return {rules:out,inline:n.getAttribute('style')};});
  const onlyChanged=(before,after,target,what)=>{
    const strip=(state)=>({rules:state.rules.filter(r=>!r.startsWith(target+' {')),inline:state.inline});
    assert.deepEqual(strip(after),strip(before),what+': a rule other than `'+target+'` (or the inline style) changed');
  };
  const ruleText=async(name)=>(await styleState()).rules.filter(r=>r.startsWith(name+' {'));

  // 1. The case in the issue: a later side keeps its value.
  await open('padding: 18px;');
  await commit('Padding top','24');
  await settle('.destination-card { padding: 18px; padding-top: 24px; }');
  await commit('Padding, all sides','20');
  // At once, from the CSSOM edit: the later side is still shown.
  await assertPoll(()=>rendered('padding-'),['24px','20px','20px','20px'],'preview right after the shorthand edit');
  assert.equal(await field('Padding top').inputValue(),'24');
  assert.equal(await field('Padding, all sides').inputValue(),'');
  assert.equal(await field('Padding, all sides').getAttribute('placeholder'),'Mixed');
  await settle('.destination-card { padding: 20px; padding-top: 24px; }');
  await assertPoll(()=>rendered('padding-'),['24px','20px','20px','20px'],'preview after the write');
  cases.push('later side keeps its value in inspector and preview, before and after the write');
  await undoRedo(false);
  await assertPoll(()=>rendered('padding-'),['24px','18px','18px','18px'],'preview after undo');
  assert.equal(await field('Padding top').inputValue(),'24');
  await undoRedo(true);
  await assertPoll(()=>rendered('padding-'),['24px','20px','20px','20px'],'preview after redo');
  assert.equal(await field('Padding top').inputValue(),'24');
  cases.push('undo and redo of the shorthand keep the later side in the preview');
  // Recapture: select the card again, then set all sides.
  await settle('.destination-card { padding: 20px; padding-top: 24px; }');
  await selectExactly();
  await commit('Padding, all sides','22');
  await assertPoll(()=>rendered('padding-'),['24px','22px','22px','22px'],'preview after recapture and shorthand edit');
  assert.equal(await field('Padding top').inputValue(),'24');
  cases.push('a recaptured selection is settled from the file again');

  // 2. A shorthand inserted after its side reaches it.
  await open('padding: 18px;');
  await commit('Margin top','10');
  await commit('Margin, all sides','6');
  await assertPoll(()=>rendered('margin-'),['6px','6px','6px','6px'],'preview after inserting margin');
  assert.equal(await field('Margin top').inputValue(),'6');
  await settle('.destination-card { padding: 18px; margin-top: 10px; margin: 6px; }');
  await assertPoll(()=>rendered('margin-'),['6px','6px','6px','6px'],'preview after the margin write');
  await undoRedo(false);
  await assertPoll(()=>rendered('margin-'),['10px','0px','0px','0px'],'preview after undoing the inserted shorthand');
  assert.equal(await field('Margin top').inputValue(),'10');
  cases.push('a margin shorthand inserted after its side reaches it; undo restores the side');

  // 3 and 4. A side a later or !important shorthand in the same rule
  // overrides: the edit is refused at the act with the reason (operator
  // decision of 2026-11-05, option B); nothing is written and nothing moves.
  const refusedAtAct=async(startRule,why)=>{
    await open(startRule);
    await commit('Padding top','30');
    const message=p.locator('[data-box-model-message]');
    await message.waitFor({state:'visible'});
    assert.match(await message.textContent(),why);
    assert.equal(await field('Padding top').inputValue(),'18');
    await p.waitForTimeout(1500);
    assert.equal(await pending(),0);
    assert.equal(await cardRule(),'.destination-card { '+startRule+' }');
    assert.deepEqual(await rendered('padding-'),['18px','18px','18px','18px']);
  };
  await refusedAtAct('padding-top: 24px; padding: 18px;',/A later `padding` declaration in `\.destination-card` overrides padding-top/);
  cases.push('a side edit a later shorthand in the same rule overrides is refused at the act');
  await refusedAtAct('padding: 18px !important; padding-top: 24px;',/The `!important` `padding` declaration in `\.destination-card` overrides padding-top/);
  cases.push('a side edit an !important shorthand in the same rule overrides is refused at the act');

  // 5. A conditional rule decides the top in another unit than the base
  // rule's: the capture measures which rule decides it, so the base rule's
  // shorthand does not move it. `@supports` rather than the example's `@media`:
  // at the compact width the box model edits the `@media` rule itself (a
  // responsive override), which is not this case.
  const conditional='@supports (display: block) { .destination-card { padding-top: 30px; } }\n';
  await open('padding: 1rem;',conditional);
  await assertPoll(()=>rendered('padding-'),['30px','16px','16px','16px'],'the conditional rule applies');
  await commit('Padding, all sides','20');
  await assertPoll(()=>rendered('padding-'),['30px','20px','20px','20px'],'preview: the conditional top is kept');
  assert.equal(await field('Padding top').inputValue(),'30');
  assert.equal(await field('Padding, all sides').inputValue(),'');
  await settle('.destination-card { padding: 20px; }');
  await assertPoll(()=>rendered('padding-'),['30px','20px','20px','20px'],'preview after the write: the conditional top is kept');
  cases.push('a side another rule decides in another unit is not moved by the base shorthand');

  // 6. The same with coinciding values (case 3).
  await open('padding: 18px;','@supports (display: block) { .destination-card { padding-top: 18px; } }\n');
  await commit('Padding, all sides','20');
  await assertPoll(()=>rendered('padding-'),['18px','20px','20px','20px'],'preview: a coinciding conditional top is kept');
  assert.equal(await field('Padding top').inputValue(),'18');
  cases.push('a side another rule decides with the same value is not moved');

  // 7. A shorthand set to a variable shows the variable on every side.
  await open('padding: 18px;');
  await commit('Padding, all sides','1.5rem');
  await assertPoll(()=>field('Padding top').inputValue(),'1.5rem','side after a length');
  await commit('Padding, all sides','var(--wl-space-card)');
  for(const side of ['top','right','bottom','left'])await assertPoll(()=>field('Padding '+side).inputValue(),'var(--wl-space-card)','side '+side+' after a variable');
  assert.equal(await field('Padding, all sides').inputValue(),'var(--wl-space-card)');
  await assertPoll(()=>rendered('padding-'),['16px','16px','16px','16px'],'preview renders the variable');
  cases.push('a shorthand set to a variable shows it on every side and the all-sides field');

  // 8. Corner radius order in Chromium.
  await open('padding: 18px; border-radius: 14px; border-top-left-radius: 8px;');
  const appearance=p.locator('[data-inspector-section-header="appearance"]');
  if((await appearance.getAttribute('aria-expanded'))!=='true')await appearance.click();
  const radiusRow=p.locator('[data-inspector-section-body="appearance"] [data-property-row-css-property="border-radius"] [data-property-row-input]');
  await radiusRow.click();await radiusRow.press('ControlOrMeta+A');await p.keyboard.type('12');await radiusRow.press('Enter');
  const corners=async()=>{const out=[];for(const c of ['top-left','top-right','bottom-right','bottom-left'])out.push(await computed('border-'+c+'-radius'));return out;};
  await assertPoll(corners,['8px','12px','12px','12px'],'preview: a later corner keeps its radius');
  await settle('.destination-card { padding: 18px; border-radius: 12px; border-top-left-radius: 8px; }');
  await assertPoll(corners,['8px','12px','12px','12px'],'preview after the radius write');
  await undoRedo(false);
  await assertPoll(corners,['8px','14px','14px','14px'],'preview after undoing the radius');
  cases.push('a corner radius declared after border-radius keeps its value in Chromium, through undo');

  // 9. The preview resolver reads `! important` with a space as a priority
  // (supplementary: a direct resolver call on the same genuine document).
  const spaced=await card().evaluate((n)=>{const ok=window.__isonimSetDeclaration(n.getAttribute('data-isonim-element-id')||'','article[data-testid="component-edit-preview"]','padding-left','41px ! important','sskSharedClass');const rule=[...document.styleSheets].flatMap(s=>[...s.cssRules]).find(r=>r.selectorText==='.destination-card');return {ok,computed:getComputedStyle(n).paddingLeft,priority:rule.style.getPropertyPriority('padding-left')};});
  assert.deepEqual(spaced,{ok:true,computed:'41px',priority:'important'});
  cases.push('the preview resolver takes `! important` with a space as a priority');

  // 10. A side a partly overridden var() shorthand gives: the measurement
  // must leave the rule as it was (review: re-parsing its text dropped the
  // other longhands, turning 24/16/16/16 into 24/0/0/0 on the next selection).
  await open('padding: 18px;');
  await commit('Padding, all sides','var(--wl-space-card)');
  await settle('.destination-card { padding: var(--wl-space-card); }');
  await commit('Padding top','24');
  await settle('.destination-card { padding: var(--wl-space-card); padding-top: 24px; }');
  await assertPoll(()=>rendered('padding-'),['24px','16px','16px','16px'],'preview after the side edit');
  await selectExactly();
  await assertPoll(()=>rendered('padding-'),['24px','16px','16px','16px'],'preview after selecting again');
  assert.equal(await field('Padding right').inputValue(),'16');
  cases.push('selecting a card whose var() shorthand a side overrides changes nothing in the preview');

  // 11. A rule inside @container decides the top; it is named with its
  // condition, so the base rule's shorthand does not move it.
  await open('padding: 1rem;','body { container-type: inline-size; }\n@container (min-width: 1px) { .destination-card { padding-top: 30px; } }\n');
  await assertPoll(()=>rendered('padding-'),['30px','16px','16px','16px'],'the @container rule applies');
  await commit('Padding, all sides','20');
  await assertPoll(()=>rendered('padding-'),['30px','20px','20px','20px'],'preview: the @container top is kept');
  assert.equal(await field('Padding top').inputValue(),'30');
  cases.push('a side an @container rule decides is not moved by the base shorthand');

  // 12. A padding transition does not hide the measurement, and the
  // measurement starts no transition.
  await open('padding: 1rem;','article.destination-card.long-tail-card { transition-property: padding; transition-duration: 10s; }\n@supports (display: block) { .destination-card { padding-top: 30px; } }\n');
  await assertPoll(()=>rendered('padding-'),['30px','16px','16px','16px'],'the conditional rule applies under a transition');
  await commit('Padding, all sides','20');
  assert.equal(await field('Padding top').inputValue(),'30');
  cases.push('a padding transition neither hides the measurement nor is started by it');

  // 13. The example's own inline corners decide the radius. A Corner radius
  // edit, which the writer puts in the card rule, would change nothing the
  // card renders: the rule's scope is shown disabled with the reason, and a
  // commit (at the local scope, which this writer also puts in the card
  // rule) is refused at the act, naming the inline style; nothing is
  // written and the corners and their fields keep their values. Editor spec
  // "Saving".
  await open('padding: 18px; border-radius: 14px;','',true);
  const appearance2=p.locator('[data-inspector-section-header="appearance"]');
  if((await appearance2.getAttribute('aria-expanded'))!=='true')await appearance2.click();
  const radiusRow2=p.locator('[data-inspector-section-body="appearance"] [data-property-row-css-property="border-radius"]');
  const radius2=radiusRow2.locator('[data-property-row-input]');
  const inlineWhy=/The element's inline style decides border-radius for this element ahead of `\.destination-card`, so changing it in `\.destination-card` would not change what this element renders/;
  const sharedChip2=radiusRow2.locator('[data-source-scope-kind="sskSharedClass"]').first();
  assert.equal(await sharedChip2.getAttribute('data-source-scope-editable'),'false');
  assert.match(await sharedChip2.getAttribute('data-source-scope-reason'),inlineWhy);
  const before13=await styleState();
  await radius2.click();await radius2.press('ControlOrMeta+A');await p.keyboard.type('12');await radius2.press('Enter');
  const message13=radiusRow2.locator('[data-property-row-message]');
  await assertPoll(async()=>inlineWhy.test(await message13.textContent()),true,'the row says why the commit was refused');
  await p.waitForTimeout(1500);
  assert.equal(await pending(),0);
  assert.equal(await cardRule(),'.destination-card { padding: 18px; border-radius: 14px; }');
  const corners2=async()=>{const out=[];for(const c of ['top-left','top-right','bottom-right','bottom-left'])out.push(await computed('border-'+c+'-radius'));return out;};
  assert.deepEqual(await corners2(),['8px','8px','8px','8px']);
  onlyChanged(before13,await styleState(),'','after the refused commit');
  const cornerValues=await p.evaluate(()=>{const props=globalThis.__isonimEditorVm.inspector.selectedElement.value.properties;const str=(v)=>typeof v==='string'?v:String.fromCharCode(...v);return props.filter(q=>str(q.name).startsWith('border-')&&str(q.name).endsWith('-radius')&&str(q.name)!=='border-radius').map(q=>str(q.name)+'='+str(q.value));});
  assert.deepEqual(cornerValues.sort(),['border-bottom-left-radius=8px','border-bottom-right-radius=8px','border-top-left-radius=8px','border-top-right-radius=8px']);
  cases.push('a Corner radius edit the inline style overrides is refused at the act, naming the inline style, and nothing is written');

  // 14. A side a variable decides, as a fresh capture (after a reload) sees
  // it: the field shows the variable, and a press on its canvas handle
  // starts no drag and shows the field's reason ("Visual box model": a side
  // that is not a number cannot be dragged without replacing it).
  await open('padding: var(--wl-space-card);');
  await assertPoll(()=>rendered('padding-'),['16px','16px','16px','16px'],'the variable renders');
  assert.equal(await field('Padding top').inputValue(),'var(--wl-space-card)');
  const history14=await p.evaluate(()=>globalThis.__isonimEditorVm.inspector.undoStack.value.length);
  const handle14=frame().getByLabel('Adjust padding top',{exact:true});
  const box14=await handle14.boundingBox();assert(box14,'the padding top handle has no box');
  await p.mouse.move(box14.x+box14.width/2,box14.y+box14.height/2);await p.mouse.down();
  await p.mouse.move(box14.x+box14.width/2,box14.y+box14.height/2+12,{steps:3});
  const canvasMessage14=frame().locator('#isonim-editor-box-drag-message');
  await canvasMessage14.waitFor({state:'visible'});
  assert.match(await canvasMessage14.textContent(),/Type a numeric value to replace var\(--wl-space-card\)/);
  assert.deepEqual(await rendered('padding-'),['16px','16px','16px','16px']);
  await p.mouse.up();
  await p.waitForTimeout(1200);
  assert.equal(await p.evaluate(()=>globalThis.__isonimEditorVm.inspector.undoStack.value.length),history14);
  assert.equal(await cardRule(),'.destination-card { padding: var(--wl-space-card); }');
  cases.push('a side a variable decides is shown as the variable after a fresh capture, and its handle refuses a drag');

  // 15. A host whose writer reports no rule order: "without either, every
  // side follows the shorthand". The variable the capture read for the
  // sides is shown, but is no own declaration, so all sides follow.
  await open('padding: var(--wl-space-card);','',false,true);
  assert.equal(await field('Padding top').inputValue(),'var(--wl-space-card)');
  await commit('Padding, all sides','20');
  for(const side of ['top','right','bottom','left'])await assertPoll(()=>field('Padding '+side).inputValue(),'20','side '+side+' follows the shorthand without writer order');
  assert.equal(await field('Padding, all sides').inputValue(),'20');
  await settle('.destination-card { padding: 20px; }');
  await assertPoll(()=>rendered('padding-'),['20px','20px','20px','20px'],'preview without writer order');
  cases.push('without writer order every side follows the shorthand, a captured variable included');

  // 16. A fresh capture of a var() shorthand a later side partly overrides:
  // the sides the variable gives show it, and their handles refuse a drag
  // (review r2, R1); the variable rule is reported as deciding them (R3).
  await open('padding: var(--wl-space-card); padding-top: 24px;');
  await assertPoll(()=>rendered('padding-'),['24px','16px','16px','16px'],'the partly overridden variable renders');
  assert.equal(await field('Padding top').inputValue(),'24');
  for(const side of ['right','bottom','left'])assert.equal(await field('Padding '+side).inputValue(),'var(--wl-space-card)','Padding '+side);
  const history16=await p.evaluate(()=>globalThis.__isonimEditorVm.inspector.undoStack.value.length);
  const handle16=frame().getByLabel('Adjust padding right',{exact:true});
  const box16=await handle16.boundingBox();assert(box16,'the padding right handle has no box');
  await p.mouse.move(box16.x+box16.width/2,box16.y+box16.height/2);await p.mouse.down();
  await p.mouse.move(box16.x+box16.width/2-12,box16.y+box16.height/2,{steps:3});
  const canvasMessage16=frame().locator('#isonim-editor-box-drag-message');
  await canvasMessage16.waitFor({state:'visible'});
  assert.match(await canvasMessage16.textContent(),/Type a numeric value to replace var\(--wl-space-card\)/);
  await p.mouse.up();
  await p.waitForTimeout(1200);
  assert.deepEqual(await rendered('padding-'),['24px','16px','16px','16px']);
  assert.equal(await p.evaluate(()=>globalThis.__isonimEditorVm.inspector.undoStack.value.length),history16);
  cases.push('a fresh capture shows the sides a partly overridden variable gives as the variable, and refuses their drag');

  // 17. A transition running on another element of the preview keeps running
  // through a selection's measurement (review r2, R2). It lasts far longer
  // than any selection takes, even on a loaded host: a shorter one could end
  // on its own during the selection, which would read as a cancellation.
  await open('padding: 18px;','h1 { transition: margin-left 600s linear; }\n');
  const heading=frame().locator('h1').first();
  await heading.evaluate((h)=>{window.__isonimTransitionCancels=0;h.addEventListener('transitioncancel',()=>window.__isonimTransitionCancels++);getComputedStyle(h).marginLeft;h.style.marginLeft='200px';getComputedStyle(h).marginLeft;});
  assert.equal(await heading.evaluate((h)=>h.getAnimations().length),1,'the heading transition runs');
  await selectExactly();
  const running=await heading.evaluate((h)=>({animations:h.getAnimations().length,cancels:window.__isonimTransitionCancels,left:parseFloat(getComputedStyle(h).marginLeft)}));
  assert.equal(running.animations,1,'the heading transition still runs after the selection');
  assert.equal(running.cancels,0,'the selection cancelled no transition');
  assert(running.left<200,'the heading did not snap to its end state: '+running.left);
  cases.push('a selection measurement leaves a transition on another element running');

  // 18. A stylesheet the capture cannot read (cross-origin) decides a side:
  // the side is not claimed by the one readable rule that declares it (review
  // r3, N1); it keeps what renders after a shorthand edit of that rule.
  await open('padding: 18px;','',false,false,'',otherOrigin+'/xorigin.css');
  await assertPoll(()=>rendered('padding-'),['18px','40px','18px','18px'],'the cross-origin rule applies');
  assert.equal(await card().evaluate(()=>[...document.styleSheets].some(s=>{try{s.cssRules;return false;}catch(e){return true;}})),true,'one sheet is unreadable');
  await commit('Padding, all sides','20');
  await assertPoll(()=>rendered('padding-'),['20px','40px','20px','20px'],'preview with the cross-origin side');
  assert.equal(await field('Padding right').inputValue(),'40');
  cases.push('a side an unreadable sheet decides is not claimed by the readable rule');

  // 19. A comment with the card's selector and an unbalanced brace before
  // its rule is not read as the rule (review r3, N2a).
  await open('padding: var(--wl-space-card); padding-top: 24px;','',false,false,'/* .destination-card{padding: var(--wl-radius-card); */\n');
  await assertPoll(()=>rendered('padding-'),['24px','16px','16px','16px'],'the variable renders past the comment');
  assert.equal(await field('Padding right').inputValue(),'var(--wl-space-card)');
  cases.push('a commented-out rule with an unbalanced brace is not read as the card rule');

  // 19a. An escaped quote or bracket before the shorthand is text: the
  // declarations after it are still read (CSS Syntax 3 §4.3.7).
  for(const name of ["a\\'b",'a\\(b']){
    await open('font-family: '+name+'; padding: var(--wl-space-card); padding-top: 24px;');
    await assertPoll(()=>rendered('padding-'),['24px','16px','16px','16px'],'the variable renders after '+name);
    assert.equal(await field('Padding right').inputValue(),'var(--wl-space-card)',name);
  }
  cases.push('an escaped quote or bracket does not hide the declarations after it');

  // 20. The shorthand changed in place in the preview's CSSOM, the <style>
  // text now stale: the stale variable is not reported (review r3, N2b).
  await open('padding: var(--wl-space-card); padding-top: 24px;');
  // Changed by a page script, as the review's standalone case did: the card
  // rule's CSSOM, in place, keeping the later side.
  await card().evaluate(()=>{const rule=[...document.styleSheets].flatMap(s=>{try{return [...s.cssRules];}catch(e){return [];}}).find(r=>r.selectorText==='.destination-card'&&!r.parentRule);rule.style.setProperty('padding','var(--wl-radius-card)');rule.style.setProperty('padding-top','24px');});
  await assertPoll(()=>rendered('padding-'),['24px','14px','14px','14px'],'the in-place shorthand renders');
  await selectExactly();
  assert.notEqual(await field('Padding right').inputValue(),'var(--wl-space-card)');
  assert.equal(await field('Padding right').inputValue(),'14');
  cases.push('a shorthand changed in place in the CSSOM is not reported from stale <style> text');

  // 21. The shorthand changed in place to another variable of the same value
  // (review r4, S1): the value cannot tell them apart, so the old variable's
  // name must not be read from the stale <style> text. The side is measured
  // not to depend on the old variable; it shows what renders.
  await open('padding: var(--wl-space-card); padding-top: 24px;',':root { --wl-same-space: 16px; }\n');
  await card().evaluate(()=>{const rule=[...document.styleSheets].flatMap(s=>{try{return [...s.cssRules];}catch(e){return [];}}).find(r=>r.selectorText==='.destination-card'&&!r.parentRule);rule.style.setProperty('padding','var(--wl-same-space)');rule.style.setProperty('padding-top','24px');});
  await assertPoll(()=>rendered('padding-'),['24px','16px','16px','16px'],'the same-value variable renders');
  await selectExactly();
  assert.equal(await field('Padding right').inputValue(),'16');
  cases.push('a shorthand changed in place to another variable of the same value is not reported by the old name');

  // 22. A page script that ran before the editor's runtime changed another
  // declaration of the block: the side the variable still gives is still
  // read, as the variable, since the side is measured to depend on it.
  await open('padding: var(--wl-space-card); padding-top: 24px;','',false,false,'','',
    "[...document.styleSheets].flatMap(s=>{try{return [...s.cssRules];}catch(e){return [];}}).find(r=>r.selectorText==='.destination-card'&&!r.parentRule).style.setProperty('padding-top','30px');");
  await assertPoll(()=>rendered('padding-'),['30px','16px','16px','16px'],'the unseen edit renders');
  assert.equal(await field('Padding right').inputValue(),'var(--wl-space-card)');
  cases.push('a side still given by the variable is read as the variable after another declaration changed');

  // 23. A shorthand edit on a rule whose padding is a partly overridden var()
  // is previewed on that rule: 24/20/20/20 at once and after the write, and no
  // other rule gains the declarations.
  await open('padding: var(--wl-space-card); padding-top: 24px;');
  await commit('Padding, all sides','20');
  await assertPoll(()=>rendered('padding-'),['24px','20px','20px','20px'],'preview right after the commit');
  const others=()=>card().evaluate((n)=>[...document.styleSheets].flatMap(s=>{try{return [...s.cssRules];}catch(e){return [];}}).filter(r=>{let m=false;try{m=n.matches(r.selectorText);}catch(e){}return m&&r.selectorText!=='.destination-card'&&!r.parentRule&&[...r.style].some(k=>k.startsWith('padding'));}).map(r=>r.selectorText));
  assert.deepEqual(await others(),[]);
  await settle('.destination-card { padding: 20px; padding-top: 24px; }');
  await p.waitForTimeout(1500);
  await assertPoll(()=>rendered('padding-'),['24px','20px','20px','20px'],'preview after the write');
  assert.deepEqual(await others(),[]);
  cases.push('a shorthand edit on a partly overridden var() rule is previewed on that rule');

  // 24 and 25. The shorthand changed in place to a same-valued variable by
  // the property accessor, and by a setProperty reference a page saved
  // before the editor's runtime loaded (review r5, T1): neither reports the
  // old variable's name.
  const sameValueSwap=async(how)=>{
    await open('padding: var(--wl-space-card); padding-top: 24px;',':root { --wl-same-space: 16px; }\n',false,false,'','',
      "window.__isonimSavedSetProperty = CSSStyleDeclaration.prototype.setProperty;");
    await card().evaluate((n,how)=>{const rule=[...document.styleSheets].flatMap(s=>{try{return [...s.cssRules];}catch(e){return [];}}).find(r=>r.selectorText==='.destination-card'&&!r.parentRule);
      if(how==='accessor'){rule.style.padding='var(--wl-same-space)';rule.style['padding-top']='24px';}
      else{window.__isonimSavedSetProperty.call(rule.style,'padding','var(--wl-same-space)');window.__isonimSavedSetProperty.call(rule.style,'padding-top','24px');}},how);
    await assertPoll(()=>rendered('padding-'),['24px','16px','16px','16px'],'the swapped variable renders ('+how+')');
    await selectExactly();
    assert.equal(await field('Padding right').inputValue(),'16',how);
  };
  await sameValueSwap('accessor');
  cases.push('a same-value variable swap by the property accessor is not reported by the old name');
  await sameValueSwap('saved-setProperty');
  cases.push('a same-value variable swap by a pre-saved setProperty is not reported by the old name');

  // 26. The shorthand changed in place to a calc() of the same variable
  // (review r6, U1): it still depends on the variable, but renders 48px, not
  // the variable's 16px, so the stale `var(--wl-space-card)` is not reported.
  await open('padding: var(--wl-space-card); padding-top: 24px;');
  await card().evaluate(()=>{const rule=[...document.styleSheets].flatMap(s=>{try{return [...s.cssRules];}catch(e){return [];}}).find(r=>r.selectorText==='.destination-card'&&!r.parentRule);rule.style.setProperty('padding','calc(var(--wl-space-card) * 3)');rule.style.setProperty('padding-top','24px');});
  await assertPoll(()=>rendered('padding-'),['24px','48px','48px','48px'],'the calc() renders');
  await selectExactly();
  assert.equal(await field('Padding right').inputValue(),'48');
  cases.push('a shorthand changed in place to calc() of the variable is not reported as the variable');

  // 27. The shorthand changed in place to an alias of the variable, declared
  // by a rule that matches the card (review r6, U1): same value, depends on
  // it, so only the alias declaration says the name cannot be told.
  await open('padding: var(--wl-space-card); padding-top: 24px;','article.destination-card { --wl-alias-space: var(--wl-space-card); }\n');
  await card().evaluate(()=>{const rule=[...document.styleSheets].flatMap(s=>{try{return [...s.cssRules];}catch(e){return [];}}).find(r=>r.selectorText==='.destination-card'&&!r.parentRule);rule.style.setProperty('padding','var(--wl-alias-space)');rule.style.setProperty('padding-top','24px');});
  await assertPoll(()=>rendered('padding-'),['24px','16px','16px','16px'],'the alias renders');
  await selectExactly();
  assert.equal(await field('Padding right').inputValue(),'16');
  cases.push('a shorthand changed in place to an alias of the variable is not reported as the variable');

  // 28. An alias of the variable on a rule that matches neither the card nor
  // an ancestor cannot reach it (custom properties inherit only from
  // ancestors): the side keeps its variable, and its handle refuses a drag
  // (review r7, V2).
  await open('padding: var(--wl-space-card); padding-top: 24px;','.nowhere-card { --wl-alias-space: var(--wl-space-card); }\n');
  assert.equal(await field('Padding right').inputValue(),'var(--wl-space-card)');
  const handle28=frame().getByLabel('Adjust padding right',{exact:true});
  const box28=await handle28.boundingBox();assert(box28,'the padding right handle has no box');
  await p.mouse.move(box28.x+box28.width/2,box28.y+box28.height/2);await p.mouse.down();
  await p.mouse.move(box28.x+box28.width/2-12,box28.y+box28.height/2,{steps:3});
  await frame().locator('#isonim-editor-box-drag-message').waitFor({state:'visible'});
  assert.match(await frame().locator('#isonim-editor-box-drag-message').textContent(),/Type a numeric value to replace var\(--wl-space-card\)/);
  await p.mouse.up();
  cases.push('an alias on a rule that cannot reach the card does not stop the variable being read');

  // 29. An alias set inline on the card itself (review r7, V3).
  await open('padding: var(--wl-space-card); padding-top: 24px;');
  await card().evaluate((n)=>n.style.setProperty('--wl-alias-space','var(--wl-space-card)'));
  await selectExactly();
  assert.equal(await field('Padding right').inputValue(),'16');
  cases.push('an alias set inline on the card falls back to what renders');

  // 30. An alias in a nested rule that does reach the card (`body { &
  // .destination-card { ... } }`): its own selector is relative to its
  // parent's and cannot be judged alone, so it counts (review r8, X1).
  await open('padding: var(--wl-space-card); padding-top: 24px;','body { & .destination-card { --wl-alias-space: var(--wl-space-card); } }\n');
  assert.equal(await field('Padding right').inputValue(),'16');
  cases.push('an alias in a nested rule counts as reaching the card');

  // 31. The card made a shadow host whose shadow tree declares an alias for
  // it (`:host`): the capture cannot judge it and falls back (review r8, X2).
  await open('padding: var(--wl-space-card); padding-top: 24px;');
  await card().evaluate((n)=>{const root=n.attachShadow({mode:'open'});root.innerHTML='<style>:host { --wl-alias-space: var(--wl-space-card); }</style><slot></slot>';});
  await selectExactly();
  assert.equal(await field('Padding right').inputValue(),'16');
  cases.push('a shadow host card falls back to what renders');

  // 32. An alias in a rule under @scope that reaches the card (`@scope
  // (body) { :scope .destination-card { ... } }`): `:scope` means the scoping
  // root there, not the element `matches` is asked about, so the rule's own
  // selector cannot be judged and it counts (review r9, Y1).
  await open('padding: var(--wl-space-card); padding-top: 24px;','@scope (body) { :scope .destination-card { --wl-alias-space: var(--wl-space-card); } }\n');
  await assertPoll(()=>rendered('padding-'),['24px','16px','16px','16px'],'renders under the scoped alias');
  assert.equal(await field('Padding right').inputValue(),'16');
  cases.push('an alias in a rule under @scope counts as reaching the card');

  // 33 onwards: which rule a preview edit lands on. Every case reads each rule
  // of the preview's stylesheets (named as the capture names a rule) and the
  // card's inline style before the commit, right after it and after the write,
  // and requires that only the rule the edit is written to changed.
  // (`styleState`, `onlyChanged` and `ruleText` are defined with the helpers above.)
  const settleWrite=async(expectedRule)=>{await settle(expectedRule);await p.waitForTimeout(1500);};
  // What the preview showed when the commit's declaration reached it, read in
  // the editor page's own listener for it (registered after the preview's,
  // so it runs right after the preview handled it, and long before the
  // automatic write can reload the preview): the rules, the card's inline
  // style, the card's computed `props`, and whether the preview showed it.
  const armCapture=(props)=>p.evaluate((props)=>{
    if(window.__isonimCaptureListener)window.removeEventListener('isonim-preview-set-declaration',window.__isonimCaptureListener);
    window.__isonimCaptured=[];
    const f=document.querySelector('iframe[title="Editable component preview"]');
    window.__isonimCaptureListener=(e)=>{const w=f.contentWindow,d=f.contentDocument;const n=d.querySelector('[data-testid="component-edit-preview"]');const out=[];
      const visit=(rs)=>{for(const r of rs){if(r.style&&r.selectorText!==undefined)out.push(w.__isonimRuleIdentity(r)+' {'+r.style.cssText+'}');if(r.cssRules)visit(r.cssRules);}};
      for(const sh of d.styleSheets){const o=sh.ownerNode;if(o&&o.id&&o.id.startsWith('isonim-editor'))continue;try{visit(sh.cssRules);}catch(x){}}
      const cs=w.getComputedStyle(n);window.__isonimCaptured.push({property:e.detail.property,applied:e.detail.applied===true,state:{rules:out,inline:n.getAttribute('style')},values:props.map(q=>cs.getPropertyValue(q))});};
    window.addEventListener('isonim-preview-set-declaration',window.__isonimCaptureListener);},props);
  const captured=async()=>{await assertPoll(()=>p.evaluate(()=>(window.__isonimCaptured||[]).length>0),true,'the commit reached the preview');return p.evaluate(()=>window.__isonimCaptured[0]);};
  const sides=['top','right','bottom','left'].map(x=>'padding-'+x);
  // The editor's auto-save timer, paused (`true`: each timer it sets is
  // cleared at once) or let run again and the pending edits saved now.
  const holdAutoSave=async(on)=>{
    await p.evaluate((on)=>{
      if(!window.__isonimSaveHoldInstalled){let t=null;window.__isonimSaveHoldInstalled=true;
        Object.defineProperty(window,'__isonimAutoSaveTimer',{configurable:true,get(){return t;},set(v){if(window.__isonimHoldSave&&v){clearTimeout(v);t=null;}else t=v;}});}
      window.__isonimHoldSave=on;},on);
    if(!on){await p.evaluate(()=>document.activeElement?.blur());await p.keyboard.press('ControlOrMeta+s');}
  };


  const dragHeld=async(host={},hold=false)=>{
    await open('padding: 18px;','body { container-type: inline-size; }\n@container (min-width: 99999px) { .long-tail-card { padding-top: 30px; } }\n',false,true,'','','','','',host);
    if(hold)await holdAutoSave(true);
    const handle=frame().getByLabel('Adjust padding top',{exact:true});
    const box=await handle.boundingBox();assert(box,'the padding top handle has no box');
    await p.mouse.move(box.x+box.width/2,box.y+box.height/2);await p.mouse.down();
    await p.mouse.move(box.x+box.width/2,box.y+box.height/2+12,{steps:3});
    const dragged=await computed('padding-top');
    assert.notEqual(dragged,'18px','the drag previews a new value');
    await p.mouse.up();
    return dragged;
  };
  const heldRules=()=>card().evaluate(()=>{const s=document.getElementById('isonim-editor-box-drag-preview');return s?s.textContent.trim():'';});

  // An edit the writer puts in a rule another declaration decides for the
  // card would change nothing the card renders: the rule's scope is shown
  // disabled with the reason, and the commit is refused at the act with the
  // reason under the box model; nothing is written and no rule or inline
  // style changes. Editor spec "Saving" (an edit changes the one declaration
  // that owns the property for the selected element).
  const refusedElsewhere=async(fieldName,value,why,writtenRule,renders)=>{
    const chip=p.locator('[data-property-row-css-property="padding"] [data-source-scope-kind="sskSharedClass"]').first();
    assert.equal(await chip.getAttribute('data-source-scope-editable'),'false','the rule\'s scope is disabled');
    assert.match(await chip.getAttribute('data-source-scope-reason'),why);
    const before=await styleState();
    await commit(fieldName,value);
    const message=p.locator('[data-box-model-message]');
    await message.waitFor({state:'visible'});
    assert.match(await message.textContent(),why);
    await p.waitForTimeout(1500);
    assert.equal(await pending(),0,'nothing is staged');
    assert.equal(await cardRule(),writtenRule,'nothing is written');
    assert.deepEqual(await rendered('padding-'),renders);
    onlyChanged(before,await styleState(),'','after the refused commit');
  };

  // 33. The issue's case: the card's own id rule decides its padding, ahead
  // of the class rule the writer writes and a later class rule.
  await open('padding: 18px;','#wl-card { padding: 10px; }\n.long-tail-card { padding: 30px; }\n',false,false,'','','','wl-card');
  await assertPoll(()=>rendered('padding-'),['10px','10px','10px','10px'],'the id rule decides');
  await refusedElsewhere('Padding, all sides','20',/`#wl-card` decides padding for this element ahead of `\.destination-card`, so changing it in `\.destination-card` would not change what this element renders/,'.destination-card { padding: 18px; }',['10px','10px','10px','10px']);
  assert.equal(await field('Padding top').inputValue(),'10');
  // A side, too: the id rule's shorthand decides it.
  await commit('Padding top','24');
  await assertPoll(async()=>/`#wl-card` decides padding-top for this element/.test(await p.locator('[data-box-model-message]').textContent()),true,'the side\'s refusal names the id rule');
  await p.waitForTimeout(1500);
  assert.equal(await pending(),0);
  assert.equal(await cardRule(),'.destination-card { padding: 18px; }');
  cases.push('an edit of the card rule an id rule overrides is refused at the act, naming the id rule, and nothing is written');
  // The same document, asked without the writer's rule (the issue's own
  // probe, on the genuine preview): the id rule is the one the cascade uses,
  // not the later class rule.
  const before33b=await styleState();
  const direct33=await card().evaluate((n)=>{const ok=window.__isonimSetDeclaration(n.getAttribute('data-isonim-element-id')||'','article[data-testid="component-edit-preview"]','padding','26px','sskSharedClass','');return {ok,right:getComputedStyle(n).paddingRight};});
  assert.deepEqual(direct33,{ok:true,right:'26px'},'without the writer\'s rule the edit lands on the id rule');
  assert.deepEqual(await ruleText('#wl-card'),['#wl-card {padding: 26px;}']);
  onlyChanged(before33b,await styleState(),'#wl-card','the cascade-resolved edit');
  cases.push('without the writer\'s rule an edit lands on the id rule the cascade uses, not on a later class rule');

  // 34. An `!important` declaration in an earlier rule decides the padding
  // over the card rule the writer writes, which comes later: refused, naming
  // the important rule. Asked without the writer's rule, the resolver takes
  // the important rule, not the later one.
  await open('padding: 18px;','',false,false,'.long-tail-card { padding: 10px !important; }\n');
  await assertPoll(()=>rendered('padding-'),['10px','10px','10px','10px'],'the important rule decides');
  await refusedElsewhere('Padding, all sides','20',/`\.long-tail-card` decides padding for this element ahead of `\.destination-card`/,'.destination-card { padding: 18px; }',['10px','10px','10px','10px']);
  const before34b=await styleState();
  const direct34=await card().evaluate((n)=>{const ok=window.__isonimSetDeclaration(n.getAttribute('data-isonim-element-id')||'','article[data-testid="component-edit-preview"]','padding','26px','sskSharedClass','');return {ok,right:getComputedStyle(n).paddingRight};});
  assert.deepEqual(direct34,{ok:true,right:'26px'},'without the writer\'s rule the edit lands on the important rule');
  assert((await ruleText('.long-tail-card')).includes('.long-tail-card {padding: 26px !important;}'));
  onlyChanged(before34b,await styleState(),'.long-tail-card','the cascade-resolved edit');
  cases.push('an !important rule earlier in the sheet decides: an edit of the writer\'s later rule is refused, naming it, and the resolver takes the important rule');

  // 35. `@layer` order: the card rule sits in a layer declared after the
  // later rule's, so it decides although it comes first.
  await open('padding: 18px;','}\n@layer low { .long-tail-card { padding: 30px; } }\n',false,true,'@layer low, card; @layer card {');
  await assertPoll(()=>rendered('padding-'),['18px','18px','18px','18px'],'the later layer decides');
  const before35=await styleState();
  await commit('Padding, all sides','20');
  await assertPoll(()=>rendered('padding-'),['20px','20px','20px','20px'],'preview right after the commit');
  assert.deepEqual(await ruleText('@layer card .destination-card'),['@layer card .destination-card {padding: 20px;}']);
  onlyChanged(before35,await styleState(),'@layer card .destination-card','right after the commit');
  await settleWrite('.destination-card { padding: 20px; }');
  assert.deepEqual(await rendered('padding-'),['20px','20px','20px','20px'],'preview after the write');
  onlyChanged(before35,await styleState(),'@layer card .destination-card','after the write');
  cases.push('a rule in a later cascade layer takes the edit, not a later rule in an earlier layer');

  // 36. Conditions that do not hold: a later rule under `@supports` and one
  // under `@media` that do not apply are not the edit's home.
  await open('padding: 18px;','@supports (display: no-such-display) { .long-tail-card { padding: 30px; } }\n@media (max-width: 1px) { .long-tail-card { padding: 31px; } }\n',false,true);
  const before36=await styleState();
  await commit('Padding, all sides','20');
  await assertPoll(()=>rendered('padding-'),['20px','20px','20px','20px'],'preview right after the commit');
  onlyChanged(before36,await styleState(),'.destination-card','right after the commit');
  await settleWrite('.destination-card { padding: 20px; }');
  assert.deepEqual(await rendered('padding-'),['20px','20px','20px','20px'],'preview after the write');
  onlyChanged(before36,await styleState(),'.destination-card','after the write');
  cases.push('a later rule under a condition that does not hold does not take the edit');

  // 37. The card's inline corners decide its radius, and the writer does not
  // say which rule it writes: no rule is the edit's home, so the preview is
  // left alone (no rule and not the inline style changes) and still shows
  // the inline corners after the write.
  await open('padding: 18px; border-radius: 14px;','',true,true);
  const appearance37=p.locator('[data-inspector-section-header="appearance"]');
  if((await appearance37.getAttribute('aria-expanded'))!=='true')await appearance37.click();
  const radius37=p.locator('[data-inspector-section-body="appearance"] [data-property-row-css-property="border-radius"] [data-property-row-input]');
  const corners37=async()=>{const out=[];for(const c of ['top-left','top-right','bottom-right','bottom-left'])out.push(await computed('border-'+c+'-radius'));return out;};
  const before37=await styleState();
  await armCapture(['border-top-left-radius','border-top-right-radius','border-bottom-right-radius','border-bottom-left-radius']);
  await radius37.click();await radius37.press('ControlOrMeta+A');await p.keyboard.type('12');await radius37.press('Enter');
  const at37=await captured();
  assert.equal(at37.property,'border-radius');
  assert.equal(at37.applied,false,'the preview did not show it');
  assert.deepEqual(at37.values,['8px','8px','8px','8px'],'preview right after the commit');
  onlyChanged(before37,at37.state,'','right after the commit');
  await settleWrite('.destination-card { padding: 18px; border-radius: 12px; }');
  await assertPoll(corners37,['8px','8px','8px','8px'],'preview after the write');
  await assertPoll(async()=>(await ruleText('.destination-card')),['.destination-card {padding: 18px; border-radius: 12px;}'],'the written rule after the write');
  onlyChanged(before37,await styleState(),'.destination-card','after the write');
  cases.push('an edit the inline style overrides changes no rule in the preview, and the write shows the inline value still');

  // 38. A sheet the preview cannot read (cross-origin) decides the right
  // padding, and the writer does not say which rule it writes. The edit is
  // set on the best readable rule and kept because the card is seen to
  // render it: three sides move at once, the unread rule keeps the fourth.
  await open('padding: 18px;','',false,true,'',otherOrigin+'/xorigin.css');
  await assertPoll(()=>rendered('padding-'),['18px','40px','18px','18px'],'the cross-origin rule applies');
  const before38=await styleState();
  await armCapture(sides);
  await commit('Padding, all sides','20');
  const at38=await captured();
  assert.equal(at38.property,'padding');
  assert.equal(at38.applied,true,'the preview showed it');
  assert.deepEqual(at38.values,['20px','40px','20px','20px'],'preview right after the commit');
  onlyChanged(before38,at38.state,'.destination-card','right after the commit');
  await settleWrite('.destination-card { padding: 20px; }');
  assert.deepEqual(await rendered('padding-'),['20px','40px','20px','20px'],'preview after the write');
  onlyChanged(before38,await styleState(),'.destination-card','after the write');
  cases.push('with a sheet the preview cannot read, an edit the card is seen to render is shown at once');

  // 38b. The unread sheet decides every side: set on the readable rule, the
  // edit moves nothing, so it is taken back and the preview is left as it
  // was; the write's reload shows the result (still the unread rule's).
  await open('padding: 18px;','',false,true,'',otherOrigin+'/xfull.css');
  await assertPoll(()=>rendered('padding-'),['40px','40px','40px','40px'],'the cross-origin rule decides');
  const before38b=await styleState();
  await armCapture(sides);
  await commit('Padding, all sides','20');
  const at38b=await captured();
  assert.equal(at38b.applied,false,'the preview did not show it');
  assert.deepEqual(at38b.values,['40px','40px','40px','40px'],'preview right after the commit: left alone');
  onlyChanged(before38b,at38b.state,'','right after the commit (the readable rule was put back)');
  await settle('.destination-card { padding: 20px; }');
  await assertPoll(async()=>(await ruleText('.destination-card')),['.destination-card {padding: 20px;}'],'the reload shows the written rule');
  assert.deepEqual(await rendered('padding-'),['40px','40px','40px','40px'],'preview after the write');
  onlyChanged(before38b,await styleState(),'.destination-card','after the write');
  cases.push('with a sheet the preview cannot read deciding every side, the edit is taken back and the reload shows the result');

  // 39. The same fallback for a declaring rule under `@container`, a
  // condition the preview cannot evaluate.
  await open('padding: 18px;','body { container-type: inline-size; }\n@container (min-width: 99999px) { .long-tail-card { padding: 30px; } }\n',false,true);
  const before39=await styleState();
  await armCapture(sides);
  await commit('Padding, all sides','20');
  const at39=await captured();
  assert.equal(at39.property,'padding');
  assert.equal(at39.applied,false,'the preview did not show it');
  assert.deepEqual(at39.values,['18px','18px','18px','18px'],'preview right after the commit: left alone');
  onlyChanged(before39,at39.state,'','right after the commit');
  await settle('.destination-card { padding: 20px; }');
  await assertPoll(()=>rendered('padding-'),['20px','20px','20px','20px'],'preview after the write: the written result');
  onlyChanged(before39,await styleState(),'.destination-card','after the write');
  cases.push('with a declaring rule under @container, the preview is left alone until the write shows the result');

  // 40. A class that starts with a digit (Tailwind's `2xl:`), which a
  // selector writes as the escape `.\32 xl`: one class, not a class and a
  // type selector, so the card rule after it decides (same specificity,
  // later) and takes the edit.
  await open('padding: 18px;','',false,true,'.\\32 xl { padding: 10px; }\n','','','','2xl');
  await assertPoll(()=>rendered('padding-'),['18px','18px','18px','18px'],'the later card rule decides');
  const before40=await styleState();
  await armCapture(sides);
  await commit('Padding, all sides','20');
  const at40=await captured();
  assert.equal(at40.applied,true,'the preview showed it');
  assert.deepEqual(at40.values,['20px','20px','20px','20px'],'preview right after the commit');
  onlyChanged(before40,at40.state,'.destination-card','right after the commit');
  await settleWrite('.destination-card { padding: 20px; }');
  assert.deepEqual(await rendered('padding-'),['20px','20px','20px','20px'],'preview after the write');
  onlyChanged(before40,await styleState(),'.destination-card','after the write');
  cases.push('a selector with a hex escape is ranked as one class');

  // 41. At-rules that hold no declarations of an element's own style --
  // `@keyframes` (which animates padding), `@font-face`, `@page` -- do not
  // stop the preview from showing the edit.
  await open('padding: 18px;','@keyframes wl-pad { from { padding: 1px; } to { padding: 2px; } }\n@font-face { font-family: WlProbe; font-weight: 700; src: local(Arial); }\n@page { margin: 1cm; }\n',false,true);
  const before41=await styleState();
  await armCapture(sides);
  await commit('Padding, all sides','20');
  const at41=await captured();
  assert.equal(at41.applied,true,'the preview showed it');
  assert.deepEqual(at41.values,['20px','20px','20px','20px'],'preview right after the commit');
  onlyChanged(before41,at41.state,'.destination-card','right after the commit');
  await settleWrite('.destination-card { padding: 20px; }');
  assert.deepEqual(await rendered('padding-'),['20px','20px','20px','20px'],'preview after the write');
  cases.push('@keyframes, @font-face and @page do not stop the preview');

  // 42. A web font's cross-origin stylesheet (only `@font-face`, rules not
  // readable): the edit is shown at once, the card being seen to render it.
  await open('padding: 18px;','',false,true,'',otherOrigin+'/xfont.css');
  assert.equal(await card().evaluate(()=>[...document.styleSheets].some(s=>{try{s.cssRules;return false;}catch(e){return true;}})),true,'one sheet is unreadable');
  const before42=await styleState();
  await armCapture(sides);
  await commit('Padding, all sides','20');
  const at42=await captured();
  assert.equal(at42.applied,true,'the preview showed it');
  assert.deepEqual(at42.values,['20px','20px','20px','20px'],'preview right after the commit');
  onlyChanged(before42,at42.state,'.destination-card','right after the commit');
  await settleWrite('.destination-card { padding: 20px; }');
  assert.deepEqual(await rendered('padding-'),['20px','20px','20px','20px'],'preview after the write');
  onlyChanged(before42,await styleState(),'.destination-card','after the write');
  cases.push('a web font\'s unreadable stylesheet does not stop the preview');

  // 43. `!important` reverses layer order: an important declaration in a
  // layer beats an unlayered important one, even a more specific, later one.
  // An edit of the writer's card rule is refused, naming the layered rule;
  // asked without the writer's rule, the resolver takes the layered rule.
  await open('padding: 18px;','article.destination-card { padding: 30px !important; }\n',false,false,'@layer low { .long-tail-card { padding: 10px !important; } }\n');
  await assertPoll(()=>rendered('padding-'),['10px','10px','10px','10px'],'the layered important rule decides');
  await refusedElsewhere('Padding, all sides','20',/`@layer low \.long-tail-card` decides padding for this element ahead of `\.destination-card`/,'.destination-card { padding: 18px; }',['10px','10px','10px','10px']);
  const before43b=await styleState();
  const direct43=await card().evaluate((n)=>{const ok=window.__isonimSetDeclaration(n.getAttribute('data-isonim-element-id')||'','article[data-testid="component-edit-preview"]','padding','26px','sskSharedClass','');return {ok,right:getComputedStyle(n).paddingRight};});
  assert.deepEqual(direct43,{ok:true,right:'26px'},'without the writer\'s rule the edit lands on the layered important rule');
  assert.deepEqual(await ruleText('@layer low .long-tail-card'),['@layer low .long-tail-card {padding: 26px !important;}']);
  onlyChanged(before43b,await styleState(),'@layer low .long-tail-card','the cascade-resolved edit');
  cases.push('an !important declaration in a layer beats an unlayered !important one');

  // 44. The writer names its rule (`.destination-card`) but the preview has
  // no rule by that name (here it sits in a layer the preview's page wraps
  // it in): the preview does not guess another rule, it is left alone and
  // the write's reload shows the result.
  await open('padding: 18px;','}\n',false,false,'@layer card {');
  const before44=await styleState();
  await armCapture(sides);
  await commit('Padding, all sides','20');
  const at44=await captured();
  assert.equal(at44.applied,false,'the preview did not show it');
  assert.deepEqual(at44.values,['18px','18px','18px','18px'],'preview right after the commit: left alone');
  onlyChanged(before44,at44.state,'','right after the commit');
  await settle('.destination-card { padding: 20px; }');
  await assertPoll(()=>rendered('padding-'),['20px','20px','20px','20px'],'preview after the write: the written result');
  onlyChanged(before44,await styleState(),'@layer card .destination-card','after the write');
  cases.push('a writer\'s rule the preview cannot find leaves the preview to the write\'s reload');

  // 45. A canvas drag whose commit the preview cannot show (a declaring rule
  // under `@container`): on release the box keeps the dragged value until the
  // write's reload shows it, rather than snapping back.
  await open('padding: 18px;','body { container-type: inline-size; }\n@container (min-width: 99999px) { .long-tail-card { padding-top: 30px; } }\n',false,true);
  const handle45=frame().getByLabel('Adjust padding top',{exact:true});
  const box45=await handle45.boundingBox();assert(box45,'the padding top handle has no box');
  await p.mouse.move(box45.x+box45.width/2,box45.y+box45.height/2);await p.mouse.down();
  await p.mouse.move(box45.x+box45.width/2,box45.y+box45.height/2+12,{steps:3});
  const dragged45=await computed('padding-top');
  assert.notEqual(dragged45,'18px','the drag previews a new value');
  // Every style change the frame makes from the release on, with the top
  // padding it then renders, recorded in the editor page (the reload
  // replaces the frame's window).
  await card().evaluate((n)=>{parent.__isonimDragTops=[];const o=new MutationObserver(()=>{parent.__isonimDragTops.push(getComputedStyle(n).paddingTop);});o.observe(document.head,{childList:true,subtree:true,characterData:true});o.observe(n,{attributes:true});});
  await p.mouse.up();
  await settle('.destination-card { padding: 18px; padding-top: '+dragged45+'; }');
  const tops45=await p.evaluate(()=>window.__isonimDragTops);
  assert.deepEqual(tops45.filter(t=>t!==dragged45),[],'the box snapped back after the release: '+JSON.stringify(tops45));
  await assertPoll(()=>computed('padding-top'),dragged45,'preview after the write');
  cases.push('a drag whose commit the preview cannot show keeps its value until the write shows it');

  // 46. A commit the preview cannot show, then one it can, written together:
  // the write still reloads the preview, so both show.
  await open('padding: 18px;','body { container-type: inline-size; }\n@container (min-width: 99999px) { .long-tail-card { padding: 30px; } }\n',false,true);
  await armCapture(sides);
  await holdAutoSave(true);
  await commit('Padding, all sides','20');
  await commit('Margin, all sides','6');
  assert.equal(await pending(),2,'both edits wait for one write');
  await holdAutoSave(false);
  await settle('.destination-card { padding: 20px; margin: 6px; }');
  const events46=await p.evaluate(()=>window.__isonimCaptured.map(c=>c.property+':'+c.applied));
  assert.deepEqual(events46.slice(0,2),['padding:false','margin:true'],'one commit not shown, one shown');
  await assertPoll(()=>rendered('padding-'),['20px','20px','20px','20px'],'preview after the write: the unshown edit');
  assert.equal(await computed('margin-top'),'6px');
  cases.push('an unshown commit followed by a shown one before the write still gets the write\'s reload');

  // 47. The verified path with a transition on the card: the edit starts a
  // transition, so the computed value still reads the old one at the commit
  // -- that is a change being rendered, and the edit is kept.
  await open('padding: 18px;','article.destination-card { transition: padding 1.5s linear; }\n',false,true,'',otherOrigin+'/xfont.css');
  await armCapture(sides);
  await commit('Padding, all sides','20');
  const at47=await captured();
  assert.equal(at47.applied,true,'the preview showed it');
  await assertPoll(()=>rendered('padding-'),['20px','20px','20px','20px'],'the transition ends at the edit');
  await settleWrite('.destination-card { padding: 20px; }');
  assert.deepEqual(await rendered('padding-'),['20px','20px','20px','20px'],'preview after the write');
  cases.push('with a sheet the preview cannot read, an edit that starts a transition is kept');

  // 48. The verified path on a block that does not survive being re-read from
  // its own text (a var() shorthand a later side partly overrides): it could
  // not be put back exactly, so it is not touched; the unread sheet decides
  // every side, and the write's reload shows the result.
  await open('padding: var(--wl-space-card); padding-top: 4px;','',false,true,'',otherOrigin+'/xfull.css');
  await assertPoll(()=>rendered('padding-'),['40px','40px','40px','40px'],'the cross-origin rule decides');
  const before48=await styleState();
  await armCapture(sides);
  await commit('Padding, all sides','20');
  const at48=await captured();
  assert.equal(at48.applied,false,'the preview did not show it');
  onlyChanged(before48,at48.state,'','right after the commit (the block was not touched)');
  await settle('.destination-card { padding: 20px; padding-top: 4px; }');
  await assertPoll(async()=>(await ruleText('.destination-card')),['.destination-card {padding: 4px 20px 20px;}'],'the reload shows the written rule');
  assert.deepEqual(await rendered('padding-'),['40px','40px','40px','40px'],'preview after the write');
  cases.push('with a sheet the preview cannot read, a block that does not round-trip is not touched');

  // 49-52. A drag held because its commit could not be shown (case 45's
  // setup), and what releases it.
  // 49. Another property's edit does not release the hold.
  const dragged49=await dragHeld({},true);
  await armCapture(['padding-top','margin-top']);
  await commit('Margin, all sides','6');
  const at49=await captured();
  assert.equal(at49.property,'margin');
  assert.deepEqual(at49.values,[dragged49,'6px'],'the held top survives a margin edit');
  assert.equal(await pending(),2,'nothing written yet');
  await holdAutoSave(false);
  await settle('.destination-card { padding: 18px; padding-top: '+dragged49+'; margin: 6px; }');
  await assertPoll(()=>computed('padding-top'),dragged49,'after the write');
  cases.push('a held drag survives an edit of another property');

  // 50. Undoing the held edit releases it (no write follows an undo that
  // withdraws a pending edit).
  const dragged50=await dragHeld({},true);
  assert.equal(await pending(),1,'the drag waits for its write');
  await armCapture(['padding-top']);
  await undoRedo(false);
  const at50=await captured();
  assert.equal(at50.property,'padding-top');
  assert.deepEqual(at50.values,['18px'],'the undo released the held top (dragged '+dragged50+')');
  await assertPoll(pending,0,'nothing pending');
  await p.evaluate(()=>{window.__isonimHoldSave=false;});
  assert.equal(await heldRules(),'');
  assert.equal(await computed('padding-top'),'18px');
  cases.push('undoing a held drag releases it');

  // 51. A project that only stages edits: the write does not reload, so the
  // hold is released when it ends.
  const dragged51=await dragHeld({stagingOnly:true});
  await assertPoll(pending,0,'the edit is staged');
  await assertPoll(()=>computed('padding-top'),'18px','the hold is released after a write with no reload (dragged '+dragged51+')');
  assert.equal(await heldRules(),'');
  cases.push('a staging-only write releases a held drag');

  // 52. A write that fails: no reload, the hold is released.
  const dragged52=await dragHeld({failWrites:true});
  await p.locator('[data-save-error]').waitFor({state:'visible'});
  await assertPoll(()=>computed('padding-top'),'18px','the hold is released after a failed write (dragged '+dragged52+')');
  assert.equal(await heldRules(),'');
  cases.push('a failed write releases a held drag');

  // 53. A declaration of the held property in another condition (a
  // responsive override's `@media` block) or another rule does not release
  // the hold; one in the same rule and condition does. Sent on the channel
  // every preview declaration takes (`isonim-preview-set-declaration`, as
  // `applyPreviewStyle` and the undo request dispatch it).
  const dragged53=await dragHeld({},true);
  const declare53=(detail)=>card().evaluate((n,detail)=>{parent.dispatchEvent(new CustomEvent('isonim-preview-set-declaration',{detail:Object.assign({id:n.getAttribute('data-isonim-element-id')||'',path:'article[data-testid="component-edit-preview"]',property:'padding-top',value:'5px',scope:'sskSharedClass',condition:'',rule:''},detail)}));return getComputedStyle(n).paddingTop;},detail);
  assert.equal(await declare53({condition:'@media (max-width: 1px)'}),dragged53,'a responsive override of the top leaves the hold');
  assert.equal(await declare53({rule:'.no-such-rule'}),dragged53,'the top in another rule leaves the hold');
  assert.notEqual(await heldRules(),'');
  assert.equal(await declare53({}),'18px','the top in the same rule and condition releases the hold');
  assert.equal(await heldRules(),'');
  await p.evaluate(()=>{window.__isonimHoldSave=false;});
  cases.push('a held drag is released only by its own property in the same rule and condition');

  // 54. A value edit of an `!important` declaration: the preview keeps the
  // priority (and never adds one), and so does the written file, so the two
  // agree before the write, after it and through undo and redo -- on the host
  // that reports the writer's rule order and on one that does not. A later
  // normal rule (`.long-tail-card { padding: 30px }`) shows which: without
  // the priority the written rules would render 30px. Editor spec "Saving" and
  // "Visual box model".
  // What the written rules render on their own, for the card's classes.
  const fileRenders=async()=>{const cls=await card().evaluate(n=>n.className);return p.evaluate(([css,cls])=>{const f=document.createElement('iframe');document.body.appendChild(f);f.contentDocument.body.innerHTML='<style>'+css+'</style><article class="'+cls+'">x</article>';const cs=f.contentWindow.getComputedStyle(f.contentDocument.querySelector('article'));const v=['top','right','bottom','left'].map(x=>cs.getPropertyValue('padding-'+x));f.remove();return v;},[(await cardRule())+'\n.long-tail-card { padding: 30px; }',cls]);};
  for(const noOrder of [false,true]){
    const what=noOrder?' (writer reports no rule order)':' (writer reports its rule order)';
    await open('padding: 18px !important;','.long-tail-card { padding: 30px; }\n',false,noOrder);
    await assertPoll(()=>rendered('padding-'),['18px','18px','18px','18px'],'the important card rule decides'+what);
    await armCapture(sides);
    await commit('Padding, all sides','20');
    const at54=await captured();
    assert.deepEqual(at54.values,['20px','20px','20px','20px'],'preview at the commit'+what);
    assert.deepEqual(at54.state.rules.filter(r=>r.startsWith('.destination-card {')),['.destination-card {padding: 20px !important;}'],'the preview keeps the priority'+what);
    await settleWrite('.destination-card { padding: 20px !important; }');
    assert.deepEqual(await rendered('padding-'),['20px','20px','20px','20px'],'preview after the write'+what);
    assert.deepEqual(await fileRenders(),['20px','20px','20px','20px'],'the written file renders what the preview shows'+what);
    await undoRedo(false);
    await settleWrite('.destination-card { padding: 18px !important; }');
    assert.deepEqual(await rendered('padding-'),['18px','18px','18px','18px'],'preview after undo'+what);
    assert.deepEqual(await fileRenders(),['18px','18px','18px','18px'],'the file after undo'+what);
    await undoRedo(true);
    await settleWrite('.destination-card { padding: 20px !important; }');
    assert.deepEqual(await rendered('padding-'),['20px','20px','20px','20px'],'preview after redo'+what);
    assert.deepEqual(await fileRenders(),['20px','20px','20px','20px'],'the file after redo'+what);
    cases.push('a value edit of an !important declaration keeps its priority in the preview and the file, through undo and redo'+what);
  }
  // No priority is manufactured: the same edit of a plain declaration. The
  // `.long-tail-card` rule comes first here, so the card rule decides and the
  // edit is admitted (with the later rule deciding it would be refused at the
  // act, as in cases 33 and 57); written after the card rule, as
  // `fileRenders` places it, the plain written declaration loses to it.
  await open('padding: 18px;','',false,false,'.long-tail-card { padding: 30px; }\n');
  await assertPoll(()=>rendered('padding-'),['18px','18px','18px','18px'],'the card rule decides');
  await armCapture(sides);
  await commit('Padding, all sides','20');
  const at55=await captured();
  assert.deepEqual(at55.state.rules.filter(r=>r.startsWith('.destination-card {')),['.destination-card {padding: 20px;}'],'the preview adds no priority');
  await settleWrite('.destination-card { padding: 20px; }');
  assert.deepEqual(await rendered('padding-'),['20px','20px','20px','20px'],'preview after the write');
  assert.deepEqual(await fileRenders(),['30px','30px','30px','30px'],'the written declaration has no priority');
  cases.push('a value edit of a plain declaration adds no priority to the preview or the file');

  // 56. The same id rule as case 33, but the card rule's declaration is
  // `!important`, so the card rule decides: its scope is offered and the
  // edit is written, keeping the priority, and the card renders it.
  await open('padding: 18px !important;','#wl-card { padding: 10px; }\n',false,false,'','','','wl-card');
  await assertPoll(()=>rendered('padding-'),['18px','18px','18px','18px'],'the important card rule decides');
  const chip56=p.locator('[data-property-row-css-property="padding"] [data-source-scope-kind="sskSharedClass"]').first();
  assert.equal(await chip56.getAttribute('data-source-scope-editable'),'true');
  await commit('Padding, all sides','20');
  await settleWrite('.destination-card { padding: 20px !important; }');
  assert.deepEqual(await rendered('padding-'),['20px','20px','20px','20px'],'the written important rule renders');
  cases.push('an !important card rule decides over an id rule: the edit is written and renders');

  // 57. A more specific class combination decides: refused, naming it.
  await open('padding: 18px;','.destination-card.long-tail-card { padding: 10px; }\n');
  await assertPoll(()=>rendered('padding-'),['10px','10px','10px','10px'],'the compound rule decides');
  await refusedElsewhere('Padding, all sides','20',/`\.destination-card\.long-tail-card` decides padding for this element ahead of `\.destination-card`/,'.destination-card { padding: 18px; }',['10px','10px','10px','10px']);
  cases.push('a more specific class combination decides: an edit of the card rule is refused, naming it');

  // 58. Responsive overrides. An id rule under `@media (max-width: 640px)`
  // decides only at a compact width: at this one the card rule decides, so
  // the edit is written and renders. One under `@media (min-width: 1000px)`
  // decides here, but the card rule still decides below 1000px, where the
  // edit changes what renders: not refused, written, and this width still
  // shows the override.
  await open('padding: 18px;','@media (max-width: 640px) { #wl-card { padding: 10px; } }\n',false,false,'','','','wl-card');
  await assertPoll(()=>rendered('padding-'),['18px','18px','18px','18px'],'the card rule decides at this width');
  await commit('Padding, all sides','20');
  await settleWrite('.destination-card { padding: 20px; }');
  assert.deepEqual(await rendered('padding-'),['20px','20px','20px','20px']);
  cases.push('a deciding rule that applies only at another width does not stop the edit');
  await open('padding: 18px;','@media (min-width: 1000px) { #wl-card { padding: 10px; } }\n',false,false,'','','','wl-card');
  await assertPoll(()=>rendered('padding-'),['10px','10px','10px','10px'],'the override decides at this width');
  await commit('Padding, all sides','20');
  await settleWrite('.destination-card { padding: 20px; }');
  assert.deepEqual(await rendered('padding-'),['10px','10px','10px','10px']);
  cases.push('a deciding rule under a width condition is not a refusal: the edit still changes other widths');

  // 59. The card rule declares no padding and an earlier rule of the same
  // specificity does: a declaration inserted into the card rule outranks it
  // (the card rule is one of the property's homes), so it is written and
  // renders.
  await open('margin: 0px;','',false,false,'.long-tail-card { padding: 10px; }\n');
  await assertPoll(()=>rendered('padding-'),['10px','10px','10px','10px'],'the earlier rule decides');
  await commit('Padding, all sides','20');
  await settleWrite('.destination-card { margin: 0px; padding: 20px; }');
  assert.deepEqual(await rendered('padding-'),['20px','20px','20px','20px']);
  cases.push('a declaration inserted into a rule that would outrank the deciding one is written and renders');

  // 60. An earlier, more specific rule decides and the card rule declares no
  // padding: a declaration inserted into the card rule, although later, would
  // not outrank it (the card rule is not a home), so the edit is refused,
  // naming it. Ranking the rules by order alone would admit it.
  await open('margin: 0px;','',false,false,'article.long-tail-card { padding: 10px; }\n');
  await assertPoll(()=>rendered('padding-'),['10px','10px','10px','10px'],'the earlier, more specific rule decides');
  await refusedElsewhere('Padding, all sides','20',/`article\.long-tail-card` decides padding for this element ahead of `\.destination-card`/,'.destination-card { margin: 0px; }',['10px','10px','10px','10px']);
  cases.push('an earlier, more specific rule decides over an insertion into the later card rule: refused, naming it');

  // 61 and 62. A rule that decides only while the card, or an ancestor, is
  // hovered. The click that selects the card leaves the pointer on it, but
  // the capture reads the card at rest: the card rule's value and the card rule
  // deciding. The hover rule never grounds a refusal: the scope is offered, the
  // edit is written, and the card renders it once it is not hovered. Review R1
  // of the shared-noeffect round 1 candidate.
  for(const [n,hoverRule] of [['61','.destination-card:hover { padding: 10px; }'],['62','*:hover > .destination-card { padding: 10px; }']]){
    await open('padding: 18px;',hoverRule+'\n',false,false,'','','','','',{hover:true});
    // The click hovers the card, so the hover rule renders while it is
    // captured; the capture, taken at rest, reads the card rule's 18px and
    // names it as deciding.
    const at=await p.evaluate(()=>{const str=(v)=>typeof v==='string'?v:String.fromCharCode(...v);const props=globalThis.__isonimEditorVm.inspector.selectedElement.value.properties;const top=props.find(q=>str(q.name)==='padding-top');return {top:str(top.value),rule:str(top.decidingRule)};});
    assert.equal(at.top,'18px','case '+n+': the capture reads the card at rest, not hovered');
    assert.equal(at.rule,'.destination-card','case '+n+': the card rule decides at rest');
    assert.equal(await field('Padding, all sides').inputValue(),'18','case '+n+': the field shows the value at rest');
    const chip=p.locator('[data-property-row-css-property="padding"] [data-source-scope-kind="sskSharedClass"]').first();
    assert.equal(await chip.getAttribute('data-source-scope-editable'),'true','case '+n+': the hover rule does not disable the scope');
    await commit('Padding, all sides','20');
    await settleWrite('.destination-card { padding: 20px; }');
    await p.mouse.move(2,2);
    await assertPoll(()=>rendered('padding-'),['20px','20px','20px','20px'],'case '+n+': not hovered, the card renders the edit');
    cases.push('a rule that decides only while '+(n==='61'?'the card':'an ancestor')+' is hovered never grounds a refusal: the edit is written and renders');
  }

  // 63. Which selectors count as depending on a state of the page: any
  // pseudo-class not known to be static, wherever it occurs, read by CSS
  // Syntax rules (an escape is part of a name, an attribute value is text).
  // Review R1b of the shared-noeffect round 2 candidate.
  await open('padding: 18px;');
  const stateful=await card().evaluate(()=>{const f=window.__isonimSelectorDependsOnState;return Object.fromEntries([
    '.a:hover','.a:interest-source','.a:-webkit-drag','.a:target-after','.a:active-view-transition','*:focus-within > .a',
    '.a:not(:hover)',':is(.a, .b:focus)','.a:nth-child(2 of .b:checked)','.a:empty',
    '.hover\\:p-4','.a:nth-child(2n+1)',':root .a','.a:not(.b)',':where(.a):is(.b)','.a::before','[data-x=":hover"]','.\\32 xl','.a:lang(en)','.a:has(> .b)'
  ].map(x=>[x,f(x)]));});
  assert.deepEqual(stateful,{
    '.a:hover':true,'.a:interest-source':true,'.a:-webkit-drag':true,'.a:target-after':true,'.a:active-view-transition':true,'*:focus-within > .a':true,
    '.a:not(:hover)':true,':is(.a, .b:focus)':true,'.a:nth-child(2 of .b:checked)':true,'.a:empty':true,
    '.hover\\:p-4':false,'.a:nth-child(2n+1)':false,':root .a':false,'.a:not(.b)':false,':where(.a):is(.b)':false,'.a::before':false,'[data-x=":hover"]':false,'.\\32 xl':false,'.a:lang(en)':false,'.a:has(> .b)':false});
  cases.push('only pseudo-classes known to be static leave a selector static; escapes and attribute values are not pseudo-classes');

  // 65-68. A shorthand edit moves only the sides it decides (editor spec
  // "Visual box model": "a shorthand edit moves the sides the shorthand
  // decides", "The preview shows the same values, before the write and after
  // it"; "Edit Mode": a spacing release another declaration decides for the
  // element is refused at the act). Every side declared after the shorthand:
  // the all-sides field and the spacing handle are refused at the act.
  {
    const all='padding: 18px; padding-top: 24px; padding-right: 2px; padding-bottom: 3px; padding-left: 4px;';
    const why='The `padding-top`, `padding-right`, `padding-bottom` and `padding-left` declarations in `.destination-card` override `padding`, so this edit would not change it.';
    await open(all);
    await commit('Padding, all sides','20');
    const note=p.locator('[data-box-model-message]');await note.waitFor({state:'visible'});
    assert.equal((await note.textContent()).trim(),'Padding, all sides: '+why+' Nothing was changed.');
    await p.waitForTimeout(1500);
    assert.equal(await pending(),0);assert.equal(await cardRule(),'.destination-card { '+all+' }');
    assert.deepEqual(await rendered('padding-'),['24px','2px','3px','4px']);
    cases.push('the all-sides field is refused at the act when every side is declared after the shorthand');
    const pf=()=>p.frameLocator('iframe[title="Editable component preview"]');
    const drag=async(dy)=>{const h=pf().getByLabel('Adjust selected spacing',{exact:true});await h.waitFor();const b=await h.boundingBox();const x=b.x+b.width/2,y=b.y+b.height/2;
      await p.mouse.move(x,y);await p.mouse.down();for(let i=1;i<=3;i++)await p.mouse.move(x,y+dy*i/3);const mid=await rendered('padding-');await p.mouse.up();return mid;};
    await open(all);
    const mid=await drag(6);
    assert.deepEqual(mid,['24px','2px','3px','4px'],'nothing moves while the pointer moves');
    assert.equal((await pf().locator('#isonim-editor-box-drag-message').textContent()).trim(),why,'the reason is on the canvas');
    await p.waitForTimeout(1500);
    assert.equal(await pending(),0);assert.equal(await cardRule(),'.destination-card { '+all+' }');
    assert.deepEqual(await rendered('padding-'),['24px','2px','3px','4px']);
    cases.push('the spacing handle is refused at the press when every side is declared after the shorthand');
    // One side declared after it: the drag previews the three sides the
    // shorthand moves, and the written file renders the same.
    await open('padding: 18px; padding-left: 4px;');
    const partial=await drag(6);
    assert.equal(partial[3],'4px','the left side does not move');
    assert.ok(partial[0]!=='18px'&&partial[0]===partial[1]&&partial[1]===partial[2],'the shorthand\'s sides move together: '+partial);
    await settle('.destination-card { padding: '+partial[0]+'; padding-left: 4px; }');
    assert.deepEqual(await rendered('padding-'),partial,'the preview after the write shows what it showed before it');
    cases.push('a spacing drag previews only the sides the shorthand moves, and the write renders the same');
    // The shorthand alone: every side moves (control).
    await open('padding: 18px;');
    const whole=await drag(6);
    assert.ok(whole.every(v=>v===whole[0])&&whole[0]!=='18px',''+whole);
    await settle('.destination-card { padding: '+whole[0]+'; }');
    cases.push('a spacing drag of a shorthand that decides every side moves every side');
  }

  // 64. A class whose name spells a state (`hover:p-4`, Tailwind's escaped
  // `.hover\:p-4`) is a class: a rule with it that decides is a ground for
  // refusal like any other.
  await open('padding: 18px;','.destination-card.hover\\:p-4 { padding: 10px; }\n',false,false,'','','','','hover:p-4');
  await assertPoll(()=>rendered('padding-'),['10px','10px','10px','10px'],'the escaped-class rule decides');
  await refusedElsewhere('Padding, all sides','20',/`\.destination-card\.hover\\:p-4` decides padding for this element ahead of `\.destination-card`/,'.destination-card { padding: 18px; }',['10px','10px','10px','10px']);
  cases.push('a class that spells a state in an escape is a class: its deciding rule refuses the edit, naming it');

  // 65. A source declaration is shown as authored only where the preview
  // renders it: the field shows `1.50em` as written, and the rendered value
  // wherever another matching rule sets the side through a logical property or
  // `all` (which the preview's cascade resolver does not rank) or the
  // preview's rule block holds another value than the source.
  await open('padding: 18px; padding-top: 1.50em;');
  assert.equal(await field('Padding top').inputValue(),'1.50em');
  cases.push('a source declaration the preview renders is shown as authored');
  const rvx='[...document.styleSheets].flatMap(s=>{try{return [...s.cssRules];}catch(e){return [];}}).find(r=>r.selectorText===\'.destination-card\'&&!r.parentRule)';
  for(const [extra,cls,script,what] of [
    ['.destination-card.rvx { padding-block: 3px; }\n','rvx','','a logical property in another rule'],
    ['.destination-card.rvx { all: initial; }\n','rvx','','`all` in another rule'],
    ['','','('+rvx+').style.setProperty(\'padding-top\',\'3em\');','the rule changed in place by a script']]){
    await open('padding: 18px; padding-top: 1.50em;',extra,false,false,'','',script,'',cls);
    const px=await computed('padding-top');
    assert.notEqual(px,'21px',what+': the case renders something else than 1.50em');
    await assertPoll(()=>field('Padding top').inputValue(),String(parseFloat(px)),what);
    cases.push('the rendered value is shown where '+what+' decides padding-top');
  }
  // 66. An animation or a transition overrides every normal declaration
  // (review r2: n-anim-own, n-anim-other, n-anim-width, y-anim-running):
  // the selection's authored value stays empty and the field shows what
  // renders; an animation of another property (opacity) does not stop the
  // declaration being shown.
  const authoredOf=(name)=>p.evaluate((name)=>{const el=window.__isonimEditorVm.inspector.selectedElement.value;
    const str=v=>typeof v==='string'?v:(Array.isArray(v)?new TextDecoder().decode(new Uint8Array(v)):v);
    for(const x of Array.from(el.properties||[]))if(str(x.name)===name)return str(x.authoredValue);return null;},name);
  // A script animation (Web Animations) of a logical property reports it as
  // written (`padding-block-start`), unlike CSS keyframes, which report the
  // physical side; the capture must still see that it sets padding-top
  // (review r3, fault m2).
  const logicalScript='document.addEventListener(\'DOMContentLoaded\',function(){document.querySelector(\'.destination-card\').animate([{paddingBlockStart:\'3px\'},{paddingBlockStart:\'3px\'}],{duration:1e9});});';
  for(const [start,extra,cls,prop,expected,what,moving,script=''] of [
    ['padding: 18px; padding-top: 1.50em; animation: rvgrow 1ms forwards;','@keyframes rvgrow { to { padding-top: 3px; } }\n','','padding-top','','an animation the rule sets',false],
    ['padding: 18px; padding-top: 1.50em;','@keyframes rvgrow { to { padding-top: 3px; } }\n.destination-card.rvx { animation: rvgrow 1ms forwards; }\n','rvx','padding-top','','an animation another rule sets',false],
    ['padding: 18px; width: 50.0%;','@keyframes rvw { to { width: 300px; } }\n.destination-card.rvx { animation: rvw 1ms forwards; }\n','rvx','width','','an animation of the width',false],
    ['padding: 18px; padding-top: 1.50em; animation: rvp 2s linear infinite alternate;','@keyframes rvp { from { padding-top: 3px; } to { padding-top: 30px; } }\n','','padding-top','','a running animation',true],
    ['padding: 18px; padding-top: 1.50em; animation: rvo 1ms forwards;','@keyframes rvo { to { opacity: 0.5; } }\n','','padding-top','1.50em','an animation of opacity only',false],
    ['padding: 18px; padding-top: 1.50em;','','','padding-top','','a script animation of padding-block-start',false,logicalScript]]){
    await open(start,extra,false,false,'','',script,'',cls,{hover:moving});
    if(script)assert.equal(await computed('padding-top'),'3px',what+': the script animation renders');
    await assertPoll(()=>authoredOf(prop),expected,what);
    if(prop==='padding-top'&&expected===''){
      const value=await field('Padding top').inputValue();
      assert.ok(/^-?[\d.]+$/.test(value),what+': the field shows the rendered pixels, not '+value);
    }
    if(expected)assert.equal(await field('Padding top').inputValue(),expected,what);
    cases.push((expected?'the declaration is shown under ':'the rendered value is shown under ')+what);
  }

  // 69-76. The capture reads the card at rest (editor spec "Visual box model":
  // which rule decides "is measured in the preview when the selection is
  // captured, without changing what the preview renders"): a value a rule gives
  // only while the card is hovered, pressed, focused or targeted is not read as
  // its own, and a transition running at the selection keeps running while the
  // field shows where it ends.
  const recapture=()=>card().evaluate(n=>window.__isonimRestoreSelection(n.getAttribute('data-isonim-element-id')));
  const atRest=(name)=>p.evaluate((name)=>{const str=(v)=>typeof v==='string'?v:String.fromCharCode(...v);const props=globalThis.__isonimEditorVm.inspector.selectedElement.value.properties;const q=props.find(x=>str(x.name)===name);return q?{value:str(q.value),rule:str(q.decidingRule)}:null;},name);
  // The inspector's controls that `open` clicks move the pointer off the
  // card after the selecting click; this puts it back on the card, checks
  // that the hover rule renders, and captures the card again the way the
  // editor does after a reload (`__isonimRestoreSelection`).
  async function hoverAndRecapture(hovered){
    await card().hover({force:true,position:{x:3,y:3}});
    await assertPoll(()=>computed('padding-top'),hovered,'the pointer is on the card');
    await recapture();
    await p.waitForTimeout(500);
  }
  const motion=()=>card().evaluate(n=>n.getAnimations().map(a=>a.constructor.name+':'+(a.transitionProperty||a.animationName)+':'+a.playState));
  // 69. Which pseudo-classes the capture holds at rest, read by CSS Syntax
  // rules like case 63: each becomes a class no element has (the same
  // specificity), so `:hover` never matches and `:not(:hover)` always does.
  {
    const X='.isonim-editor-at-rest-state';
    const rest=await card().evaluate(()=>{const f=window.__isonimSelectorAtRest;return Object.fromEntries([
      '.a:hover','.a:HOVER','.a:not(:hover)',':is(.a, .b:focus)','*:focus-within > .a','.a:focus-visible','.a:active',':target','.a:-webkit-drag',
      '.a:nth-child(2 of .b:hover)','&:hover','.a\\:hover:hover',
      '.hover\\:p-4','[data-x=":hover"]','.a:checked','.a:hover-x','.a:has(> .b)','.a::before'
    ].map(x=>[x,f(x)]));});
    assert.deepEqual(rest,{
      '.a:hover':'.a'+X,'.a:HOVER':'.a'+X,'.a:not(:hover)':'.a:not('+X+')',':is(.a, .b:focus)':':is(.a, .b'+X+')','*:focus-within > .a':'*'+X+' > .a',
      '.a:focus-visible':'.a'+X,'.a:active':'.a'+X,':target':X,'.a:-webkit-drag':'.a'+X,
      '.a:nth-child(2 of .b:hover)':'.a:nth-child(2 of .b'+X+')','&:hover':'&'+X,'.a\\:hover:hover':'.a\\:hover'+X,
      '.hover\\:p-4':null,'[data-x=":hover"]':null,'.a:checked':null,'.a:hover-x':null,'.a:has(> .b)':null,'.a::before':null});
    cases.push('the user-state pseudo-classes are held at rest wherever they occur; escapes, attribute values and other states are not');
  }
  // 70. Hovered at the selection: the capture reads the card rule, so the
  // token scope (`--wl-space-card` holds 16px) writes nothing, the class
  // scope writes the value at rest, and a step steps from it.
  {
    // Held rules inside an at-rule and nested in another rule too: the
    // selection's measurement compares every rule block, so each must be
    // put back as written.
    const H='.destination-card:hover { padding: 18px; }\n@media (min-width: 1px) { .destination-card:hover { padding-bottom: 18px; } }\narticle { &.destination-card:hover { padding-left: 18px; } }\n';
    await open('padding: var(--wl-space-card);',H,false,false,'','','','','',{hover:true});
    await hoverAndRecapture('18px');
    assert.deepEqual(await atRest('padding-top'),{value:'16px',rule:'.destination-card'});
    assert.deepEqual(await atRest('padding-bottom'),{value:'16px',rule:'.destination-card'},'the @media hover rule is held at rest');
    assert.deepEqual(await atRest('padding-left'),{value:'16px',rule:'.destination-card'},'the nested hover rule is held at rest');
    const chip=(kind)=>p.locator('[data-property-row-css-property="padding"] [data-source-scope-kind="'+kind+'"]').first();
    const before=await source();
    assert.equal(await chip('sskComponentToken').getAttribute('data-source-scope-editable'),'true');
    await chip('sskComponentToken').evaluate(n=>n.click());
    await p.waitForTimeout(2500);
    assert.equal(await pending(),0);
    assert.equal(await source(),before,'choosing the token scope writes the token\'s own value: nothing changes');
    cases.push('hovered at the selection, the token scope writes nothing: the hover value is not the token\'s');
    await open('padding: var(--wl-space-card);',H,false,false,'','','','','',{hover:true});
    await hoverAndRecapture('18px');
    await chip('sskSharedClass').evaluate(n=>n.click());
    await settleWrite('.destination-card { padding: 16px; }');
    cases.push('hovered at the selection, the class scope writes the value at rest');
    await open('padding: 16px;',H,false,false,'','','','','',{hover:true});
    await hoverAndRecapture('18px');
    assert.equal(await field('Padding, all sides').inputValue(),'16');
    await field('Padding, all sides').click();await p.keyboard.press('ArrowUp');
    await settleWrite('.destination-card { padding: 17px; }');
    await p.mouse.move(2,2);
    await assertPoll(()=>rendered('padding-'),['17px','17px','17px','17px'],'not hovered, the card renders the step');
    cases.push('hovered at the selection, a step steps from the value at rest');
  }
  // 71. A rule that applies only while the card is NOT hovered decides at
  // rest: the capture reads it, and names it as written.
  await open('padding: 16px;','.destination-card:not(:hover) { padding: 12px; }\n',false,false,'','','','','',{hover:true});
  await hoverAndRecapture('16px');
  assert.deepEqual(await atRest('padding-top'),{value:'12px',rule:'.destination-card:not(:hover)'});
  assert.equal(await field('Padding, all sides').inputValue(),'12');
  cases.push('a rule that applies only while not hovered is read, and named as written');
  // 72. Focused by the selecting press (the card is focusable).
  {
    const focusable='document.addEventListener(\'DOMContentLoaded\',function(){document.querySelector(\'.destination-card\').tabIndex=0;});';
    await open('padding: 16px;','.destination-card:focus { padding: 18px; }\n',false,false,'','',focusable,'','',{hover:true});
    // The click focused the card; the inspector's own controls took the
    // focus back since, so it is focused again for the capture.
    assert.equal(await card().evaluate(n=>{n.focus();return n.matches(':focus');}),true,'the card is focused');
    assert.equal(await computed('padding-top'),'18px','the focus rule renders');
    await recapture();
    await assertPoll(()=>atRest('padding-top'),{value:'16px',rule:'.destination-card'},'focused');
    assert.deepEqual(await atRest('padding-top'),{value:'16px',rule:'.destination-card'});
    await field('Padding, all sides').click();await p.keyboard.press('ArrowUp');
    await settleWrite('.destination-card { padding: 17px; }');
    cases.push('focused by the selecting press, the capture reads the card at rest and a step writes from it');
  }
  // 73. Focus within, a fragment target and a held press, each holding at a
  // capture the editor makes again (the selection restored after a reload).
  for(const [what,extra,arrange] of [
    ['a focused descendant','.destination-card:focus-within { padding: 18px; }\n',async()=>card().evaluate(n=>{const k=n.querySelector('*');k.tabIndex=0;k.focus();return n.matches(':focus-within');})],
    ['the fragment','.destination-card:target { padding: 18px; }\n',async()=>card().evaluate(n=>{n.id='cs-target';location.hash='#cs-target';return n.matches(':target');})],
    ['a held press','.destination-card:active { padding: 18px; }\n',async()=>{const b=await card().boundingBox();await p.mouse.move(b.x+3,b.y+3);await p.mouse.down();return card().evaluate(n=>n.matches(':active'));}]]){
    await open('padding: 16px;',extra);
    assert.equal(await arrange(),true,what+' holds');
    assert.equal(await computed('padding-top'),'18px',what+': the state renders');
    await recapture();
    await assertPoll(()=>atRest('padding-top'),{value:'16px',rule:'.destination-card'},what);
    if(what==='a held press')await p.mouse.up();
    cases.push('the capture reads the card at rest while '+what+' holds');
  }
  // 74. A transition running at the selection keeps running (the selection
  // measurement compares the card's animations), and the field shows where
  // it ends; one that has ended shows the same.
  const startCssTransition=(prop,from,to)=>card().evaluate((n,[prop,from,to])=>{const rs=[...document.styleSheets].flatMap(s=>{try{return [...s.cssRules];}catch(e){return [];}}).filter(r=>r.selectorText==='.destination-card'&&!r.parentRule);
    const set=(v)=>rs.forEach(r=>r.style.setProperty(prop,v,r.style.getPropertyPriority(prop)));n.style.setProperty('transition','none','important');set(from);getComputedStyle(n).paddingTop;n.style.removeProperty('transition');if(!n.getAttribute('style'))n.removeAttribute('style');getComputedStyle(n).paddingTop;set(to);getComputedStyle(n).paddingTop;return n.getAnimations().length;},[prop,from,to]);
  for(const [what,start,prop,wait] of [
    ['running','padding-top: 1.50em; transition: padding-top 600s linear !important;','padding-top',0],
    ['ended','padding-top: 1.50em; transition: padding-top 1ms linear !important;','padding-top',300],
    ['running, set by the shorthand','padding: 1.50em; transition: padding 600s linear !important;','padding',0]]){
    await open(start);
    assert.ok(await startCssTransition(prop,'12px','1.5em')>0,what+': the transition starts');
    await p.waitForTimeout(wait);
    const running=await motion();
    // A point on the card itself, in page coordinates through the preview's
    // scale: this rule leaves the card's left padding at 0 and its top
    // padding near 12px, so a corner point may be on a child.
    const inFrame=await card().evaluate(n=>{const r=n.getBoundingClientRect();for(let y=r.top+1;y<r.bottom;y+=1)for(let x=r.left+2;x<r.right;x+=4)if(document.elementFromPoint(x,y)===n&&document.elementFromPoint(x,y+1)===n&&document.elementFromPoint(x,y-1)===n)return {x,y};return null;});
    assert.ok(inFrame,what+': a point on the card');
    const view=await p.evaluate(()=>{const f=document.querySelector('iframe[title="Editable component preview"]');const r=f.getBoundingClientRect();return {x:r.x,y:r.y,s:r.width/f.contentWindow.innerWidth};});
    await selectExactly(true,false,{page:true,x:view.x+inFrame.x*view.s,y:view.y+inFrame.y*view.s});
    assert.equal(await card().getAttribute('data-isonim-selected'),'true',what+': the card is selected');
    assert.deepEqual(await motion(),running,what+': the selection leaves the transition as it was');
    // Where it ends is what the card rule gives (1.50em is 21px): the field
    // shows that declaration as written, not a value on the way.
    assert.equal((await atRest('padding-top')).value,'21px',what+': the capture reads where the transition ends');
    assert.equal(await field('Padding top').inputValue(),'1.50em',what+': the field shows the declaration the transition ends at');
    if(wait===0)assert.notEqual(await computed('padding-top'),'21px',what+': still moving');
    cases.push('a transition '+what+' at the selection: kept, and the field shows where it ends');
  }
  // 75. The hover itself starts a transition: capturing the card while it
  // runs does not cancel it or make it jump (it goes on moving towards the
  // hover value from where it was). The hover rule it depends on stays in
  // force while it runs, so the padding is not read at rest: it is withheld,
  // with the reason, never shown as the value on the way or at its end
  // (reading it by cancelling and restarting the transition would read
  // 16px, and change what runs).
  // A normal (not `!important`) transition, more specific than the
  // example's `.long-tail-card { transition-duration: 0s }`: the capture's
  // zero-duration hold outranks it, so the card keeps its transition only
  // because it is already running one.
  await open('padding: 16px;','article.destination-card.long-tail-card { transition: padding 30s linear; }\n.destination-card:hover { padding: 18px; }\n',false,false,'','','','','',{hover:true,moving:true});
  await card().hover({force:true,position:{x:3,y:3}});
  await p.waitForTimeout(300);
  const inFlight=await motion();
  assert.equal(inFlight.length,4,'the hover transition runs: '+inFlight);
  const top=async()=>parseFloat(await computed('padding-top'));
  const v1=await top();
  await recapture();
  await assertPoll(()=>atRest('padding-top'),{value:'',rule:'.destination-card'},'captured during the hover transition: withheld, its rule at rest named');
  assert.ok(/^Not measured: /.test(await p.evaluate(()=>{const str=(v)=>typeof v==='string'?v:(v?String.fromCharCode(...v):'');const q=globalThis.__isonimEditorVm.inspector.selectedElement.value.properties.find(x=>str(x.name)==='padding-top');return q?str(q.unmeasured):'';})),'captured during the hover transition: says why');
  assert.deepEqual(await motion(),inFlight,'the capture leaves the hover transition running');
  const v2=await top();
  assert.ok(v2>=v1&&v2<18,'the transition goes on from where it was: '+v1+' then '+v2);
  await p.waitForTimeout(1000);
  const v3=await top();
  assert.ok(v3>v2&&v3<18,'and keeps moving towards the hover value: '+v2+' then '+v3);
  assert.equal(await field('Padding, all sides').inputValue(),'16');
  cases.push('a hover transition running at the capture is not cancelled, and the field shows the value at rest');
  // 76. A hover rule that starts an animation: holding the rule at rest
  // would end the animation, so the rule stays in force while it runs (the
  // animation goes on, the same object at its own time), and the padding
  // the rule sets is not read at rest: it is withheld, its rule at rest
  // named.
  await open('padding: 16px;','@keyframes cspulse { from { opacity: 1; } to { opacity: 0.5; } }\n.destination-card:hover { padding: 18px; animation: cspulse 60s linear infinite; }\n',false,false,'','','','','',{hover:true,moving:true});
  await card().hover({force:true,position:{x:3,y:3}});
  await p.waitForTimeout(1500);
  const clock=()=>card().evaluate(n=>{const a=n.getAnimations().find(x=>x.animationName==='cspulse');return a?a.currentTime:null;});
  const t1=await clock();
  assert.ok(t1>=1000,'the hover animation runs: '+t1);
  const pulse=await card().evaluate(n=>{window.__c2pulse=n.getAnimations().find(x=>x.animationName==='cspulse');return !!window.__c2pulse;});
  await recapture();
  await assertPoll(()=>atRest('padding-top'),{value:'',rule:'.destination-card'},'the padding a running animation\'s rule sets is withheld');
  assert.ok(pulse&&await card().evaluate(n=>n.getAnimations().includes(window.__c2pulse)&&window.__c2pulse.playState==='running'),'the hover animation is the same object, running');
  const t2=await clock();
  assert.ok(t2>=t1,'the animation keeps its time across the capture: '+t1+' then '+t2);
  cases.push('a hover animation keeps its time across the capture');

  // 77-83 (review of round 1). The capture leaves the preview as it was:
  // it does not scroll it, a page exception inside the capture leaves every
  // rule as written, a rule it could not put back is reported, and the
  // value at rest also holds where the state or the transition is not the
  // card's own.
  const sheetText=()=>card().evaluate(()=>{const out=[];const visit=(rs)=>{for(const r of rs){out.push(r.cssText);}};
    for(const sh of [...document.styleSheets,...document.adoptedStyleSheets]){try{visit(sh.cssRules);}catch(e){out.push('unreadable');}}
    return {rules:out,adopted:document.adoptedStyleSheets.length};});
  // 77. A hover rule that makes the page taller, the preview scrolled while
  // the pointer is on the card: laying the page out at rest would clamp the
  // offset; the capture puts it back, and nothing moves (no layout shift).
  for(const smooth of [false,true]){
    await open('padding: 16px;',(smooth?'html { scroll-behavior: smooth; }\n':'')+'.destination-card:hover { margin-bottom: 2000px; }\n');
    await card().hover({force:true,position:{x:3,y:5}});
    await assertPoll(()=>computed('margin-bottom'),'2000px','hovered, the page is taller');
    await card().evaluate(()=>{document.scrollingElement.scrollTo({top:40,behavior:'instant'});});
    // The layout shifts are counted from after the test's own scroll has
    // been painted (Chromium reports a script's scroll as one).
    await p.waitForTimeout(400);
    const at=await card().evaluate(n=>{window.__csShift=0;
      new PerformanceObserver(l=>{for(const e of l.getEntries())window.__csShift+=e.value;}).observe({type:'layout-shift'});
      return {st:document.scrollingElement.scrollTop,top:n.getBoundingClientRect().top,hover:n.matches(':hover')};});
    assert.deepEqual([at.st,at.hover],[40,true],'scrolled 40px with the pointer on the card');
    await recapture();
    await assertPoll(()=>atRest('margin-bottom').then(x=>x.value),'0px','the capture reads the margin at rest');
    await p.waitForTimeout(400);
    const after=await card().evaluate(n=>({st:document.scrollingElement.scrollTop,top:n.getBoundingClientRect().top,shift:window.__csShift}));
    assert.deepEqual(after,{st:40,top:at.top,shift:0},(smooth?'smooth scrolling: ':'')+'the capture scrolls nothing and shifts nothing');
    cases.push('a capture whose rest layout is shorter leaves the preview scrolled where it was'+(smooth?', under smooth scrolling':''));
  }
  // 78. Page code that throws inside the capture (a wrapped getComputedStyle
  // that fails while the capture holds the page): the capture fails, and
  // every rule -- the hover rules, one under @media -- reads as written, no
  // sheet of the capture's is left adopted, the hover still renders, and the
  // next capture works.
  {
    await open('padding: 16px;','.destination-card:hover { padding-top: 18px; }\n@media (min-width: 1px) { .destination-card:hover { padding-left: 18px; } }\n',false,false,'','','','','',{hover:true});
    const before=await sheetText();
    await card().evaluate(()=>{const base=document.adoptedStyleSheets.length;const g=window.getComputedStyle;
      window.getComputedStyle=function(e,p){if(document.adoptedStyleSheets.length>base&&!window.__csOff)throw new Error('page getComputedStyle fails');return g.call(window,e,p);};});
    await card().hover({force:true,position:{x:3,y:3}});
    const thrown=await recapture().then(()=>'',e=>String(e));
    assert.match(thrown,/page getComputedStyle fails/,'the page\'s exception reaches the capture');
    await card().evaluate(()=>{window.__csOff=true;});
    assert.deepEqual(await sheetText(),before,'every rule reads as written and no sheet is left adopted');
    assert.equal(await computed('padding-top'),'18px','the hover rule still renders');
    await recapture();
    await assertPoll(()=>atRest('padding-top'),{value:'16px',rule:'.destination-card'},'the next capture works');
    cases.push('an exception inside the capture leaves every rule as written and the next capture works');
  }
  // 79. A held rule the capture cannot put back (page code that refuses the
  // selector being set back) is reported, not passed over: nothing is
  // selected, the fault is recorded in window.__isonimCaptureFault, and the
  // editor's status bar names the rule and offers to reload the preview.
  {
    await open('padding: 16px;','.destination-card:hover { padding-top: 18px; }\n',false,false,'','','','','',{hover:true});
    await card().evaluate(()=>{const r=[...document.styleSheets].flatMap(s=>{try{return [...s.cssRules];}catch(e){return [];}}).find(x=>x.selectorText==='.destination-card:hover');
      const d=Object.getOwnPropertyDescriptor(CSSStyleRule.prototype,'selectorText');window.__csRule=r;
      Object.defineProperty(r,'selectorText',{configurable:true,get(){return d.get.call(this);},set(v){if(v==='.destination-card:hover'&&window.__csRefuse)return;d.set.call(this,v);}});window.__csRefuse=true;});
    await card().hover({force:true,position:{x:3,y:3}});
    const thrown=await recapture().then(()=>'',e=>String(e));
    assert.equal(thrown,'','the refused capture is reported, not thrown at the editor');
    assert.deepEqual(await card().evaluate(()=>window.__isonimCaptureFault&&window.__isonimCaptureFault.faults),['.destination-card:hover']);
    assert.equal(await card().evaluate(()=>document.adoptedStyleSheets.length),0,'the rest of the hold is still put back');
    const notice=p.locator('[data-preview-capture-fault]');
    await notice.waitFor();
    assert.match(await notice.locator('[data-preview-capture-fault-message]').textContent(),/the rule \.destination-card:hover is left changed/,'the status bar names the rule');
    assert.equal(await notice.getAttribute('role'),'alert');
    assert.ok(await p.getByRole('button',{name:'Reload preview'}).isVisible(),'the status bar offers to reload the preview');
    await card().evaluate(()=>{window.__csRefuse=false;window.__csRule.selectorText='.destination-card:hover';delete window.__csRule.selectorText;delete window.__isonimCaptureFault;});
    cases.push('a rule the capture cannot put back is reported by name');
  }
  // 80. A state rule that matches only an ancestor (the body hovered, a
  // custom property the card reads): held at rest too.
  await open('padding: var(--wl-space-card);','body:hover { --wl-space-card: 30px; }\n',false,false,'','','','','',{hover:true});
  await hoverAndRecapture('30px');
  assert.deepEqual(await atRest('padding-top'),{value:'16px',rule:'.destination-card'},'an ancestor\'s state is not the card\'s');
  cases.push('a state rule matching only an ancestor is held at rest');
  // 81. A page's own `!important` transition on a card that is not moving:
  // the capture's hold outranks it, so holding the focus rule at rest starts
  // no transition on it.
  {
    const focusable='document.addEventListener(\'DOMContentLoaded\',function(){document.querySelector(\'.destination-card\').tabIndex=0;});';
    // A second rule declares the side, so the capture probes which decides
    // it: a transition the hold let start would hold the side at its start
    // value and the probe would measure nothing.
    await open('padding: 16px; transition: padding 300ms linear !important;','.destination-card.cs-x { padding-top: 16px; }\n.destination-card:focus { padding: 18px; }\n',false,false,'','',focusable,'','cs-x',{hover:true,moving:true});
    await card().evaluate(n=>n.focus());
    await assertPoll(async()=>[await computed('padding-top'),(await motion()).length],['18px',0],'focused, the transition to the focus value has ended');
    await card().evaluate(n=>{window.__csEvents=[];for(const e of ['transitionrun','transitioncancel'])document.addEventListener(e,ev=>window.__csEvents.push(e),true);});
    await recapture();
    await assertPoll(()=>atRest('padding-top'),{value:'16px',rule:'.destination-card.cs-x'},'focused: the capture measures the rule that decides at rest');
    assert.deepEqual([await motion(),await card().evaluate(()=>window.__csEvents),await computed('padding-top')],[[],[],'18px'],'no transition started or cancelled');
    cases.push('the capture\'s transition hold outranks a page\'s !important transition');
  }
  // 82. A transition of a registered custom property the card's padding
  // reads: the capture reads where it ends, and it keeps running.
  await open('padding: var(--cs-pad);','.destination-card { --cs-pad: 10px; transition: --cs-pad 60s linear; }\n.destination-card.cs-big { --cs-pad: 40px; }\n',false,false,'@property --cs-pad { syntax: \'<length>\'; inherits: false; initial-value: 0px; }\n');
  await card().evaluate(n=>{getComputedStyle(n).paddingTop;n.classList.add('cs-big');getComputedStyle(n).paddingTop;});
  await p.waitForTimeout(500);
  const pad=await motion();
  assert.deepEqual(pad,['CSSTransition:--cs-pad:running'],'the custom property moves');
  await recapture();
  await assertPoll(()=>atRest('padding-top').then(x=>x.value),'40px','the capture reads where the custom property ends');
  assert.deepEqual(await motion(),pad,'and it keeps running');
  assert.notEqual(await computed('padding-top'),'40px','still on the way');
  cases.push('a transition of a registered custom property the card reads: the capture reads where it ends');
  // 83. An ancestor's font-size transition the card's `em` padding reads.
  await open('padding: 1em;');
  await card().evaluate(n=>{const q=n.parentElement;q.style.transition='font-size 60s linear';q.style.fontSize='10px';getComputedStyle(q).fontSize;q.style.fontSize='40px';getComputedStyle(n).fontSize;});
  await p.waitForTimeout(500);
  await recapture();
  await assertPoll(()=>atRest('padding-top').then(x=>x.value),'40px','the capture reads the padding where the ancestor\'s font-size ends');
  assert.equal(await card().evaluate(n=>n.parentElement.getAnimations().map(a=>a.playState).join()),'running','the ancestor keeps moving');
  cases.push('an ancestor\'s font-size transition: the capture reads the em padding where it ends');

  // 84-85 (review of round 2). A scroll container inside an open shadow root
  // keeps its offset too; and page code that makes scrollTo fail does not
  // leave an offset changed: the capture assigns it instead, and reports an
  // offset it cannot put back.
  // 84. The card slotted into a shadow root's scroller, scrolled; a
  // focus-within rule makes the card taller, so at rest the scroller would
  // clamp. Once with the scroller in a shadow root of the document, once with
  // it in a shadow root inside another shadow root (the card slotted through
  // both).
  // Each once more with the shadow roots attached `closed` (resolver3 review
  // round 1): the capture reaches a closed root through the preview's hook.
  for(const [nested,mode] of [[false,'open'],[true,'open'],[false,'closed'],[true,'closed']]){
    await open('padding: 16px;','.destination-card:focus-within { padding-bottom: 600px; }\n');
    const offset=nested?450:400;
    const before=await card().evaluate((n,[nested,offset,mode])=>{const h=document.createElement('div');n.parentElement.insertBefore(h,n);const sr=h.attachShadow({mode});
      let sc;
      if(nested){sr.innerHTML='<style>.a{max-height:200px;overflow:auto}</style><div class=a><div class=h2><slot></slot></div></div>';
        const inner=sr.querySelector('.h2').attachShadow({mode});inner.innerHTML='<style>.b{max-height:80px;overflow:auto}</style><div class=b><slot></slot></div>';sc=inner.querySelector('.b');}
      else{sr.innerHTML='<style>.s{max-height:80px;overflow:auto}</style><div class=s><slot></slot></div>';sc=sr.querySelector('.s');}
      h.appendChild(n);
      const i=document.createElement('input');n.appendChild(i);i.focus({preventScroll:true});getComputedStyle(n).height;sc.scrollTop=offset;window.__csScroller=sc;
      return {st:sc.scrollTop,fw:n.matches(':focus-within')};},[nested,offset,mode]);
    assert.deepEqual(before,{st:offset,fw:true},mode+': '+(nested?'nested: ':'')+'the shadow-root scroller is scrolled and the card has focus within');
    await p.waitForTimeout(400);
    await card().evaluate(()=>{window.__csShift=0;new PerformanceObserver(l=>{for(const e of l.getEntries())window.__csShift+=e.value;}).observe({type:'layout-shift'});});
    await recapture();
    await assertPoll(()=>atRest('padding-bottom').then(x=>x.value),'16px','the capture reads the card at rest');
    await p.waitForTimeout(400);
    assert.deepEqual(await card().evaluate(()=>({st:window.__csScroller.scrollTop,shift:window.__csShift})),{st:offset,shift:0},mode+': '+(nested?'nested: ':'')+'the shadow-root scroller keeps its offset');
    cases.push('a scroll container inside an '+mode+' shadow root'+(nested?' inside another shadow root':'')+' keeps its offset across the capture');
  }
  // 85. Page code makes Element.prototype.scrollTo throw while the capture
  // runs (a focus-within rule makes the page taller): the offset is assigned instead and nothing is reported; and with
  // the document's scrollTop refusing assignment too, the capture reports
  // the offset it could not put back.
  for(const refuse of [false,true]){
    // The state is a focused descendant, not the pointer: the test's own
    // scroll would move the card under a pointer.
    await open('padding: 16px;','.destination-card:focus-within { margin-bottom: 2000px; }\n');
    await card().evaluate(n=>{const i=document.createElement('input');n.appendChild(i);i.focus({preventScroll:true});});
    await assertPoll(()=>computed('margin-bottom'),'2000px','focus within, the page is taller');
    await card().evaluate(()=>{document.scrollingElement.scrollTo({top:40,behavior:'instant'});});
    await p.waitForTimeout(300);
    await card().evaluate((n,refuse)=>{const o=Element.prototype;window.__csScrollTo=o.scrollTo;o.scrollTo=function(){throw new Error('page scrollTo fails');};
      if(refuse){const root=document.scrollingElement;const d=Object.getOwnPropertyDescriptor(Element.prototype,'scrollTop');
        Object.defineProperty(root,'scrollTop',{configurable:true,get(){return d.get.call(this);},set(v){}});}},refuse);
    await p.evaluate(()=>{window.__captureSelected=0;window.addEventListener('isonim-preview-element-selected',()=>window.__captureSelected++);});
    const thrown=await recapture().then(()=>'',e=>String(e));
    const after=await card().evaluate(()=>{const r={st:document.scrollingElement.scrollTop,fault:window.__isonimCaptureFault?window.__isonimCaptureFault.faults:null,adopted:document.adoptedStyleSheets.length};
      Element.prototype.scrollTo=window.__csScrollTo;delete document.scrollingElement.scrollTop;delete window.__isonimCaptureFault;return r;});
    if(!refuse){
      assert.equal(thrown,'','the capture completes');
      assert.deepEqual(after,{st:40,fault:null,adopted:0},'the offset is assigned back when scrollTo fails');
      assert.equal(await computed('margin-bottom'),'2000px','the focus is still within the card');
      await assertPoll(()=>atRest('margin-bottom').then(x=>x.value),'0px','the capture reads the card at rest');
      cases.push('page code that makes scrollTo fail does not leave the preview scrolled');
    }else{
      // An offset alone changes no value the capture read: it is reported
      // and the card is still selected with its values at rest.
      assert.equal(thrown,'','the capture completes');
      assert.deepEqual(after.fault,['the scroll position of the page']);
      assert.equal(await p.evaluate(()=>window.__captureSelected),1,'the capture reports the selection');
      assert.equal(after.adopted,0,'the rest of the hold is still put back');
      await assertPoll(()=>atRest('margin-bottom').then(x=>x.value),'0px','the card is still selected, read at rest');
      const notice=p.locator('[data-preview-capture-fault]');
      await notice.waitFor();
      assert.match(await notice.locator('[data-preview-capture-fault-message]').textContent(),/could not scroll the page back to where it was/,'the status bar names the offset');
      assert.equal(await p.getByRole('button',{name:'Reload preview'}).isVisible(),false,'an offset alone offers no reload');
      cases.push('an offset the capture cannot put back is reported and the card is still selected');
    }
  }

  // 86-93. Which declaration decides a property at rest, longhand by
  // longhand (editor spec "Visual box model": a side another rule decides "is
  // not changed by the edit"; "Saving": a scope the project cannot write for
  // the property is shown disabled, with the reason; CSS Logical Properties 1
  // §4, CSS Cascade 4 §3.2 and §6.1). A flow-relative property mapped by the
  // card's writing mode and direction, `all`, and an animation that holds at
  // rest are declarations that decide; the class scope is shown disabled naming
  // the one that decides, and a step at the row's scope writes nothing; where
  // the card rule decides, or an edit made in it would, the step is written and
  // renders.
  const cascadeOf=(name)=>p.evaluate((name)=>{const str=(v)=>typeof v==='string'?v:(Array.isArray(v)?new TextDecoder().decode(new Uint8Array(v)):String(v));const list=(v)=>Array.from(v||[]).map(str);
    const q=Array.from(window.__isonimEditorVm.inspector.selectedElement.value.properties).find(x=>str(x.name)===name);
    return q?{decider:str(q.cascadeDecider),deciders:list(q.cascadeDeciders),homes:list(q.cascadeHomes),via:str(q.cascadeVia),undecided:str(q.cascadeUndecided),stated:!!q.cascadeStated}:null;},name);
  const classChip=(prop)=>p.locator('[data-property-row-css-property="'+prop+'"] [data-source-scope-kind="sskSharedClass"]').first();
  const BOX={'padding-top':'Padding top','padding-right':'Padding right','padding-bottom':'Padding bottom','padding-left':'Padding left','padding':'Padding, all sides'};
  // ``c``: what, the card rule (start), extra CSS, the card's extra class,
  // a script run after the styles, the property, and what is expected:
  // `decider` (and `via`) or `undecided` (a reason it contains), and whether
  // the class scope (``chip``: another scope kind) is refused with a reason
  // naming ``named`` (and saying ``says``, by default that the edit would
  // not change what renders, and not ``notSays``).
  async function decides(c){
    console.log('case:',c.what);
    await open(c.start,c.extra||'',false,false,'','',c.script||'','',c.cls||'',{hover:!!c.moving,moving:!!c.moving,onCard:true,silentDeclares:!!c.silentDeclares});
    const what=c.what;
    // The card itself, captured the way the editor captures it again after
    // a reload (a rule under test can leave a child under every point).
    // A script animation the page starts is captured once the browser
    // reports it on the card (a capture before that sees none).
    if(c.animated)await assertPoll(()=>card().evaluate(n=>n.getAnimations().length>0),true,what+': the animation is running');
    await recapture();
    await assertPoll(()=>frame().locator('[data-isonim-selected="true"]').first().getAttribute('data-testid'),'component-edit-preview',what+': the card is selected');
    let answer=null;
    for(const deadline=Date.now()+20000;Date.now()<deadline;await p.waitForTimeout(200)){answer=await cascadeOf(c.prop);if(answer&&answer.stated)break;}
    assert.ok(answer&&answer.stated,what+': the resolver answered: '+JSON.stringify(answer)+' '+JSON.stringify(await p.evaluate(()=>{const str=(v)=>typeof v==='string'?v:(Array.isArray(v)?new TextDecoder().decode(new Uint8Array(v)):String(v));return Array.from(window.__isonimEditorVm.inspector.selectedElement.value.properties).map(x=>str(x.name)).filter(n=>/padding/.test(n));})));
    if(c.undecided){assert.match(answer.undecided,c.undecided,what+': the resolver says why it cannot tell');assert.equal(answer.decider,'',what);}
    else{assert.equal(answer.decider,c.decider,what+': the deciding declaration');assert.equal(answer.via,c.via||'',what+': decided through');assert.equal(answer.undecided,'',what);}
    const chip=c.chip?p.locator('[data-property-row-css-property="'+c.prop+'"] [data-source-scope-kind="'+c.chip+'"]').first():classChip(c.prop);
    assert.equal(await chip.getAttribute('data-source-scope-editable'),c.refused?'false':'true',what+': the '+(c.chip||'class')+' scope');
    if(c.refused){
      const reason=await chip.getAttribute('data-source-scope-reason');
      assert.ok(reason.includes(c.named),what+': the reason names '+c.named+': '+reason);
      assert.ok(reason.includes(c.says||'would not change what this element renders'),what+': '+reason);
      if(c.notSays)assert.ok(!reason.includes(c.notSays),what+': the reason does not say '+c.notSays+': '+reason);
    }
    // The field shows what renders (no other declaration's text).
    if(c.fieldIs!==undefined)assert.equal(await field(BOX[c.prop]).inputValue(),c.fieldIs,what+': the field');
    if(c.nostep){cases.push('the resolver answers where '+what);return;}
    const before=await source();
    const shown=await computed(c.prop);
    const f=field(BOX[c.prop]);await f.click();await p.keyboard.press('ArrowUp');
    if(c.refused){
      await p.waitForTimeout(1500);
      assert.equal(await pending(),0,what+': nothing staged');
      assert.equal(await source(),before,what+': a step writes nothing');
      cases.push('refused at the class scope where '+what);
    }else{
      await assertPoll(async()=>[await pending(),(await source())!==before],[0,true],what+': the step is written');
      await p.waitForTimeout(1500);
      await p.mouse.move(2,2);
      if(!c.moving&&!c.elsewhere)await assertPoll(async()=>(await computed(c.prop))!==shown,true,what+': the written step renders');
      if(c.elsewhere)assert.equal(await computed(c.prop),shown,what+': the conditional rule still renders here');
      cases.push('written and rendered where '+what);
    }
  }
  // 86. The flow-relative sides, corners and sizes map as Chromium renders
  // them, for every writing mode and direction the resolver maps; a vertical
  // `upright` `rtl` element (CSS Writing Modes 4 §5.1 makes the used
  // direction `ltr`; Chromium does not) is not mapped.
  await open('padding: 16px;');
  {
    const mismatches=await card().evaluate(()=>{const out=[];const map=window.__isonimPhysicalLonghand;
      const logical=['padding-block-start','padding-block-end','padding-inline-start','padding-inline-end','margin-block-start','margin-inline-end','inset-block-start','inset-block-end','inset-inline-start','inset-inline-end','border-block-start-width','border-inline-end-width','border-start-start-radius','border-start-end-radius','border-end-start-radius','border-end-end-radius','inline-size','block-size','max-block-size'];
      for(const wm of ['horizontal-tb','vertical-rl','vertical-lr','sideways-rl','sideways-lr'])for(const dir of ['ltr','rtl'])for(const to of ['mixed','sideways']){
        const d=document.createElement('div');d.style.cssText='position:absolute;writing-mode:'+wm+';direction:'+dir+';text-orientation:'+to+';border-style:solid';document.body.appendChild(d);
        for(const name of logical){const physical=map(name,d);d.style.setProperty(name,'7px');const cs=getComputedStyle(d);
          const set=['padding-top','padding-right','padding-bottom','padding-left','margin-top','margin-right','margin-bottom','margin-left','top','right','bottom','left','border-top-width','border-right-width','border-bottom-width','border-left-width','border-top-left-radius','border-top-right-radius','border-bottom-right-radius','border-bottom-left-radius','width','height','min-width','min-height','max-width','max-height'].filter(x=>cs.getPropertyValue(x).split(' ')[0]==='7px');
          if(set.length!==1||set[0]!==physical)out.push(wm+'/'+dir+'/'+to+' '+name+': mapped '+physical+', renders '+set.join(','));d.style.removeProperty(name);}
        d.remove();}
      const u=document.createElement('div');u.style.cssText='writing-mode:vertical-rl;direction:rtl;text-orientation:upright';document.body.appendChild(u);
      if(map('padding-inline-start',u)!==null)out.push('upright rtl is mapped');u.remove();
      if(map('padding-top',document.body)!=='padding-top')out.push('a physical longhand is itself');
      return out;});
    assert.deepEqual(mismatches,[]);
    cases.push('flow-relative sides, offsets, borders, corners and sizes map as Chromium renders them in every writing mode and direction');
  }
  const R='padding: 18px; padding-top: 1.50em;';
  const X='.destination-card.rvx ';
  // 87. A flow-relative property in a more specific rule, across writing
  // modes and directions.
  for(const c of [
    {what:'padding-block in a more specific rule sets padding-top',start:R,extra:X+'{ padding-block: 3px; }\n',cls:'rvx',prop:'padding-top',decider:'.destination-card.rvx',via:'padding-block-start',refused:true,named:'`.destination-card.rvx`'},
    {what:'padding-block in a more specific rule leaves padding-left',start:R,extra:X+'{ padding-block: 3px; }\n',cls:'rvx',prop:'padding-left',decider:'.destination-card'},
    {what:'padding-inline-start sets padding-right under direction: rtl set by that rule',start:'padding: 18px; padding-right: 1.50em;',extra:X+'{ padding-inline-start: 3px; direction: rtl; }\n',cls:'rvx',prop:'padding-right',decider:'.destination-card.rvx',via:'padding-inline-start',refused:true,named:'`.destination-card.rvx`'},
    {what:'padding-inline-start leaves padding-left under direction: rtl',start:'padding: 18px; padding-left: 1.50em; direction: rtl;',extra:X+'{ padding-inline-start: 3px; }\n',cls:'rvx',prop:'padding-left',decider:'.destination-card'},
    {what:'padding-block-start sets padding-right in vertical-rl',start:'padding: 18px; padding-right: 1.50em; writing-mode: vertical-rl;',extra:X+'{ padding-block-start: 3px; }\n',cls:'rvx',prop:'padding-right',decider:'.destination-card.rvx',via:'padding-block-start',refused:true,named:'`.destination-card.rvx`'},
    {what:'padding-inline-start sets padding-bottom in vertical-lr rtl',start:'padding: 18px; padding-bottom: 1.50em; writing-mode: vertical-lr; direction: rtl;',extra:X+'{ padding-inline-start: 3px; }\n',cls:'rvx',prop:'padding-bottom',decider:'.destination-card.rvx',via:'padding-inline-start',refused:true,named:'`.destination-card.rvx`'},
    {what:'padding-inline-start sets padding-bottom in sideways-lr',start:'padding: 18px; padding-bottom: 1.50em; writing-mode: sideways-lr;',extra:X+'{ padding-inline-start: 3px; }\n',cls:'rvx',prop:'padding-bottom',decider:'.destination-card.rvx',via:'padding-inline-start',refused:true,named:'`.destination-card.rvx`'},
    {what:'a flow-relative property under a writing mode the editor does not map',start:'padding: 18px; padding-top: 1.50em; writing-mode: vertical-rl; direction: rtl; text-orientation: upright;',extra:X+'{ padding-inline-start: 3px; }\n',cls:'rvx',prop:'padding-top',undecided:/does not map flow-relative properties/,refused:true,named:'cannot tell'},
    {what:'padding-block in a less specific rule',start:R,extra:'article { padding-block: 3px; }\n',prop:'padding-top',decider:'.destination-card'},
    {what:'the card rule\'s own padding-block comes after its padding-top',start:'padding: 18px; padding-top: 1.50em; padding-block: 3px;',prop:'padding-top',decider:'.destination-card',via:'padding-block-start',refused:true,named:'through its later `padding-block-start`'},
    {what:'the card rule\'s own padding-block comes before its padding-top',start:'padding: 18px; padding-block: 3px; padding-top: 1.50em;',prop:'padding-top',decider:'.destination-card'},
    {what:'padding-block and padding-inline in a more specific rule set every side',start:R,extra:X+'{ padding-block: 9px; padding-inline: 8px; }\n',cls:'rvx',prop:'padding',decider:'.destination-card.rvx',via:'padding-block-start',refused:true,named:'`.destination-card.rvx`'},
    {what:'padding-block in a more specific rule leaves two sides of padding to the card rule',start:R,extra:X+'{ padding-block: 3px; }\n',cls:'rvx',prop:'padding',decider:'',nostep:true}])await decides(c);
  // 88. `all`, in its variants: it sets every longhand but direction,
  // unicode-bidi and custom properties, where it comes in the cascade.
  for(const c of [
    // The whole padding row: under `all: initial` the card is inline, and
    // the capture exposes its padding only through the shorthand.
    ...['initial','unset','revert','revert-layer'].map(v=>({what:'all: '+v+' in a more specific rule',start:R,extra:X+'{ all: '+v+'; }\n',cls:'rvx',prop:'padding',decider:'.destination-card.rvx',via:'all',refused:true,named:'`.destination-card.rvx`'})),
    {what:'all: unset in a less specific rule',start:R,extra:'article { all: unset; }\n',prop:'padding-top',decider:'.destination-card'},
    {what:'the card rule\'s own all comes after its padding',start:'padding: 18px; padding-top: 1.50em; all: initial;',prop:'padding-top',decider:'.destination-card',via:'all',refused:true,named:'through its later `all`'},
    {what:'the card rule\'s own all comes before its padding',start:'all: initial; padding: 18px; padding-top: 1.50em;',prop:'padding-top',decider:'.destination-card'},
    {what:'an !important all in a cascade layer',start:R,extra:'@layer rvl { '+X+'{ all: initial !important; } }\n',cls:'rvx',prop:'padding-top',decider:'@layer rvl .destination-card.rvx',via:'all',refused:true,named:'`@layer rvl .destination-card.rvx`'}])await decides(c);
  // 89. Animations, which override every normal declaration (and lose to an
  // `!important` one): one that holds at rest decides; one that ends, takes
  // the value under it or adds to it leaves the declaration rendering; a
  // transition reads at its end, the cascade's value.
  const K1='@keyframes rvgrow { to { padding-top: 3px; } }\n',KB='@keyframes rvb { from { padding-top: 3px; } to { padding-top: 30px; } }\n';
  const animate=(frames,timing)=>"document.addEventListener('DOMContentLoaded',function(){document.querySelector('.destination-card').animate("+frames+","+timing+");});";
  for(const c of [
    {what:'a forwards animation the card rule sets',start:R+' animation: rvgrow 1ms forwards;',extra:K1,prop:'padding-top',decider:'@animation rvgrow',refused:true,named:'The CSS animation `rvgrow`'},
    {what:'a forwards animation another rule sets',start:R,extra:K1+X+'{ animation: rvgrow 1ms forwards; }\n',cls:'rvx',prop:'padding-top',decider:'@animation rvgrow',refused:true,named:'The CSS animation `rvgrow`'},
    {what:'a forwards animation of a flow-relative property',start:R+' animation: rvl 1ms forwards;',extra:'@keyframes rvl { to { padding-block-start: 3px; } }\n',prop:'padding-top',decider:'@animation rvl',refused:true,named:'The CSS animation `rvl`'},
    {what:'a looping animation with both ends',start:R+' animation: rvb 2s linear infinite alternate;',extra:KB,prop:'padding-top',decider:'@animation rvb',refused:true,named:'The CSS animation `rvb`',moving:true},
    {what:'a paused animation with both ends',start:R+' animation: rvb 1s linear paused;',extra:KB,prop:'padding-top',decider:'@animation rvb',refused:true,named:'The CSS animation `rvb`'},
    {what:'an alternating animation that ends on its only keyframe',start:R+' animation: rvf 1ms linear 2 alternate forwards;',extra:'@keyframes rvf { from { padding-top: 3px; } }\n',prop:'padding-top',decider:'@animation rvf',refused:true,named:'The CSS animation `rvf`'},
    {what:'a script animation that fills forwards',start:R,script:animate("[{paddingTop:'3px'},{paddingTop:'3px'}]","{duration:1,fill:'forwards'}"),prop:'padding-top',decider:'@animation',animated:true,refused:true,named:'A script animation'},
    {what:'a looping animation with one keyframe, which takes the value under it',start:R+' animation: rvgrow 2s linear infinite;',extra:K1,prop:'padding-top',decider:'.destination-card',moving:true},
    {what:'an animation that ends with nothing filled',start:R+' animation: rvb 600s linear;',extra:KB,prop:'padding-top',decider:'.destination-card',moving:true},
    {what:'an animation added to the value under it',start:R+' animation: rvb 2s linear infinite; animation-composition: add;',extra:KB,prop:'padding-top',decider:'.destination-card',moving:true},
    {what:'a forwards animation under an !important declaration',start:'padding: 18px; padding-top: 1.50em !important; animation: rvgrow 1ms forwards;',extra:K1,prop:'padding-top',decider:'.destination-card'},
    {what:'an animation that ends on a keyframe without the side',start:R+' animation: rvf 1ms linear 1 forwards;',extra:'@keyframes rvf { from { padding-top: 3px; } }\n',prop:'padding-top',decider:'.destination-card'},
    {what:'a script animation with one keyframe',start:R,script:animate("[{paddingTop:'3px'}]","{duration:1e9}"),prop:'padding-top',decider:'.destination-card',moving:true},
    {what:'an animation of another side',start:R+' animation: rvl2 1ms forwards;',extra:'@keyframes rvl2 { to { padding-left: 3px; } }\n',prop:'padding-top',decider:'.destination-card'},
    // A scroll timeline the preview cannot scroll is inactive: the animation
    // is not in effect, and the declaration renders.
    {what:'a scroll-driven animation that is not in effect',start:R+' animation: rvb linear both; animation-timeline: scroll(root);',extra:KB,prop:'padding-top',decider:'.destination-card'},
    {what:'a running transition',start:'padding: 18px; padding-top: 1.50em; transition: padding-top 600s linear;',script:"document.addEventListener('DOMContentLoaded',function(){var n=document.querySelector('.destination-card');n.style.paddingTop='3px';getComputedStyle(n).paddingTop;n.style.removeProperty('padding-top');n.removeAttribute('style');getComputedStyle(n).paddingTop;});",prop:'padding-top',decider:'.destination-card',moving:true}])await decides(c);
  // 90. A rule that applies only while the card is not hovered decides at
  // rest (shorthand-order case 71's cascade): the class scope is disabled
  // naming it, and the commit is refused; a hover rule does not decide.
  for(const c of [
    {what:'a :not(:hover) rule decides padding',start:'padding: 16px;',extra:'.destination-card:not(:hover) { padding: 12px; }\n',prop:'padding',decider:'.destination-card:not(:hover)',refused:true,named:'`.destination-card:not(:hover)`',moving:true},
    {what:'a :not(:hover) rule\'s padding-block decides padding-top',start:R,extra:'.destination-card:not(:hover) { padding-block: 3px; }\n',prop:'padding-top',decider:'.destination-card:not(:hover)',via:'padding-block-start',refused:true,named:'`.destination-card:not(:hover)`',moving:true},
    {what:'a :hover rule\'s padding-block, at rest',start:R,extra:'.destination-card:hover { padding-block: 3px; }\n',prop:'padding-top',decider:'.destination-card',moving:true},
    {what:'a hovered ancestor\'s :not rule',start:R,extra:'body:not(:hover) .destination-card { padding-top: 3px; }\n',prop:'padding-top',decider:'body:not(:hover) .destination-card',refused:true,named:'`body:not(:hover) .destination-card`',moving:true}])await decides(c);
  {
    // The issue's own flow: the class chip, chosen, writes nothing.
    await open('padding: 16px;','.destination-card:not(:hover) { padding: 12px; }\n',false,false,'','','','','',{hover:true});
    await hoverAndRecapture('16px');
    const before=await source();
    assert.equal(await classChip('padding').getAttribute('data-source-scope-editable'),'false');
    await classChip('padding').evaluate(n=>n.click());
    await p.waitForTimeout(1500);
    assert.equal(await pending(),0);
    assert.equal(await source(),before,'the disabled class chip writes nothing into a rule that renders nothing at rest');
    cases.push('a :not(:hover) rule at rest: the class chip is disabled and choosing it writes nothing');
  }
  // 91. Importance, layers, conditions and selector forms with a
  // flow-relative property; the inline style.
  for(const c of [
    {what:'an !important padding-block in a more specific rule over an !important side',start:'padding: 18px; padding-top: 1.50em !important;',extra:X+'{ padding-block: 3px !important; }\n',cls:'rvx',prop:'padding-top',decider:'.destination-card.rvx',via:'padding-block-start',refused:true,named:'`.destination-card.rvx`'},
    {what:'an !important side over a normal padding-block',start:'padding: 18px; padding-top: 1.50em !important;',extra:X+'{ padding-block: 3px; }\n',cls:'rvx',prop:'padding-top',decider:'.destination-card'},
    {what:'padding-block in a cascade layer',start:R,extra:'@layer rvl { '+X+'{ padding-block: 3px; } }\n',cls:'rvx',prop:'padding-top',decider:'.destination-card'},
    {what:'an !important padding-block in a cascade layer',start:R,extra:'@layer rvl { '+X+'{ padding-block: 3px !important; } }\n',cls:'rvx',prop:'padding-top',decider:'@layer rvl .destination-card.rvx',via:'padding-block-start',refused:true,named:'`@layer rvl .destination-card.rvx`'},
    {what:'padding-block under an @media that holds, a condition the card rule does not share',start:R,extra:'@media (min-width: 1px) { '+X+'{ padding-block: 3px; } }\n',cls:'rvx',prop:'padding-top',decider:'@media (min-width: 1px) .destination-card.rvx',via:'padding-block-start',elsewhere:true},
    {what:'padding-block under an @media that does not hold',start:R,extra:'@media (max-width: 1px) { '+X+'{ padding-block: 3px; } }\n',cls:'rvx',prop:'padding-top',decider:'.destination-card'},
    {what:'padding-block in an :is() rule',start:R,extra:':is(.destination-card.rvx) { padding-block: 3px; }\n',cls:'rvx',prop:'padding-top',decider:':is(.destination-card.rvx)',via:'padding-block-start',refused:true,named:'`:is(.destination-card.rvx)`'},
    {what:'padding-block in a :where() rule',start:R,extra:':where(.destination-card) { padding-block: 3px; }\n',prop:'padding-top',decider:'.destination-card'},
    {what:'padding-block in a :not() rule',start:R,extra:'.destination-card:not(.zzz) { padding-block: 3px; }\n',prop:'padding-top',decider:'.destination-card:not(.zzz)',via:'padding-block-start',refused:true,named:'`.destination-card:not(.zzz)`'},
    {what:'padding-block in a :has() rule',start:R,extra:'.destination-card:has(*) { padding-block: 3px; }\n',prop:'padding-top',decider:'.destination-card:has(*)',via:'padding-block-start',refused:true,named:'`.destination-card:has(*)`'},
    {what:'the inline style\'s padding-block',start:R,script:"document.addEventListener('DOMContentLoaded',function(){document.querySelector('.destination-card').style.paddingBlock='3px';});",prop:'padding-top',decider:'style',via:'padding-block-start',refused:true,named:'inline style decides'},
    {what:'a pseudo-element\'s padding-block',start:R,extra:".destination-card::before { content: ''; padding-block: 3px; }\n",prop:'padding-top',decider:'.destination-card'},
    {what:'a pseudo-element\'s forwards animation',start:R,extra:".destination-card::before { content: ''; animation: rvgrow 1ms forwards; }\n"+K1,prop:'padding-top',decider:'.destination-card'}])await decides(c);
  // 92. The capture's own hold on the page's transitions (an adopted sheet
  // with no owner node) is the editor's, never a rule that decides.
  await open('padding: 16px;');
  {
    const answer=await cascadeOf('transition-duration');
    assert.ok(!answer||!/isonim-editor-still/.test(answer.decider+answer.deciders.join(' ')+answer.homes.join(' ')),'the hold is not a decider: '+JSON.stringify(answer));
    cases.push('the capture\'s hold on transitions decides nothing');
  }

  // 93. Review round 1 (decider): an !important inline style over an
  // !important rule; two @keyframes of one name (the last one is used);
  // a keyframe's own animation-composition, counted only where the
  // animation shows that keyframe at rest; and a rule deciding through a
  // later flow-relative declaration after `all`, whose `padding-top` reads
  // the `all` keyword, gives the field no text of its own.
  for(const c of [
    {what:'an !important inline side over an !important rule',start:R,extra:X+'{ padding-top: 5px !important; }\n',cls:'rvx',script:"document.addEventListener('DOMContentLoaded',function(){document.querySelector('.destination-card').style.setProperty('padding-top','3px','important');});",prop:'padding-top',decider:'style',refused:true,named:'inline style decides'},
    {what:'an !important inline padding-block over an !important side',start:'padding: 18px; padding-top: 1.50em !important;',script:"document.addEventListener('DOMContentLoaded',function(){document.querySelector('.destination-card').style.setProperty('padding-block','3px','important');});",prop:'padding-top',decider:'style',via:'padding-block-start',refused:true,named:'inline style decides'},
    {what:'two @keyframes of one name, the last without the side',start:R+' animation: rvd 1s paused;',extra:'@keyframes rvd { from { padding-top: 3px; } to { padding-top: 3px; } }\n@keyframes rvd { to { padding-left: 3px; } }\n',prop:'padding-top',decider:'.destination-card'},
    {what:'two @keyframes of one name, the last with the side',start:R+' animation: rvd 1s paused;',extra:'@keyframes rvd { to { padding-left: 3px; } }\n@keyframes rvd { from { padding-top: 3px; } to { padding-top: 3px; } }\n',prop:'padding-top',decider:'@animation rvd',refused:true,named:'The CSS animation `rvd`'},
    {what:'a forwards animation whose last keyframe adds to the value under it',start:R+' animation: rvc 1ms forwards;',extra:'@keyframes rvc { from { padding-top: 3px; } to { padding-top: 3px; animation-composition: add; } }\n',prop:'padding-top',decider:'.destination-card'},
    {what:'a forwards animation whose first keyframe, not shown at rest, adds',start:R+' animation: rve 1ms forwards;',extra:'@keyframes rve { from { padding-top: 3px; animation-composition: add; } to { padding-top: 3px; } }\n',prop:'padding-top',decider:'@animation rve',refused:true,named:'The CSS animation `rve`'},
    {what:'a script animation that fills forwards on a replacing keyframe after an adding one',start:R,script:animate("[{paddingTop:'3px',composite:'add'},{paddingTop:'3px'}]","{duration:1,fill:'forwards'}"),prop:'padding-top',decider:'@animation',animated:true,refused:true,named:'A script animation'},
    // Paused: only the keyframes around where it is held count, not every
    // keyframe it has (review round 2, its case Q5 and fault n2).
    {what:'a paused animation held on its only keyframe, whose ends take the value under it',start:R+' animation: rvh 1s linear -0.5s paused;',extra:'@keyframes rvh { 50% { padding-top: 3px; } }\n',prop:'padding-top',decider:'@animation rvh',refused:true,named:'The CSS animation `rvh`'},
    {what:'a paused animation held on a replacing keyframe between adding ones',start:R+' animation: rvi 1s linear -0.5s paused;',extra:'@keyframes rvi { from { padding-top: 3px; animation-composition: add; } 50% { padding-top: 3px; } to { padding-top: 3px; animation-composition: add; } }\n',prop:'padding-top',decider:'@animation rvi',refused:true,named:'The CSS animation `rvi`'},
    {what:'a rule that decides through padding-block-start after all: initial',start:'padding: 18px; padding-top: 1.50em !important;',extra:X+'{ all: initial; padding-block-start: 2px !important; }\n',cls:'rvx',prop:'padding-top',decider:'.destination-card.rvx',via:'padding-block-start',refused:true,named:'`.destination-card.rvx`',fieldIs:'2'}])await decides(c);

  // 94. Rules are told apart by where they are, not by name (editor spec
  // "Visual box model": a side another rule decides is not changed by the edit;
  // CSS Cascade 5 §6.1 (context) and §7.3.3 (revert-layer); CSS Scoping 1 §3).
  // A rule named like the card rule in another style sheet, or in a sheet
  // imported into a layer, is named with its place; where an edit of one
  // rule of the writer's name would render and of another would not, which
  // one the writer writes cannot be told, and the class scope is refused
  // saying so. A shadow tree's `:host` or `::slotted()` rule is ranked in
  // its own context (an `!important` one decides over the page's, a normal
  // one loses to it), and one whose reach cannot be told is not guessed.
  // `revert-layer` is resolved to the earlier layer's declaration it rolls
  // back to.
  const laterSheet=(css)=>"(function(){var s=document.createElement('style');s.textContent="+JSON.stringify(css)+";document.head.appendChild(s);})();";
  const earlierSheet=(css)=>"(function(){var s=document.createElement('style');s.textContent="+JSON.stringify(css)+";document.head.insertBefore(s,document.head.firstChild);})();";
  const shadowOf=(css,parent)=>"document.addEventListener('DOMContentLoaded',function(){var n=document.querySelector('.destination-card');"+(parent?'n=n.parentNode;':'')+"var r=n.attachShadow({mode:'open'});r.innerHTML="+JSON.stringify('<style>'+css+'</style><slot></slot>')+";});";
  const cannotTell='cannot tell which one the edit writes';
  for(const c of [
    {what:'a later style sheet\'s rule named like the card rule decides through padding-block',start:R,script:laterSheet('.destination-card { padding-block: 3px; }'),prop:'padding-top',decider:'.destination-card @in rule 1 of style sheet 2',via:'padding-block-start',refused:true,named:'`.destination-card` (rule 1 of style sheet 2)',says:cannotTell},
    {what:'a later style sheet\'s rule named like the card rule decides padding-top',start:R,script:laterSheet('.destination-card { padding-top: 3px; }'),prop:'padding-top',decider:'.destination-card @in rule 1 of style sheet 2',refused:true,named:'`.destination-card` (rule 1 of style sheet 2)',says:cannotTell},
    // The card rule decides, and an edit of it would render, but an edit of
    // the earlier sheet's rule of the same name would not: which one the
    // writer means is not known to the preview.
    {what:'an earlier style sheet\'s rule named like the card rule',start:R,script:earlierSheet('.destination-card { padding-block: 3px; }'),prop:'padding-top',decider:'.destination-card @in rule 2 of style sheet 2',refused:true,named:'`.destination-card` (rule 2 of style sheet 2)',says:cannotTell},
    {what:'an !important rule named like the card rule in a sheet imported into a layer',start:'padding: 18px; padding-top: 1.50em !important;',script:laterSheet('@import url("data:text/css,.destination-card{padding-block:3px !important}") layer(rvimp);'),prop:'padding-top',decider:'.destination-card @in rule 1 of the style sheet imported into layer `rvimp` by rule 1 of style sheet 2',via:'padding-block-start',refused:true,named:'A rule named `.destination-card` (rule 1 of the style sheet imported into layer `rvimp`',notSays:'ahead of'},
    // A rule of the card rule's name that declares no padding is not taken
    // for the card rule (review F2/F3): the card rule decides and is a home.
    {what:'an earlier style sheet\'s rule named like the card rule that sets only color',start:R,script:earlierSheet('.destination-card { color: rgb(1, 2, 3); }'),prop:'padding-top',decider:'.destination-card'},
    {what:'the card rule decides through its own later padding-block, with an earlier color-only rule of its name',start:'padding: 18px; padding-top: 1.50em; padding-block: 3px;',script:earlierSheet('.destination-card { color: rgb(1, 2, 3); }'),prop:'padding-top',decider:'.destination-card',via:'padding-block-start',refused:true,named:'through its later `padding-block-start`',notSays:'ahead of'},
    // The token scope (review F1/F2, cases T1/T2): a later or imported rule of
    // the card rule's name that sets only color leaves the token's var() in
    // the deciding rule; a rule of that name that sets padding too makes it
    // unknowable which one carries the token.
    // Review F6 (its cases A1, A2): the writer's rule declares no padding,
    // and a later rule of its name that does decides. The writer says so
    // (`editRuleDeclares`), so the rule that declares it is not taken for
    // the writer's: which one an edit writes cannot be told.
    {what:'a later rule of the card rule\'s name sets padding-top that the card rule does not declare',start:'color: rgb(9, 9, 9);',script:laterSheet('.destination-card { padding-top: 3px; }'),prop:'padding-top',decider:'.destination-card',refused:true,named:'`.destination-card` (rule 1 of style sheet 2)',says:cannotTell},
    {what:'an imported rule of the card rule\'s name sets padding-top that the card rule does not declare',start:'color: rgb(9, 9, 9);',script:laterSheet('@import url("data:text/css,.destination-card{padding-top:3px}");'),prop:'padding-top',decider:'.destination-card',refused:true,named:'`.destination-card` (rule 1 of the style sheet imported by rule 1 of style sheet 2)',says:cannotTell},
    // A writer that does not say whether its rule declares the property:
    // an earlier color-only rule of its name, which the example's writer
    // would show is not its own (admitted above), cannot be told apart.
    {what:'a writer that does not say, with an earlier color-only rule of the card rule\'s name',start:R,script:earlierSheet('.destination-card { color: rgb(1, 2, 3); }'),prop:'padding-top',decider:'.destination-card',silentDeclares:true,refused:true,named:'`.destination-card` (rule 2 of style sheet 2)',says:cannotTell},
    {what:'the token scope with a later color-only rule of the card rule\'s name',start:'padding: var(--wl-space-card);',script:laterSheet('.destination-card { color: rgb(1, 2, 3); }'),prop:'padding',chip:'sskComponentToken',decider:'.destination-card',nostep:true},
    {what:'the token scope with an imported color-only rule of the card rule\'s name',start:'padding: var(--wl-space-card);',script:laterSheet('@import url("data:text/css,.destination-card{color:rgb(1,2,3)}");'),prop:'padding',chip:'sskComponentToken',decider:'.destination-card',nostep:true},
    {what:'the token scope with a later rule of the card rule\'s name that sets padding-block',start:'padding: var(--wl-space-card);',script:laterSheet('.destination-card { padding-block: 3px; }'),prop:'padding',chip:'sskComponentToken',decider:'',refused:true,named:'`.destination-card` (rule 1 of style sheet 2)',says:cannotTell,notSays:'ahead of',nostep:true},
    {what:'an !important :host rule in the card\'s shadow tree',start:R,script:shadowOf(':host { padding-top: 3px !important; }'),prop:'padding-top',decider:':host @in its own shadow tree',refused:true,named:'`:host` (its own shadow tree)'},
    {what:'an !important :host() rule over the card\'s !important inline style',start:R,script:shadowOf(':host(.destination-card) { padding-block: 3px !important; }')+"document.addEventListener('DOMContentLoaded',function(){document.querySelector('.destination-card').style.setProperty('padding-top','5px','important');});",prop:'padding-top',decider:':host(.destination-card) @in its own shadow tree',via:'padding-block-start',refused:true,named:'`:host(.destination-card)` (its own shadow tree)'},
    {what:'a normal :host rule, which the page\'s rule overrides',start:R,script:shadowOf(':host { padding-block: 3px; }'),prop:'padding-top',decider:'.destination-card'},
    {what:'an !important ::slotted() rule in the shadow tree the card is slotted into',start:R,script:shadowOf('::slotted(*) { padding-block: 3px !important; }',true),prop:'padding-top',decider:'::slotted(*) @in the shadow tree of the slot it is assigned to',via:'padding-block-start',refused:true,named:'`::slotted(*)` (the shadow tree of the slot it is assigned to)'},
    // Review F5 (its cases H5, H13, U1): the trees an element is slotted into
    // come before its own; :host-context() is matched on an ancestor; a rule
    // whose reach cannot be told may win over the page's !important one.
    {what:'an !important ::slotted() rule and an !important :host rule of the card\'s own tree',start:R,script:"document.addEventListener('DOMContentLoaded',function(){var n=document.querySelector('.destination-card');var r=n.parentNode.attachShadow({mode:'open'});r.innerHTML='<style>::slotted(*){padding-top:4px !important}</style><slot></slot>';var q=n.attachShadow({mode:'open'});q.innerHTML='<style>:host{padding-top:5px !important}</style><slot></slot>';});",prop:'padding-top',decider:':host @in its own shadow tree',refused:true,named:'`:host` (its own shadow tree)'},
    {what:'an !important :host-context() rule',start:R,script:shadowOf(':host-context(body) { padding-top: 3px !important; }'),prop:'padding-top',decider:':host-context(body) @in its own shadow tree',refused:true,named:'`:host-context(body)` (its own shadow tree)'},
    {what:'an !important :host() rule whose reach cannot be told, over the card rule\'s !important side',start:'padding: 18px; padding-top: 1.50em !important;',script:shadowOf(':host(:not(:focus)) { padding-top: 3px !important; }'),prop:'padding-top',undecided:/cannot tell whether it styles this element/,refused:true,named:'cannot tell'},
    {what:'an !important :host() rule whose argument depends on a state',start:R,script:shadowOf(':host(:not(:focus)) { padding-top: 3px !important; }'),prop:'padding-top',undecided:/cannot tell whether it styles this element/,refused:true,named:'cannot tell'},
    {what:'all: revert-layer rolls back to a cascade layer\'s declaration',start:R,extra:'@layer rva { '+X+'{ padding-top: 7px; } }\n'+X+'{ all: revert-layer; }\n',cls:'rvx',prop:'padding-top',decider:'@layer rva .destination-card.rvx',refused:true,named:'`@layer rva .destination-card.rvx`'},
    {what:'padding-top: revert-layer rolls back to a cascade layer\'s padding-block',start:R,extra:'@layer rva { '+X+'{ padding-block: 7px; } }\n'+X+'{ padding-top: revert-layer; }\n',cls:'rvx',prop:'padding-top',decider:'@layer rva .destination-card.rvx',via:'padding-block-start',refused:true,named:'`@layer rva .destination-card.rvx`'},
    {what:'an !important revert-layer',start:R,extra:X+'{ padding-top: revert-layer !important; }\n',cls:'rvx',prop:'padding-top',undecided:/revert-layer !important/,refused:true,named:'cannot tell'}])await decides(c);

  // 95. Blocks nested in a style rule, closed shadow trees, and a selector
  // written twice (editor spec "Visual box model": which rule decides a side is
  // measured in the preview; "Saving": a refusal the editor can know at the act
  // is made at the act; CSS Nesting 1 §3; CSS Scoping 1 §3). A nested block
  // that cannot style the card at rest decides nothing; one that may, sets
  // the side and could win leaves it undecided ("cannot tell"); the rule's
  // own declarations after a nested rule are still its own. A closed
  // shadow tree the page attaches is read through the preview's hook on
  // `attachShadow`, as an open one is.
  const closedShadowOf=(css,parent)=>"document.addEventListener('DOMContentLoaded',function(){var n=document.querySelector('.destination-card');"+(parent?'n=n.parentNode;':'')+"var r=n.attachShadow({mode:'closed'});r.innerHTML="+JSON.stringify('<style>'+css+'</style><slot></slot>')+";});";
  const twin=laterSheet('.destination-card { padding-top: 3px; }');
  const nestedWhy=/nested in another rule, may set it/;
  for(const c of [
    // C2, E9t: a nested rule that does not style the card at rest; the later
    // rule of the card rule's name decides, as without the nested rule.
    {what:'a later rule of the card rule\'s name, with a nested `& .x` rule that sets padding-top',start:'color: rgb(9, 9, 9); & .x { color: red; padding-top: 2px; }',script:twin,prop:'padding-top',decider:'.destination-card',refused:true,named:'`.destination-card` (rule 1 of style sheet 2)',says:cannotTell},
    {what:'a later rule of the card rule\'s name, with a nested `&:hover` rule that sets padding-top',start:'color: rgb(9, 9, 9); &:hover { color: red; padding-top: 2px; }',script:twin,moving:true,prop:'padding-top',decider:'.destination-card',refused:true,named:'`.destination-card` (rule 1 of style sheet 2)',says:cannotTell},
    // C3: a nested @media block that applies and sets the side is not ranked.
    {what:'a later rule of the card rule\'s name, with a nested @media block that sets padding-top',start:'color: rgb(9, 9, 9); @media (min-width: 1px) { color: red; padding-top: 2px; }',script:twin,prop:'padding-top',undecided:nestedWhy,refused:true,named:'cannot tell'},
    {what:'a nested @media block in the card rule that sets padding-top',start:R+' @media (min-width: 1px) { padding-top: 2px; }',prop:'padding-top',undecided:nestedWhy,refused:true,named:'cannot tell'},
    {what:'a rule nested in another rule whose selector, read against its parent\'s, matches the card',start:R,extra:'body { & .destination-card { padding-top: 2px; } }\n',prop:'padding-top',undecided:nestedWhy,refused:true,named:'cannot tell'},
    // Not refused for what cannot change the side.
    {what:'a nested `& .x` rule that sets padding-top and does not match the card',start:R+' & .x { padding-top: 2px; }',prop:'padding-top',decider:'.destination-card'},
    {what:'a nested @media block that sets only color',start:R+' @media (min-width: 1px) { color: rgb(1, 2, 3); }',prop:'padding-top',decider:'.destination-card'},
    {what:'a nested @media block that sets padding-top in a rule that does not match the card',start:R,extra:'.rvz { @media (min-width: 1px) { padding-top: 2px; } }\n',prop:'padding-top',decider:'.destination-card'},
    // Review round 1 (its faults N1, N2): a nested `&` is read as its
    // parent, not as any element, and a nested condition that does not hold
    // decides nothing.
    {what:'a nested `&` rule that sets padding-top in a rule that does not match the card',start:R,extra:'.rvz { & { padding-top: 2px; } }\n',prop:'padding-top',decider:'.destination-card'},
    {what:'a nested @media block whose condition does not hold sets padding-top',start:R+' @media (max-width: 1px) { padding-top: 2px; }',prop:'padding-top',decider:'.destination-card'},
    {what:'a nested @supports block whose condition does not hold sets padding-top',start:R+' @supports (not-a-property: 1px) { padding-top: 2px; }',prop:'padding-top',decider:'.destination-card'},
    {what:'the card rule\'s own padding-top after a nested `&:hover` rule',start:'padding: 18px; &:hover { color: rgb(1, 2, 3); } padding-top: 1.50em;',prop:'padding-top',decider:'.destination-card'},
    {what:'a nested @media block that sets padding-top under an !important inline side',start:R+' @media (min-width: 1px) { padding-top: 2px; }',script:"document.addEventListener('DOMContentLoaded',function(){document.querySelector('.destination-card').style.setProperty('padding-top','3px','important');});",prop:'padding-top',decider:'style',refused:true,named:'inline style decides'},
    // H10, H11: closed shadow trees.
    {what:'an !important :host rule in the card\'s closed shadow tree',start:R,script:closedShadowOf(':host { padding-top: 3px !important; }'),prop:'padding-top',decider:':host @in its own closed shadow tree',refused:true,named:'`:host` (its own closed shadow tree)'},
    {what:'an !important ::slotted() rule in the closed shadow tree the card is slotted into',start:R,script:closedShadowOf('::slotted(*) { padding-block: 3px !important; }',true),prop:'padding-top',decider:'::slotted(*) @in the closed shadow tree of the slot it is assigned to',via:'padding-block-start',refused:true,named:'`::slotted(*)` (the closed shadow tree of the slot it is assigned to)'},
    {what:'a normal :host rule in a closed shadow tree, which the page\'s rule overrides',start:R,script:closedShadowOf(':host { padding-block: 3px; }'),prop:'padding-top',decider:'.destination-card'},
    {what:'an !important :host() rule whose reach cannot be told, in a closed shadow tree',start:R,script:closedShadowOf(':host(:not(:focus)) { padding-top: 3px !important; }'),prop:'padding-top',undecided:/cannot tell whether it styles this element/,refused:true,named:'cannot tell'}])await decides(c);
  // S7: the writer refuses a selector written twice at the top level of
  // the file it writes. It says so at the act: the class scope is disabled
  // with its reason, and a step changes neither the preview nor the source.
  {
    const what='a second top-level rule of the card rule\'s selector in the written file';
    console.log('case:',what);
    await open(R,'.destination-card { padding-top: 3px; }\n',false,false,'','','','','',{onCard:true});
    await recapture();
    await assertPoll(()=>frame().locator('[data-isonim-selected="true"]').first().getAttribute('data-testid'),'component-edit-preview',what+': the card is selected');
    const chip=classChip('padding-top');
    await assertPoll(()=>chip.getAttribute('data-source-scope-editable'),'false',what+': the class scope');
    const reason=await chip.getAttribute('data-source-scope-reason');
    assert.ok(reason.includes('has 2 .destination-card rules'),what+': the writer\'s reason: '+reason);
    const before=await source();
    const shown=await computed('padding-top');
    const f=field(BOX['padding-top']);await f.click();await p.keyboard.press('ArrowUp');
    await p.waitForTimeout(1500);
    assert.equal(await pending(),0,what+': nothing staged');
    assert.equal(await source(),before,what+': nothing written');
    assert.equal(await computed('padding-top'),shown,what+': the preview still shows what renders');
    cases.push('refused at the act where '+what);
  }

  // 96. A math function as written. The preview's
  // stylesheet serialises `calc(2px + 3px)` as `calc(5px)` and
  // `calc(1.50em + 2px)` as `calc(1.5em + 2px)`: the field shows the rule's
  // source text where it is what renders (with the writer, and from the
  // preview's own `<style>` text in a host whose writer reads no rules), and
  // the rendered value where the text cannot be told -- a rule changed in
  // place by a script, a linked sheet, the inline style, a comment in the
  // value, a selector whose block the text does not single out. A comment
  // before the declaration leaves its value as written. A value with a
  // substitution is kept as the stylesheet keeps it (its tokens as written).
  {
    // 96a. The helpers, read as the capture reads a value.
    await open('padding: 18px;');
    const rewrites=await card().evaluate(()=>['calc(5px)','calc(1.5em + 2px)','min(1px, 2px)','CLAMP(1px, 2vw, 3px)','-webkit-calc(1px + 2px)','1px calc(2px + 3px)',
      'calc(var(--a) + 2px)','var(--a)','16px','1.5em','auto','translate(1px)','rem','calc-size(auto)','env(x, calc(1px + 1px))'].map(t=>window.__isonimSerialisationRewrites(t)));
    assert.deepEqual(rewrites,[true,true,true,true,true,true,false,false,false,false,false,false,false,false,false],'which values the stylesheet rewrites');
    const parts=await card().evaluate(()=>[['calc(2px + 3px)',0],['1px calc(2px + 3px)',1],['1px calc(2px + 3px)',3],['1px 2px 3px',3],['1px 2px 3px 4px',2],['1px 2px 3px 4px 5px',0],['1px / 2px',0],['calc(1px / 2)',2]].map(([v,i])=>window.__isonimShorthandPart(v,i)));
    assert.deepEqual(parts,['calc(2px + 3px)','calc(2px + 3px)','calc(2px + 3px)','2px','3px','','','calc(1px / 2)'],'a side of a shorthand as written');
    cases.push('the values the stylesheet rewrites, and a shorthand\'s sides as written');
    const inPlace=(prop,value)=>'document.addEventListener(\'DOMContentLoaded\',function(){[...document.styleSheets].flatMap(s=>{try{return [...s.cssRules];}catch(e){return [];}}).find(r=>r.selectorText===\'.destination-card\'&&!r.parentRule).style.setProperty(\''+prop+'\',\''+value+'\');});';
    const inline='document.addEventListener(\'DOMContentLoaded\',function(){document.querySelector(\'.destination-card\').style.paddingTop=\'calc(2px + 3px)\';});';
    for(const c of [
      {what:'a side the rule declares',start:'padding: 18px; padding-top: calc(2px + 3px);',prop:'padding-top',authored:'calc(2px + 3px)',renders:'5px'},
      {what:'a side of the rule\'s shorthand',start:'padding: 18px calc(2px + 3px);',prop:'padding-right',authored:'calc(2px + 3px)',renders:'5px'},
      {what:'a side, in a host whose writer reads no rules',start:'padding: 18px; padding-top: calc(2px + 3px);',prop:'padding-top',authored:'calc(2px + 3px)',renders:'5px',orderless:true},
      {what:'a calc() of another unit, in a host whose writer reads no rules',start:'padding: 18px; padding-top: calc(1.50em + 2px);',prop:'padding-top',authored:'calc(1.50em + 2px)',orderless:true},
      {what:'the width',start:'padding: 18px; width: calc(100px + 20px);',prop:'width',authored:'calc(100px + 20px)',renders:'120px',mapped:'width'},
      {what:'a variable inside calc()',start:'padding: 18px; padding-top: calc(var(--wl-space-card) + 2px);',prop:'padding-top',authored:'calc(var(--wl-space-card) + 2px)',renders:'18px'},
      {what:'the rule changed in place to another calc()',start:'padding: 18px; padding-top: calc(2px + 3px);',script:inPlace('padding-top','calc(1px + 5px)'),prop:'padding-top',authored:'',renders:'6px'},
      {what:'the rule changed in place to the same calc() written otherwise',start:'padding: 18px; padding-top: calc(2px + 3px);',script:inPlace('padding-top','calc(4px + 1px)'),prop:'padding-top',authored:'calc(2px + 3px)',renders:'5px'},
      {what:'a calc() in a linked sheet',start:'padding: 18px;',link:origin+'/c2calc.css',cls:'c2-link',prop:'padding-top',authored:'',renders:'5px'},
      {what:'a variable inside calc() in a linked sheet',start:'padding: 18px;',link:origin+'/c2calc.css',cls:'c2-linkvar',prop:'padding-top',authored:'calc(var(--wl-space-card) + 2px)',renders:'18px'},
      {what:'a calc() followed in the rule by an invalid one the browser drops',start:'padding: 18px; padding-top: calc(2px + 3px); padding-top: calc(2px + );',prop:'padding-top',authored:'calc(2px + 3px)',renders:'5px',orderless:true},
      {what:'a side of an !important shorthand after the side',start:'padding: 18px; padding-top: 7px; padding: calc(1px + 1px) 18px !important;',prop:'padding-top',authored:'calc(1px + 1px)',renders:'2px',orderless:true},
      {what:'a calc() in the inline style',start:'padding: 18px;',script:inline,prop:'padding-top',authored:'',renders:'5px'},
      {what:'a calc() in a rule with a comment in the declaration',start:'padding: 18px; padding-top: calc(2px /* two */ + 3px);',prop:'padding-top',authored:'',renders:'5px',orderless:true},
      {what:'a calc() after a comment before the declaration',start:'padding: 18px; /* spacing */ padding-top: calc(2px + 3px);',prop:'padding-top',authored:'calc(2px + 3px)',renders:'5px',orderless:true},
      {what:'the left side of a three-value shorthand',start:'padding: 18px calc(2px + 3px) 7px;',prop:'padding-left',authored:'calc(2px + 3px)',renders:'5px'},
      // The card rule's selector also ends another top-level selector in
      // the same stylesheet text, before it: which block is the card rule's
      // cannot be told from the text, so its text is not taken.
      {what:'a rule whose selector text also ends an earlier selector',start:'padding: 18px; padding-top: calc(2px + 3px);',prefix:'.c2-nomatch .destination-card { padding-top: calc(1px + 4px); }\n',prop:'padding-top',authored:'',renders:'5px',orderless:true}]){
      console.log('case:',c.what);
      await open(c.start,'',false,!!c.orderless,c.prefix||'',c.link||'',c.script||'','',c.cls||'',{mapped:c.mapped});
      if(c.renders)assert.equal(await computed(c.prop),c.renders,c.what+': the case renders');
      await assertPoll(()=>authoredOf(c.prop),c.authored,c.what+': the authored value');
      if(c.prop!=='width'){
        const shown=await field(BOX[c.prop]).inputValue();
        if(c.authored)assert.equal(shown,c.authored,c.what+': the field shows the text as written');
        else assert.equal(shown,String(parseFloat(c.renders)),c.what+': the field shows the rendered pixels');
      }
      cases.push((c.authored?'shown as written: ':'shown as rendered: ')+c.what);
    }
  }

  // 97. The content box's size is read at rest while another element's
  // state applies: a
  // rule for the card's children while the card is hovered (in the page's
  // stylesheet, and in a sheet the document adopts), a child's own hover, a
  // sibling's hover in a row the card is stretched in, a hover rule in a
  // child's open or closed shadow tree. The model's height and the Height
  // row are the card's height at rest.
  //
  // And the capture changes nothing that runs (editor spec "Visual box
  // model": which rule decides is measured
  // "without changing what the preview renders"): every transition and
  // animation of the page -- on a child, on the card itself, on an element
  // elsewhere, in a shadow root; of padding, a percentage, a transform, a
  // width; started by a hover, a class or a popover; one a state rule would
  // stop (`transition-property: none`) or whose container it would hide;
  // a CSS animation a hover rule names -- is after the capture the same
  // Animation object, on the same timeline (its current time has moved
  // exactly as the document's has), with the same effect, and no
  // transition or animation event reaches the page. A state rule a
  // running animation depends on stays in force, so what it may change is
  // not read: the card's size, where it sets a layout
  // property (`withheld`: the model's value and the Height row are empty,
  // and the property says why), a transform included (it can make a
  // containing block), while a side no layout decides is still read. A
  // transition no state rule starts is read where it ends (a class's or a
  // popover's: the page at rest is 93px high with the popover open). And the capture runs no page code and makes no
  // request: inline handlers, a nested frame, a preload, an image.
  {
    const size=()=>card().evaluate(n=>getComputedStyle(n).height);
    // What a state changes: the card's height and width (and as drawn: a
    // zoom does not change the computed height), its own top padding, transform and
    // colour, the width of the other element under the pointer, the
    // first child's padding, transform and width (a width transition can
    // run for seconds before it moves the card's height).
    const look=()=>card().evaluate(n=>{const far=document.querySelector('.c2-far');const twin=document.querySelector('.c2-twin');const k=n.firstElementChild;return [twin?getComputedStyle(twin).paddingLeft:'',getComputedStyle(n).height,getComputedStyle(n).width,Math.round(n.getBoundingClientRect().height),getComputedStyle(n).paddingTop,getComputedStyle(n).transform,getComputedStyle(n).color,far?getComputedStyle(far).width:'',k?getComputedStyle(k).paddingTop+getComputedStyle(k).transform+getComputedStyle(k).width:''].join(' ');});
    const heightRow=()=>p.locator('[data-property-row-css-property="height"] [data-property-row-input]').first();
    // The drawn box the selection summarises (`box=WxH`, from the client
    // rect), or '' where the capture withheld it.
    const drawnBox=()=>p.evaluate(()=>{const str=(v)=>typeof v==='string'?v:(v?String.fromCharCode(...v):'');return (globalThis.__isonimEditorVm.inspector.selectedElement.value.children||[]).map(str).find(x=>/^box=/.test(x))||'';});
    const unmeasured=(name)=>p.evaluate((name)=>{const str=(v)=>typeof v==='string'?v:(v?String.fromCharCode(...v):'');const q=globalThis.__isonimEditorVm.inspector.selectedElement.value.properties.find(x=>str(x.name)===name);return q?str(q.unmeasured):null;},name);
    // Moves the pointer to the point ``pick`` finds, in the preview's own
    // pixels.
    async function pointTo(pick){
      if(pick===offPreview){await p.mouse.move(2,2);return;}
      const inFrame=await card().evaluate(pick);
      const f=await p.evaluate(()=>{const n=document.querySelector('iframe[title="Editable component preview"]');const r=n.getBoundingClientRect();return {x:r.x,y:r.y,s:r.width/n.contentWindow.innerWidth};});
      await p.mouse.move(f.x+inFrame.x*f.s,f.y+inFrame.y*f.s);
    }
    const onCard=n=>{const r=n.getBoundingClientRect();for(let y=r.top+1;y<r.bottom;y+=2)for(let x=r.left+1;x<r.right;x+=2)if(document.elementFromPoint(x,y)===n)return {x,y};return {x:r.left+3,y:r.top+3};};
    const onChild=n=>{const k=n.firstElementChild;const r=k.getBoundingClientRect();return {x:r.left+Math.min(4,r.width/2),y:r.top+Math.min(4,r.height/2)};};
    const onSibling=n=>{const r=document.querySelector('.c2-sib').getBoundingClientRect();return {x:r.left+5,y:r.top+5};};
    const onSib2=n=>{const r=document.querySelector('.c2-sib2').getBoundingClientRect();return {x:r.left+5,y:r.top+5};};
    const onSibk=n=>{const r=document.querySelector('.c2-sibk').getBoundingClientRect();return {x:r.left+5,y:r.top+5};};
    const onAnc=n=>{const r=document.querySelector('.c2-anc').getBoundingClientRect();return {x:r.left+5,y:r.top+5};};
    const onSib3=n=>{const r=document.querySelector('.c2-sib3').getBoundingClientRect();return {x:r.left+5,y:r.top+5};};
    const onSibp=n=>{const r=document.querySelector('.c2-sibp').getBoundingClientRect();return {x:r.left+5,y:r.top+5};};
    const onFar=n=>{const r=document.querySelector('.c2-far').getBoundingClientRect();return {x:r.left+3,y:r.top+2};};
    const onShadowIn=n=>{const r=document.querySelector('.c2-host').shadowRoot.querySelector('.c2-in').getBoundingClientRect();return {x:r.left+3,y:r.top+3};};
    const offPreview=()=>null;
    // Page scripts: every transition and animation event the page receives
    // is recorded (`window.__c2events`), and every inline handler the
    // page's elements carry (`window.__c2handlers`); shadow roots are listed
    // in `window.__c2roots` for the snapshot below.
    const recorder='window.__c2events=[];window.__c2handlers=[];window.__c2roots=[];for(const t of [\'transitionrun\',\'transitionstart\',\'transitionend\',\'transitioncancel\',\'animationstart\',\'animationcancel\',\'animationend\'])window.addEventListener(t,function(e){window.__c2events.push(t+\':\'+(e.target.className||e.target.localName)+\':\'+(e.propertyName||e.animationName));},true);';
    const onload=(body)=>recorder+'document.addEventListener(\'DOMContentLoaded\',function(){'+body+'});';
    // ``via``: the realm whose `attachShadow` attaches the root -- the
    // preview's own, or the editor's above it (a preview node whose wrapper
    // Chromium made in the editor's realm calls that one).
    const shadowChild=(mode,via)=>onload('const k=document.querySelector(\'.destination-card\').firstElementChild;const r='+(via==='editor'?'parent.Element.prototype.attachShadow.call(k,':'k.attachShadow(')+'{mode:\''+mode+'\'});r.innerHTML=\'<style>:host(:hover) { display: block; padding-top: 80px; }</style><slot></slot>\';window.__c2roots.push(r);');
    const shadowMoving=onload('const k=document.querySelector(\'.destination-card\').firstElementChild;const r=k.attachShadow({mode:\'open\'});r.innerHTML=\'<style>span { display: block; transition: padding-top 120s linear; } :host(:hover) span { padding-top: 40px; }</style><span><slot></slot></span>\';window.__c2roots.push(r);');
    // The same shadow tree attached through the editor realm's
    // `attachShadow` (its wrapper is still the preview's: a returned
    // object takes the realm of the object it was reached through).
    const shadowMovingEditor=onload('const k=document.querySelector(\'.destination-card\').firstElementChild;const r=parent.Element.prototype.attachShadow.call(k,{mode:\'open\'});r.innerHTML=\'<style>span { display: block; transition: padding-top 120s linear; } :host(:hover) span { padding-top: 40px; }</style><span><slot></slot></span>\';window.__c2roots.push(r);');
    // The same shadow tree on a child of the card whose JS wrapper is the
    // editor realm's, as the flaky row's host sometimes was: an
    // element made by the editor's document and moved into the card. Its
    // `attachShadow`, the shadow root and that root's CSS transition are
    // then the editor realm's too (`__c2realm` says so), and `instanceof`
    // in the preview's realm does not know them.
    const shadowWalked=onload('const c=document.querySelector(\'.destination-card\');const k=parent.document.createElement(\'span\');k.className=\'c2-k\';k.textContent=\'k\';c.prepend(k);const r=k.attachShadow({mode:\'open\'});r.innerHTML=\'<style>span { display: block; transition: padding-top 120s linear; } :host(:hover) span { padding-top: 40px; }</style><span><slot></slot></span>\';window.__c2roots.push(r);window.__c2realm=(Object.getPrototypeOf(k)===HTMLSpanElement.prototype?\'preview\':\'editor\')+\'/\'+(r.getAnimations instanceof Function?\'preview\':\'editor\');');
    // The same host, with a CSS animation its hover names in place of the
    // transition: that `CSSAnimation` is the editor realm's too.
    const shadowWalkedAnim=onload('const c=document.querySelector(\'.destination-card\');const k=parent.document.createElement(\'span\');k.className=\'c2-k\';k.textContent=\'k\';c.prepend(k);const r=k.attachShadow({mode:\'open\'});r.innerHTML=\'<style>@keyframes c2wsway { to { transform: translateX(4px); } } span { display: block; } :host(:hover) span { animation: c2wsway 9s linear infinite; padding-top: 40px; }</style><span><slot></slot></span>\';window.__c2roots.push(r);window.__c2realm=(Object.getPrototypeOf(k)===HTMLSpanElement.prototype?\'preview\':\'editor\')+\'/\'+(r.getAnimations instanceof Function?\'preview\':\'editor\');');
    // A spinner and a font-size animation defined only in the open shadow
    // tree of an item beside the card.
    // The same keyframes and spinner in a sheet the document adopts, the
    // spinner an item beside the card.
    const adoptedFrames=onload('const c=document.querySelector(\'.destination-card\');const h=document.createElement(\'span\');h.className=\'c2-as\';h.textContent=\'*\';c.after(h);const s=new CSSStyleSheet();s.replaceSync(\'@keyframes c2aturn { to { transform: rotate(360deg); } } @keyframes c2afs { to { font-size: 30px; } } .c2-as { display: inline-block; animation: c2aturn 120s linear infinite; }\');document.adoptedStyleSheets=[...document.adoptedStyleSheets,s];');
    const shadowFrames=onload('const c=document.querySelector(\'.destination-card\');const h=document.createElement(\'span\');h.className=\'c2-host\';c.after(h);const r=h.attachShadow({mode:\'open\'});r.innerHTML=\'<style>@keyframes c2sturn { to { transform: rotate(360deg); } } @keyframes c2sfs { to { font-size: 30px; } } .c2-ss { display: inline-block; animation: c2sturn 120s linear infinite; }</style><span class="c2-ss">*</span>\';window.__c2roots.push(r);');
    const sibling=onload('const c=document.querySelector(\'.destination-card\');const s=document.createElement(\'div\');s.className=\'c2-sib\';c.after(s);');
    const adopted=onload('const s=new CSSStyleSheet();s.replaceSync(\'.destination-card:hover > * { padding-top: 40px; }\');document.adoptedStyleSheets=[...document.adoptedStyleSheets,s];');
    const far=onload('const s=document.createElement(\'div\');s.className=\'c2-far\';document.body.appendChild(s);');
    const custom=onload('customElements.define(\'c2-x\',class extends HTMLElement{});const x=document.createElement(\'c2-x\');x.textContent=\'x\';document.querySelector(\'.destination-card\').prepend(x);');
    const inner=onload('const k=document.querySelector(\'.destination-card\').firstElementChild;const i=document.createElement(\'span\');i.className=\'c2-inner\';i.textContent=\'i\';k.appendChild(i);');
    const twin=onload('const t=document.createElement(\'div\');t.className=\'destination-card c2-twin c2-big\';t.textContent=\'t\';document.body.appendChild(t);');
    const spin=onload('const s=document.createElement(\'span\');s.className=\'c2-spin\';s.textContent=\'*\';document.querySelector(\'.destination-card\').after(s);');
    const spinWrap=onload('const c=document.querySelector(\'.destination-card\');const w=document.createElement(\'div\');w.className=\'c2-wrap\';c.before(w);w.appendChild(c);const s=document.createElement(\'span\');s.className=\'c2-spin\';s.textContent=\'*\';w.appendChild(s);');
    const farSpin=onload('const s=document.createElement(\'div\');s.className=\'c2-far\';document.body.appendChild(s);const c=document.querySelector(\'.destination-card\');const n=document.createElement(\'span\');n.className=\'c2-spin\';n.textContent=\'*\';c.after(n);');
    const sibSpin=onload('const c=document.querySelector(\'.destination-card\');const s=document.createElement(\'div\');s.className=\'c2-sib\';c.after(s);const n=document.createElement(\'span\');n.className=\'c2-spin\';n.textContent=\'*\';s.after(n);');
    // Pages where layout reaches the card from outside its own box: a
    // spinner keeps every state rule in force (the
    // page uses container queries), and the hovered element is one the
    // card's size depends on through a path outside its own box.
    const shrinkWrap=onload('const c=document.querySelector(\'.destination-card\');const w=document.createElement(\'div\');w.className=\'c2-wrap\';c.before(w);const s=document.createElement(\'div\');s.className=\'c2-sib2\';w.appendChild(s);w.appendChild(c);const n=document.createElement(\'span\');n.className=\'c2-spin\';n.textContent=\'*\';w.appendChild(n);');
    const flexLabel=onload('const c=document.querySelector(\'.destination-card\');const s=document.createElement(\'div\');s.className=\'c2-sibx\';const k=document.createElement(\'span\');k.className=\'c2-sibk\';s.appendChild(k);c.after(s);const n=document.createElement(\'span\');n.className=\'c2-spin\';n.textContent=\'*\';document.body.appendChild(n);');
    const anchored=onload('const c=document.querySelector(\'.destination-card\');const a=document.createElement(\'div\');a.className=\'c2-anc\';c.before(a);const n=document.createElement(\'span\');n.className=\'c2-spin\';n.textContent=\'*\';a.after(n);');
    const floated=onload('const c=document.querySelector(\'.destination-card\');const s=document.createElement(\'div\');s.className=\'c2-sib3\';c.before(s);const n=document.createElement(\'span\');n.className=\'c2-spin\';n.textContent=\'*\';c.after(n);');
    const besideParent=onload('const c=document.querySelector(\'.destination-card\');const w=document.createElement(\'div\');w.className=\'c2-wrap\';c.before(w);w.appendChild(c);const n=document.createElement(\'span\');n.className=\'c2-spin\';n.textContent=\'*\';w.appendChild(n);const s=document.createElement(\'div\');s.className=\'c2-sibp\';w.after(s);');
    // Pages for containing blocks: the card absolutely positioned in a positioned
    // grandparent, inside a wrapper that a state can make its containing
    // block (`filter`, `transform`, `will-change`), a spinner in the
    // wrapper; and an item beside the card in a flex row whose own
    // open shadow tree holds a hover rule and a spinner.
    const cbWrap=onload('const c=document.querySelector(\'.destination-card\');const g=document.createElement(\'div\');g.className=\'c2-g\';c.before(g);const w=document.createElement(\'div\');w.className=\'c2-wrap\';g.appendChild(w);w.appendChild(c);const s=document.createElement(\'span\');s.className=\'c2-spin\';s.textContent=\'*\';w.appendChild(s);');
    const shadowSib=onload('const c=document.querySelector(\'.destination-card\');const h=document.createElement(\'div\');h.className=\'c2-host\';c.after(h);const r=h.attachShadow({mode:\'open\'});r.innerHTML=\'<style>@keyframes c2sturn { to { transform: rotate(360deg); } } .c2-in { display: block; width: 40px; height: 10px; } .c2-in:hover { height: 400px; } .c2-ss { display: inline-block; animation: c2sturn 120s linear infinite; }</style><div class="c2-in"><span class="c2-ss">*</span></div>\';window.__c2roots.push(r);');
    const popover=onload('const pp=document.createElement(\'div\');pp.id=\'c2pp\';pp.popover=\'manual\';pp.textContent=\'p\';document.body.appendChild(pp);');
    // Page elements whose handlers and requests would show page code run or
    // a resource fetched again: handlers record into
    // `window.__c2handlers`, resources are counted by the server.
    const handler=(name)=>"(window.__c2handlers=window.__c2handlers||[]).push('"+name+"');try{(top.__c2handlers=top.__c2handlers||[]).push('"+name+"')}catch(e){}";
    const inertHtml='<iframe style="width:1px;height:1px;border:0" srcdoc="x" onload="'+handler('iframe')+'"></iframe><img src="/c2ping-img.png" style="width:1px;height:1px" onerror="'+handler('img')+'"><svg width="1" height="1" onload="'+handler('svg')+'"></svg><details open ontoggle="'+handler('details')+'"><summary>s</summary></details>';
    const inert=onload("document.querySelector('.destination-card').insertAdjacentHTML('beforeend',"+JSON.stringify(inertHtml)+");const l=document.createElement('link');l.rel='preload';l.as='image';l.href='/c2ping-preload.png';document.head.appendChild(l);");
    // Every animation of the preview (shadow roots in `__c2roots` too), its
    // effect object, its current time and the document timeline's; and what
    // of that holds later. (Keyframes are not compared as text: Chromium
    // reports a percentage transition's as lengths that follow the layout.)
    const snapshot=()=>card().evaluate(()=>{const all=[...document.getAnimations()];for(const r of window.__c2roots)all.push(...r.getAnimations());
      window.__c2snap={list:all,effects:all.map(a=>a.effect),times:all.map(a=>a.currentTime),tl:document.timeline.currentTime};window.__c2events.length=0;
      return all.map(a=>a.constructor.name+':'+(a.transitionProperty||a.animationName)+':'+a.playState);});
    const since=()=>card().evaluate(()=>{const s=window.__c2snap;const now=[...document.getAnimations()];for(const r of window.__c2roots)now.push(...r.getAnimations());const moved=document.timeline.currentTime-s.tl;
      return {running:s.list.map(a=>a.playState),present:s.list.map(a=>now.includes(a)),drift:s.list.map((a,i)=>Math.abs((a.currentTime-s.times[i])-moved)<1),effect:s.list.map((a,i)=>a.effect===s.effects[i]),events:window.__c2events.slice()};});
    const childClass=(cls)=>card().evaluate((n,cls)=>{const k=n.firstElementChild;getComputedStyle(k).transform;getComputedStyle(k).width;k.classList.add(cls);getComputedStyle(k).transform;},cls);
    for(const c of [
      {what:'a rule for the card\'s children while the card is hovered',css:'.destination-card:hover > * { padding-top: 40px; }\n',script:recorder,point:onCard},
      {what:'a rule for the card\'s children in a sheet the document adopts',script:adopted,point:onCard},
      {what:'a child\'s own hover rule',css:'.destination-card > :first-child:hover { padding-top: 40px; }\n',script:recorder,point:onChild},
      {what:'a sibling\'s hover rule in a row the card is stretched in',css:':has(> .destination-card) { display: flex; align-items: stretch; }\n.c2-sib { width: 40px; height: 10px; flex: none; }\n.c2-sib:hover { height: 400px; }\n',script:sibling,point:onSibling},
      {what:'a hover rule in a child\'s open shadow tree',script:shadowChild('open'),point:onChild},
      {what:'a hover rule in a child\'s closed shadow tree',script:shadowChild('closed'),point:onChild},
      {what:'a hover rule in a child\'s closed shadow tree attached through the editor\'s realm',script:shadowChild('closed','editor'),point:onChild},
      // The same after the preview is reloaded: the editor's
      // wrapper, installed by the first preview, keeps the new preview's
      // root in the new preview, is the same wrapper (wrapped once), and is
      // a function of the editor's realm, not of the replaced preview.
      // The same in a preview reloaded under a content security policy that
      // refuses `eval`: the preview's own realm is still wrapped, so
      // the closed root is kept and its hover rule held at rest.
      {what:'a hover rule in a child\'s closed shadow tree, the preview reloaded under a policy that refuses eval',script:shadowChild('closed')+'try{eval(\'1\');window.__c2eval=\'allowed\';}catch(e){window.__c2eval=\'refused\';}',point:onChild,reload:'csp'},
      {what:'a hover rule in a child\'s closed shadow tree attached through the editor\'s realm after the preview reloads',script:shadowChild('closed','editor'),point:onChild,reload:true},
      {what:'a child\'s transition the card\'s hover set going',css:'.destination-card > * { transition: padding-top 120s linear, padding-bottom 50ms linear; }\n.destination-card:hover > * { padding-top: 120px; padding-bottom: 6px; }\n',script:recorder,point:onCard,moving:'CSSTransition:padding-top:running',withheld:true},
      {what:'a child\'s percentage transition the card\'s hover set going',css:'.destination-card > * { transition: padding-top 120s linear; }\n.destination-card:hover > * { padding-top: 10%; }\n',script:recorder,point:onCard,moving:'CSSTransition:padding-top:running',withheld:true},
      // A transform the card's hover sets makes a containing block
      // and counts as layout: the card's size is withheld.
      {what:'a child\'s transform transition the card\'s hover set going',css:'.destination-card > * { transition: transform 120s linear; }\n.destination-card:hover > * { transform: translateY(-4px); }\n',script:recorder,point:onCard,moving:'CSSTransition:transform:running',withheld:true},
      {what:'the card\'s own transition its hover set going',start:'padding: 16px;',css:'.destination-card.long-tail-card { transition: padding-top 120s linear; }\n.destination-card:hover { padding-top: 40px; }\n',script:recorder,point:onCard,moving:'CSSTransition:padding-top:running',withheld:true,ownWithheld:'padding-top',selectHover:true},
      {what:'the card\'s own transition, reversed and set going again',start:'padding: 16px;',css:'.destination-card.long-tail-card { transition: padding-top 120s linear; }\n.destination-card:hover { padding-top: 40px; }\n',script:recorder,point:onCard,moving:'CSSTransition:padding-top:running',withheld:true,ownWithheld:'padding-top',selectHover:true,again:true},
      {what:'the card\'s own transform transition its hover set going',start:'padding: 16px;',css:'.destination-card.long-tail-card { transition: transform 120s linear; }\n.destination-card:hover { transform: translateY(-4px); }\n',script:recorder,point:onCard,moving:'CSSTransition:transform:running',withheld:true,ownPadding:'16px',selectHover:true},
      {what:'a transition on another element of the page, under the pointer',css:'.c2-far { position: fixed; left: 0; top: 0; z-index: 99; width: 10px; height: 5px; transition: width 120s linear; }\n.c2-far:hover { width: 300px; }\n',script:far,point:onFar,moving:'CSSTransition:width:running',withheld:true},
      {what:'a child\'s CSS animation the card\'s hover names',css:'@keyframes c2spin { to { transform: rotate(360deg); } }\n@keyframes c2sway { to { transform: translateX(4px); } }\n.destination-card > :first-child { animation: c2spin 3s linear infinite; }\n.destination-card:hover > :first-child { animation-name: c2sway; animation-duration: 9s; padding-top: 40px; }\n',script:recorder,point:onCard,moving:'CSSAnimation:c2sway:running',withheld:true},
      {what:'a custom element\'s transition the card\'s hover set going',css:'c2-x:defined { display: block; padding-top: 6px; transition: padding-top 120s linear; }\n.destination-card:hover > c2-x { padding-top: 40px; }\n',script:custom,point:onCard,moving:'CSSTransition:padding-top:running',withheld:true},
      // A rule left in force that would stop a running transition counts
      // what that transition moves: here a transform, layout.
      {what:'a running transition a state rule would stop (transition-property: none at rest)',css:'.destination-card > :first-child { transition: transform 120s linear; }\n.destination-card > .c2-moved { transform: translateY(-4px); }\n.destination-card:not(:hover) > * { transition-property: none; }\n',script:recorder,point:onCard,quiet:true,go:'c2-moved',moving:'CSSTransition:transform:running',withheld:true},
      {what:'a running transition whose container a state rule hides at rest',css:'.c2-inner { display: inline-block; transition: transform 120s linear; }\n.c2-inner.c2-moved { transform: translateY(-4px); }\n.destination-card:not(:hover) > :first-child { display: none; }\n',script:inner,point:onCard,goInner:'c2-moved',moving:'CSSTransition:transform:running',withheld:true},
      // With a container query on the page, a size the hold changes anywhere
      // can change any element's style, so every state rule stays in force
      // while a transition runs: the hover rule for the card's last child,
      // which a running transition on its first child does not depend on
      // otherwise, is not held at rest, and the height is withheld.
      {what:'a running transition on a page with container queries',css:'.destination-card > :first-child { transition: transform 120s linear; }\n.destination-card > .c2-moved { transform: translateY(-4px); }\n.destination-card > :last-child:not(:first-child):hover, .destination-card:hover > :last-child:not(:first-child) { padding-top: 40px; }\n@container (min-width: 1px) { .c2-never { color: red; } }\n',script:recorder,point:onCard,go:'c2-moved',moving:'CSSTransition:transform:running',withheld:true},
      {what:'a transition in a child\'s shadow tree its host\'s hover set going',script:shadowMoving,point:onChild,moving:'CSSTransition:padding-top:running',withheld:true},
      // The same tree attached through the editor realm's attachShadow.
      {what:'a transition in a child\'s shadow tree attached through the editor\'s realm, its host\'s hover set going',script:shadowMovingEditor,point:onChild,moving:'CSSTransition:padding-top:running',withheld:true},
      // The same tree on a child whose wrapper is the editor realm's:
      // its running transition is the editor realm's `CSSTransition`, which
      // the capture must still see as one.
      {what:'a transition in the shadow tree of a child whose wrapper is the editor realm\'s, its host\'s hover set going',script:shadowWalked,point:onChild,realm:'editor/editor',moving:'CSSTransition:padding-top:running',withheld:true},
      // The same with a CSS animation the host's hover names: the capture
      // must see the editor realm's `CSSAnimation` as a running animation.
      {what:'a CSS animation in the shadow tree of a child whose wrapper is the editor realm\'s, its host\'s hover naming it',script:shadowWalkedAnim,point:onChild,realm:'editor/editor',moving:'CSSAnimation:c2wsway:running',withheld:true},
      // A probe of which rule decides the card's padding-left would set it on
      // `.destination-card`, which also decides the side another element
      // is moving: that rule is not probed (the side is unmeasured).
      {what:'a transition another element runs of a side the card\'s rule decides',css:'.destination-card.long-tail-card { padding-left: 16px; }\n.c2-twin { transition: padding-left 120s linear; }\n.c2-twin.c2-big { padding-left: 60px; }\n',script:twin,point:offPreview,twinOff:'c2-big',moving:'CSSTransition:padding-left:running'},
      {what:'a child\'s transform transition a class set going',css:'.destination-card > :first-child { transition: transform 120s linear; }\n.destination-card > .c2-moved { transform: translateY(-4px); }\n',script:recorder,point:offPreview,go:'c2-moved',moving:'CSSTransition:transform:running'},
      {what:'a child\'s percentage width transition a class set going',css:'.destination-card > :first-child { width: 50%; transition: width 120s linear; }\n.destination-card > .c2-moved { width: 80%; }\n',script:recorder,point:offPreview,go:'c2-moved',moving:'CSSTransition:width:running',atItsEnd:true},
      {what:'a child\'s transition a popover a script opened set going',css:'.destination-card > :first-child { transition: padding-top 120s linear; }\nbody:has(#c2pp:popover-open) .destination-card > :first-child { padding-top: 40px; }\n',script:popover,point:offPreview,popover:true,moving:'CSSTransition:padding-top:running',atItsEnd:true},
      // A state rule left in force that passes an inherited value down to
      // the card: a spinner beside the card keeps the hover rule of the
      // card's parent in force, and the card's own top padding reads what
      // that rule sets: `font-size` (an `em`), a custom property (a
      // `var()`), `line-height` (an `lh`). Every value of the card is
      // withheld. (The example's own classes set the card's font size and
      // line height, so the card inherits them here.)
      {what:'an em padding under a font-size the hover of the card\'s parent sets, a spinner beside the card',start:'padding: 16px; padding-top: 1em; font-size: inherit !important;',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n:has(> .destination-card):hover { font-size: 20px !important; }\n',script:spin,point:onCard,moving:'CSSAnimation:c2turn:running',withheld:true,ownWithheld:'padding-top',selectHover:true},
      {what:'a var() padding under a custom property the hover of the card\'s parent sets, a spinner beside the card',start:'padding: 16px; padding-top: var(--c2pad, 14px);',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n:has(> .destination-card):hover { --c2pad: 30px; }\n',script:spin,point:onCard,moving:'CSSAnimation:c2turn:running',withheld:true,ownWithheld:'padding-top',selectHover:true},
      {what:'an lh padding under a line-height the hover of the card\'s parent sets, a spinner beside the card',start:'padding: 16px; padding-top: 1lh; line-height: inherit !important;',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n:has(> .destination-card):hover { line-height: 40px !important; }\n',script:spin,point:onCard,moving:'CSSAnimation:c2turn:running',withheld:true,ownWithheld:'padding-top',selectHover:true},
      // A layout property the same rule changes on the parent (its width)
      // moves a percentage side of the card, which reads the parent's
      // width: withheld.
      {what:'a percentage padding under a width the hover of the card\'s parent sets, a spinner beside the card',start:'padding: 16px; padding-top: 5%;',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n:has(> .destination-card):hover { width: 300px !important; }\n',script:spin,point:onCard,moving:'CSSAnimation:c2turn:running',withheld:true,ownWithheld:'padding-top',selectHover:true},
      // A query container the card is laid out in, whose size a rule left in
      // force changes: the card's container-relative lengths and the
      // `@container` rules that apply to it read that size, and their
      // computed values do not say so (`5cqw` computes to pixels): every
      // value of the card is withheld.
      {what:'a cqw padding in a container the hover of the card\'s parent narrows, a spinner beside the card',start:'padding: 16px; padding-top: 5cqw;',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n:has(> .destination-card) { container-type: inline-size; }\n:has(> .destination-card):hover { width: 600px !important; }\n',script:spin,point:onCard,moving:'CSSAnimation:c2turn:running',withheld:true,ownWithheld:'padding-top',selectHover:true},
      {what:'a cqh padding in a container the hover of the card\'s parent heightens, a spinner beside the card',start:'padding: 16px; padding-top: 5cqh;',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n:has(> .destination-card) { container-type: size; height: 400px; }\n:has(> .destination-card):hover { height: 600px !important; }\n',script:spin,point:onCard,moving:'CSSAnimation:c2turn:running',withheld:true,ownWithheld:'padding-top',selectHover:true},
      {what:'an @container padding in a container the hover of the card\'s parent narrows, a spinner beside the card',start:'padding: 16px;',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n:has(> .destination-card) { container-type: inline-size; }\n:has(> .destination-card):hover { width: 600px !important; }\n@container (max-width: 1000px) { .destination-card.long-tail-card { padding-top: 30px; } }\n',script:spin,point:onCard,moving:'CSSAnimation:c2turn:running',withheld:true,ownWithheld:'padding-top',selectHover:true},
      // A colour the parent's hover passes down: the card's paint
      // values are withheld -- its colour, and a shadow that reads it
      // (`currentColor`), which no rule left in force declares -- and its
      // sides and size are read.
      {what:'a colour the hover of the card\'s parent passes down, a spinner beside the card',start:'padding: 16px; color: inherit !important; box-shadow: 0 0 0 2px currentColor !important;',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n:has(> .destination-card):hover { color: rgb(200, 0, 0) !important; }\n',script:spin,point:onCard,moving:'CSSAnimation:c2turn:running',paintWithheld:['color','box-shadow'],ownPadding:'16px',selectHover:true},
      // A writing mode and a zoom a wrapper of the card passes down while
      // it is not hovered. The pointer on the card is the state that
      // lifts them, so the selecting click lands on a card laid out as it
      // is then; and a wrapper, not the body, whose writing mode would be
      // the viewport's and move the whole page. Every value of the card is
      // withheld.
      {what:'a writing mode the card\'s wrapper has while not hovered passes down, a spinner beside the card',start:'padding: 16px; writing-mode: inherit !important;',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n.c2-wrap:not(:hover) { writing-mode: vertical-rl !important; }\n',script:spinWrap,point:onCard,moving:'CSSAnimation:c2turn:running',withheld:true,ownWithheld:'padding-top',selectHover:true},
      {what:'a zoom the card\'s wrapper has while not hovered sets, a spinner beside the card',start:'padding: 16px;',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n.c2-wrap:not(:hover) { zoom: 1.25; }\n',script:spinWrap,point:onCard,moving:'CSSAnimation:c2turn:running',withheld:true,ownWithheld:'padding-top',selectHover:true},
      // Rules no state applies to: a page using container queries
      // keeps every state rule in force while the spinner runs, but with the
      // pointer away a hover rule matches what it matches at rest and
      // changes nothing the card shows: its values are read, under a size
      // container or not (nothing renders a state: `noState`).
      {what:'unhovered hover rules, a spinner beside the card, on a page with container queries',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n.c2-far { position: fixed; left: 0; top: 0; z-index: 99; width: 10px; height: 5px; }\n.c2-far:hover { width: 300px; }\n.c2-btn:hover { padding: 30px; }\n@container (min-width: 1px) { .c2-never { color: red; } }\n',script:farSpin,point:offPreview,noState:true,moving:'CSSAnimation:c2turn:running',ownPadding:'16px'},
      {what:'the same, the card under a size container',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n.c2-far { position: fixed; left: 0; top: 0; z-index: 99; width: 10px; height: 5px; }\n.c2-far:hover { width: 300px; }\n.c2-btn:hover { padding: 30px; }\n@container (min-width: 1px) { .c2-never { color: red; } }\n:has(> .destination-card) { container-type: inline-size; }\n',script:farSpin,point:offPreview,noState:true,moving:'CSSAnimation:c2turn:running',ownPadding:'16px'},
      // A rule for an item beside the card in a flex row it is stretched in
      //: it reaches the card's height; withheld.
      {what:'a hover rule for an item beside the card in a flex row, a spinner beside the card, on a page with container queries',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n:has(> .destination-card) { display: flex; align-items: stretch; }\n.c2-sib { width: 40px; height: 10px; flex: none; }\n.c2-sib:hover { height: 400px; }\n@container (min-width: 1px) { .c2-never { color: red; } }\n',script:sibSpin,point:onSibling,moving:'CSSAnimation:c2turn:running',withheld:true},
      // A size container two levels above the card, and a rule
      // left in force that makes the card's parent a size container:
      // the card's `cqw` padding reads it; withheld.
      {what:'a cqw padding in a container two levels up the hover of which narrows, a spinner beside the card',start:'padding: 16px; padding-top: 5cqw;',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n:has(> .c2-wrap) { container-type: inline-size; }\n:has(> .c2-wrap):hover { width: 600px !important; }\n',script:spinWrap,point:onCard,moving:'CSSAnimation:c2turn:running',withheld:true,ownWithheld:'padding-top',selectHover:true},
      {what:'a cqw padding in a container a rule left in force makes of the card\'s parent while not hovered, a spinner beside the card',start:'padding: 16px; padding-top: 5cqw;',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n:has(> .destination-card) { width: 800px; }\n:has(> .destination-card):not(:hover) { container-type: inline-size; }\n',script:spin,point:onCard,moving:'CSSAnimation:c2turn:running',withheld:true,ownWithheld:'padding-top',selectHover:true},
      // Layout reaching the card from outside its own box: a rule kept
      // in force that a state makes match now -- the pointer over the
      // element it styles -- withholds the card's size, wherever that
      // element is: a block sibling in a shrink-to-fit ancestor, a
      // descendant of the flex item beside the card, the anchor the card is
      // sized against, a sibling that floats, a flex item beside the card's
      // parent.
      {what:'a block sibling in a shrink-to-fit wrapper that widens on hover, a spinner in it',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n@container (min-width: 1px) { .c2-never { color: red; } }\n.c2-wrap { display: inline-block; }\n.c2-sib2 { width: 100px; height: 12px; }\n.c2-sib2:hover { width: 500px; }\n',script:shrinkWrap,point:onSib2,moving:'CSSAnimation:c2turn:running',withheld:true},
      {what:'a descendant of the flex item beside the card that widens on that item\'s hover, a spinner',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n@container (min-width: 1px) { .c2-never { color: red; } }\n:has(> .destination-card) { display: flex; width: 600px; }\n.c2-sibx { flex: none; }\n.c2-sibk { display: block; width: 40px; height: 12px; }\n.c2-sibx:hover .c2-sibk { width: 400px; }\n',script:flexLabel,point:onSibk,moving:'CSSAnimation:c2turn:running',withheld:true},
      {what:'the anchor the card is sized against widening on hover, a spinner',css:'.destination-card.long-tail-card { position: absolute !important; position-anchor: --c2a; width: anchor-size(width) !important; top: anchor(bottom); left: anchor(left); }\n@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n@container (min-width: 1px) { .c2-never { color: red; } }\n.c2-anc { anchor-name: --c2a; width: 120px; height: 12px; }\n.c2-anc:hover { width: 380px; }\n',script:anchored,point:onAnc,moving:'CSSAnimation:c2turn:running',withheld:true},
      {what:'a sibling that floats on hover beside a flow-root card, a spinner',start:'padding: 16px; display: flow-root;',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n@container (min-width: 1px) { .c2-never { color: red; } }\n.c2-sib3 { width: 100px; height: 12px; }\n.c2-sib3:hover { float: left; height: 300px; }\n',script:floated,point:onSib3,moving:'CSSAnimation:c2turn:running',withheld:true},
      {what:'a flex item beside the card\'s parent widening on hover, a spinner',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n@container (min-width: 1px) { .c2-never { color: red; } }\n:has(> .c2-wrap) { display: flex; width: 700px; }\n.c2-wrap { flex: 1 1 auto; min-width: 0; }\n.c2-sibp { flex: none; width: 40px; height: 12px; }\n.c2-sibp:hover { width: 500px; }\n',script:besideParent,point:onSibp,moving:'CSSAnimation:c2turn:running',withheld:true},
      // A state rule kept in force whose properties only paint the wrapper
      // it matches, but make that wrapper the containing block of the
      // absolutely positioned card: the card is half the wrapper's
      // width while hovered and half the grandparent's at rest; withheld.
      {what:'a filter the hover of the card\'s wrapper sets, the card absolutely positioned, a spinner',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n.c2-g { position: relative; width: 600px; }\n.c2-wrap { width: 300px; }\n.c2-g .destination-card.long-tail-card { position: absolute !important; left: 0; top: 0; width: 50% !important; }\n.c2-wrap:hover { filter: blur(0px); }\n',script:cbWrap,point:onCard,moving:'CSSAnimation:c2turn:running',withheld:true,selectHover:true},
      {what:'a backdrop filter the hover of the card\'s wrapper sets, the card absolutely positioned, a spinner',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n.c2-g { position: relative; width: 600px; }\n.c2-wrap { width: 300px; }\n.c2-g .destination-card.long-tail-card { position: absolute !important; left: 0; top: 0; width: 50% !important; }\n.c2-wrap:hover { backdrop-filter: blur(0px); }\n',script:cbWrap,point:onCard,moving:'CSSAnimation:c2turn:running',withheld:true,selectHover:true},
      {what:'a transform the hover of the card\'s wrapper sets, the card absolutely positioned, a spinner',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n.c2-g { position: relative; width: 600px; }\n.c2-wrap { width: 300px; }\n.c2-g .destination-card.long-tail-card { position: absolute !important; left: 0; top: 0; width: 50% !important; }\n.c2-wrap:hover { transform: translateX(0px); }\n',script:cbWrap,point:onCard,moving:'CSSAnimation:c2turn:running',withheld:true,selectHover:true},
      {what:'a will-change the hover of the card\'s wrapper sets, the card absolutely positioned, a spinner',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n.c2-g { position: relative; width: 600px; }\n.c2-wrap { width: 300px; }\n.c2-g .destination-card.long-tail-card { position: absolute !important; left: 0; top: 0; width: 50% !important; }\n.c2-wrap:hover { will-change: transform; }\n',script:cbWrap,point:onCard,moving:'CSSAnimation:c2turn:running',withheld:true,selectHover:true},
      // An animation a state rule kept in force starts is judged by what
      // its keyframes set: one of `font-size` on the card's wrapper
      // moves the card's `em` padding; every value of the card is withheld.
      {what:'an em padding under a font-size animation the hover of the card\'s wrapper starts, a spinner',start:'padding: 16px; padding-top: 1em; font-size: inherit !important;',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n@keyframes c2fs { from { font-size: 14px; } to { font-size: 30px; } }\n.c2-wrap { font-size: 14px; }\n.c2-wrap:hover { animation: c2fs 120s linear infinite; }\n',script:spinWrap,point:onCard,moving:'CSSAnimation:c2fs:running',withheld:true,ownWithheld:'padding-top',selectHover:true},
      // A state rule in a shadow tree, judged in its own tree:
      // the hover rule of an element in the open shadow tree of the item
      // beside the card, kept in force by a spinner in that tree, stretches
      // the card's row; withheld.
      {what:'a hover rule in the shadow tree of an item beside the card in a flex row, a spinner in that tree',css:':has(> .destination-card) { display: flex; align-items: stretch; }\n.c2-host { flex: none; }\n',script:shadowSib,point:onShadowIn,moving:'CSSAnimation:c2sturn:running',withheld:true},
      // A rule left in force that renames or stops an animation counts what
      // the animation it stops moves, not only the one it starts: the
      // card's width animation, which its hover renames to an opacity one;
      // a height animation a hovered wrapper renames. Withheld.
      {what:'the card\'s own width animation its hover renames to an opacity one',start:'padding: 16px;',css:'@keyframes c2grow { from { width: 200px; } to { width: 400px; } }\n@keyframes c2pulse { from { opacity: 1; } to { opacity: 0.5; } }\n.destination-card.long-tail-card { animation: c2grow 60s linear infinite; }\n.destination-card.long-tail-card:hover { animation-name: c2pulse; }\n',script:recorder,point:onCard,moving:'CSSAnimation:c2pulse:running',withheld:true,selectHover:true},
      {what:'the card\'s height animation the hover of its wrapper renames to an opacity one, a spinner',start:'padding: 16px;',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n@keyframes c2tall { from { height: 120px; } to { height: 260px; } }\n@keyframes c2pulse { from { opacity: 1; } to { opacity: 0.5; } }\n.destination-card.long-tail-card { animation: c2tall 60s linear infinite; }\n.c2-wrap:hover .destination-card.long-tail-card { animation-name: c2pulse; }\n',script:spinWrap,point:onCard,moving:'CSSAnimation:c2pulse:running',withheld:true,selectHover:true},
      // What cannot be resolved counts as everything: the hover of the
      // card's parent, kept in force by a spinner beside the card, sets
      // `transition: all`, an animation name no rule defines, or
      // an animation's play state on a page with a stylesheet it cannot
      // read; or an unnamed animation rule on a page whose keyframes
      // are in a shadow tree, one of them a font size. The card's own
      // 16px top padding, which no layout decides, is withheld. (Nothing
      // these rules set renders: `noState`.)
      {what:'transition: all the hover of the card\'s parent sets, a spinner beside the card',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n:has(> .destination-card):hover { transition: all 120s linear; }\n',script:spin,point:onCard,noState:true,moving:'CSSAnimation:c2turn:running',withheld:true,ownWithheld:'padding-top'},
      {what:'an animation name no rule defines the hover of the card\'s parent sets, a spinner beside the card',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n:has(> .destination-card):hover { animation-name: c2nosuch; }\n',script:spin,point:onCard,noState:true,moving:'CSSAnimation:c2turn:running',withheld:true,ownWithheld:'padding-top'},
      {what:'an animation play state the hover of the card\'s parent sets on a page with a stylesheet it cannot read, a spinner beside the card',css:'@keyframes c2turn { to { transform: rotate(360deg); } }\n.c2-spin { display: inline-block; animation: c2turn 120s linear infinite; }\n:has(> .destination-card):hover { animation-play-state: running; }\n',link:'/xfont.css',script:spin,point:onCard,noState:true,moving:'CSSAnimation:c2turn:running',withheld:true,ownWithheld:'padding-top'},
      {what:'an animation play state the hover of the card\'s parent sets, the keyframes in a shadow tree beside the card',css:':has(> .destination-card):hover { animation-play-state: running; }\n',script:shadowFrames,point:onCard,noState:true,moving:'CSSAnimation:c2sturn:running',withheld:true,ownWithheld:'padding-top'},
      // The same keyframes in a sheet the document adopts.
      {what:'an animation play state the hover of the card\'s parent sets, the keyframes in a sheet the document adopts',css:':has(> .destination-card):hover { animation-play-state: running; }\n',script:adoptedFrames,point:onCard,noState:true,moving:'CSSAnimation:c2aturn:running',withheld:true,ownWithheld:'padding-top'},
      // A keyframes rule that animates a custom property the card's top
      // padding reads: an unnamed animation rule of the card's
      // wrapper counts it, a custom property, so every value of the card is
      // withheld, its padding included. (The spinner's own keyframes only
      // paint.) And the same keyframes, and the spinner's, behind an
      // `@import` from the other host name, which cannot be read:
      // the keyframes are unknown, so every value is withheld.
      {what:'a custom property a keyframes rule animates, which the card\'s padding reads, under an unnamed animation rule the hover of its wrapper sets',start:'padding: 16px; padding-top: var(--c2pad, 14px);',css:'@keyframes c2blink { to { opacity: 0.5; } }\n@keyframes c2var { from { --c2pad: 10px; } to { --c2pad: 30px; } }\n.c2-spin { display: inline-block; animation: c2blink 120s linear infinite; }\n.c2-wrap:hover { animation-play-state: running; }\n',script:spinWrap,point:onCard,noState:true,moving:'CSSAnimation:c2blink:running',withheld:true,ownWithheld:'padding-top'},
      {what:'the same keyframes behind an @import from another origin',start:'padding: 16px; padding-top: var(--c2pad, 14px);',css:'.c2-spin { display: inline-block; animation: c2xblink 120s linear infinite; }\n.c2-wrap:hover { animation-play-state: running; }\n',sameLink:'/c2imp.css',script:spinWrap,point:onCard,noState:true,moving:'CSSAnimation:c2xblink:running',withheld:true,ownWithheld:'padding-top'},
      {what:'page code and resources around a running transition',css:'.destination-card > * { transition: padding-top 120s linear; }\n.destination-card:hover > * { padding-top: 40px; }\n',script:inert,point:onCard,moving:'CSSTransition:padding-top:running',withheld:true,inert:true}]){
      console.log('case:',c.what);
      // The selecting click hovers the card: its own hover rule changes its
      // sides and starts its transition (`selectExactly`).
      await open(c.start||'padding: 16px;',c.css||'',false,false,'',c.link?otherOrigin+c.link:(c.sameLink?origin+c.sameLink:''),c.script||'','','',{onCard:true,hover:!!c.selectHover,moving:!!c.selectHover});
      if(c.realm)assert.equal(await card().evaluate(()=>window.__c2realm),c.realm,c.what+': the wrappers are the editor realm\'s');
      if(c.reload){
        const wrapped=()=>p.evaluate(()=>{const f=Element.prototype.attachShadow;return {wrapped:!/\[native code\]/.test(String(f)),editorRealm:f.constructor===Function};});
        assert.deepEqual(await wrapped(),{wrapped:true,editorRealm:true},c.what+': the editor\'s attachShadow is wrapped, in the editor\'s realm');
        await card().evaluate(()=>{window.__c2replaced=true;});
        await p.evaluate((csp)=>{window.__c2attach=Element.prototype.attachShadow;const f=document.querySelector('iframe[title="Editable component preview"]');f.srcdoc=(csp?f.srcdoc.replace(/<head([^>]*)>/i,'<head$1><meta http-equiv="Content-Security-Policy" content="script-src \'unsafe-inline\' \'self\'">'):f.srcdoc)+'\n';},c.reload==='csp');
        await assertPoll(()=>card().evaluate(()=>document.readyState==='complete'&&!window.__c2replaced&&!!window.__c2events).catch(()=>false),true,c.what+': the preview reloaded');
        await p.waitForTimeout(500);
        assert.equal(await p.evaluate(()=>Element.prototype.attachShadow===window.__c2attach),true,c.what+': the reload wraps the editor\'s attachShadow no further');
        assert.deepEqual(await wrapped(),{wrapped:true,editorRealm:true},c.what+': still in the editor\'s realm');
        if(c.reload==='csp')assert.deepEqual(await card().evaluate(()=>({evalInPage:window.__c2eval,wrapped:!/\[native code\]/.test(String(Element.prototype.attachShadow))})),{evalInPage:'refused',wrapped:true},c.what+': the policy refuses eval, and the preview\'s attachShadow is wrapped');
        await selectExactly(false,false,{x:3,y:3});
      }
      // At rest: the pointer off the preview, and the card's size steady
      // (a transition the selecting click set going has ended).
      await p.mouse.move(2,2);
      let still=await look();
      for(const deadline=Date.now()+20000;Date.now()<deadline;){await p.waitForTimeout(500);const now=await look();if(now===still)break;still=now;}
      const rest=await size();
      await pointTo(c.point);
      // The pointer's state first, then what a class or a popover sets
      // going (a class set on an element its state still hides starts no
      // transition).
      // (A hover that changes only `transition-property` shows nothing: its
      // row is judged once the class has set the transition going.)
      if(c.point!==offPreview&&!c.quiet&&!c.noState)await assertPoll(async()=>(await look())!==still,true,c.what+': the state renders');
      if(c.go)await childClass(c.go);
      if(c.goInner)await card().evaluate((n,cls)=>{const i=n.querySelector('.c2-inner');getComputedStyle(i).transform;i.classList.add(cls);getComputedStyle(i).transform;},c.goInner);
      if(c.popover)await card().evaluate(()=>document.getElementById('c2pp').showPopover());
      if(c.twinOff)await card().evaluate((n,cls)=>{const t=document.querySelector('.c2-twin');getComputedStyle(t).paddingLeft;t.classList.remove(cls);getComputedStyle(t).paddingLeft;},c.twinOff);
      if((c.point===offPreview||c.quiet)&&!c.noState)await assertPoll(async()=>(await look())!==still,true,c.what+': the state renders');
      if(c.moving)await p.waitForTimeout(600);
      // The pointer leaves while the transition runs (it reverses from
      // where it was) and comes back (it turns again): the transition now
      // starts from a value on the way, not from the value at rest.
      if(c.again){await p.mouse.move(2,2);await p.waitForTimeout(300);await pointTo(c.point);await p.waitForTimeout(300);}
      const shown=await size();
      const before=await blocks();
      const running=await snapshot();
      if(c.moving)assert.ok(running.includes(c.moving),c.what+': runs before the capture: '+running.join(', '));
      const pings=c2pings.length;
      if(c.inert){await p.waitForTimeout(500);assert.ok(c2pings.some(x=>/c2ping-img/.test(x))&&c2pings.some(x=>/c2ping-preload/.test(x)),c.what+': the page itself requested its image and preload: '+c2pings.join(', '));assert.ok((await card().evaluate(()=>window.__c2handlers.slice())).includes('iframe'),c.what+': the page itself ran its frame\'s handler');await card().evaluate(()=>{window.__c2handlers.length=0;});await p.evaluate(()=>{window.__c2handlers=[];});}
      await recapture();
      await p.waitForTimeout(500);
      const captured=(await atRest('height')).value;
      if(c.withheld){
        assert.equal(captured,'',c.what+': the captured height is withheld (the state renders '+shown+')');
        assert.equal(await heightRow().inputValue(),'',c.what+': the Height row is empty');
        assert.equal((await atRest('width')||{value:'?'}).value,'',c.what+': the captured width is withheld');
        assert.equal(await drawnBox(),'',c.what+': the drawn box is withheld');
        assert.ok(/^Not measured: /.test(await unmeasured('height')||''),c.what+': the height says why it was not read: '+(await unmeasured('height')));
        // In words on the row itself, not only in a tooltip.
        const said=p.locator('[data-property-row-css-property="height"] [data-property-row-message]').first();
        assert.equal(((await said.textContent())||'').trim(),await unmeasured('height'),c.what+': the Height row says why');
        assert.ok(await said.isVisible(),c.what+': the reason is visible on the Height row');
      }else if(!c.atItsEnd){
        assert.equal(captured,rest,c.what+': the captured height is the height at rest ('+rest+'; the state renders '+shown+')');
        assert.equal(await heightRow().inputValue(),String(parseFloat(rest)),c.what+': the Height row');
        assert.ok(/^box=\d+x\d+$/.test(await drawnBox()),c.what+': the drawn box is read: '+(await drawnBox()));
      }
      if(c.ownWithheld){
        assert.equal((await atRest(c.ownWithheld)).value,'',c.what+': the card\'s own '+c.ownWithheld+' is withheld');
        assert.ok(/^Not measured: /.test(await unmeasured(c.ownWithheld)||''),c.what+': it says why');
      }
      for(const name of c.paintWithheld||[]){
        const got=await atRest(name);
        assert.ok(got&&got.value==='',c.what+': the card\'s '+name+' is withheld: '+JSON.stringify(got));
        assert.ok(/^Not measured: /.test(await unmeasured(name)||''),c.what+': its '+name+' says why');
      }
      if(c.ownPadding){
        assert.equal((await atRest('padding-top')).value,c.ownPadding,c.what+': the captured padding-top is the card\'s at rest');
        assert.equal(await field('Padding top').inputValue(),String(parseFloat(c.ownPadding)),c.what+': the Padding top field');
      }
      const after=await blocks();
      delete before.sides;delete after.sides;
      if(c.moving){delete before.animations;delete after.animations;}
      assert.deepEqual(after,before,c.what+': the capture changed the preview');
      const later=await since();
      assert.deepEqual(later,{running:running.map(()=>'running'),present:running.map(()=>true),drift:running.map(()=>true),effect:running.map(()=>true),events:[]},c.what+': every animation runs on as it did ('+running.join(', ')+')');
      if(c.inert){
        await p.waitForTimeout(800);
        assert.deepEqual(await card().evaluate(()=>window.__c2handlers.slice()),[],c.what+': no page handler ran');
        assert.deepEqual(await p.evaluate(()=>(window.__c2handlers||[]).slice()),[],c.what+': no page handler ran in the editor\'s window');
        assert.deepEqual(c2pings.slice(pings),[],c.what+': no request was made');
      }
      if(c.atItsEnd){
        // Where a transition no state rule started ends is the page at
        // rest: the capture read the size it has once the transition has
        // ended.
        // (The transitions run for 120 s, so they are finished here, after
        // every check of what the capture left running.)
        await card().evaluate(n=>{for(const a of n.firstElementChild.getAnimations())a.finish();});
        let end=await size();
        for(const deadline=Date.now()+20000;Date.now()<deadline;){await p.waitForTimeout(500);const now=await size();if(now===end&&(await card().evaluate(n=>n.firstElementChild.getAnimations().length))===0)break;end=now;}
        assert.equal(captured,end,c.what+': the captured height is where the transition ends ('+end+'; the state renders '+shown+')');
      }
      cases.push((c.withheld?'withheld':'read at rest')+', and every animation runs on, under '+c.what);
    }
  }

  assert.deepEqual(errors,[]);
  console.log('Shorthand order GUI passed:',pub,cases.length);
} finally {
  if(browser)await browser.close();
  await new Promise(resolve=>server.close(resolve));
}
