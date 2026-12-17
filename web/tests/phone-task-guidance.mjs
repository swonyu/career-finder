import assert from 'node:assert/strict';
import { productionRead } from './phone-read-test-helpers.mjs';
import test from 'node:test';
import fs from 'node:fs';
import vm from 'node:vm';
import ts from 'typescript';
import React from 'react';
import {renderToStaticMarkup} from 'react-dom/server';

const read = path => fs.readFileSync(new URL('../'+path, import.meta.url), 'utf8');
const catalog = JSON.parse(read('app/i18n/messages.ar.json'));
const core={exports:{},Intl,require:name=>{assert.equal(name,'./messages.ar.json');return catalog;}};
vm.runInNewContext(ts.transpileModule(read('app/i18n/core.ts'),{compilerOptions:{target:ts.ScriptTarget.ES2022,module:ts.ModuleKind.CommonJS,esModuleInterop:true}}).outputText,core);
const translate = language => (text,values=[])=>core.exports.translate(text,language,values);
const source = read('app/phone/PhoneApp.tsx');
const tree = ts.createSourceFile('PhoneApp.tsx',source,ts.ScriptTarget.Latest,true,ts.ScriptKind.TSX);
function nodes(root,predicate){const found=[];function visit(node){if(predicate(node))found.push(node);ts.forEachChild(node,visit);}visit(root);return found;}
function compile(code,context){vm.runInNewContext(ts.transpileModule(code,{compilerOptions:{target:ts.ScriptTarget.ES2022,module:ts.ModuleKind.None,jsx:ts.JsxEmit.React}}).outputText,context);return context;}
function declaration(path,name){const code=read(path),ast=ts.createSourceFile(path,code,ts.ScriptTarget.Latest,true,ts.ScriptKind.TSX);const node=nodes(ast,node=>ts.isFunctionDeclaration(node)&&node.name?.text===name)[0];assert(node);return node.getText(ast).replace(/^export /,'');}
const rightsScope = nodes(tree,node=>ts.isVariableDeclaration(node)&&node.name.getText(tree)==='rightsScope')[0]?.initializer?.kind === ts.SyntaxKind.TrueKeyword;
assert.equal(rightsScope,true);
const icon = ()=>null;
function fixture(language='en',overrides={}){
  let completeNotice;
  const noticePromise=new Promise(resolve=>{completeNotice=resolve;});
  const ctx={...productionRead,rightsScope,cannotSave:false,openAddJob:()=>{ctx.dialog='add';},React,t:translate(language),language,useI18n:()=>({language,t:translate(language)}),formatNumber:value=>new Intl.NumberFormat(language).format(value),ListChecks:icon,FileText:icon,ArrowRight:icon,Copy:icon,profile:{firstName:'Maya',lastName:'Faris',email:'maya@example.invalid',phone:'',linkedin:'',website:'',resume:null},account:null,workspace:null,autoSearch:null,jobs:[],records:[],checkingIdentity:false,locked:false,tab:'apply',noticePromise,setSavedQuery:value=>ctx.query=value,setSavedFilter:value=>ctx.view=value,setSavedStage:value=>ctx.stage=value,navigate:value=>ctx.destination=value,SignInOptions:()=>React.createElement('div',null,'Optional sign-in'),useState:initial=>[initial,value=>{ctx.notice=value;completeNotice(value);}],...overrides};
  compile(declaration('app/phone/ApplicationGuide.tsx','ApplicationGuide')+';globalThis.ApplicationGuide=ApplicationGuide;',ctx);
  return ctx;
}
const apply=nodes(tree,node=>ts.isJsxExpression(node)&&node.getText(tree).startsWith('{!checkingIdentity && !locked && tab === "apply"'))[0];assert(apply);
function appView(ctx){compile('globalThis.result=('+apply.expression.getText(tree)+');',ctx);return ctx.result;}
function descendants(node){if(!node||typeof node!=='object')return[];return[node,...React.Children.toArray(node.props?.children).flatMap(descendants)];}

