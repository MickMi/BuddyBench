'use strict';
const fs=require('node:fs'),path=require('node:path'),vm=require('node:vm'),assert=require('node:assert/strict');
for(const file of ['Resources/insights.js','Resources/report.js','Resources/export.js','Tests/example.js']){
  vm.runInThisContext(fs.readFileSync(path.resolve(__dirname,'..',file),'utf8'),{filename:file});
}
const run=exampleRun(),m=analyzeRun(run),qs=m.questions,s=m.summary(qs);
const counts=x=>[x.count,x.success,x.failed,x.unknown,x.successRate,x.failRate,x.unknownRate,x.knownRate];
assert.deepEqual([s.done,s.failed,s.planned,s.progress,s.incident,s.incidentRate,s.withMerchant,s.merchants],[96,4,100,'100%',12,'12.5%',80,8]);
assert.deepEqual(counts(s.api),[200,170,25,5,'85%','12.5%','2.5%','97.5%']);
assert.equal(m.filter(qs,{state:'incident'}).length,12);
assert.equal(m.filter(qs,{state:'failed'}).length,4);
for(const text of ['#42','＃042','第 42 题','第42题'])assert.deepEqual(m.filter(qs,{text}).map(q=>q.n),[42]);
assert.equal(m.filter(qs,{text:'#101'}).length,0);
assert.equal(m.filter(qs,{text:'#42',state:'failed'}).length,0);
assert.deepEqual(m.filter(qs.slice(40,45),{text:'#42'}).map(q=>q.n),[42]);
assert.equal(m.filter(qs,{merchant:'?'}).length,20);
const byName=(rows,name)=>m.groups(rows,'api').find(g=>g.name===name);
const product=byName(qs,'商品列表'),analysis=byName(qs,'商品数据分析');
assert.deepEqual([product.questionCount,product.count,product.avgCalls.toFixed(2)],[42,60,'1.43']);
assert.deepEqual(counts(analysis),[40,28,10,2,'70%','25%','5%','95%']);
assert.equal(analysis.questionCount,20);
assert.deepEqual(analysis.records.filter(r=>r.code==='10001').map(r=>r.q.n),[12,12,37,42,58,58]);
assert.equal(analysis.records.filter(r=>r.code==='41002').length,3);
assert.equal(analysis.records.filter(r=>r.code==='未返回错误码').length,1);
const merchant=byName(m.filter(qs,{merchant:'商家 A'}),'商品数据分析');
assert.deepEqual([merchant.questionCount,merchant.count,merchant.failed],[4,8,3]);
const [skill]=m.groups(qs,'skill');
assert.deepEqual([skill.loaded,skill.questionCount,skill.merchants,...counts(skill)],[45,32,6,40,35,3,2,'87.5%','7.5%','5%','95%']);
assert.equal(m.groups([qs[41]],'skill')[0].measurable,false);
const q=qs[41],slow=qs[36].slow;
assert.deepEqual([slow.kind,slow.order,slow.ms,qs[36].times.first],['tool',5,39000,null]);
assert.deepEqual([q.times.total,q.times.first,q.times.longest,q.times.model,q.times.tool],[18000,15000,8900,12100,5900]);
assert.deepEqual(counts(byName([q],'商品数据分析')),[2,1,1,0,'50%','50%','0%','100%']);
const token=m.modelUsage(q.models.map(e=>({e})));
assert.deepEqual([token.inputTokens.value,token.outputTokens.value,token.ttftMs.value],[2800,360,400]);
const rank=m.filter(qs,{intent:'成交金额排名'}).map(row=>row.calls.at(-1).api.sort);
assert.deepEqual(['成交金额','成交件数',null].map(k=>rank.filter(v=>v===k).length),[4,2,2]);
const before=structuredClone(run);
const late=before.tasks[0].result.events.find(e=>e.api?.status==='success');
late.api.status='unknown';
const pending=analyzeRun(before);
assert.deepEqual(counts(pending.summary(pending.questions).api).slice(0,4),[200,169,25,6]);
const selected=shareSnapshot(run,qs,{text:true,evidence:true});
const redone=analyzeRun(selected);
assert.deepEqual(counts(redone.summary(redone.questions).api),counts(s.api));
const versions=structuredClone(run);
const loaded=versions.tasks[0].result.events.find(e=>e.toolName==='Skill');
Object.assign(loaded,{version:'0.4.1',requestedVersion:'0.5.2',versionSource:'回执正文与运行快照一致'});
const apiTest=versions.tasks.flatMap(t=>t.result.events).find(e=>e.api?.status==='success');
Object.assign(apiTest.api,{dataCode:'20024001',dataMessage:'yesterday data not ready',dataChecked:true,yesterdayReady:false,
  receiptSource:'本次会话的工具返回文件'});
