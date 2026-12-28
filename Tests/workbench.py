"""Exercise only the packaged UI with a fake bridge. No permission, login, or model is used."""
from playwright.sync_api import sync_playwright
from pathlib import Path
import csv, io, json, sys

directory = Path(__file__).resolve().parents[1]
target = Path(sys.argv[1]).resolve() if len(sys.argv)>1 else directory/'Resources'
out = Path(sys.argv[2]).resolve() if len(sys.argv)>2 else None
bridge = r"""
const seen=[],saved=new Map(),issued=new Set();
window.stub={ax:true,running:true,modes:['经营分析','商品管理','素材生成','订单与售后'],problem:'',hold:false,breakSave:false,seen,saved,
 environment:{application:'微信小店',mode:'经营分析',model:'Hy4.1 flash'},result:{},
 rows:[{title:'一次查询',question:'查看昨天成交件数最高的商品',expected:'仅供核对',mode:'经营分析'},
 {title:'风险',question:'库存 +1',risk:'可能变更库存'},{title:'缺题',question:'',issue:'无题目'}]};
window.webkit={messageHandlers:{bench:{postMessage:async m=>{
 // Keep the operation sequence without retaining every full batch snapshot.
 seen.push(m.op==='save'?{op:m.op}:m);
 const s=window.stub;
 switch(m.op){
 case 'env':return {benchVersion:'0.5.23',benchBuild:'29',desktopIssue:s.desktopIssue||'',benchInstalled:!s.onDiskImage,onDiskImage:s.onDiskImage,installed:s.running,running:s.running,version:'5.14.0',ax:s.ax,sample:'请只回复「连接成功」，不要调用工具或访问任何文件。'};
 case 'previewTarget':return s.unverified?{}:{id:'preview',...s.environment,availableModes:s.modes.slice(),
   unavailable:m.modes.filter(name=>!s.modes.includes(name||m.baseline||s.environment.mode))};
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
   return {problem:s.problem,sentAt:Date.now(),delivery,environment:{...s.environment}};
 }
 case 'checkAllocation':return s.allocate?s.allocate(m):false;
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
        page.set_default_timeout(6500)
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
        assert '后台发题' in p.locator('.checks').inner_text()
        if p.locator('#caps').is_visible():
            assert '可切到其他应用' in p.locator('#caps').inner_text()
            assert '最小化' in p.locator('#caps').inner_text()
        p.locator('#agree').check()
        click('launch')
    def load_pair():
        page=load()
        page.evaluate("stub.rows=[stub.rows[0],{...stub.rows[0]}]")
        return page
    count="stub.seen.filter(m=>m.op==='send').length"
    batches="stub.seen.filter(m=>m.op==='authorizeBatch').map(m=>m.items)"
    def report_action(action,value=None):
        item='[data-r="'+action+'"]'
        if value is not None:item+='[data-value="'+str(value)+'"]'
        p.locator(item).first.click()
    def export(kind,share=False):
        click('export')
        p.locator('#fileType').select_option(kind)
        if share:
            p.locator('#shareText').check()
            p.locator('#shareEvidence').check()
        click('download')
        return p.evaluate("stub.seen.filter(m=>m.op==='export').at(-1).text")
    def shot(name):
        if out:
            out.mkdir(parents=True,exist_ok=True)
            p.screenshot(path=str(out/(name+'.png')))
    def example():
        page=load()
        page.evaluate((directory/'Tests/example.js').read_text()+'\nopenRun(exampleRun());void 0')
        return page
    p=load()
    p.evaluate("stub.running=false;refreshEnv()")
    p.wait_for_selector('[data-do=install]')
    p.evaluate("stub.running=true;stub.ax=false;refreshEnv()")
    click('template')
    assert '意图标签' in p.evaluate("stub.seen.find(m=>m.op==='export').text")
    p.evaluate("stub.rows=Array.from({length:100},()=>({...stub.rows[0]}))")
    click('import')
    wait('run.tasks.length===100&&!loading')
    assert p.locator('[data-do=start]').is_disabled()
    shot('start')
    p.locator('.accessHelp summary').click()
    click('resetAX');click('close')
    assert not p.evaluate("stub.seen.some(x=>x.op==='resetAccess')")
    click('resetAX');click('confirmReset')
    assert p.evaluate("stub.seen.filter(x=>x.op==='resetAccess'&&x.confirmed).length") == 1
    p.evaluate("stub.ax=true;stub.unverified=true;refreshEnv()")
    assert p.locator('[data-do=start]').is_disabled()
    p.evaluate("stub.unverified=false;refreshEnv()")
    click('start');shot('review')
    p.evaluate('stub.ax=false;refreshEnv()')
    p.locator('#agree').check()
    assert p.locator('[data-do=launch]').is_disabled()
    click('close')
    assert p.evaluate(count)==0 and p.evaluate('run.tasks.length')==100
    p.evaluate("stub.onDiskImage=true;stub.ax=true;refreshEnv()")
    assert p.locator('[data-do=start]').is_disabled() and not p.locator('[data-do=settings]').count()
    print('First-use permissions, missing target, disk image, import before approval and cancel OK')
    p=load();setup()
    wait("!busy()&&run.tasks[0].state==='done'")
    assert p.evaluate(count)==1 and p.evaluate('run.tasks.map(t=>t.state)')==['done','skip','invalid']
    assert p.evaluate(batches)==[[dict(id=p.evaluate('run.tasks[0].id'),q='查看昨天成交件数最高的商品',mode='经营分析')]]
    assert '仅供核对' not in json.dumps(p.evaluate("stub.seen.find(m=>m.op==='send')"),ensure_ascii=False)
    report_action('timeline','1:-1')
    assert p.locator('.bb-answer table').count()==1 and p.locator('img').count()==0
    p.locator('#note').fill('核对入口')
    p.locator('[data-edit=intents]').fill('查销量、查库存')
    p.locator('[data-edit=intents]').press('Tab')
    wait("stub.saved.get(run.id).tasks[0].manualIntents.length===2")
    assert not p.locator('[name=verdict]').count()
    redacted=json.loads(export('json'))
    assert len(redacted['tasks'])==1 and 'answer' not in redacted['tasks'][0]['result']
    assert 'session' not in redacted['tasks'][0]
    report_action('back')
    shared=json.loads(export('json',True))
    assert len(shared['tasks'])==3 and shared['tasks'][0]['note']=='核对入口'
    assert all('expected' not in t for t in shared['tasks'])
    assert p.evaluate("csv([['=1+3']]).includes(\"'=1+3\")")
    print('Import, risk and invalid skips, isolated calls, answer tables, notes and sharing scopes OK')
    p=example()
    shot('report')
    assert p.locator('.tasks-grid tbody tr').count()==100
    p.locator('[data-q]').fill('#42')
    assert p.locator('.tasks-grid tbody tr').count()==1
    assert p.locator('.tasks-grid [data-r=timeline][data-value="42:-1"]').count()
    p.locator('[data-q]').fill('')
    assert p.locator('.tasks-grid tbody tr').count()==100
    report_action('summary','failed')
    assert p.locator('.tasks-grid tbody tr').count()==4
    report_action('timeline','37:-1')
    assert '39 秒' in p.locator('.lane').last.inner_text() or '39 秒' in p.locator('.bb-legend').inner_text()
    report_action('back')
    report_action('reset')
    report_action('tab','usage')
    shot('usage')
    report_action('users')
    report_action('user','商家 A')
    assert p.locator('[data-filter=merchant]').input_value()=='商家 A'
    assert '8' in p.locator('tr[data-r=group]').filter(has_text='商品数据分析').inner_text()
    report_action('reset')
    p.locator('button.name-btn').filter(has_text='商品数据分析').click()
    report_action('code','err:10001')
    assert p.locator('.group-info tbody tr').count()==6 and '涉及 4 题' in p.locator('.group-info').inner_text()
    shot('errors')
    rows=list(csv.DictReader(io.StringIO(export('errors',True))))
    assert [int(r['题号']) for r in rows]==[12,12,37,42,58,58]
    assert {r['接口调用分母'] for r in rows}=={'40'} and {r['接口失败率'] for r in rows}=={'25%'}
    p.locator('.group-info tbody tr').filter(has_text='第 42 题').first.click()
    assert '10001' in p.locator('.call-focus').inner_text()
    assert '5.9 秒' in p.locator('#report').inner_text()
    assert p.locator('.lane').count()==6
    shot('error-step')
    report_action('step',2)
    p.evaluate("document.querySelector('#report').scrollTop=0")
    shot('timeline')
    report_action('clock')
    assert ':' in p.locator('.lane').first.inner_text()
    report_action('switchDetail')
    assert '成交金额' in p.locator('.bb-question').inner_text() and '成交件数' in p.locator('.call-focus').inner_text()
    assert '成交件数' in p.locator('.intent-steps .chosen .key-metric').inner_text()
    shot('intent-detail')
    report_action('back')
    report_action('tab','intent')
    report_action('intent','成交金额排名')
    assert p.locator('.intent-grid tbody tr').count()==8
    report_action('sortFilter','成交件数')
    assert p.locator('.intent-grid tbody tr').count()==2
    shot('intent')
    exported=json.loads(export('json',True))
    assert len(exported['tasks'])==2 and 42 in [t['number'] for t in exported['tasks']]
    assert all(t['result']['events'] for t in exported['tasks'])
    p.locator('[data-select=rule]').select_option('first')
    assert p.locator('.intent-grid tbody tr').count()==8
    report_action('reset')
    report_action('tab','tasks')
    p.set_viewport_size({'width':900,'height':610})
    shot('report-min')
    report_action('tab','usage')
    shot('usage-min')
    assert p.evaluate("document.querySelector('#report').scrollWidth<=document.querySelector('#report').clientWidth")
    doc=export('html',True)
    assert 'window.webkit' not in doc and '<img' not in doc
    import tempfile
    with tempfile.TemporaryDirectory() as base:
        file=Path(base)/'offline.html'
        file.write_text(doc)
        offline=browser.new_page(viewport={'width':1112,'height':720},offline=True)
        offline.on('pageerror',lambda e:errors.append(str(e)))
        offline.set_default_timeout(5000)
        offline.goto(file.as_uri())
        offline.wait_for_selector('.tasks-grid')
        assert offline.locator('.tasks-grid tbody tr').count()==100
        offline.locator('[data-r=tab][data-value=usage]').click()
        offline.locator('button.name-btn').filter(has_text='商品数据分析').click()
        offline.locator('[data-r=code][data-value="err:10001"]').click()
        assert offline.locator('.group-info tbody tr').count()==6
        offline.locator('.group-info tbody tr').filter(has_text='第 42 题').first.click()
        assert '10001' in offline.locator('.call-focus').inner_text() and not offline.locator('[data-do]').count()
        assert not offline.evaluate("!!window.webkit")
        offline.close()
    print('PRD sample, timelines, filters, 10001 drill-down and offline parity OK')
    if '--report-only' in sys.argv:
        assert not errors,errors
        browser.close()
        sys.exit(0)
    p=load_pair()
    p.evaluate("stub.rows[1].mode='商店管理';stub.rows.push({...stub.rows[0],mode:'也未启用',risk:'写入'})")
    click('import')
    wait("!checkingTarget&&!!document.getElementById('agree')")
    assert '0.5.23' in p.locator('header .name').inner_text()
    assert p.locator('header .name small').get_attribute('title')=='构建 29'
    reason=p.locator('#needAccess').inner_text()
    assert '第 3 行' in reason and '商店管理' in reason and '商品管理' in reason
    assert '也未启用' not in reason and '题可运行' not in p.locator('.reviewTop').inner_text()
    p.locator('#agree').check()
    assert p.locator('[data-do=launch]').is_disabled()
    p.evaluate("launch()")
    assert p.evaluate(count)==0 and p.evaluate(batches)==[] and not p.evaluate('!!run.startedAt')
    shot('mode-unavailable')
    click('close')
    assert p.locator('[data-do=start]').is_disabled()
    p.evaluate("stub.modes.push('商店管理');refreshEnv()")
    wait('!checkingTarget')
    click('start')
    wait('!checkingTarget')
    assert '按题自动切换' in p.locator('.modeLine').inner_text()
    p.locator('#agree').check()
    p.evaluate('stub.modes.pop();refreshEnv()')
    assert not p.locator('#agree').is_checked() and p.locator('[data-do=launch]').is_disabled()
    assert p.evaluate(count)==0
    print('Mode preflight: incompatible row identified before authorization, risk excluded, recheck requires valid modes OK')

    p=load_pair()
    p.evaluate("""async()=>{stub.desktopIssue='Mac 已锁屏，发题已暂停。';await readEnvironment()}""")
    assert p.evaluate("needTarget().includes('锁屏')&&!ready()&&!previewTarget.id")
    assert p.evaluate(count)==0 and p.evaluate(batches)==[]
    p.evaluate("""async()=>{stub.desktopIssue='';await readEnvironment()}""")
    wait("ready()")
    assert not p.evaluate("!!needTarget()") and p.evaluate(count)==0
    print('Locked Mac clearly blocks launch, unlock by itself never sends OK')

    # Legacy 0.5.2: first row bound, next blocked before typing, no account
    # alias, target, number or planned flags. Only #2–5 may be authorized.
    p=load()
    p.evaluate("""() => {
      const common={group:'评测-ABCD',groupID:'group',mode:'商品管理',model:'Hy4.1 flash',application:'微信小店'};
      const receipt={state:'done',session:'saved-1',groupName:common.group,groupID:'group',groupVerified:true,
        mode:'微信小店 · 商品管理',modeID:'catalog',applicationID:'shop',permissionMode:'fullAccess',
        configuredModel:'hy4.1-flash',answer:'原回答'};
      const tasks=Array.from({length:5},(_,i)=>({id:'item-'+(i+1),mode:'商品管理',row:'第 '+(i+2)+' 行',question:'查看商品 '+(i+1),
        state:'pending',issue:'',risk:'',title:'商品信息 '+(i+1)}));
      Object.assign(tasks[0],{state:'done',since:100,noResend:true,session:'saved-1',environment:common,result:receipt});
      tasks[1].hint='本题未发送。前台控件与工作模式不符，未点击。';
      const old={id:'ABCD',name:'已暂停的五题',limit:8,startedAt:100,verifiedGroupID:'group',tasks};
      stub.saved.set(old.id,structuredClone(old));
      stub.candidates=(c,m)=>[m.id==='saved-1'?{...receipt,account:'账号 A',groupID:stub.mismatch?'wrong':'group'}:
        {...c,mode:'微信小店 · 商品管理',modeID:'catalog',account:'账号 A',groupName:common.group,groupID:'group',groupVerified:true}];
      const bridge=webkit.messageHandlers.bench;
      const original=bridge.postMessage;
      bridge.postMessage=async m=>{
        const r=await original(m);
        if(m.op==='send'){
          r.environment={...common};
          r.sceneEvents=[{at:110,end:530,kind:'mode',label:'切换工作模式',reason:'经营分析 → 商品管理'}];
        }
        return r;
      };
      openRun(old);
      select(1);
    }""")
    assert p.locator('.notice [data-do=start]').count()==1 and not p.locator('.notice [data-do=skip]').count()
    assert '商品管理' in p.locator('.notice').inner_text()
    shot('mode-recovery')
    p.evaluate('stub.mismatch=true')
    p.locator('.notice [data-do=start]').click()
    wait('!checkingTarget')
    p.locator('#agree').check()
    assert p.locator('[data-do=launch]').is_disabled() and '原批账号和分组' in p.locator('#needAccess').inner_text()
    p.evaluate("stub.mismatch=false;refreshEnv()")
    wait('!checkingTarget')
    assert '上次为 账号 A' in p.locator('#accountLabel').inner_text()
    assert '4 题可运行' in p.locator('#planCount').inner_text() and '按题自动切换至 商品管理' in p.locator('.modeLine').inner_text()
    shot('mode-resume')
    launch()
    wait("!busy()&&run.tasks.every(t=>t.state==='done')")
    assert p.evaluate(count)==4 and p.evaluate("stub.seen.filter(m=>m.op==='send').map(m=>m.id)")==['item-2','item-3','item-4','item-5']
    assert p.evaluate("run.tasks[0].session==='saved-1' && run.tasks[0].result.answer==='原回答' && run.tasks[0].result.account==='账号 A'")
    assert p.evaluate("run.tasks.slice(1).every(t=>t.schedule.filter(e=>e.kind==='mode').length===1)")
    assert p.evaluate("new Set(run.tasks.map(t=>t.session)).size===5")
    print('0.5.2 recovery: group mismatch blocks, original account recovered, only #2–5 sent once, 5 sessions and switch evidence OK')
    if '--mode-only' in sys.argv:
        assert not errors,errors
        browser.close()
        sys.exit(0)
    p=load();p.evaluate("stub.problem='发送状态不明，请勿重复发送。'");setup()
    wait("run.tasks[0].state==='uncertain'")
    assert not p.locator('[data-do=copyQ]').count()
    p.evaluate("openRun(structuredClone(run))");click('attention')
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
    click('stop');click('end')
    wait("!active&&run.tasks[0].state==='uncertain'")
    assert p.evaluate(count)==1
    print('blocked preflight requires fresh approval, partial entry never retried OK')
    p=load_pair();p.evaluate("stub.hold=true");setup()
    wait("run.tasks[0].state==='running'")
    click('stop');click('close')
    assert p.evaluate("queue&&live.size===1&&stub.allowed.length===1")
    click('stop');click('end')
    wait("run.tasks[1].state==='stopped'")
    assert p.evaluate(count)==1 and p.evaluate("!!run.stoppedAt")
    print('stop and cancel stop while awaiting results OK')
    p=load();p.evaluate('stub.breakSave=true');setup()
    wait("!active&&run.tasks[0].state==='pending'&&!run.tasks[0].since&&!!document.querySelector('.panel')")
    assert p.evaluate(count)==0
    print('save error blocks send OK')
    p=load();p.evaluate("stub.answer='未连接成功'");click('sample');p.locator('#agree').check();click('launch')
    wait("run.tasks[0].state==='failed'")
    p=load();p.evaluate("stub.answer='连接成功'");click('sample');p.locator('#agree').check();click('launch')
    wait("run.tasks[0].state==='done'&&sampleReceipt===run.id")
    p.evaluate("window.refreshEnv()")
    p=load_pair();setup()
    wait("!queue&&run.tasks.every(t=>t.state==='done')")
    assert p.evaluate(count)==2
    assert p.evaluate("run.tasks[0].session!==run.tasks[1].session")
    p.locator('[data-q]').fill('没有这个任务')
    assert p.locator('tr[data-r=timeline]').count()==0
    p.locator('[data-q]').fill('')
    click('history');click('load')
    assert p.locator('tr[data-r=timeline]').count()==2 and p.evaluate(count)==2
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

    p=load_pair()
    p.evaluate("stub.candidates=(c,m)=>[stub.first?c:(stub.first={...c,state:'failed',answer:'',errorCode:'MODEL_STOP'})];void 0")
    setup()
    wait("!busy()&&run.tasks[1].state==='done'")
    assert p.evaluate("run.tasks[0].state==='failed'") and p.evaluate(count)==2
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

    # WorkBuddy can create a task and delay the first matching transcript.
    # The queue holds its slot and never sends the same question again.
    p=load_pair();p.evaluate("stub.hold=true");setup()
    wait("run.tasks[0].state==='running'&&!live.get(run.tasks[0].id).reading")
    p.evaluate("""async()=>{const clock=Date.now;Date.now=()=>clock()+135000;await scan(run.tasks[0],epoch)}""")
    assert p.evaluate(count)==1 and p.evaluate("queue&&live.size===1&&!run.tasks[0].session&&!run.tasks[1].since")
    assert p.evaluate("run.tasks[0].schedule.some(e=>e.kind==='receiptWait'&&!e.end)")
    p.evaluate("stub.hold=false;scan(run.tasks[0],epoch)")
    wait("!busy()&&run.tasks.every(t=>t.state==='done')")
    assert p.evaluate(count)==2 and p.evaluate("run.tasks[0].schedule.filter(e=>e.kind==='receiptWait'&&e.end>e.at).length===1")
    p=load_pair();p.evaluate("stub.hold=true");setup()
    wait("run.tasks[0].state==='running'&&!live.get(run.tasks[0].id).reading")
    p.evaluate("""async()=>{const clock=Date.now;Date.now=()=>clock()+601000;await scan(run.tasks[0],epoch)}""")
    wait("!busy()&&run.tasks[0].state==='uncertain'")
    assert p.evaluate(count)==1 and p.evaluate("run.tasks[0].noResend&&!run.tasks[1].since")
    p.evaluate("stub.hold=false")
    click('recheck')
    wait("run.tasks[0].state==='done'")
    assert p.evaluate(count)==1 and not p.evaluate("queue")
    print('Slow receipt: observed at 135s, stop after 10min, recheck original only, no extra sends OK')

    for change in ({'mode':'微信小店 · 素材创作'},{'configuredModel':'unexpected-model'}):
        p=load_pair();p.evaluate("value=>stub.result=value",change);setup()
        wait("!queue&&run.tasks[0].state==='uncertain'")
        assert p.evaluate(count)==1 and p.evaluate("run.tasks[1].state")=='pending'
        assert p.evaluate("!!run.tasks[0].hint")
    p=load_pair()
    p.evaluate("""stub.rows.push({...stub.rows[0]})
        stub.candidates=c=>[stub.first?{...c,permissionMode:'default'}:(stub.first=c)]
        void 0""")
    setup()
    wait("!queue&&run.tasks[1].state==='uncertain'")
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
    # An active session passed 30 minutes while still returning new order
    # details. Only true transcript changes extend the observation window.
    p=pool(1)
    p.evaluate("""()=>{
      Object.assign(stub.environment,{group:'test-group',groupID:'A'});
      stub.running={kind:'tool',id:'A1',source:'调用记录',name:'订单详情',status:'running'};
      stub.result={groupVerified:true,groupName:'test-group',groupID:'A',events:[stub.running]};
    }""")
    setup();settle(1)
    p.evaluate("""async()=>{
      const t=run.tasks[0],s=t.session,start=t.checkedAt;
      const poll=async (minutes,events)=>{
        Date.now=()=>start+minutes*60000;
        stub.result.events=events;
        await scan(t,epoch);
        if(t.session!==s)throw Error('lost original turn');
      };
      const a=stub.running,b={...a,id:'A2'};
      const receipt={...a,receiptAt:start+40*60000,status:'done'};
      await poll(20,[a,b]);
      await poll(34,[b,a]);
      if(!queue||t.state!=='running')throw Error('active turn hit absolute cutoff');
      await poll(40,[receipt,b]);
      await poll(57,[{...receipt,ms:7201}]);
      await poll(69,[b,{...receipt,ms:9900}]);
      if(!queue||t.state!=='running')throw Error('receipt did not extend idle timeout');
      await poll(71,[receipt,b,{...b,id:'summary',source:'首轮统计'}]);
    }""")
    wait("!busy()&&run.tasks[0].state==='uncertain'")
    assert p.evaluate(count)==1 and p.evaluate("run.tasks[0].noResend&&run.tasks[0].hint.includes('30 分钟')")
    p.evaluate("stub.ends.set(0,{state:'done',answer:'原任务已结束'});void 0")
    click('recheck')
    wait("run.tasks[0].state==='done'")
    assert p.evaluate(count)==1 and not p.evaluate('queue')
    print('Active turn beyond 30 minutes, receipt renews once, stale partial data never renews, no re-send OK')

    # The title in WorkBuddy can precede a real first user transcript.
    # A reservation is never a result. Allow a small bounded look-ahead, then
    # stop on conflict and do not send a duplicate.
    p=pool(12)
    p.evaluate("""()=>{
      Object.assign(stub.environment,{group:'test-group',groupID:'A'});
      stub.result={groupVerified:true,groupName:'test-group',groupID:'A',account:'one'};
      const regular=stub.candidates;
      stub.candidates=(c,m)=>{
        const pos=stub.rows.findIndex(r=>r.question===m.text);
        if(pos===0)return regular(c,m);
        if(stub.release===pos)return [{...c,session:stub.conflict?'other-id':'provisional-'+pos,state:'running'}];
        return [];
      };
      stub.allocate=m=>({...stub.result,session:'provisional-'+stub.rows.findIndex(r=>r.question===m.text),
        permissionMode:'fullAccess',mode:'微信小店 · 经营分析',modeID:'example',applicationID:'shop',configuredModel:'hy4.1-flash'});
    }""")
    click('import');p.locator('[name=cap][value="100"]').check();launch()
    wait("run.tasks.filter(t=>t.allocatedSession).length===4&&!pumping")
    assert p.evaluate(count)==5 and p.evaluate("launchReceipts===1 && live.size===5 && run.tasks.filter(t=>t.session||t.result).length===1")
    assert '运行中 1' in p.locator('.bb-title').inner_text() and '待核实 4' in p.locator('.bb-title').inner_text()
    p.evaluate("stub.release=2;scan(run.tasks[2],epoch)")
    wait("!!run.tasks[5].allocatedSession&&!pumping")
    assert p.evaluate(count)==6 and p.evaluate("run.tasks[2].session==='provisional-2'&&launchReceipts===2")
    p.evaluate("stub.release=1;stub.conflict=true;scan(run.tasks[1],epoch)")
    wait("!queue&&run.tasks[1].state==='uncertain'")
    assert p.evaluate(count)==6 and p.evaluate("!run.tasks[1].result&&run.tasks[1].noResend")
    print('Pending creation, four-slot bound, deferred binding, mismatched real turn stops without replay OK')

    # The look-ahead grows on independent turns only. Stop on the oldest
    # delayed first message, even if a different pending slot just freed up.
    for verified,window in [(8,8),(16,16),(64,16)]:
        p=pool(verified+window+4)
        p.set_default_timeout(30000)
        p.evaluate("""n=>{
          Object.assign(stub.environment,{group:'test-group',groupID:'A'});
          stub.result={groupVerified:true,groupName:'test-group',groupID:'A',account:'one'};
          const pos=m=>stub.rows.findIndex(r=>r.question===m.text);
          stub.candidates=(c,m)=>{
            const i=pos(m);
            if(i>=n&&i!==stub.release)return [];
            return [{...c,session:'created-'+(stub.redirect??i),state:'done'}];
          };
          stub.allocate=m=>({...stub.result,session:'created-'+pos(m),permissionMode:'fullAccess',
            mode:'微信小店 · 经营分析',modeID:'example',applicationID:'shop',configuredModel:'hy4.1-flash'});
        }""",verified)
        click('import');p.locator('[name=cap][value="100"]').check();launch()
        wait(f"run.tasks.filter(t=>t.allocatedSession).length==={window}&&!pumping")
        assert p.evaluate(count)==verified+window
        assert p.evaluate("[launchReceipts,receiptWindow(),live.size,run.tasks.filter(t=>!!t.result).length]")==[verified,window,window,verified]
        p.evaluate("""async n=>{
          run.tasks[n].sentAt=Date.now()-120001;
          stub.release=n+1;
          await scan(run.tasks[n+1],epoch);
        }""",verified)
        wait(f"launchReceipts==={verified+1}&&!pumping")
        assert p.evaluate(count)==verified+window
        p.evaluate("""async n=>{
          stub.release=n;
          await scan(run.tasks[n],epoch);
        }""",verified)
        wait(f"!!run.tasks[{verified+window+1}].allocatedSession&&!pumping")
        assert p.evaluate(count)==verified+window+2
        p.evaluate("""async n=>{
          stub.redirect=n+3;
          stub.release=n+2;
          await scan(run.tasks[n+2],epoch);
        }""",verified)
        wait(f"!queue&&run.tasks[{verified+2}].state==='uncertain'")
        assert p.evaluate(count)==verified+window+2
        assert p.evaluate("i=>run.tasks[i].noResend&&!run.tasks[i].result&&run.tasks[i].hint.includes('其他题')",verified+2)
    print('Verified-only waiting windows 8/16/16, oldest age guard and reserved session collision stop OK')

    # The selected ceiling is a request. Count only new verified bindings.
    p=pool(103)
    p.set_default_timeout(30000)
    p.evaluate("""()=>{
      Object.assign(stub.environment,{group:'test-group',groupID:'A'});
      stub.result={groupVerified:true,groupName:'test-group',groupID:'A'};
    }""")
    click('import')
    p.locator('[name=cap][value="100"]').check()
    shot('hundred-confirm')
    launch();settle(100)
    assert p.evaluate(count)==100
    assert p.evaluate("[0,8,16,32,64,99].map(i=>run.tasks[i].parallelLimit)")==[8,16,32,64,100,100]
    assert p.evaluate("effective()===100 && launchReceipts===100 && new Set(run.tasks.filter(t=>t.session).map(t=>t.session)).size===100")
    assert '运行中 100' in p.locator('.bb-title').inner_text()
    shot('hundred-running')
    p.evaluate("stub.finish(36)");settle(100)
    assert p.evaluate(count)==101 and p.evaluate("run.tasks[36].state==='done' && !!run.tasks[100].session")
    p.evaluate("""async()=>{
      for(const [i,ceiling] of [50,25,12,6,3,1,1].entries()){
        await stub.finish(i,{state:'failed',rateLimited:true,rateFailure:true,retryAfterMs:60000,answer:''});
        if(effective()!==ceiling||run.backoffUntil-Date.now()<59000)throw Error('wrong backoff at '+i);
      }
      if(launchReceipts!==101||rampAllowed||effective()!==1)throw Error('duplicate receipt or ramp after limit');
    }""")
    assert p.evaluate(count)==101 and p.evaluate("run.tasks[101].state==='pending'&&run.tasks[102].state==='pending'")
    click('pause')
    print('100 held sessions, staged refill, out-of-order completion and 100 → 1 backoff OK')

    p=pool(100);setup();settle(8)
    assert p.evaluate(count)==8 and '上限 8 题' in p.locator('.bb-title').inner_text()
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

    p=pool(10);setup();settle(8)
    click('stop')
    p.evaluate("stub.finish(2)");settle(7)
    assert p.evaluate(count)==8
    click('close');settle(8)
    assert p.evaluate(count)==9
    print('No extra dispatch during stop confirmation. Cancel resumes the active queue OK')

    p=pool(14);setup();settle(8)
    p.evaluate("""async()=>{
      await stub.finish(3,{state:'failed',rateLimited:true,rateFailure:true,retryAfterMs:12000,answer:''});
      if(effective()!==4||run.backoffUntil-Date.now()<11000)throw Error('no server delay');
      await Promise.all([0,1,2,4].map(i=>stub.finish(i)));
    }""")
    settle(3)
    assert p.evaluate(count)==8 and '限流' in p.locator('.bb-title').inner_text()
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
    export('json')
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
    setup();settle(8)
    assert len(p.evaluate(batches)[0])==9 and p.evaluate("run.tasks[3].state==='skip'")
    assert not p.evaluate("stub.seen.some(m=>m.op==='send'&&m.text==='库存 +1')")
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

    p=load_pair();p.evaluate("stub.hold=true");setup()
    wait("run.tasks[0].state==='running'")
    p.evaluate("openRun(structuredClone(stub.saved.get(run.id)))")
    assert p.evaluate("!queue && run.tasks[0].state==='uncertain'") and p.evaluate(count)==1
    click('attention')
    p.evaluate("stub.hold=false")
    click('recheck');wait("!busy()&&run.tasks[0].state==='done'")
    p.evaluate("stub.environment.model='另一个模型'")
    click('start')
    p.locator('#agree').check()
    assert p.locator('[data-do=launch]').is_disabled() and p.evaluate(count)==1
    p.evaluate("stub.environment.model='Hy4.1 flash';refreshEnv()")
    assert not p.locator('#agree').is_checked()
    launch();wait("!busy()&&run.tasks.every(t=>t.state==='done')")
    assert p.evaluate(count)==2
    print('Interrupted run, manual check, changed model blocks resume, restored model only sends unissued items OK')
    p=pool(5)
    p.evaluate("""stub.rows.forEach((t,i)=>{
        t.title=['01 店铺体验分与查分入口','02 昨天销量第一款的库存试算','03 两家店的权限提示','04 换货单的备货缺口','05 标题校对与更新预览'][i];
        t.mode='商品管理'
    });stub.environment.mode='商品管理';stub.result={mode:'微信小店 · 商品管理',modeID:'catalog'}""")
    click('import')
    p.wait_for_selector('#agree')
    assert p.evaluate(count)==0 and p.locator('.reviewList details').count()==5
    assert '微信小店' in p.locator('.modeLine').inner_text() and 'Hy4.1 flash' in p.locator('.modeLine').inner_text()
    if out:p.screenshot(path=str(out/'review-040.png'))
    p.locator('.reviewList summary').first.click()
    assert p.locator('.reviewList details').first.locator('.plain').inner_text()==p.evaluate('stub.rows[0].question')
    click('close')
    assert p.evaluate('run.tasks.length===5 && !!stub.saved.get(run.id)') and p.evaluate(count)==0
    p.set_viewport_size({'width':900,'height':610})
    click('start')
    assert p.evaluate("document.querySelector('.panel').scrollWidth<=document.querySelector('.panel').clientWidth")
    if out:p.screenshot(path=str(out/'review-min.png'))
    launch();settle(5)
    p.evaluate("stub.finish(1)");settle(4)
    if out:p.screenshot(path=str(out/'queue-040.png'))
    assert '运行中 4' in p.locator('.bb-title').inner_text()
    p=load();p.evaluate("stub.rows=[{issue:'未填问题',title:'缺失',question:''}]")
    click('import')
    p.wait_for_selector('.panel')
    assert '没有可运行的题目' in p.locator('.panel').inner_text() and p.evaluate(count)==0
    print('one review after import, cancel keeps imported tasks, invalid rows, minimum viewport OK')
    assert not errors,errors
    browser.close()