test('the phone skip link moves focus into the current tab without replacing its route', () => {
  const link = nodes(tree, node => ts.isJsxElement(node) && node.openingElement.tagName.getText(tree) === 'a' &&
    node.openingElement.attributes.getText(tree).includes('className="skip-link"'))[0];
  const context = compile('globalThis.link = (' + link.getText(tree) + ');', {React, t: text => text});
  const target = nodes(tree, node => ts.isJsxOpeningElement(node) && node.tagName.getText(tree) === 'main')[0];
  const attributes = target.attributes.getText(tree);
  assert.match(attributes, /id="phone-main"/);
  assert.match(attributes, /tabIndex=\{-1\}/);
  let focused = false, prevented = false;
  context.link.props.onClick({
    currentTarget: {ownerDocument: {getElementById(id) {
      assert.equal('#' + id, context.link.props.href);
      return {focus() { focused = true; }};
    }}},
    preventDefault() { prevented = true; },
  });
  assert(focused && prevented);
});

test('the actual guest Apply route offers manual work before optional sign-in and resets stale Saved filters',()=>{
  for(const recordKind of ['none','bookmark','record']){
    const hasJobs=recordKind!=='none';
    const ctx=fixture('en',{jobs:recordKind==='bookmark'?[{id:'synthetic-job'}]:[],records:recordKind==='record'?[{identity:'https://example.com/job'}]:[],query:'old search',view:'followups',stage:'closed'});
    const view=appView(ctx),guide=descendants(view).find(node=>node.type===ctx.ApplicationGuide);assert(guide);
    const html=renderToStaticMarkup(view);assert(html.indexOf('Apply on the employer')<html.indexOf('Optional sign-in'));assert(!html.includes('Auto Apply unavailable'));
    guide.props.onJobs();
    if(hasJobs){assert.equal(ctx.destination,'saved');assert.equal(ctx.query,'');assert.equal(ctx.view,'all');assert.equal(ctx.stage,'all');}
    else{assert.equal(ctx.dialog,'add');assert.equal(ctx.destination,undefined);assert.equal(ctx.query,'old search');assert.equal(ctx.view,'followups');assert.equal(ctx.stage,'closed');}
    guide.props.onProfile();assert.equal(ctx.destination,'profile');
  }
});

test('the rights notice and manual-link actions stay localized and respect disabled state',()=>{
  for(const language of ['en','ar'])for(const disabled of [false,true]){
    let adds=0;
    const ctx=fixture(language,{cannotSave:disabled});
    const card={...ctx,disabled,add:()=>{adds++;}};
    compile(declaration('app/phone/PhoneApp.tsx','RightsScopedSearchOptions')+';globalThis.options=RightsScopedSearchOptions({onAdd:add,disabled});',card);
    const button=descendants(card.options).find(node=>node.type==='button');
    assert.equal(button.props.disabled,disabled);
    assert.equal(button.props.children,translate(language)('Add job link'));
    assert(renderToStaticMarkup(card.options).includes(language==='ar'?'مراجعة حقوق عرض المصادر':'source display rights'));
    if(!disabled){button.props.onClick();assert.equal(adds,1);}
    const view=appView(ctx),guide=descendants(view).find(node=>node.type===ctx.ApplicationGuide);
    assert.equal(guide.props.searchUnavailable,true);assert.equal(guide.props.addDisabled,disabled);
    const action=descendants(ctx.ApplicationGuide(guide.props)).find(node=>node.type==='button'&&node.props.className==='button primary full');
    assert.equal(action.props.disabled,disabled);assert.equal(action.props.children[0],translate(language)('Add job link'));
  }
});

test('guest guidance is localized, retains a real CV filename and does not label it as a submitted application',()=>{
  const ctx=fixture('ar');ctx.profile.resume={name:'Maya-CV-2026.pdf'};
  const html=renderToStaticMarkup(appView(ctx));
  for(const text of ['التقديم على موقع جهة العمل','مراجعة الملف الشخصي والسيرة الذاتية','Maya-CV-2026.pdf','لا يُعد تأكيدًا من جهة العمل','راجع خيارات الموافقة'])assert(html.includes(text),text);
  assert(!html.includes('Check your CV'));assert(!html.includes('Submission confirmed'));
});

test('the first-search language switch is reachable in the header and reports a failed preference save',()=>{
  const header=nodes(tree,node=>ts.isJsxElement(node)&&node.openingElement.tagName.getText(tree)==='header')[0];assert(header);
  for(const language of ['en','ar']){
    const changes=[],notices=[];
    const ctx={React,language,t:translate(language),account:null,tab:'search',BrandMark:icon,Settings2:icon,setDialog:()=>{},navigate:()=>{},setLanguagePreference:value=>{changes.push(value);return false;},setNotice:value=>notices.push(value)};
    compile('globalThis.header=('+header.getText(tree)+');',ctx);
    const button=descendants(ctx.header).find(node=>node.type==='button'&&node.props['aria-label']===translate(language)(language==='ar'?'Switch to English':'Switch to Arabic'));
    assert(button);assert.equal(button.props.lang,language==='ar'?'en':'ar');assert.equal(button.props.type,'button');
    button.props.onClick();assert.deepEqual(changes,[language==='ar'?'en':'ar']);assert.equal(notices.length,1);assert.equal(notices[0].error,true);
  }
});