const intermediate=analyzeRun(versions);
const shared=shareSnapshot(versions,intermediate.questions);
const afterStatus=analyzeRun(shared);
assert.deepEqual(counts(afterStatus.summary(afterStatus.questions).api),counts(s.api));
const sampleReceipt=shared.tasks.flatMap(t=>t.result.events).find(e=>e.api?.dataCode);
assert.equal(sampleReceipt.api.yesterdayReady,false);
assert.equal(sampleReceipt.api.dataMessage,undefined);
assert.equal(sampleReceipt.api.receiptSource,'本次会话的工具返回文件');
const detailed=tableRows(shareSnapshot(versions,intermediate.questions,{evidence:true}),'calls');
assert(detailed.some(row=>row[detailed[0].indexOf('数据状态码')]==='20024001'&&
  row[detailed[0].indexOf('业务结果')]==='成功'&&row[detailed[0].indexOf('数据状态说明')]==='yesterday data not ready'));
const columns=tableRows(shared,'calls');
const loadRow=columns.find(row=>row[columns[0].indexOf('实际工具')]==='Skill');
assert.deepEqual(['版本','请求版本','版本依据'].map(k=>loadRow[columns[0].indexOf(k)]),
  ['0.4.1','0.5.2','回执正文与运行快照一致']);
const delegated=structuredClone(run);
const parentTask=delegated.tasks.find(t=>t.result.events.some(e=>e.api)&&t.result.events.length>1);
const sub=parentTask.result.events.find(e=>e.api);
const owner=parentTask.result.events.find(e=>e!==sub);
Object.assign(owner,{id:'RAW-PARENT-SECRET',name:'Agent',kind:'tool'});
Object.assign(sub,{source:'子任务调用记录',parentCallID:owner.id});
Object.assign(parentTask.result,{hasSubtasks:true,gap:'PRIVATE-GAP'});
const nested=shareSnapshot(delegated,analyzeRun(delegated).questions);
const owned=nested.tasks.find(t=>t.result.hasSubtasks);
const childEvent=owned.result.events.find(e=>e.parentCallID);
assert(owned.result.gap.includes('子任务')&&owned.result.events.some(e=>e.id===childEvent.parentCallID&&e.name==='Agent'));
assert(!JSON.stringify(nested).includes('RAW-PARENT-SECRET')&&!JSON.stringify(nested).includes('PRIVATE-GAP'));
const nestedCSV=tableRows(nested,'calls');
assert(nestedCSV.some(row=>row.at(-2)==='子任务调用记录'&&row.at(-1)===childEvent.parentCallID));
const brief=shareSnapshot(run,qs);
assert(brief.tasks.every(t=>!t.result.answer&&!t.session&&!t.result.events.some(e=>e.api?.parameters||e.api?.response)));
for(const t of ['questions','usage','calls','people','times','errors']){
  const rows=tableRows(selected,t,{key:analysis.key,code:'10001'});
  assert(rows.length>1&&rows.every(row=>row.length===rows[0].length),t);
  if(t==='questions'||t==='people')assert.equal(rows.length,101);
  if(t==='errors'){
    assert.equal(rows.length,7);
    for(const row of rows.slice(1))assert.deepEqual(row.slice(-6,-2),[40,'70%','25%','5%']);
  }
}
const injected=structuredClone(run);
const sample=injected.tasks[0];
sample.question='=123\n </script><img src=x onerror=alert(1)> 订单号：987654321 手机号：13900001111 access_token=TOP_SECRET';
sample.note='Cookie: NO_COOKIES';
sample.result.events[0].error='参数不正确, rid: aabbccdd-112233aa-001122cc';
sample.result.answer='</script> Bearer TEST_TOKEN\n姓名: 私人姓名，地址：武汉市中山路';
sample.environment.groupID='DO_NOT_SHARE';
sample.result.raw='HIDDEN_REASONING';
sample.result.events[0].payload='NO_HEADERS';
sample.result.events[0].requestID='NO_SESSION';
const snap=shareSnapshot(injected,analyzeRun(injected).questions,{text:true,evidence:true});
const html=offlineHTML(snap);
for(const marker of ['TOP_SECRET','NO_COOKIES','aabbccdd-112233aa-001122cc','TEST_TOKEN','987654321','13900001111','私人姓名','武汉市','DO_NOT_SHARE','HIDDEN_REASONING','NO_HEADERS','NO_SESSION','<img src=x','window.webkit']){
  assert(!html.includes(marker),'unsafe export '+marker);
}
assert.equal(html.match(/<\/script>/g).length,1);
assert(csv([['=x','  +test','-2','@X','＝1']]).split("'").length===6);
const none=analyzeRun({tasks:[{state:'pending',planned:true},{state:'skip'},{state:'invalid'}]});
assert.equal(none.summary(none.questions).api.successRate,'—');
assert.equal(none.summary(none.questions).planned,1);
assert.equal(none.diff(10,5),null);
assert.equal(none.union([[0,50],[30,30],[10,20],[60,12]]),72);
console.log('PRD fixture OK: 96 + 4, 12 incidents, 200 = 170 + 25 + 5, 10001 x6 on 4 questions, Q42 5.9s/12.1s, Q37 39s, 8 intent samples, coverage, re-read and safe exports');
if(process.argv[2]){
  fs.writeFileSync(process.argv[2],offlineHTML(selected,'小店日常巡检 · 示例数据'),{flag:'wx'});
  console.log('Wrote synthetic offline report');
}
