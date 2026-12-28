/** A CSS value typed into a row of the packaged editor example: a wrong one is
 * refused beside the control, which shows the old value again, and nothing is
 * written; a valid one reaches the source and the preview; undo restores both.
 * A ratio with a zero is written too, with a note that it has no effect.
 *
 * The real packaged editor (`just editor-build`) with its example writer, over
 * the example's stylesheet. Physical pointer and keyboard; nothing is mocked.
 * The page clock is Playwright's, advanced to fire each save.
 */
import {spawn} from 'node:child_process';
import {mkdtempSync,writeFileSync} from 'node:fs';
import {createServer} from 'node:net';
import {chromium} from '../node_modules/playwright/index.mjs';
import assert from 'node:assert/strict';
import path from 'node:path';
import {tmpdir} from 'node:os';
import {fileURLToPath} from 'node:url';
const repo=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..');
const root=mkdtempSync(path.join(process.env.ISONIM_POPUP_ARTIFACTS||tmpdir(),'css-values-'));
const port=process.env.ISONIM_GUI_PORT?Number(process.env.ISONIM_GUI_PORT):await new Promise((resolve,reject)=>{const probe=createServer();probe.once('error',reject);probe.listen(0,'127.0.0.1',()=>{const {port}=probe.address();probe.close(()=>resolve(port));});});
const server=spawn(process.execPath,[repo+'/tests/browser/tools/static_server.mjs',repo+'/build/editor',String(port)],{stdio:'ignore'});
const proof={head:process.env.ISONIM_TEST_HEAD||'working copy',sourceState:process.env.ISONIM_TEST_SOURCE_STATE||'working copy',steps:[],errors:[]};
const record=()=>writeFileSync(root+'/proof.json',JSON.stringify(proof,null,2));
let browser;
try{
 const origin='http://127.0.0.1:'+port;
 for(let a=0;;a++){try{if((await fetch(origin+'/index.html')).ok)break;}catch(e){if(a>100)throw e;}await new Promise(r=>setTimeout(r,100));}
 const chromeEnv={...process.env};delete chromeEnv.LD_LIBRARY_PATH;
 browser=await chromium.launch({headless:true,env:chromeEnv,executablePath:process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE});
 const page=await browser.newPage({viewport:{width:1440,height:900}});page.setDefaultTimeout(60000);
 page.on('pageerror',e=>proof.errors.push(e.message));
 await page.clock.install();
 await page.goto(origin+'/');
 await page.getByRole('button',{name:'Open Components section'}).click();
 await page.getByRole('button',{name:'Toggle DestinationCard stories'}).click();
 await page.locator('[aria-label="Select story DestinationCard / Default"]').click();
 await page.locator('[aria-label="Preview mode"]').getByRole('button',{name:'Switch to edit mode',exact:true}).click();
 await page.frameLocator('iframe[title="Editable component preview"]').locator('[data-testid="component-edit-preview"]').click();
 const file='examples/wanderlust/design-system/foundations.css';
 const source=()=>page.evaluate(f=>(window.__isonimDemoSources||{})[f],file);
 const row=page.locator('[data-property-row="aspect-ratio"]').first();
 await row.waitFor({state:'visible'});
 // The page exposes the source on its first read: the row's actions menu
 // reads it.
 await row.locator('[data-property-row-field-label="true"]').click({button:'right'});
 await page.keyboard.press('Escape');
 const input=row.locator('[data-property-row-input="true"]');
 const message=row.locator('[data-property-row-message="true"]');
 const note=row.locator('[data-property-row-note="true"]');
 const shown=()=>page.frameLocator('iframe[title="Editable component preview"]').locator('[data-testid="component-edit-preview"]').evaluate(node=>{const card=node.matches('.long-tail-card')?node:node.querySelector('.long-tail-card')||node;return getComputedStyle(card).aspectRatio;});
 const type=async value=>{await input.click();await input.fill(value);await input.press('Enter');await page.clock.runFor(1500);};
 const noteText=async()=>await note.isVisible()?(await note.textContent()).trim():'';
 const original=await source();
 assert(original&&original.includes(' aspect-ratio: auto;'),'the example source is exposed');
 const withRatio=value=>original.replace(' aspect-ratio: auto;',' aspect-ratio: '+value+';');
 const before=await shown();
 for(const [value,words] of [['16 / banana',"cannot take 'banana' after '16 /'"],['16 / 9 / 4',"cannot take '/' after '16 / 9'. It takes auto there."],['-1','cannot be negative']]){
  await type(value);
  assert(await message.isVisible(),value+': the reason is shown');
  assert((await message.textContent()).includes(words),value+': '+await message.textContent());
  assert.equal(await source(),original,value+': nothing is written');
  assert.equal(await shown(),before,value+': the preview is as it was');
  await page.evaluate(()=>document.activeElement?.blur());
  assert.equal(await input.inputValue(),'auto',value+': the control shows the old value again');
  proof.steps.push({refused:value});record();
 }
 await type('4 / 3');
 assert.equal(await source(),withRatio('4 / 3'),'a valid value is written as typed');
 assert.equal(await message.isVisible(),false,'the reason is gone');
 assert.equal(await noteText(),'','an ordinary ratio has no note');
 assert.equal(await shown(),'4 / 3','the preview shows it');
 proof.steps.push({written:'4 / 3'});record();
 await type('0 / 1');
 assert.equal(await source(),withRatio('0 / 1'),'a ratio with a zero is written');
 assert.equal(await noteText(),'This ratio has no effect: it behaves as auto.');
 assert.equal(await message.isVisible(),false,'and is not refused');
 await row.screenshot({path:root+'/note.png'});
 proof.steps.push({noted:'0 / 1'});record();
 await page.evaluate(()=>document.activeElement?.blur());
 for(const [value,text] of [['4 / 3',withRatio('4 / 3')],['auto',original]]){
  await page.keyboard.press('ControlOrMeta+Z');await page.clock.runFor(1500);
  assert.equal(await source(),text,'undo restores '+value);
  assert.equal(await input.inputValue(),value,'the control shows '+value);
  assert.equal(await noteText(),'','the note is gone');
 }
 assert.equal(await shown(),before,'undo restores the preview');
 assert.deepEqual(proof.errors,[]);
 proof.result='PASS';record();
 console.log('Editor CSS values GUI passed: '+root+' '+proof.steps.length);
}catch(e){proof.result='FAIL: '+e.message;record();console.error('Editor CSS values GUI FAILED:',e.message);process.exitCode=1;}
finally{if(browser)await browser.close();server.kill('SIGTERM');}
