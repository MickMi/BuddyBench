'use strict';

// Everything that can leave the app goes through the same allowlist, including JSON.
// The offline renderer needs no local paths, conversation IDs, files or native bridge.
function shareSnapshot(run,chosen,{text=false,evidence=false,scope='全部题目',now=Date.now()}={}){
  const mask=value=>String(value??'')
    .replace(/(?:[,，]\s*)?\b(?:rid|request[_-]?id|trace[_-]?id)\s*[:=：]\s*[a-z0-9_-]{8,}/gi,'')
    .replace(/-----BEGIN[^-]*-----[\s\S]*?(?:-----END[^-]*-----|$)/gi,'[凭据已隐藏]')
    .replace(/(?:https?|file):\/\/[^\s，。]+|\/Users\/[^\s，。]+/gi,'[地址已遮蔽]')
    .replace(/(?:authorization|set-cookie|cookie)\s*[:：=][^\r\n]+/gi,'[凭据已隐藏]')
    .replace(/(?:bearer|basic)\s+[\w~+.\/=-]+|sk-[\w-]{10,}|eyJ[\w-]+\.[\w-]+\.[\w-]+/gi,'[凭据已隐藏]')
    .replace(/(?:password|secret|session[_-]?id|token|api[_-]?key|access[_-]?key|signature|credentials?|密钥|令牌|密码|口令|凭据)["']?\s*(?:[:=：]|为|是|\s)\s*(?:"[^"]*"|'[^']*'|[^\t\n，。,;；& ]+)/gi,'[凭据已隐藏]')
    .replace(/(?:[a-z0-9_.+-]+@[a-z0-9.-]+\.[a-z]{2,}|wx[a-f0-9]{12,}|(?:\+?86[- ]?)?1[3-9]\d{9}|\d{12,}[Xx]?)/gi,'[已遮蔽]')
    .replace(/(?:(?:user|shop|store|customer|merchant|open|union|account|app|order)[_-]?(?:id|name|no)|订单(?:号|编号|ID)?|收件人|收货人|姓名|联系人|手机号?|地址|店铺(?:名(?:称)?|编号|ID)?|商家(?:名(?:称)?|编号|ID)?|账号|微信号)["']?\s*(?:[:=：]|是|为)\s*(?:"[^"]*"|'[^']*'|[^\r\n，。;；,]+)/gi,'[身份已遮蔽]')
    .replace(/(?:订单|手机号?|商家ID|店铺ID)\s*[A-Z0-9_-]{4,}/gi,'[身份已遮蔽]')
    .replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f]/g,'');
  const pick=(src,keys)=>{
    const out={};
    for(const key of keys.split(' ')){
      const v=src?.[key];
      if(typeof v==='boolean'||Number.isFinite(v))out[key]=v;
      else if(typeof v==='string')out[key]=mask(v);
    }
    return out;
  };
  const strings=arr=>Array.isArray(arr)?arr.filter(x=>typeof x==='string').map(mask):[];
  const aliases=new Map();
  const alias=(key,name)=>{
    if(!name)return;
    if(new RegExp('^'+key+' (?:[A-F0-9]{12}|[A-Z])$').test(name))return name;
    const id=key+'\0'+name;
    if(!aliases.has(id))aliases.set(id,key+' #'+(aliases.size+1));
    return aliases.get(id);
  };
  const identity=String(run.id||'').replace(/-/g,'');
  const batch=/^[a-f0-9]{32}$/i.test(identity)?'评测-'+identity.slice(0,10).toUpperCase():'离线评测';
  const data={...pick(run,'sample startedAt endedAt stoppedAt effectiveLimit limit rateCount clientVersion'),name:batch,scope:mask(scope),
    exportedAt:now,sharing:{text,evidence},tasks:[]};
  for(const q of chosen){
    const {t,r,n}=q;
    const row={...pick(t,'state planned queuedAt preparedAt sentAt confirmedAt delivery checkedAt parallelLimit clientVersion mode attachments limitedAt limitAfter'),
      number:n,row:mask(t.row||'').replace(/^.*?(\d+)\s*(行)?$/,'原行 $1'),merchant:alias('商家',t.merchant),store:alias('来源店铺',t.store),
      intents:strings(t.intents),manualIntents:strings(t.manualIntents),schedule:[],checks:[],observations:{}};
    if(!/^(原行 \d+|\d+)$/.test(row.row))row.row=text?mask(t.row):'第 '+n+' 题';
    if(text){
      Object.assign(row,pick(t,'title question note row'));
      row.context=pick(t.context,'context askedAt timezone period subject metric filters unit');
    }else row.question='第 '+n+' 题 · 未分享原话';
    if(t.issue||t.hint||t.risk)row.hint=text?mask(q.reason):'本机有状态说明';
    row.environment=pick(t.environment,'application mode model');
    if(q.confirmed)row.confirmed=true;
    row.schedule=(t.schedule||[]).map(e=>pick(e,text?'kind label at end reason':'kind label at end'));
    row.checks=(t.checks||[]).map(e=>({...pick(e,'at'),note:text?mask(e.note):'已核对原会话'}));
    const result={...pick(r,'state startedAt questionAt endedAt firstAt firstMs totalMs modelMs toolMs waitMs model mode configuredModel permissionMode finishReason errorCode unpaired unkeyed unverifiedStarts rateLimited writeSuspected hasSubtasks'),
      account:alias('账号',r.account),coverage:pick(r.coverage,'api tool skill skillLoad model'),skills:strings(r.skills),events:[]};
    if(Array.isArray(r.availableSkills))result.availableSkills=strings(r.availableSkills);
    if(r.gap)result.gap=q.events.some(e=>e.indirectAPI)?'脚本中的接口调用次数无法逐次核对，统计仅含已观察调用。':'本题发起明细不全';
    if(r.hasSubtasks)result.gap=(q.events.some(e=>e.indirectAPI)?result.gap||'':'')+'本题有子任务，仅计入可核实的调用，子任务总量无法独立核全。';
    if(text)Object.assign(result,pick(r,'answer error errorDetail'));
    const ids=new Map(q.events.filter(e=>e.id).map(e=>[e.id,'Q'+n+'-'+(e.x+1)]));
    for(const e of q.events){
      const out=pick(e,'kind name at ms offsetMs receiptAt status toolName skill connector source sourceSkill version versionSource requestedVersion clockNote httpStatus errorCode connectorCode ttftMs inputTokens outputTokens writeSuspected indirectAPI');
      out.id='Q'+n+'-'+(e.x+1);
      if(e.retryOf&&ids.has(e.retryOf))out.retryOf=ids.get(e.retryOf);
      if(e.parentCallID&&ids.has(e.parentCallID))out.parentCallID=ids.get(e.parentCallID);
      if(text&&t.observations?.[e.id||'step'+e.x])row.observations[out.id]=mask(t.observations[e.id||'step'+e.x]);
      if(evidence)Object.assign(out,pick(e,'parameters response error'));
      if(e.api){
        out.api={...pick(e.api,'status code reason connector path count collection masked truncated dataCode dataChecked yesterdayReady receiptSource'),shop:alias('业务店铺',e.api.shop)};
        if(evidence){
          Object.assign(out.api,pick(e.api,'parameters sort response message dataMessage'),{fields:strings(e.api.fields)});
          out.api.values=Object.fromEntries(Object.entries(e.api.values||{}).filter(([k,v])=>
            /^[a-z_]{1,32}$/.test(k)&&!/(?:key|secret|token|cookie|pass|auth|credential|session|email|phone|address)/i.test(k)&&typeof v==='string'
          ).map(([k,v])=>[k,mask(v)]));
        }
        else out.api.masked=true;
      }
      result.events.push(out);
    }
    row.result=result;
    data.tasks.push(row);
  }
  return data;
}

function offlineHTML(data,title=data.name){
  const nonce=Array.from(crypto.getRandomValues(new Uint8Array(16)),n=>n.toString(16).padStart(2,'0')).join('');
  const json=JSON.stringify(data).replace(/</g,'\\u003c').replace(/&/g,'\\u0026').replace(/\u2028/g,'\\u2028').replace(/\u2029/g,'\\u2029');
  const safe=s=>String(s).replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;');
  const cutoff=new Date(data.exportedAt).toLocaleString('zh-CN',{hour12:false});
  const label=[data.scope,!data.sharing?.text?'未含原话和回答':'',!data.sharing?.evidence?'未含参数和返回摘要':''].filter(Boolean).join(' · ');
  return `<!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'nonce-${nonce}'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>BuddyBench · ${safe(title)}</title><style>
body{margin:0;font-family:-apple-system,BlinkMacSystemFont,"PingFang SC","Microsoft Yahei",sans-serif;color:#19233d}
header{background:#fbfbff;border-bottom:1px solid #e2e6f1;box-sizing:border-box;height:60px;display:flex;align-items:center;gap:14px;padding:0 clamp(20px,2.8vw,48px)}
header strong{font-size:17px;letter-spacing:-.5px;white-space:nowrap}header b{font-weight:600;font-size:14px}
header span{margin-left:auto;font-size:12px;color:#596785;text-align:right}
header i{flex:none;background:linear-gradient(140deg,#7677ff,#4139cc);color:white;padding:4px;display:flex;border-radius:9px}
${reportStyle}</style></head>
<body><header><i><svg width="23" height="23" viewBox="0 0 24 24"><path d="M5 6v12M10 4v10M15 8v12M20 6v10" stroke="white" stroke-width="3" stroke-linecap="round"/></svg></i><strong>BuddyBench</strong><b>${safe(title)}</b><span>${safe(label)}<br>离线报告 · ${safe(cutoff)}</span></header>
<main class="bb" id="report"></main><script nonce="${nonce}">'use strict';
${analyzeRun.toString()}
${mountReport.toString()}
mountReport(document.getElementById('report'),${json});
</script></body></html>`;
}

function csv(rows) {
  return rows.map(row=>row.map(value=>{
    let s=String(value??'');
    if(/^[\s\uFEFF]*[=+\-@＝＋－＠]/u.test(s))s="'"+s;
    return '"'+s.replace(/"/g,'""')+'"';
  }).join(',')).join('\r\n')+'\r\n';
}
const exportTypes={html:'离线分析报告 · HTML',questions:'逐题结果 · CSV',calls:'逐次调用 · CSV',usage:'Skill 与 API 用量 · CSV',
  people:'意图与使用者 · CSV',times:'时间明细 · CSV',errors:'当前接口错误明细 · CSV',json:'脱敏记录 · JSON'};
function tableRows(data,type,selection={}){
  const m=analyzeRun(data),qs=m.questions,s=m.summary(qs),join=xs=>xs.join('、');
  const date=n=>Number.isFinite(n)?new Date(n).toISOString():'';
  const key=q=>[q.t.row,q.n];
  const rows=[],keys=['原行','题号'];
  const final=(heads,values)=>{
    const coverage=['model','skill','tool','api'].map(k=>m.types[k]+' '+s.coverage[k]+'/'+s.confirmed).join(' · ');
    const meta=[data.name,data.scope,date(data.exportedAt),coverage];
    return [['批次','题目范围','导出时间 UTC','发起明细完整题 / 已发题',...heads],...values.map(v=>[...meta,...v])];
  };
  if(type==='questions')return final([...keys,'标题','原话','题目状态','原因','来源商家','来源店铺','运行账号','业务店铺','题集意图','人工意图','首轮开始 UTC','首答 ms','整题 ms','模型占用 ms','工具占用 ms',
    'API 发起','业务成功','业务失败','业务未知','业务错误码','结束原因','题目错误码','最终可见回答','本题观察','最后核对 UTC','记录缺口'],
    qs.map(q=>{
      const {t,r}=q,counts=m.summary([q]).api,observed=q.coverage.api||counts.count;
      return [...key(q),t.title,t.question,q.status,q.reason,t.merchant,t.store,r.account,join(q.shops),join(t.intents),join(t.manualIntents),
        date(r.startedAt),q.times.first,q.times.total,q.times.model,q.times.tool,...(observed?[counts.count,counts.success,counts.failed,counts.unknown]:['','','','']),
        join(q.calls.map(m.codeOf).filter(Boolean)),r.finishReason,r.errorCode,r.answer,t.note,date(t.checkedAt),r.gap];
    }));
  if(type==='people'){
    for(const q of qs)rows.push([...key(q),q.t.merchant,q.t.store,q.r.account,join(q.shops),join(q.t.intents),join(q.t.manualIntents),
      join(q.skillLoads),join(q.events.filter(e=>e.kind==='skill').map(e=>e.name)),join(q.tools.map(e=>e.toolName||e.name)),
      join(q.calls.map(e=>m.keyOf(e.api))),q.calls.length||q.coverage.api?q.calls.length:'',q.calls.length||q.coverage.api?q.apiFail:'',q.t.question,q.t.note]);
    return final([...keys,'来源商家','来源店铺','运行账号','业务店铺','题集意图','人工意图','Skill 加载','Skill 执行','工具','电商 API','API 调用','业务失败','原话','本题观察'],rows);
  }
  if(type==='usage'){
    for(const kind of ['skill','api','tool','model']){
      for(const g of m.groups(qs,kind).sort((a,b)=>b.count-a.count)){
        const count=value=>g.measurable?value:'未取得';
        rows.push([m.types[kind],g.name,g.key,kind==='skill'?g.loaded:'',kind==='skill'?g.loadCount||'未取得':'',
          count(g.count),count(g.questionCount),g.avgCalls?.toFixed(2),count(g.merchants),count(g.stores),count(g.accounts),count(g.noSource),
          count(g.success),count(g.failed),count(g.unknown),g.successRate,g.failRate,g.unknownRate,g.knownRate,
          count(g.failedQuestions),count(g.failedMerchants),g.avg,g.samples,join(m.distinct([...g.records,...g.loads].map(x=>x.q.n)))]);
      }
    }
    return final(['层级','名称','分组标识','加载题数','加载次数','调用次数','涉及题数','题均调用','来源商家数','来源店铺数','运行账号数','缺来源题数',
      '成功','失败','未知','成功率','失败率','未知占比','可判定比例','失败题数','失败商家数','平均耗时 ms','计时样本','涉及题号'],rows);
  }
  if(type==='times'){
    for(const q of qs){
      const {t,r}=q;
      const add=(label,step,name,start,ms,offset,why)=>rows.push([...key(q),label,step,name,date(start),offset,ms,why]);
      for(const s of t.schedule)add('调度','',s.label,s.at,m.diff(s.at,s.end),null,s.reason);
      for(const [k,name,start] of [['queue','排队',t.queuedAt],['send','发题操作',t.preparedAt],['startup','启动等待',t.sentAt],['total','整题',r.startedAt],
        ['first','首答',r.startedAt],['elapsed','发出至结束',t.sentAt],['tool','工具占用'],['model','模型占用'],['wait','等待本人']]){
        if(start||q.times[k]!=null)add('题目指标','',name,start,q.times[k]);
      }
      for(const e of q.events)add(m.types[e.kind],e.order,e.title,e.at,e.ms,e.offsetMs,e.clockNote||e.source);
    }
    return final([...keys,'层级','次序','步骤','开始 UTC','相对首轮 ms','耗时 ms','证据或说明'],rows);
  }
  const selected=type==='errors';
  const components=m.groups(qs,'api',selected?{shop:selection.shop,sourceSkill:selection.sourceSkill}:{});
  const group=selected?components.find(g=>g.key===selection.key):null;
  const allowed=new Set(group?.records.map(c=>c.e));
  for(const q of qs){
    for(const e of q.events){
      const a=e.api||{},k=m.keyOf(a);
      if(selected&&(!allowed.has(e)||e.business!=='failed'||(selection.code&&m.codeOf(e)!==selection.code)))continue;
      if(!['skill','model','tool'].includes(e.kind))continue;
      const denom=components.find(g=>g.key===k);
      rows.push([...key(q),m.types[e.kind],e.order,e.id,e.name,e.toolName,e.sourceSkill,e.skill,e.version,e.requestedVersion,e.versionSource,q.t.merchant,q.t.store,q.r.account,
        date(e.at),e.offsetMs,e.ms,m.stateNames[e.state],e.errorCode,e.connectorCode,e.error,e.httpStatus,e.ttftMs,e.inputTokens,e.outputTokens,
        e.apiNo,a.connector,a.path,a.shop,m.stateNames[e.business],a.code??m.codeOf(e),a.message,a.reason,date(e.receiptAt),a.receiptSource,a.dataCode,a.dataMessage,a.dataChecked,a.yesterdayReady,e.indirectAPI?'脚本内调用无法逐次核对':'',
        a.parameters||e.parameters,a.sort,join(a.fields||[]),a.count,a.response||e.response,a.truncated,a.masked,e.retryOf,q.t.observations?.[e.id],
        selected?selection.code||'所有失败':'',e.api?denom?.count:'',e.api?denom?.successRate:'',e.api?denom?.failRate:'',e.api?denom?.unknownRate:'',e.source,e.parentCallID]);
    }
  }
  return final([...keys,'层级','次序','调用标识','名称','实际工具','明确来源 Skill','加载 Skill','版本','请求版本','版本依据','来源商家','来源店铺','运行账号','开始 UTC','相对开始 ms','耗时 ms',
    '执行状态','执行错误码','连接器错误码','执行错误说明','传输状态','首 Token ms','输入 Token','输出 Token','API 次序','连接器','接口路径','业务店铺','业务结果','业务回执码','业务说明','判定依据','回执 UTC','回执来源','数据状态码','数据状态说明','已检查数据','昨日数据已就绪','调用覆盖提示',
    '关键参数','排序','返回字段','条数','返回摘要','已截断','已遮蔽','重试来源','步骤观察','错误筛选','接口调用分母','接口成功率','接口失败率','接口未知占比','证据来源','上级调用标识'],rows);
}

function exportDialog(){
  if(!run||!report)return;
  const current=ui.section&&ui.question;
  const error=ui.tab==='usage'&&!ui.users&&ui.group&&JSON.parse(ui.group)[0]==='api'&&(ui.code==='failed'||ui.code?.startsWith('err:'));
  const by=report.subset().length;
  const filtered=by<run.tasks.length;
  const options=Object.entries(exportTypes).filter(([key])=>key!=='errors'||error).map(([key,label])=>`<option value="${key}">${label}</option>`);
  dialog('导出报告',`<label>导出范围<select id="fileScope">
    ${current?`<option value="one">第 ${ui.question} 题</option>`:''}
    ${filtered&&by?`<option value="filter">当前筛选 · ${by} 题</option>`:''}
    <option value="all">全部 · ${run.tasks.length} 题</option></select></label>
    <label>文件类型<select id="fileType">${options.join('')}</select></label>
    <label><input type=checkbox id="shareText">包含脱敏原话、回答、上下文与备注</label>
    <label><input type=checkbox id="shareEvidence">包含脱敏参数、错误说明和返回摘要</label>
    <p class="sub">始终排除参考答案、凭据和原始会话。请检查下方内容后再分享。</p>
    <div id="exportPreview" class="data-preview"></div>`,B('download','选择保存位置','btn primary'));
  exportPreview();
}
function captureExport(){
  const type=$('#fileType').value,scope=$('#fileScope'),model=analyzeRun(run);
  const chosen=scope.value==='one'?model.questions.filter(q=>q.n===ui.question):scope.value==='filter'?report.subset():model.questions;
  const key=ui.group?JSON.parse(ui.group)[1]:'',code=ui.code?.startsWith('err:')?ui.code.slice(4):'';
  const criteria=scope.value==='filter'?Object.entries(ui.filters).filter(([,v])=>v).map(([k,v])=>k==='text'?'原话关键词':v).join('、'):'';
  const selection={key,code,shop:ui.filters.shop,sourceSkill:ui.attributed?ui.filters.skill:''};
  const scopeName=scope.value==='one'?'第 '+ui.question+' 题':scope.value==='filter'?'筛选 '+chosen.length+' 题':'全部 '+chosen.length+' 题';
  const detail=scope.value==='filter'&&ui.tab==='intent'&&ui.sortFilter?
    ' · '+(ui.rule==='first'?'首次':'末次')+' '+(ui.compareAPI||'')+' '+(ui.param||'排序')+'='+ui.sortFilter:'';
  const includeEvidence=$('#shareEvidence').checked;
  const data=shareSnapshot(run,chosen,{text:$('#shareText').checked,evidence:includeEvidence,
    scope:scopeName+(criteria?' · '+criteria:'')+(includeEvidence?detail:detail?' · 已按参数筛选':'')+(type==='errors'?' · '+key+' · '+(code||'失败'):'')});
  return {data,selection,type};
}
let exportCache;
function exportPreview(){
  const errors=$('#fileType').value==='errors',scope=$('#fileScope');
  if(errors)scope.value=[...scope.options].some(o=>o.value==='filter')?'filter':'all';
  scope.disabled=errors;
  const {data,type,selection}=captureExport();
  exportCache={data,type,selection};
  const s=analyzeRun(data),summary=s.summary(s.questions);
  const details=[data.scope+' · '+summary.api.count+' 次 API 调用'];
  const csvType=!['json','html'].includes(type);
  if(csvType){
    const rows=tableRows(data,type,selection);
    details.push(`明细 ${rows.length-1} 行`,csv(rows));
    $('[data-do=download]').disabled=rows.length<2;
  }else{
    $('[data-do=download]').disabled=!data.tasks.length;
    for(const q of s.questions){
      const fields=[q.t.row,q.t.title,q.t.question,q.r.answer,q.t.note,q.r.errorDetail,q.reason,q.intents.join('、'),...Object.values(q.t.context||{}),...Object.values(q.t.observations||{}),
        ...q.events.flatMap(e=>[e.parameters,e.response,e.error,e.api?.parameters,e.api?.response,e.api?.message])].filter(Boolean);
      if(data.sharing.text||data.sharing.evidence)details.push('第 '+q.n+' 题\n'+fields.join('\n'));
    }
    if(!data.sharing.text&&!data.sharing.evidence){
      details.push('仅含脱敏标识、意图标签、状态、时间、用量与回执码。');
      details.push('意图标签　'+(s.distinct(s.questions.flatMap(q=>q.intents)).join('、')||'无'));
    }
  }
  $('#exportPreview').textContent=details.join('\n\n');
}
async function output(format){
  const template=format==='template';
  let text;
  if(template){
    format='csv';text=csv([['标题','问题','参考答案','工作模式','意图标签','商家标识','店铺标识','提问日期','时区','时间范围','指标','对象','筛选条件','单位','上下文'],
      ['加法示例','请计算 17 加 25 的结果，只回复数字。','42','','计算','','','','','','','','','','']]);
  }else{
    const {data,type,selection}=exportCache;
    text=type==='html'?offlineHTML(data):type==='json'?JSON.stringify(data,null,2):csv(tableRows(data,type,selection));
    format=['json','html'].includes(type)?type:'csv';
  }
  try{
    if(await rpc('export',{format,template,text,category:template?'template':exportCache?.type||''})){
      if(!template)closeModal();
      toast(template?'样表已保存':'报告已导出');
    }
  }catch(err){toast('未能导出。'+String(err?.message||err))}
}
