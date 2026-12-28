'use strict';

// Computed from individual, bound first turns. The offline report uses this same model.
function analyzeRun(run) {
  const statuses={done:'已完成',failed:'执行失败',running:'运行中',sending:'运行中',pending:'排队中',
    invalid:'未运行',skip:'未运行',stopped:'未运行',uncertain:'待核对',waiting:'待核对',match:'待核对',check:'待核对'};
  const types={model:'模型',tool:'工具',skill:'Skill',api:'电商 API',wait:'等待',notice:'异常',context:'上下文'};
  const names={
    '/channels/ec/compass/shop/product/analysis':'商品数据分析','/channels/ec/compass/shop/product/data/get':'商品数据详情',
    '/channels/ec/compass/shop/product/list/get':'商品数据列表','/channels/ec/compass/shop/product/detail':'商品分析详情',
    '/channels/ec/compass/shop/overall/get':'经营概览','/channels/ec/product/list/get':'商品列表',
    '/channels/ec/product/get':'查询商品','/channels/ec/product/stock/get':'查询库存','/channels/ec/product/stock/batchget':'批量查库存',
    '/channels/ec/product/stock/batchgetv2':'批量查库存 v2','/channels/ec/mcp/getstorelist':'店铺列表',
    '/channels/ec/mcp/sellerknowledgesearch':'商家知识搜索','/channels/ec/basics/info/get':'店铺基础信息',
    '/channels/ec/order/list/get':'订单列表','/channels/ec/order/search':'订单搜索','/channels/ec/order/get':'订单详情',
    '/channels/ec/compass/shop/transaction/analysis':'交易分析','/channels/ec/compass/shop/live/analysis/get_v2':'直播分析'
  };
  const numeric=n=>Number.isFinite(n)&&n>=0;
  const num=n=>numeric(n)?n:null;
  const diff=(a,b)=>numeric(a)&&numeric(b)&&b>=a?b-a:null;
  const sum=xs=>xs.reduce((a,b)=>a+b,0);
  const avg=xs=>xs.length?sum(xs)/xs.length:null;
  const rate=(a,b)=>b>0&&numeric(a)?Math.round(a*10000/b)/100+'%':'—';
  const seconds=n=>numeric(n)?String(Math.round(n)/1000):'';
  const duration=n=>numeric(n)?(n<1000&&n!==0?Math.round(n)+' ms':seconds(n)+' 秒'):'未取得';
  const distinct=xs=>[...new Set(xs.filter(x=>x!==undefined&&x!==null&&x!==''))];
  const union=spans=>{
    const parts=spans.filter(x=>numeric(x[0])&&numeric(x[1])).sort((a,b)=>a[0]-b[0]);
    let right=0,total=0;
    for(const [start,ms] of parts){const end=start+ms;total+=Math.max(0,end-Math.max(right,start));right=Math.max(right,end)}
    return parts.length?total:null;
  };
  const stateOf=value=>['success','done','ok','completed'].includes(value)?'success':['failed','error'].includes(value)?'failed':'unknown';
  const stateNames={success:'成功',failed:'失败',unknown:'未知',waiting:'等待中',running:'进行中'};
  const apiTitle=a=>names[a.path]||a.path||'接口未识别';
  const keyOf=a=>[a.connector||'连接器未识别',a.path||'接口未识别'].join(' · ');
  const codeOf=e=>e.api?.status==='failed'?(e.api.code??'未返回错误码'):'';
  const labels=t=>distinct([...(Array.isArray(t.intents)?t.intents:[]),...(t.manualIntents||[])]);
  const questions=run.tasks.map((t,i)=>{
    const n=t.number||i+1,r=t.result||{},coverage=r.coverage||{},seq={};
    const events=(r.events||[]).map((e,x)=>{
      const kind=e.kind||'tool',order=seq[kind]=(seq[kind]||0)+1;
      return {...e,kind,order,x,n,apiNo:e.api?(seq.api=(seq.api||0)+1):null,
        title:e.api?apiTitle(e.api):e.name||types[kind],ms:num(e.ms),offsetMs:num(e.offsetMs),
        state:stateOf(e.status),business:e.api?stateOf(e.api.status):null};
    });
    const calls=events.filter(e=>e.api),models=events.filter(e=>e.kind==='model'),tools=events.filter(e=>e.kind==='tool');
    const slow=events.filter(e=>['tool','model','skill'].includes(e.kind)&&numeric(e.ms)).sort((a,b)=>b.ms-a.ms)[0];
    const confirmed=!!(t.confirmed||t.sentAt||t.session||t.delivery==='sent'||r.session);
    const apiFail=calls.filter(e=>e.business==='failed').length,unknown=calls.filter(e=>e.business==='unknown').length;
    const skillLoads=distinct([...tools.filter(e=>e.skill&&e.state==='success').map(e=>e.skill),...(r.skills||[])]);
    const skills=distinct([...skillLoads,...events.map(e=>e.sourceSkill),...events.filter(e=>e.kind==='skill').map(e=>e.name)]);
    const ratios=kind=>events.filter(e=>e.kind===kind).map(e=>[e.offsetMs,e.ms]);
    const used=kind=>{
      const spans=ratios(kind);
      if(spans.some(([a,b])=>!numeric(a)||!numeric(b)))return null;
      return spans.length?union(spans):num(r[kind+'Ms']);
    };
    const times={queue:diff(t.queuedAt,t.preparedAt),send:diff(t.preparedAt,t.sentAt),startup:diff(t.sentAt,r.startedAt),
      elapsed:diff(t.sentAt,r.endedAt),first:num(r.firstMs),total:['failed','done'].includes(t.state)?num(r.totalMs):null,
      combined:diff(t.preparedAt,r.startedAt),ongoing:t.state==='running'?diff(r.startedAt,t.checkedAt):null,longest:num(slow?.ms),
      tool:used('tool'),model:used('model'),wait:used('wait')};
    const waits=(t.schedule||[]).filter(v=>v.kind==='pause'||v.kind==='throttle');
    for(const k of ['pause','throttle'])times[k]=union(waits.filter(e=>e.kind===k).map(e=>[e.at,diff(e.at,e.end)]));
    const shops=distinct(calls.map(e=>e.api.shop));
    const unassigned=calls.some(e=>!e.api.shop);
    const row={n,t,r,events,models,tools,calls,skills,skillLoads,shops,unassigned,apiFail,unknown,confirmed,times,slow,coverage,
      status:statuses[t.state]||'待核对',intents:labels(t),reason:t.issue||t.hint||r.error||t.risk||'',
      planned:t.planned??!['invalid','skip'].includes(t.state)};
    return row;
  });
  function filter(rows,query={}) {
    const includes=(xs,x)=>!x||(x==='?'?!xs.length:xs.includes(x));
    // The displayed question number is stable across filtering and exports.
    // A source row may be offset by a header or come from a different sheet.
    const term=(query.text||'').trim().toLowerCase();
    const exact=term.match(/^(?:[#＃]\s*(\d+)|第\s*(\d+)\s*题)$/);
    return rows.filter(q=>{
      const {t,r}=q;
      return (exact?q.n===Number(exact[1]||exact[2]):!term||[t.title,t.question,t.row,...q.intents].join(' ').toLowerCase().includes(term))
        &&includes([t.merchant].filter(Boolean),query.merchant)&&includes([t.store].filter(Boolean),query.store)
        &&includes([r.account].filter(Boolean),query.account)&&(query.shop==='?'?q.unassigned||!q.shops.length:includes(q.shops,query.shop))
        &&includes(q.skills,query.skill)&&includes(q.intents,query.intent)
        &&(!query.api||q.calls.some(e=>keyOf(e.api)===query.api))
        &&(!query.tool||q.tools.some(e=>(e.toolName||e.name)===query.tool))
        &&(!query.state||({failed:t.state==='failed',done:t.state==='done',incident:t.state==='done'&&q.apiFail>0,
          unknown:q.unknown>0,gap:q.confirmed&&!q.coverage.api,pending:t.state==='pending',
          review:q.status==='待核对',skipped:q.status==='未运行',running:['running','sending'].includes(t.state),
          none:q.coverage.api&&!q.calls.length,called:q.calls.length>0}[query.state]));
    });
  }
  function totals(records) {
    const success=records.filter(c=>c.status==='success').length, failed=records.filter(c=>c.status==='failed').length;
    const unknown=records.length-success-failed,timed=records.filter(c=>numeric(c.ms));
    const affected=records.filter(c=>c.status==='failed');
    const unique=(arr,fn)=>distinct(arr.map(c=>fn(c.q))).length;
    const samples=timed.map(c=>c.ms),count=records.length,questionCount=unique(records,q=>q.n);
    return {count,success,failed,unknown,questionCount,avgCalls:questionCount?count/questionCount:null,
      merchants:unique(records,q=>q.t.merchant),accounts:unique(records,q=>q.r.account),stores:unique(records,q=>q.t.store),
      noSource:unique(records.filter(c=>!c.q.t.merchant),q=>q.n),
      failedQuestions:unique(affected,q=>q.n),failedMerchants:unique(affected,q=>q.t.merchant),
      successRate:rate(success,count),failRate:rate(failed,count),unknownRate:rate(unknown,count),knownRate:rate(count-unknown,count),
      avg:avg(samples),samples:timed.length,longest:timed.reduce((a,b)=>!a||a.ms<b.ms?b:a,null)};
  }
  function groups(rows,kind,options={}) {
    const grouped=new Map();
    const init=(key,name)=>{
      if(!grouped.has(key))grouped.set(key,{key,name,kind,loads:[],records:[]});
      return grouped.get(key)
    };
    for(const q of rows) {
      if(kind==='skill'){
        for(const key of q.skillLoads){
          const evidence=q.tools.filter(e=>e.skill===key&&e.state==='success');
          const group=init(key,key);
          for(const e of evidence.length?evidence:[null])group.loads.push({q,e});
        }
      }
      for(const e of q.events){
        if(kind==='api'?!e.api:e.kind!==kind)continue;
        if(kind==='api'&&options.shop&&!(options.shop==='?'?!e.api.shop:e.api.shop===options.shop))continue;
        if(kind==='api'&&options.sourceSkill&&options.sourceSkill!==e.sourceSkill)continue;
        const key=kind==='api'?keyOf(e.api):kind==='tool'?e.toolName||e.name:e.name;
        const g=init(key,kind==='api'?apiTitle(e.api):key);
        g.records.push({q,e,ms:e.ms,status:kind==='api'?e.business:e.state,code:kind==='api'?codeOf(e):(e.errorCode||e.connectorCode||'')});
      }
    }
    return Array.from(grouped.values(),g=>{
      const counts=totals(g.records);
      const loaded=distinct(g.loads.map(c=>c.q.n)).length, loadCount=g.loads.filter(c=>c.e).length;
      const measurable=g.records.length>0||kind!=='skill'||g.loads.length>0&&g.loads.every(c=>c.q.coverage.skill);
      return {...g,...counts,loaded,loadCount,measurable};
    });
  }
  function summary(rows){
    const confirmed=rows.filter(q=>q.confirmed),done=rows.filter(q=>q.t.state==='done'),failed=rows.filter(q=>q.t.state==='failed');
    const ended=done.length+failed.length,planned=rows.filter(q=>q.planned).length;
    const api=totals(groups(rows,'api').flatMap(g=>g.records));
    const coverage={};
    for(const k of ['model','skill','skillLoad','tool','api'])coverage[k]=confirmed.filter(q=>q.coverage[k]).length;
    return {done:done.length,failed:failed.length,ended,planned,confirmed:confirmed.length,api,coverage,
      withMerchant:confirmed.filter(q=>q.t.merchant).length,merchants:distinct(confirmed.map(q=>q.t.merchant)).length,
      incident:done.filter(q=>q.apiFail).length,
      progress:rate(ended,planned),failureRate:rate(failed.length,planned),doneRate:rate(done.length,planned),
      incidentRate:rate(done.filter(q=>q.apiFail).length,done.length)};
  }
  function parameter(q,{api,tool,param='sort',rule='last'}={}){
    const rows=q.tools.filter(e=>(!tool||(e.toolName||e.name)===tool)&&(!api||e.api&&keyOf(e.api)===api));
    const candidates=tool?rows:rows.filter(e=>e.api);
    const e=rule==='first'?candidates[0]:candidates.at(-1);
    if(!e)return {value:q.coverage[tool?'tool':'api']?'无调用':'调用记录未取得'};
    const v=param==='sort'?e.api?.sort:e.api?.values?.[param];
    return {e,value:v==null||v===''?(param==='sort'?'排序未取得':'参数未取得'):String(v)};
  }
  function modelUsage(records){
    const totals={};
    for(const k of ['inputTokens','outputTokens','ttftMs']){
      const values=records.map(c=>c.e[k]).filter(numeric);
      totals[k]={known:values.length,value:!values.length?null:k==='ttftMs'?avg(values):sum(values)}
    }
    return totals;
  }
  return {questions,numeric,sum,avg,rate,seconds,duration,distinct,union,filter,groups,summary,totals,modelUsage,types,
    stateNames,apiTitle,keyOf,codeOf,diff,parameter};
}
