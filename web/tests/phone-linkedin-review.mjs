import assert from 'node:assert/strict';
import test,{after} from 'node:test';
import {mkdtemp,readFile,rm} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {pathToFileURL} from 'node:url';
import vm from 'node:vm';
import ts from 'typescript';
import React from 'react';
import {renderToStaticMarkup} from 'react-dom/server';
import {build} from 'esbuild';

// Execute the actual opener and modal JSX with synthetic account and draft
// state. Refreshing the same workspace between review and Fill must be safe.
const source=await readFile(new URL('../app/phone/PhoneApp.tsx',import.meta.url),'utf8');
const tree=ts.createSourceFile('PhoneApp.tsx',source,ts.ScriptTarget.Latest,true,ts.ScriptKind.TSX);
let opener,review;
function visit(node){
  if(ts.isJsxElement(node)&&node.openingElement.tagName.getText(tree)==='button'&&node.getText(tree).includes('{t("Review LinkedIn details")}')){
    const click=node.openingElement.attributes.properties.find(value=>ts.isJsxAttribute(value)&&value.name.text==='onClick');
    if(click?.initializer&&ts.isJsxExpression(click.initializer))opener=click.initializer.expression.getText(tree);
  }
  if(ts.isJsxExpression(node)&&node.expression?.getText(tree).startsWith('dialog?.kind === "linkedin-suggestion"'))review=node.expression.getText(tree);
  ts.forEachChild(node,visit);
}
visit(tree);assert(opener&&review,'The production LinkedIn review controls must be present');
const code=ts.transpileModule(`globalThis.openReview=${opener};globalThis.renderReview=()=>(${review});`,{compilerOptions:{target:ts.ScriptTarget.ES2022,module:ts.ModuleKind.None,jsx:ts.JsxEmit.React}}).outputText;
const directory=await mkdtemp(join(tmpdir(),'career-linkedin-review-'));
after(()=>rm(directory,{recursive:true,force:true}));
await build({entryPoints:['app/phone/model.ts'],outfile:join(directory,'model.mjs'),bundle:true,platform:'node',format:'esm'});
const {linkedInFillChanges}=await import(pathToFileURL(join(directory,'model.mjs')).href);
const suggestion={source:'linkedin',givenName:'Ada',familyName:'Lovelace',verifiedEmail:'ada@example.com'};
const blank={firstName:'',lastName:'',email:'',resume:null};

function harness(overrides={}){
  const workspace={accountId:'synthetic-owner-a',workspaceId:'synthetic-workspace-a',confirmedEmail:'ada@example.com',profileSuggestion:{...suggestion},...overrides};
  const state={draft:{...blank},dialog:null,notice:null,changed:false};
  const context={React,Modal:({children})=>React.createElement('section',null,children),workspace,workspaceRef:{current:workspace},snapshot:{scope:'account:a:workspace:a'},snapshotRef:{current:{scope:'account:a:workspace:a'}},dialog:null,profile:state.draft,notice:null,checkingIdentity:false,identityCheckRef:{current(){}},busy:false,cannotSave:false,identityUnverified:{current:false},t:value=>value,displayHistoricalText:value=>value??'',same:(a,b)=>JSON.stringify(a)===JSON.stringify(b),linkedInFillChanges};
  context.setDialog=value=>{state.dialog=value;context.dialog=value;};
  context.setNotice=value=>{state.notice=value;context.notice=value;};
  context.setProfile=value=>{state.draft=typeof value==='function'?value(state.draft):value;context.profile=state.draft;};
  context.setFormChanged=value=>{state.changed=value;};
  context.setReviewAccepted=()=>{};
  vm.createContext(context);vm.runInContext(code,context);
  context.openReview();
  return {context,state};
}
function fillButton(view){
  let found=null;
  const visit=node=>{if(!React.isValidElement(node))return;if(node.type==='button'&&node.props.children==='Fill empty fields')found=node;React.Children.forEach(node.props.children,visit);};
  visit(view);assert(found,'The review must expose Fill empty fields');return found;
}

test('a same-workspace refresh cannot replace LinkedIn details after the user opens review',()=>{
  const {context,state}=harness();
  assert.notEqual(state.dialog.suggestion,context.workspace.profileSuggestion,'The viewed suggestion must be captured, not aliased');
  const changed={...context.workspace,profileSuggestion:{...suggestion,givenName:'Grace',familyName:'Hopper'}};
  context.workspace=changed;context.workspaceRef.current=changed;
  const view=context.renderReview(),html=renderToStaticMarkup(view);
  assert.match(html,/Ada/);assert.match(html,/Lovelace/);assert.doesNotMatch(html,/Grace|Hopper/,'The open dialog must not silently change its displayed details');
  fillButton(view).props.onClick();
  assert.deepEqual(state.draft,blank,'Changed details must not fill the draft');
  assert.equal(state.dialog,null);assert.equal(state.notice.error,true);
  assert.match(state.notice.text,/LinkedIn details changed/);
});

test('Fill uses the reviewed values only and preserves edits made after render',()=>{
  const {context,state}=harness();
  const view=context.renderReview();
  const newerResume={sha256:'synthetic-current-cv'};
  state.draft={...blank,firstName:'Manual',resume:newerResume};
  fillButton(view).props.onClick();
  assert.deepEqual(JSON.parse(JSON.stringify(state.draft)),{firstName:'Manual',lastName:'Lovelace',email:'ada@example.com',resume:newerResume});
  assert.equal(state.changed,true);assert.equal(state.notice.error,undefined);
});

test('changed confirmed email or mismatched suggested email cannot be copied',()=>{
  const changed=harness();
  changed.context.workspaceRef.current={...changed.context.workspace,confirmedEmail:'other@example.com'};
  fillButton(changed.context.renderReview()).props.onClick();
  assert.deepEqual(changed.state.draft,blank);assert.equal(changed.state.notice.error,true);

  const inconsistent=harness({confirmedEmail:'other@example.com'});
  fillButton(inconsistent.context.renderReview()).props.onClick();
  assert.deepEqual(inconsistent.state.draft,blank);assert.equal(inconsistent.state.notice.error,true);
});

test('a changed account or draft scope cannot use the open review',()=>{
  const account=harness();
  account.context.workspaceRef.current={...account.context.workspace,accountId:'synthetic-owner-b'};
  fillButton(account.context.renderReview()).props.onClick();
  assert.deepEqual(account.state.draft,blank);assert.equal(account.state.notice.error,true);

  const scope=harness();
  scope.context.snapshotRef.current={scope:'account:b:workspace:b'};
  fillButton(scope.context.renderReview()).props.onClick();
  assert.deepEqual(scope.state.draft,blank);assert.equal(scope.state.notice.error,true);
});
