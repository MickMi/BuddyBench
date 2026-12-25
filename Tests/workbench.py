"""Exercise only the packaged UI with a fake bridge. No permission, login, or model is used."""
from playwright.sync_api import sync_playwright
from pathlib import Path
import csv, io, json, sys

directory = Path(__file__).resolve().parents[1]
target = Path(sys.argv[1]).resolve() if len(sys.argv)>1 else directory/'Resources'
out = Path(sys.argv[2]).resolve() if len(sys.argv)>2 else None
bridge = r"""
const seen=[],saved=new Map(),issued=new Set();
window.stub={ax:true,running:true,problem:'',hold:false,breakSave:false,seen,saved,
 environment:{application:'微信小店',mode:'经营分析',model:'Hy4.1 flash'},result:{},
 rows:[{title:'一次查询',question:'查看昨天成交件数最高的商品',expected:'仅供核对',mode:'经营分析'},
 {title:'风险',question:'库存 +1',risk:'可能变更库存'},{title:'缺题',question:'',issue:'无题目'}]};
window.webkit={messageHandlers:{bench:{postMessage:async m=>{
 // Keep the operation sequence without retaining every full batch snapshot.
 seen.push(m.op==='save'?{op:m.op}:m);
 const s=window.stub;
 switch(m.op){
 case 'env':return {installed:s.running,running:s.running,version:'5.14.0',ax:s.ax,sample:'请只回复「连接成功」，不要调用工具或访问任何文件。'};
 case 'previewTarget':return {id:'preview',...s.environment};
 case 'resetAccess':if(s.resetFail)throw Error('重置失败');return true;
 case 'list':return [...saved.values()].map(t=>({name:t.name,id:t.id,time:t.createdAt})).reverse();
 case 'save':if(s.breakSave&&m.run.tasks.some(t=>t.state==='sending'))throw Error('磁盘写入失败');saved.set(m.run.id,structuredClone(m.run));return true;
 case 'load':return structuredClone(saved.get(m.id));
 case 'import':return {name:'小店日常巡检',rows:s.rows.map((r,i)=>({row:'第 '+(i+2)+' 行',issue:'',expected:'',mode:'',risk:'',...r}))};
 case 'authorizeBatch':s.allowed=m.items.slice();return true;
 case 'cancel':case 'release':s.allowed=[];return true;
 case 'send':{
   const item=s.allowed.shift();
   if(!item||item.id!==m.id||item.q!==m.text||item.mode!==m.mode||issued.has(m.id))
     throw Error('Dispatch does not match the authorized queue');
   const delivery=s.delivery||(s.problem?'uncertain':'sent');
   if(delivery!=='blocked')issued.add(m.id);
   return {problem:s.problem,delivery,environment:{...s.environment}};
 }
 case 'scan':
   if(s.hold)return [];
   const candidate={session:m.id||'a1234567-eeee-eeee-eeee-'+String(seen.length).padStart(12,'0'),
     startedAt:m.since+1,mode:'微信小店 · 经营分析',modeID:'example',applicationID:'shop',
     model:'hy4.1-flash',configuredModel:'hy4.1-flash',permissionMode:'fullAccess',
     connectors:['minishop-connector'],state:'done',
     answer:s.answer||'宠物玩具 9 总计 **50 件**。\n\n|商品|件数|\n|---|---|\n|玩具|50|\n<img src=x onerror=alert(1)>',
     totalMs:24600,toolMs:10600,modelMs:12500,firstMs:16000,skills:['测试技能'],
     events:[{kind:'tool',offsetMs:1000,name:'查询商品',ms:600,status:'failed',businessCode:'40263'},
             {kind:'tool',offsetMs:1600,name:'查询商品',ms:10000,status:'done'},
             {kind:'model',offsetMs:11600,name:'hy4.1-flash',ms:12500,status:'done'}],
     ...s.result};
   return s.candidates?s.candidates(candidate,m):[candidate];
 default:return true;
 }
}}}};
"""
with sync_playwright() as playwright:
    browser=playwright.chromium.launch(headless=True,timeout=30000)
    print("launched",flush=True)
    errors=[]
    def load():
        for context in browser.contexts:
            context.close()
        page=browser.new_page(viewport={'width':1112,'height':710})
        page.set_default_timeout(3200)
        page.on('pageerror',lambda e:(print('script error',str(e),flush=True),errors.append(str(e))))
        page.add_init_script(bridge)
        print("page ready",flush=True)
        page.goto((target/'index.html').as_uri())
        page.wait_for_selector('.setup')
        return page
    def click(action):
        p.locator('[data-do="'+action+'"]').first.click()
    def wait(expr):
        p.wait_for_function('()=>('+expr+')')
    def setup():
        click('import')
        p.wait_for_selector('#agree')
        assert p.locator('[name=cap]:checked').input_value()=='8'
        assert not p.locator('[data-do=accept]').count()
        launch()
    def launch():
        if not p.locator('#agree').count():
            click('start')
        assert p.locator('[data-do=launch]').is_disabled()
        assert not p.locator('#manual').count()
        p.locator('#agree').check()
        click('launch')
    def load_pair():
        page=load()
        page.evaluate("stub.rows=[stub.rows[0],{...stub.rows[0]}]")
        return page
    count="stub.seen.filter(m=>m.op==='send').length"
    batches="stub.seen.filter(m=>m.op==='authorizeBatch').map(m=>m.items)"
    p=load()
    p.evaluate('stub.running=false;refreshEnv()')
    p.wait_for_selector('[data-do=install]')
    p.evaluate('stub.running=true;refreshEnv()')
    if out:p.screenshot(path=str(out/'connection.png'))
    click('template')
    assert '参考答案' in p.evaluate("stub.seen.find(m=>m.op==='export').text")
    setup()
    wait("run.tasks[1].state==='check'")
    assert p.evaluate(count)==1
    assert p.evaluate(batches)==[[dict(id=p.evaluate('run.tasks[0].id'),q='查看昨天成交件数最高的商品',mode='经营分析')]]
    assert '仅供核对' not in json.dumps(p.evaluate("stub.seen.find(m=>m.op==='send')"),ensure_ascii=False)
    click('select')
    assert p.locator('article table').count()==1 and p.locator('img').count()==0
    if out:p.screenshot(path=str(out/'workbench.png'))
    p.locator('nav button').nth(1).click()
    diagnostic=p.locator('article').inner_text()
    assert all(word in diagnostic for word in ('测试技能','minishop-connector','hy4.1-flash','完全访问','40263'))
    p.locator('nav button').nth(2).click()
    assert '仅供核对' in p.locator('article').inner_text()
    assert p.locator('.reviewBox').count()==1 and '人工判定' in p.locator('.reviewBox').inner_text()
    p.locator('.verdictSeg label').nth(1).click()
    p.locator('#note').fill('核对一致，字段完整')
    wait("run.tasks[0].verdict==='pass'&&stub.saved.get(run.id)?.tasks[0].note==='核对一致，字段完整'")
    p.locator('#note').blur()
    p.evaluate("saving")
    assert p.locator('.verdictSeg input:checked').input_value()=='pass'
    click('view')
    p.wait_for_selector('.overview')
    assert '完成进度' in p.locator('.summaryGrid').inner_text() and '整题用时' in p.locator('.summaryGrid').inner_text()
    assert '已评 1' in p.locator('.summaryGrid').inner_text()
    assert p.locator('.overviewTable tbody tr').count()==3
    headers=p.locator('.overviewTable thead th').all_inner_texts()
    assert all(h in headers for h in ('整题','首答','模型请求','工具调用','失败调用','判定','备注'))
    first_row=p.locator('.overviewTable tbody tr').first.inner_text()
    assert all(v in first_row for v in ('一次查询','已完成','24.6 秒','16.0 秒','通过'))
    p.locator('.overviewTable tbody tr').first.click()
    assert p.locator('.overview').count()==0 and p.locator('.reviewBox').count()==1
    click('export')
    assert '已选 7 项指标' in p.locator('.panel').inner_text() and p.locator('.exportList .picker').count()==3
    click('json')
    report=json.loads(p.evaluate("stub.seen.filter(m=>m.op==='export').at(-1).text"))
    assert report['version']=='0.5.3' and report['metrics']==['totalMs','firstMs','modelCalls','toolCalls','failedCalls','verdict','note']
    assert report['tasks'][0]['totalMs']==24600 and report['tasks'][2]['state']=='需修正'
    result=report['tasks'][0]
    assert result['session']==p.evaluate('run.tasks[0].session')
    assert result['environment']==p.evaluate('stub.environment')
    assert result['modeID']=='example' and result['applicationID']=='shop'
    assert result['permissionMode']=='fullAccess' and result['connectors']==['minishop-connector']
    assert result['model']==result['configuredModel']=='hy4.1-flash'
    assert result['events'][0]['businessCode']=='40263' and result['state']=='已完成'
    assert result['verdict']=='pass' and result['note']=='核对一致，字段完整'
    click('export');click('csv')
    raw=p.evaluate("stub.seen.filter(m=>m.op==='export').at(-1).text")
    rows=list(csv.reader(io.StringIO(raw)))
    assert len(rows)==4 and all(len(r)==len(rows[0]) for r in rows) and len(rows[0])==15
    assert rows[0]==['来源','标题','问题','状态','整题用时（秒）','首次回复（秒）','模型请求（次）','工具调用（次）','失败调用（次）','人工判定','评测备注','实际回答','参考答案','说明','普通会话编号']
    assert rows[1][4:11]==['24.600','16.000','1','2','1','通过','核对一致，字段完整'] and result['session'] in rows[1]
    assert rows[2][3]=='待核对' and rows[2][9]=='未评' and rows[3][3]=='需修正'
    assert p.evaluate("csv([['=1+3']]).includes(\"'=1+3\")")
    click('metrics')
    assert p.locator('input[name=metric]:checked').count()==7 and p.locator('input[name=metric]').count()==17
    p.locator('.preset').nth(3).click()
    assert p.locator('input[name=metric]:checked').count()==17
    click('saveMetrics');p.evaluate('saving')
    assert p.evaluate('run.metrics.length')==17 and p.evaluate('stub.saved.get(run.id).metrics.length')==17
    click('export');click('csv')
    raw=p.evaluate("stub.seen.filter(m=>m.op==='export').at(-1).text")
    rows=list(csv.reader(io.StringIO(raw)))
    assert len(rows)==4 and len(rows[0])==25
    assert '已加载技能' in rows[0] and '已调用连接器（次）' not in rows[0] and '已调用连接器' in rows[0]
    assert 'minishop-connector' in rows[1] and '测试技能' in rows[1] and result['session'] in rows[1]
    click('export');click('html')
    doc=p.evaluate("stub.seen.filter(m=>m.op==='export'&&m.format==='html').at(-1).text")
    assert doc.startswith('<!doctype html>') and '<title>小店日常巡检 · BuddyBench 评测报告</title>' in doc
    assert '测试技能' in doc and 'minishop-connector' in doc and '核对一致，字段完整' in doc and '调用链 · 3 条' in doc
    assert 'vbadge v-pass' in doc and '<img' not in doc and '&lt;img src=x onerror=alert(1)&gt;' in doc
    click('current')
    assert '不会自动发送' in p.locator('.notice').inner_text() and not p.locator('[data-do=prepare]').count()
    click('skip')
    wait("!busy()&&run.tasks[1].state==='skip'")
    assert p.evaluate(count)==1 and not p.locator('[data-do=copyQ]').count()
    print('setup, import, preview, queue, rendered answer, trace, reference, risk skip, CSV and JSON OK')
    p=load();click('import');p.wait_for_selector('#agree')
    assert '标准 · 7 项' in p.locator('.startPanel .metricSummary').inner_text()
    p.locator('.startPanel .metricPick summary').click()
    assert p.locator('.startPanel input[name=metric]:checked').count()==7
    p.locator('.startPanel input[name=metric][value=toolCalls]').uncheck()
    assert '自定义 · 6 项' in p.locator('.startPanel .metricSummary').inner_text()
    p.locator('.startPanel .preset').nth(1).click()
    assert '效率 · 7 项' in p.locator('.startPanel .metricSummary').inner_text()
    assert p.locator('.startPanel input[name=metric]:checked').count()==7 and p.evaluate('run.metrics.includes("modelMs")&&run.metrics.includes("toolMs")')
    p.evaluate("""()=>{const panel=document.querySelector('.startPanel');panel.querySelectorAll('input[name=metric]').forEach(el=>el.checked=false);const last=panel.querySelector('input[name=metric][value=verdict]');last.checked=true;last.click()}""")
    assert p.locator('.startPanel input[name=metric][value=verdict]').is_checked() and '至少保留 1 项' in p.locator('#toast').inner_text()
    p.evaluate('saving');click('close')
    assert p.evaluate('stub.saved.get(run.id).metrics')==['totalMs','firstMs','modelMs','toolMs','modelCalls','toolCalls','failedCalls']
    assert p.evaluate(count)==0 and p.evaluate('run.tasks.length')==3
    p=load()
    p.evaluate("""()=>{const legacy={id:uuid(),name:'旧版批次',createdAt:Date.now()-1000,limit:4,tasks:[{id:uuid(),row:'第 2 行',title:'旧题',question:'旧题内容',expected:'旧答案',mode:'',state:'done',since:1,session:'11111111-1111-4111-8111-111111111111',result:{session:'11111111-1111-4111-8111-111111111111',state:'done',startedAt:1,answer:'旧回答',totalMs:1200,firstMs:600,model:'Hy4.1 flash',events:[{kind:'model',name:'Hy4.1 flash',status:'done',ms:600}]}}]};openRun(legacy)}""")
    assert p.evaluate('run.metrics')==['totalMs','firstMs','modelCalls','toolCalls','failedCalls','verdict','note'] and p.evaluate('run.tasks[0].note')==''
    click('view');p.wait_for_selector('.overview')
    assert '1.2 秒' in p.locator('.summaryGrid').inner_text() and '未评' in p.locator('.overviewTable').inner_text()
    p.locator('.overviewTable tbody tr').first.click()
    assert '旧回答' in p.locator('.answer').inner_text() and p.locator('input[name=verdict]:checked').input_value()==''
    print('metric presets, minimum-one guard, pre-launch persistence and legacy batch defaults OK')
    p=load();p.evaluate("stub.ax=false;refreshEnv()")
    p.wait_for_function("()=>document.querySelector('.setup [data-do=resetAX]')")
    assert p.locator('[data-do=sample]').is_disabled() and '自动发题前需要先启用辅助功能' in p.locator('.setup').inner_text()
    click('import');p.wait_for_selector('#agree')
    assert not p.locator('#manual').count()
    assert '辅助功能未就绪' in p.locator('#access').inner_text()
    p.locator('#agree').check()
    assert p.locator('[data-do=launch]').is_disabled()
    assert p.locator('#needAccess [data-do=resetAX]').count()==1
    p.evaluate("stub.resetFail=true");click('resetAX')
    wait("document.querySelector('#toast').innerText.includes('未能重置辅助功能授权')")
    assert '已清除' not in p.locator('#needAccess').inner_text()
    p.evaluate("stub.resetFail=false");click('resetAX')
    wait("document.querySelector('#needAccess').innerText.includes('已清除旧的辅助功能授权')")
    assert p.evaluate("stub.seen.filter(m=>m.op==='resetAccess').length")==2
    assert p.locator('[data-do=launch]').is_disabled()
    p.evaluate("stub.ax=true")
    click('refresh')
    wait("!document.querySelector('[data-do=launch]').disabled")
    assert '辅助功能已就绪' in p.locator('#access').inner_text() and '已清除' not in p.locator('#needAccess').inner_text()
    click('launch')
    wait("!queue&&run.tasks[0].state==='done'")
    assert p.evaluate(count)==1
    print('accessibility required, reset authorization path and no manual fallback OK')
    p=load();p.evaluate("stub.problem='发送状态不明，请勿重复发送。'");setup()
    wait("run.tasks[0].state==='uncertain'")
    assert not p.locator('[data-do=copyQ]').count()
    p.evaluate("openRun(structuredClone(run))");click('start')
    assert p.evaluate(count)==1
    print('ambiguous submission and recovery without resending OK')
    p=load_pair();p.evaluate("stub.problem='已有草稿';stub.delivery='blocked'");setup()
    wait("!queue&&!active&&run.tasks[0].state==='pending'")
    assert p.evaluate(count)==1 and not p.evaluate("!!run.tasks[0].since")
    assert p.evaluate("stub.allowed.length") == 0
    p.evaluate("stub.delivery='sent';stub.problem=''")
    launch()
    wait("!queue&&run.tasks.every(t=>t.state==='done')")
    assert p.evaluate(count)==3
    p=load_pair();p.evaluate("stub.problem='请核对输入';stub.delivery='drafted';stub.hold=true");setup()
    wait("!queue&&run.tasks[0].state==='match'")
    assert p.evaluate(count)==1 and p.evaluate("stub.allowed.length")==0
    click('abandon');click('mark')
    wait("!active&&run.tasks[0].state==='failed'")
    assert p.evaluate(count)==1
    print('blocked before input requires fresh approval, partial entry never retried OK')
    p=load();p.evaluate("stub.hold=true; stub.rows[1].risk=''; stub.rows[1].question='查看库存'");setup()
    wait("run.tasks[0].state==='running'")
    click('stop')
    p.evaluate("stub.hold=false;scan(focusJob(),epoch)")
    wait("run.tasks[0].state==='done'")
    assert p.evaluate(count)==1
    click('end');wait("run.tasks[1].state==='stopped'")
    print('stop while awaiting results OK')
    p=load();p.evaluate('stub.breakSave=true');setup()
    wait("!active&&run.tasks[0].state==='pending'&&!run.tasks[0].since&&!!document.querySelector('.panel')")
    assert p.evaluate(count)==0
    print('save error blocks send OK')
    p=load();p.evaluate("stub.answer='未连接成功'");click('sample');p.locator('#agree').check();click('launch')
    wait("run.tasks[0].state==='failed'")
    p=load();p.evaluate("stub.answer='连接成功'");click('sample');p.locator('#agree').check();click('launch')
    wait("run.tasks[0].state==='done'&&connectedThisLaunch")
    p.evaluate("window.refreshEnv()")
    assert '已连接' in p.locator('#conn').inner_text()
    p=load_pair();setup()
    wait("!queue&&run.tasks.every(t=>t.state==='done')")
    assert p.evaluate(count)==2
    assert p.evaluate("run.tasks[0].session!==run.tasks[1].session")
    p.locator('#search').fill('没有这个任务')
    assert p.locator('.item').count()==0
    p.locator('#search').fill('')
    click('history');click('load')
    assert p.locator('.item').count()==2 and p.evaluate(count)==2
    print('positive greeting, window refresh, two same questions, distinct sessions and history OK')
    # Reproduce the two sample prompts followed by an anonymized shop query.
    # The third answer appears only on the second scan of its own session.
    p=load()
    p.evaluate("""stub.rows=[
        {question:'请计算 17 加 25 的结果，只回复数字。'},
        {question:'请从“红色有 3 件，蓝色有 5 件”中列出数量最多的颜色，只回复颜色。'},
        {question:'查询示例店铺昨日成交件数最多的商品',mode:'经营分析'}
    ];stub.candidates=(c,m)=>{
        const row=stub.rows.findIndex(r=>r.question===m.text)
        if(row<2)return [{...c,answer:['42','蓝色'][row],skills:[],connectors:[],events:c.events.slice(-1)}]
        return [m.id?{...c,answer:'玩具 50 件'}:{...c,state:'running',answer:''}]
    };void 0""")
    setup()
    p.wait_for_function("()=>!queue&&run.tasks.every(t=>t.state==='done')",timeout=10000)
    assert p.evaluate(count)==3 and len(p.evaluate(batches))==1
    assert p.evaluate("run.tasks.map(t=>t.result.answer)")==['42','蓝色','玩具 50 件']
    assert p.evaluate("run.tasks.map(t=>t.result.connectors.length)")==[0,0,1]
    assert p.evaluate("new Set(run.tasks.map(t=>t.session)).size")==3
    assert p.evaluate("stub.seen.filter(m=>m.op==='scan').at(-1).id===run.tasks[2].session")
    print('three simulated questions, independent answers and connector evidence after polling OK')

    p=load_pair();p.evaluate("stub.hold=true");setup()
    wait("run.tasks[0].state==='running'")
    click('pause')
    p.evaluate("stub.hold=false;scan(focusJob(),epoch)")
    wait("!active&&!queue&&run.tasks[0].state==='done'")
    assert p.evaluate(count)==1
    launch()
    wait("!queue&&run.tasks.every(t=>t.state==='done')")
    first,second=p.evaluate(batches)
    assert len(first)==2 and second==first[1:]
    assert p.evaluate("stub.seen.filter(m=>m.op==='send').map(m=>m.id)") == [item['id'] for item in first]
    print('pause, save current answer, resume only pending rows OK')

    p=load_pair();p.evaluate("stub.result={state:'waiting',answer:''}");setup()
    wait("!queue&&run.tasks[0].state==='waiting'")
    initial=p.evaluate("run.tasks[0].session")
    assert initial and p.evaluate(count)==1 and p.evaluate('stub.allowed.length')==0
    p.evaluate("stub.result={}")
    click('recheck')
    wait("!queue&&run.tasks[0].state==='done'")
    assert p.evaluate("run.tasks[0].session")==initial
    assert p.evaluate(count)==1 and p.evaluate("run.tasks[1].state")=='pending'
    print('simulated WorkBuddy approval pauses batch, recheck does not resend or resume OK')

    for change in ({'mode':'微信小店 · 素材创作'},{'configuredModel':'unexpected-model'}):
        p=load_pair();p.evaluate("value=>stub.result=value",change);setup()
        wait("!queue&&run.tasks[0].state==='failed'")
        assert p.evaluate(count)==1 and p.evaluate("run.tasks[1].state")=='pending'
        assert p.evaluate("!!run.tasks[0].hint")
    p=load_pair()
    p.evaluate("""stub.rows.push({...stub.rows[0]})
        stub.candidates=c=>[stub.first?{...c,permissionMode:'default'}:(stub.first=c)]
        void 0""")
    setup()
    wait("!queue&&run.tasks[1].state==='failed'")
    assert p.evaluate(count)==2 and p.evaluate("run.tasks[2].state")=='pending'
    assert p.evaluate('stub.allowed.length')==0
    print('unexpected mode, model or changed permission settings pause dispatch OK')

    p=load_pair()
    p.evaluate("""stub.candidates=(candidate,m)=> {
        if(!stub.first)stub.first=candidate
        return [stub.first]
    };void 0""")
    setup()
    wait("stub.seen.filter(m=>m.op==='scan').length>=2")
    assert p.evaluate("run.tasks[0].state==='done'&&!run.tasks[1].session&&!run.tasks[1].result")
    p.evaluate("stub.candidates=c=>[stub.first,c];scan(focusJob(),epoch)")
    wait("!queue&&run.tasks.every(t=>t.state==='done')")
    assert p.evaluate(count)==2 and p.evaluate("run.tasks[0].session!==run.tasks[1].session")

    p=load_pair()
    p.evaluate("stub.candidates=(c,m)=>m.id?[c]:[c,{...c,session:'abc12345-eeee-eeee-eeee-000000000000'}];void 0")
    setup()
    wait("!queue&&run.tasks[0].state==='match'")
    assert p.locator('[data-do=choose]').count()==2 and p.evaluate(count)==1
    assert not p.evaluate("run.tasks[0].session")
    p.locator('[data-do=choose]').nth(1).click()
    wait("!queue&&run.tasks[0].state==='done'")
    assert p.evaluate("run.tasks[0].session")=='abc12345-eeee-eeee-eeee-000000000000'
    assert p.evaluate(count)==1
    print('prior session ignored, competing sessions require explicit selection OK')

    p=load()
    p.evaluate("""stub.rows=Array.from({length:100},(_,i)=>({
        ...stub.rows[0],title:'商品 '+i,question:'查询商品 '+(i%10)+' 的销量'
    }))""")
    setup()
    p.wait_for_function("()=>!queue&&run.tasks.every(t=>t.state==='done')",timeout=30000)
    allowed,=p.evaluate(batches)
    assert len(allowed)==100 and len({r['id'] for r in allowed})==100
    assert p.evaluate("""stub.seen.filter(m=>m.op==='send').map(m=>({id:m.id,q:m.text,mode:m.mode}))""")==allowed
    assert p.evaluate("""stub.seen.filter(m=>['send','scan'].includes(m.op)).map(m=>m.op)""")==['send','scan']*100
    assert p.evaluate("""new Set(stub.saved.get(run.id).tasks.filter(t=>t.state==='done'&&t.session).map(t=>t.session)).size""")==100
    assert p.evaluate("run.tasks.every((t,i)=>t.question===stub.rows[i].question)")
    print('100 immediate simulated completions, repeated text, one authorization, 100 saved independent sessions OK')
    # Force the host to keep sessions running, complete out of order and
    # return stable session IDs when the same question is polled again.
    def pool(size):
        page=load()
        page.evaluate("""n=>{
          stub.rows=Array.from({length:n},(_,i)=>({...stub.rows[0],title:'第 '+(i+1)+' 题',question:'查询第 '+(i+1)+' 款销量'}));
          stub.ends=new Map();
          stub.candidates=(c,m)=>{
            const index=stub.rows.findIndex(t=>t.question===m.text);
            if(index<0)throw Error('wrong question');
            const r={...c,state:'running',answer:'',...stub.ends.get(index)};
            return [r]
          };
          stub.finish=async(index,extra={})=>{
            const t=run.tasks[index];
            if(!t.session || !live.get(t.id)?.ready)throw Error('no bound session '+index);
            stub.ends.set(index,{state:'done',answer:'第'+(index+1)+'题',...extra});
            await scan(t,epoch);
          };
        }""",size)
        return page
    def settle(size):
        wait("live.size==="+str(size)+" && [...live.values()].every(j=>j.ready&&!j.reading)&&!pumping")
    p=pool(100);setup();settle(8)
    assert p.evaluate(count)==8 and '上限 8 题' in p.locator('.counters').inner_text()
    p.evaluate("stub.finish(4)");settle(8)
    assert p.evaluate(count)==9 and p.evaluate("run.tasks[0].state==='running' && run.tasks[4].state==='done' && !!run.tasks[8].session")
    p.evaluate("""async()=>{
      for(let n=0;n<100&&live.size;n++){
        const available=[...live.values()].filter(j=>j.ready&&!j.reading).map(j=>run.tasks.indexOf(j.t));
        if(!available.length)throw Error('unexpected stalled pool');
        const index=available[(n*7+2)%available.length];
        await stub.finish(index);
        if(live.size>8)throw Error('excess parallel sessions');
      }
    }""")
    wait('!queue&&!busy()')
    assert p.evaluate(count)==100 and p.evaluate('new Set(run.tasks.map(t=>t.session)).size')==100
    assert p.evaluate("""stub.saved.get(run.id).tasks.every((t,i)=>t.state==='done'&&t.result.answer==='第'+(i+1)+'题')""")
    print('100 non-instant rows, peak 8, #5 unlocks #9, answers kept in input order OK')
    for n in (1,2,4):
        p=pool(10);click('import')
        p.locator('[name=cap][value="'+str(n)+'"]').check()
        launch();settle(n)
        assert p.evaluate(count)==n
        p.evaluate("stub.finish(0)");settle(n)
        assert p.evaluate(count)==n+1
    print('caps 1, 2, 4 with automatic refill OK')

    p=pool(14);setup();settle(8)
    p.evaluate("""async()=>{
      await stub.finish(3,{state:'failed',rateLimited:true,rateFailure:true,retryAfterMs:12000,answer:''});
      if(effective()!==4||run.backoffUntil-Date.now()<11000)throw Error('no server delay');
      await Promise.all([0,1,2,4].map(i=>stub.finish(i)));
    }""")
    settle(3)
    assert p.evaluate(count)==8 and '限流' in p.locator('.queueNote').inner_text()
    p.evaluate("run.backoffUntil=Date.now()-1;next()");settle(4)
    assert p.evaluate(count)==9
    p.evaluate("""async()=>{
      const t=run.tasks[5];stub.ends.set(5,{rateLimited:true});
      await scan(t,epoch);await scan(t,epoch);
      if(effective()!==2 || run.rateCount!==2)throw Error('double charge for one incident');
      await stub.finish(5,{rateLimited:true});
      await stub.finish(6,{state:'failed',rateLimited:true,rateFailure:true,answer:''});
      await Promise.all([7,8].map(i=>stub.finish(i)));
      if(effective()!==1||run.rateCount!==3)throw Error('cap floor');
    }""")
    settle(0)
    assert p.evaluate(count)==9 and p.evaluate('queue')
    p.evaluate("run.backoffUntil=Date.now()-1;next()");settle(1)
    for i in range(9,14):
        p.evaluate("i=>stub.finish(i)",i)
    wait('!busy()')
    assert p.evaluate(count)==14 and p.evaluate("run.tasks.filter(t=>t.state==='failed').length")==2
    assert p.evaluate("new Set(stub.seen.filter(m=>m.op==='send').map(m=>m.id)).size")==14
    click('export');click('json')
    data=json.loads(p.evaluate("stub.seen.filter(m=>m.op==='export').at(-1).text"))
    assert data['limit']==8 and data['effectiveLimit']==1 and data['rateCount']==3
    print('rate limits 8 -> 4 -> 2 -> 1, Retry-After, in-flight drain, no replay, JSON OK')

    p=pool(15);setup();settle(8)
    click('pause')
    p.evaluate('Promise.all([0,1,2,3,4,5,6,7].map(i=>stub.finish(i)))')
    wait('!busy()')
    assert p.evaluate(count)==8 and p.evaluate('run.tasks.slice(8).every(t=>!t.since)')
    launch();settle(7)
    click('stop');click('end')
    assert p.evaluate("!busy()&&run.tasks.slice(8).every(t=>t.state==='uncertain'&&t.noResend)")
    assert p.evaluate(count)==15
    p=pool(15);setup();settle(8)
    p.evaluate("stub.finish(2,{state:'waiting',answer:'',writeSuspected:true})")
    p.evaluate("Promise.all([0,1,3,4,5,6,7].map(i=>stub.finish(i)))")
    wait('!busy()')
    assert p.evaluate(count)==8 and p.evaluate("run.tasks[2].state==='waiting'")
    print('pause/drain/resume, stop preserves sent rows, and unexpected write holds remaining queue OK')

    p=pool(10)
    p.evaluate("stub.rows[3].risk='请核对库存写入';stub.rows[3].question='库存 +1'")
    setup();settle(3)
    assert len(p.evaluate(batches)[0])==3
    p.evaluate("Promise.all([2,0,1].map(i=>stub.finish(i)))")
    wait("!queue&&run.tasks[3].state==='check'")
    assert p.evaluate(count)==3
    p=load_pair()
    p.evaluate("""stub.rows[1].mode='商品管理';
        stub.candidates=(c,m)=>{
          const idx=stub.seen.filter(a=>a.op==='send').length;
          return [idx===1?c:{...c,mode:'微信小店 · 商品管理',modeID:'catalog'}]
        };void 0""")
    p.evaluate("""const sendOld=webkit.messageHandlers.bench.postMessage;
        webkit.messageHandlers.bench.postMessage=m=>{
          if(m.op==='send')stub.environment.mode=m.mode;
          return sendOld(m);
        };void 0""")
    setup();wait("!busy()&&run.tasks.every(t=>t.state==='done')")
    assert p.evaluate("run.tasks.map(t=>t.result.modeID)")==['example','catalog']
    print('mixed mode receipts and per-row mode verification OK')

    p=pool(5)
    p.evaluate("""stub.rows.forEach((t,i)=>{
        t.title=['01 店铺体验分与查分入口','02 昨天销量第一款的库存试算','03 两家店的权限提示','04 换货单的备货缺口','05 标题校对与更新预览'][i];
        t.mode='商品管理'
    });stub.environment.mode='商品管理';stub.result={mode:'微信小店 · 商品管理',modeID:'catalog'}""")
    click('import')
    p.wait_for_selector('#agree')
    assert p.evaluate(count)==0 and p.locator('.reviewList details').count()==5
    assert '标准 · 7 项' in p.locator('.startPanel .metricSummary').inner_text()
    assert '微信小店' in p.locator('.modeLine').inner_text() and 'Hy4.1 flash' in p.locator('.modeLine').inner_text()
    if out:p.screenshot(path=str(out/'review-040.png'))
    p.locator('summary').first.click()
    assert p.locator('details').first.locator('.plain').inner_text()==p.evaluate('stub.rows[0].question')
    click('close')
    assert p.evaluate('run.tasks.length===5 && !!stub.saved.get(run.id)') and p.evaluate(count)==0
    p.set_viewport_size({'width':900,'height':610})
    click('start')
    assert p.evaluate("document.querySelector('.panel').scrollWidth<=document.querySelector('.panel').clientWidth")
    if out:p.screenshot(path=str(out/'review-min.png'))
    launch();settle(5)
    p.evaluate("stub.finish(1)");settle(4)
    if out:p.screenshot(path=str(out/'queue-040.png'))
    assert '4 题运行中' in p.locator('.counters').inner_text()
    p=load();p.evaluate("stub.rows=[{issue:'未填问题',title:'缺失',question:''}]")
    click('import')
    p.wait_for_selector('.panel')
    assert '没有可运行的题目' in p.locator('.panel').inner_text() and p.evaluate(count)==0
    print('one review after import, cancel keeps imported tasks, invalid rows, minimum viewport OK')

    # 0.5.0 visual fixture: five completed synthetic tasks, summary cards,
    # selected-metric table, review verdicts and the standalone HTML report.
    p=load()
    p.evaluate("""()=>{
      const titles=['店铺体验分与查分入口','销量榜首的库存试算','两家店的权限提示','换货单的备货缺口','标题校对与更新预览'];
      const stats=[[81200,4200,15,28,4],[192800,8900,19,44,1],[23600,5900,5,4,0],[15200,4200,3,2,0],[18500,3800,3,4,0]];
      stub.rows=titles.map((title,i)=>({title,question:'示例问题 '+(i+1)+'：请按题面完成查询或试算，不改变店铺数据。',expected:'参考要点 '+(i+1)+'：仅核对，不提交。',mode:'商品管理'}));
      stub.environment.mode='商品管理';stub.result={mode:'微信小店 · 商品管理',modeID:'catalog'};
      stub.candidates=(c,m)=>{
        const i=stub.rows.findIndex(r=>r.question===m.text);
        if(i<0)throw Error('unknown sample');
        const [totalMs,firstMs,mc,tc,fc]=stats[i], events=[];
        for(let k=0;k<mc;k++)events.push({kind:'model',offsetMs:k*900+200,name:'Hy4.1 flash',ms:900+((k*137)%600),status:'done'});
        for(let k=0;k<tc;k++)events.push({kind:'tool',offsetMs:k*500+100,name:['查询商品','get_store_list','get_shop_score','CommApiCall'][k%4],ms:350+((k*211)%700),status:k<fc?'failed':'done',...(k<fc?{businessCode:'40263'}:{})});
        events.sort((a,b)=>a.offsetMs-b.offsetMs);
        const answer='已完成示例核对，关键结论如下。\\n\\n| 项目 | 结果 |\\n| --- | --- |\\n| 示例项 A | '+(10+i)+' 件 |\\n| 示例项 B | '+(12+i)+' 件 |\\n\\n本回答为界面测试样例，不代表真实店铺数据。';
        return [{...c,mode:'微信小店 · 商品管理',modeID:'catalog',state:'done',answer,totalMs,firstMs,modelMs:Math.round(totalMs*0.42),toolMs:Math.round(totalMs*0.36),waitMs:i===1?1800:null,model:'Hy4.1 flash',configuredModel:'hy4.1-flash',skills:['minishop-connector'],connectors:['minishop-connector'],events}];
      };
    }""")
    setup();wait("!queue&&run.tasks.every(t=>t.state==='done')")
    p.evaluate("""()=>{const verdicts=['pass','partial','pass','pass','pass'];run.tasks.forEach((t,i)=>{t.verdict=verdicts[i];t.note=i===1?'日期口径不完整，结果需补充说明。':i===0?'与参考答案一致，未发现权限变更。':''});save()}""")
    p.evaluate('saving');p.set_viewport_size({'width':1280,'height':900})
    click('view');p.wait_for_selector('.overview')
    summary=p.locator('.summaryGrid').inner_text()
    assert '已评 5 / 5' in summary and '通过 4 · 部分通过 1 · 未通过 0' in summary and '合计 127 次' in summary
    assert p.locator('.overviewTable tbody tr').count()==5
    assert all(v in p.locator('.overviewTable tbody tr').first.inner_text() for v in ('81.2 秒','通过','与参考答案一致'))
    p.evaluate("document.querySelector('#toast').textContent=''")
    if out:p.screenshot(path=str(out/'overview-050.png'))
    p.locator('.overviewTable tbody tr').first.click()
    p.evaluate("document.querySelector('article').scrollTop=9999")
    if out:p.screenshot(path=str(out/'detail-050.png'))
    click('view');p.wait_for_selector('.overview')
    click('metrics')
    if out:p.screenshot(path=str(out/'metrics-050.png'))
    click('close')
    click('metrics');p.locator('.preset').nth(1).click();click('saveMetrics');p.evaluate('saving');p.wait_for_selector('.overview')
    efficient=p.locator('.overviewTable thead th').all_inner_texts()
    assert '判定' not in efficient and '模型' in efficient and '工具' in efficient and '分项耗时' in p.locator('.summaryGrid').inner_text()
    click('metrics');p.locator('.preset').nth(0).click();click('saveMetrics');p.evaluate('saving');p.wait_for_selector('.overview')
    p.set_viewport_size({'width':900,'height':610})
    assert p.evaluate("document.documentElement.scrollWidth<=window.innerWidth")
    p.set_viewport_size({'width':1280,'height':900})
    click('export');click('html')
    doc=p.evaluate("stub.seen.filter(m=>m.op==='export'&&m.format==='html').at(-1).text")
    assert '已评 5 / 5' in doc and '按原题顺序' in doc and '日期口径不完整，结果需补充说明。' in doc
    if out:(out/'report-050.html').write_text(doc,encoding='utf-8')
    print('overview summary cards, five-question report fixture and review notes OK')
    assert not errors,errors
    print('negative greeting, JS error checks OK')
    browser.close()