test('empty search results open employer-board choices and focus their summary in both languages',()=>{
  const expression=nodes(tree,node=>ts.isVariableDeclaration(node)&&node.name.getText(tree)==='chooseEmployerBoards')[0].initializer.getText(tree);
  for(const language of ['en','ar']){
    let focused=false;
    const details={open:false,querySelector(selector){assert.equal(selector,'summary');return{focus(){focused=true;}}}};
    const ctx=fixture(language,{searchOptions:{current:details}});
    compile('globalThis.chooseEmployerBoards='+expression+';'+declaration('app/phone/PhoneApp.tsx','DiscoveryEmptyState')+';globalThis.empty=DiscoveryEmptyState({status:"complete",busy:false,onChooseBoards:chooseEmployerBoards});',ctx);
    const button=descendants(ctx.empty).find(node=>node.type==='button');assert(button);
    assert.equal(button.props.children,translate(language)('Choose employer boards'));
    button.props.onClick();assert.equal(details.open,true);assert.equal(focused,true);
  }
});

test('Profile names browser-only, divergent and last-checked online states without hiding export settings',()=>{
  const context=nodes(tree,node=>ts.isJsxElement(node)&&node.openingElement.attributes.properties.some(p=>ts.isJsxAttribute(p)&&p.name.text==='className'&&p.initializer?.text==='profile-context'))[0];assert(context);
  const cases=[
    {workspace:null,profilesDiffer:null,formChanged:false,text:'Phone draft only.'},
    {workspace:{workspaceId:'synthetic'},profilesDiffer:true,formChanged:false,text:'not confirmed online'},
    {workspace:{workspaceId:'synthetic'},profilesDiffer:false,formChanged:false,text:'last checked online profile'},
  ];
  for(const values of cases){
    const destinations=[];
    const ctx={React,t:translate('en'),ShieldCheck:icon,ChevronRight:icon,navigate:value=>destinations.push(value),...values};
    compile('globalThis.context=('+context.getText(tree)+');',ctx);
    const html=renderToStaticMarkup(ctx.context);assert(html.includes(values.text),values.text);
    assert(html.includes('Data and recovery settings'));
    descendants(ctx.context).find(node=>node.type==='button').props.onClick();assert.deepEqual(destinations,['settings']);
  }
});

test('synthetic and uncertain receipt IDs are not presented as employer references',()=>{
  const expression=nodes(tree,node=>ts.isJsxExpression(node)&&node.getText(tree).startsWith('{receipt.state === "confirmed" && receipt.applicationId && receipt.applicationId.trim().length > 0 && !hasUnpairedText(receipt.applicationId) && <p'))[0].expression.getText(tree);
  const predicate=nodes(tree,node=>ts.isVariableDeclaration(node)&&node.name.getText(tree)==='isConfirmedLiveReceipt')[0].initializer.getText(tree);
  for(const [receipt,label] of [
    [{state:'confirmed',mode:'test',evidenceMode:'test',applicationId:'synthetic-123'},'Test reference (not sent):'],
    [{state:'uncertain',mode:'local',evidenceMode:'live',applicationId:'unconfirmed-123'},null],
    [{state:'confirmed',mode:'local',evidenceMode:'live',applicationId:'accepted-123'},'Employer reference:'],
    [{state:'confirmed',mode:'local',evidenceMode:'live',applicationId:'   '},null],
  ]){
    for(const language of ['en','ar']){
      const ctx={React,receipt,t:translate(language),displayHistoricalText:productionRead.displayHistoricalText,hasUnpairedText:productionRead.hasUnpairedText};
      compile('globalThis.isConfirmedLiveReceipt='+predicate+';globalThis.reference=('+expression+');',ctx);
      const html=renderToStaticMarkup(ctx.reference);
      if(label===null){assert.equal(html,'');continue;}
      assert(html.includes(translate(language)(label)));assert(html.includes(receipt.applicationId));
      if(label!=='Employer reference:')assert(!html.includes(translate(language)('Employer reference:')));
    }
  }
});

