'use strict';
const test=require('node:test'),assert=require('node:assert/strict');
const {validateReceipt,validateStage}=require('./authority-deployment.cjs');
const crypto=require('node:crypto');
const path=require('node:path');
const {spawnSync}=require('node:child_process');
const hash=v=>crypto.createHash('sha256').update(v).digest('hex');
function fixture(){const hashes=['_routes.json','_worker.js','index.html','truth/v2/index.json'].map(file=>({file,sha256:'1'.repeat(64)}));return {disposition:'PASS',candidateCommit:'a'.repeat(40),candidateTree:'b'.repeat(40),sourceClean:true,determinism:{independentProcesses:2},semanticParity:'PASS',visualParity:'PASS',publicProducts:7,channels:11,signingAuthority:'HOLD',installationAuthority:'NONE',rollback:{commit:'c7d8a49972e95aa2dd9e4edd8c2085ae1d9f30ce',deploymentId:'fbc586a2-2146-4db8-8052-0a074fc28276'},hashes,outputInventorySha256:hash(JSON.stringify(hashes))};}
const identity={commit:'a'.repeat(40),tree:'b'.repeat(40)};
test('exact sealed candidate receipt qualifies without touching network or credential stores',()=>{const r=fixture();assert.equal(validateReceipt(r,identity,r.hashes),true);});
for(const [name,mutate] of [
 ['wrong source commit',r=>r.candidateCommit='c'.repeat(40)],['wrong tree',r=>r.candidateTree='c'.repeat(40)],['dirty source',r=>r.sourceClean=false],['one generation',r=>r.determinism.independentProcesses=1],['failed visuals',r=>r.visualParity='HOLD'],['incomplete catalog',r=>r.publicProducts=6],['signing escalation',r=>r.signingAuthority='ACTIVE'],['install escalation',r=>r.installationAuthority='INSTALL'],['wrong rollback',r=>r.rollback.commit='c'.repeat(40)],['missing function bundle',r=>r.hashes=r.hashes.filter(x=>x.file!=='_worker.js')],['changed artifact population',r=>r.hashes.push({file:'unexpected.html',sha256:'2'.repeat(64)})]
])test('publication rejects '+name,()=>{const r=fixture(),actual=JSON.parse(JSON.stringify(r.hashes));mutate(r);assert.throws(()=>validateReceipt(r,identity,actual));});
function stage(r){return {disposition:'PASS',candidateCommit:r.candidateCommit,outputInventorySha256:r.outputInventorySha256,origin:'https://123abc.proof-foundry-site.pages.dev',environment:'preview',served:r.hashes.filter(x=>!x.file.startsWith('_')),runtimeParity:'PASS',runtime:Array.from({length:8},()=>({parity:'PASS'}))};}
test('only a complete immutable served preview permits production',()=>{const r=fixture();validateStage(stage(r),r);});
for(const [name,mutate] of [['unverified stage',s=>s.disposition='HOLD'],['mutable alias',s=>s.origin='https://preview.proof-foundry-site.pages.dev'],['missing served byte',s=>s.served.pop()],['unqualified runtime',s=>s.runtimeParity='HOLD'],['production substituted for preview',s=>s.environment='production'],['different candidate artifact',s=>s.outputInventorySha256='2'.repeat(64)]])test('production rejects '+name,()=>{const r=fixture(),s=stage(r);mutate(s);assert.throws(()=>validateStage(s,r));});
// Declared release-fact changes: a version publication differs from production
// in exactly the records the qualification receipt names, and nowhere else.
const {RUNTIME_PATHS}=require('./authority-deployment.cjs');
const {classifyRuntime,runtimeVerdict}=require('./verify-stage.cjs');
const DECLARED=['truth/index.json','truth/products/lights-out.json'];
function declaredFixture(){const r=fixture();r.intendedRuntimeChanges=[...DECLARED];return r;}
function declaredStage(r){const s=stage(r);s.intendedRuntimeChanges=[...DECLARED];s.runtime=RUNTIME_PATHS.map(p=>({path:p,parity:DECLARED.includes(p)?'INTENDED_CHANGE':'PASS'}));return s;}
test('a receipt without declarations still requires full production parity',()=>{const r=fixture(),s=stage(r);s.runtime[5]={path:'truth/products/lights-out.json',parity:'INTENDED_CHANGE'};assert.throws(()=>validateStage(s,r));});
test('declared release-fact changes qualify and permit production when observed exactly',()=>{const r=declaredFixture();assert.equal(validateReceipt(r,identity,r.hashes),true);validateStage(declaredStage(r),r);});
for(const [name,mutate] of [
 ['an empty declaration',r=>r.intendedRuntimeChanges=[]],['a duplicate declaration',r=>r.intendedRuntimeChanges.push('truth/index.json')],['a declaration outside the runtime records',r=>r.intendedRuntimeChanges.push('index.html')],['a non-list declaration',r=>r.intendedRuntimeChanges='truth/index.json']
])test('qualification rejects '+name,()=>{const r=declaredFixture();mutate(r);assert.throws(()=>validateReceipt(r,identity,r.hashes));});
for(const [name,mutate] of [
 ['an undeclared runtime change',s=>s.runtime[1].parity='INTENDED_CHANGE'],['an unexplained runtime difference',s=>s.runtime[1].parity='DIFF'],['a declared change that was not observed',s=>s.runtime[0].parity='PASS'],['a declared change observed twice',s=>s.runtime[1]={path:'truth/index.json',parity:'INTENDED_CHANGE'}],['a stage verified against different declarations',s=>s.intendedRuntimeChanges=['truth/index.json']],['a stage that omits the declarations',s=>delete s.intendedRuntimeChanges]
])test('production rejects '+name,()=>{const r=declaredFixture(),s=declaredStage(r);mutate(s);assert.throws(()=>validateStage(s,r));});
test('stage verification classifies records against production and the declarations',()=>{
  const prod={id:'lights-out',version:'11.2.0',source:{commit:'a'},generatedAt:'x'},same={...prod,source:{commit:'b'},generatedAt:'y'},next={...prod,version:'11.5.1',source:{commit:'b'}};
  assert.deepEqual(classifyRuntime('truth/products/cleanroom.json',same,prod,DECLARED),{path:'truth/products/cleanroom.json',parity:'PASS'});
  assert.equal(classifyRuntime('truth/products/cleanroom.json',next,prod,DECLARED).parity,'DIFF');
  const c=classifyRuntime('truth/products/lights-out.json',next,prod,DECLARED);
  assert.equal(c.parity,'INTENDED_CHANGE');assert.deepEqual(c.version,{production:'11.2.0',stage:'11.5.1'});assert.notEqual(c.productionSemanticSha256,c.stageSemanticSha256);
  assert.equal(classifyRuntime('truth/products/lights-out.json',same,prod,DECLARED).parity,'DECLARED_BUT_UNCHANGED');
  const ok=RUNTIME_PATHS.map(p=>({path:p,parity:DECLARED.includes(p)?'INTENDED_CHANGE':'PASS'}));
  assert.equal(runtimeVerdict(ok,DECLARED),'PASS');
  assert.equal(runtimeVerdict(ok.map(r=>r.path==='truth/index.json'?{...r,parity:'DECLARED_BUT_UNCHANGED'}:r),DECLARED),'FAIL');
  assert.equal(runtimeVerdict(ok.map(r=>r.path==='truth/products/cleanroom.json'?{...r,parity:'DIFF'}:r),DECLARED),'FAIL');
  assert.equal(runtimeVerdict(ok,[]),'FAIL');
  assert.equal(runtimeVerdict(RUNTIME_PATHS.map(p=>({path:p,parity:'PASS'})),[]),'PASS');
});
test('public deploy entry point refuses missing candidate or stage qualification before authentication',()=>{
  const file=path.resolve(__dirname,'../deploy.ps1');
  for(const args of [[],['-Mode','production','-Artifact','unused','-QualificationReceipt','unused']]){
    const r=spawnSync('pwsh',['-NoProfile','-File',file,...args],{encoding:'utf8',windowsHide:true});
    assert.notEqual(r.status,0);assert.match(r.stderr,/required|requires/);assert.doesNotMatch(r.stdout,/wrangler|Uploading|Building/);
  }
});