test('account revalidation and lock keep the complete Apply subtree, including CV metadata, hidden',()=>{
  for(const flag of ['checkingIdentity','locked']){
    const ctx=fixture('en',{[flag]:true});ctx.profile.resume={name:'private-synthetic.pdf'};
    assert.equal(renderToStaticMarkup(appView(ctx)),'');
  }
});

test('saved profile role shortcuts change only the explicit keyword field and never start a search',()=>{
  const expression=nodes(tree,node=>ts.isVariableDeclaration(node)&&node.name.getText(tree)==='savedRoleSuggestions')[0].initializer.getText(tree);
  const shortcut=nodes(tree,node=>ts.isJsxElement(node)&&node.openingElement.attributes.properties.some(p=>ts.isJsxAttribute(p)&&p.name.text==='className'&&p.initializer?.text==='phone-profile-search'))[0].getText(tree);
  const ctx=fixture('ar',{snapshot:{profile:{targetRoles:['  Analyst  ','Analyst','ممرّض','Designer','Sales','']}},filters:{query:'old',location:'Riyadh',remoteOnly:true,sources:['lever:global:synthetic']},setFilters:value=>ctx.changed=value});
  ctx.filterDraftRef = {current:ctx.filters}; ctx.snapshotRef = {current:ctx.snapshot};
  compile(declaration('app/phone/PhoneApp.tsx','editFilter')+';globalThis.savedRoleSuggestions='+expression+';globalThis.shortcut=('+shortcut+');',ctx);
  assert.deepEqual(Array.from(ctx.savedRoleSuggestions),['Analyst','ممرّض','Designer']);
  const buttons=descendants(ctx.shortcut).filter(node=>node.type==='button');assert.equal(buttons.length,3);
  buttons[1].props.onClick();assert.equal(ctx.changed.query,'ممرّض');assert.equal(ctx.changed.location,'Riyadh');assert.equal(ctx.changed.remoteOnly,true);assert.equal(ctx.changed.sources,ctx.filters.sources);
});

test('contact reuse exposes only chosen contact fields and copies the exact chosen value',async()=>{
  const writes=[];const ctx=fixture('en',{navigator:{clipboard:{writeText:async value=>{writes.push(value);}}}});
  ctx.profile={...ctx.profile,phone:'+966 50 123 4567',resume:{name:'private.pdf',dataBase64:'PRIVATE_PDF_BYTES'},targetRoles:['Private target']};
  compile(declaration('app/phone/ProfileReuse.tsx','ProfileReuse')+';globalThis.reuse=ProfileReuse({profile});',ctx);
  const html=renderToStaticMarkup(ctx.reuse);assert(!html.includes('PRIVATE_PDF_BYTES'));assert(!html.includes('Private target'));assert(!html.includes('private.pdf'));
  const button=descendants(ctx.reuse).find(node=>node.type==='button'&&node.props['aria-label']==='Copy Email');assert(button);button.props.onClick();await ctx.noticePromise;
  assert.deepEqual(writes,['maya@example.invalid']);assert.match(ctx.notice,/Copied/);
});

test('clipboard denial leaves selectable details available with a recovery message',async()=>{
  const ctx=fixture('ar',{navigator:{clipboard:{writeText:async()=>{throw Error('Synthetic denied');}}}});
  compile(declaration('app/phone/ProfileReuse.tsx','ProfileReuse')+';globalThis.reuse=ProfileReuse({profile});',ctx);
  const button=descendants(ctx.reuse).find(node=>node.type==='button');button.props.onClick();await ctx.noticePromise;
  assert.match(ctx.notice,/Copy is unavailable/);assert(renderToStaticMarkup(ctx.reuse).includes('maya@example.invalid'));assert.equal(ctx.profile.email,'maya@example.invalid');
});

test('job actions name the employer and location of same-title openings in both languages',()=>{
  for(const language of ['en','ar']){
    const ctx=fixture(language,{ArrowUpRight:icon,Bookmark:icon});
    for(const location of ['Amman','Toronto','']){
      ctx.job={title:'محلل / Analyst',company:'Synthetic employer',url:'https://example.com/careers/'+(location||'remote'),location,sourceName:'Example board'};
      compile(declaration('app/phone/components.tsx','JobCard')+';globalThis.card=JobCard({job,saved:false,onSave:()=>{},onDetails:()=>{}});',ctx);
      const actions=descendants(ctx.card).filter(node=>node.type==='button'||node.type==='a');
      assert.equal(actions.length,4);
      for(const {props} of actions){
        const label=props['aria-label'];
        for(const field of [ctx.job.title,ctx.job.company,location].filter(Boolean))assert(label.includes(field));
        assert(!label.trimEnd().endsWith('·'));
      }
      const anchor=actions.find(node=>node.type==='a');
      const visible=React.Children.toArray(anchor.props.children).filter(value=>typeof value==='string').join('').trim();
      assert(visible);assert(anchor.props['aria-label'].includes(visible));assert.equal(anchor.props.href,ctx.job.url);
      assert.equal(anchor.props.rel,'noopener noreferrer');
    }
  }
});

// Exercise the real correction handler and edit function. The DOM port models
// removal of the focused confirmation button, as observed in the live browser.
function correctionFocusFixture(){
  const code=read('app/phone/components.tsx'),ast=ts.createSourceFile('components.tsx',code,ts.ScriptTarget.Latest,true,ts.ScriptKind.TSX);
  const component=nodes(ast,node=>ts.isFunctionDeclaration(node)&&node.name?.text==='RecordEditor')[0];
  const initializer=name=>nodes(component,node=>ts.isVariableDeclaration(node)&&node.name.getText(ast)===name)[0].initializer.getText(ast);
  const frames=[],focusCalls=[];
  const body={isConnected:true},html={isConnected:true},other={isConnected:true};
  const document={body,documentElement:html,activeElement:null,focused:true,hasFocus(){return this.focused;}};
  const dialog={open:true},form={isConnected:true,closest(selector){assert.equal(selector,'dialog');return dialog;},contains(node){return node.ownerForm===form;}};
  const field={isConnected:true,ownerForm:form,disabled:false,hidden:false,matches(selector){assert.equal(selector,':disabled');return this.disabled;},closest(selector){assert.equal(selector,'[hidden], [inert]');return this.hidden?form:null;},focus(options){focusCalls.push(options);document.activeElement=this;}};
  const button={isConnected:true,form,ownerDocument:document};document.activeElement=button;
  const record=Object.freeze({stage:'applied',note:'Saved note',followUpDate:'2026-11-30',appliedElsewhere:true});
  const ctx={record,draft:{...record,stage:'saved',note:'Unfinished note متابعة'},stageInput:{current:field},requestAnimationFrame:callback=>frames.push(callback),setDraft:value=>ctx.draft=value,onDraftChange:value=>ctx.reported=value,setConfirmClear:value=>ctx.confirm=value};
  compile('globalThis.edit='+initializer('edit')+';globalThis.keepAppliedRecord='+initializer('keepAppliedRecord')+';',ctx);
  const activate=()=>{ctx.keepAppliedRecord(button);button.isConnected=false;document.activeElement=body;};
  const flush=()=>{assert.equal(frames.length,1);frames.shift()();};
  return {document,body,html,other,dialog,form,field,button,record,ctx,focusCalls,activate,flush};
}

test('cancelling an applied-mark correction restores Stage after removal and preserves other draft fields',()=>{
  const h=correctionFocusFixture();h.activate();assert.equal(h.document.activeElement,h.body);assert.equal(h.focusCalls.length,0);
  assert.equal(h.ctx.draft.stage,'applied');assert.equal(h.ctx.draft.note,'Unfinished note متابعة');assert.equal(h.ctx.draft.followUpDate,'2026-11-30');assert.equal(h.ctx.draft.appliedElsewhere,true);assert.equal(h.ctx.confirm,false);
  h.flush();assert.equal(h.document.activeElement,h.field);assert.equal(h.focusCalls[0].preventScroll,false);assert.equal(h.record.note,'Saved note');
});

test('correction focus recovery leaves another chosen control, an inactive window and closed or replaced editors alone',()=>{
  for(const mode of ['other-focus','inactive','closed','removed-form','removed-field','moved-field','disabled','hidden']){
    const h=correctionFocusFixture();h.activate();
    if(mode==='other-focus')h.document.activeElement=h.other;
    if(mode==='inactive')h.document.focused=false;
    if(mode==='closed')h.dialog.open=false;
    if(mode==='removed-form')h.form.isConnected=false;
    if(mode==='removed-field')h.field.isConnected=false;
    if(mode==='moved-field')h.field.ownerForm={};
    if(mode==='disabled')h.field.disabled=true;
    if(mode==='hidden')h.field.hidden=true;
    const before=h.document.activeElement;h.flush();assert.equal(h.document.activeElement,before,mode);assert.equal(h.focusCalls.length,0,mode);
  }
});
