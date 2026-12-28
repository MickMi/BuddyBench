'use strict';

function mountReport(el,run,ui={},host={}) {
  const m=analyzeRun(run),{questions:all,rate,duration,avg,numeric,distinct,types,stateNames}=m;
  const esc=raw=>String(raw??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  const btn=(action,label,v='',cls='txt',title='')=>`<button type="button" data-r="${action}" data-value="${esc(v)}" class="${cls}"${title?` title="${esc(title)}"`:''}>${label}</button>`;
  const place=(text='未取得')=>`<span class="dim">${esc(text)}</span>`;
  const val=(v,f=esc)=>v!=null&&v!==''?f(v):place();
  const time=(ms,clock=false)=>numeric(ms)?new Date(ms).toLocaleString('zh-CN',clock?{hour12:false,hour:'2-digit',minute:'2-digit',second:'2-digit',fractionalSecondDigits:3}:{hour12:false}):'未取得';
  const take=(arr,key)=>distinct(arr.flatMap(q=>key(q)||[]));
  const tones={failed:'bad',success:'good',waiting:'amber',running:'blue'};
  const tone=(s,label)=>`<span class="${tones[s]||'dim'}">${esc(label||stateNames[s]||'未知')}</span>`;
  const status=q=>tone(({done:'success',failed:'failed',waiting:'waiting',match:'waiting',uncertain:'waiting',running:'running',check:'waiting',sending:'running'})[q.t.state],q.status);
  const cell=(v,cls='')=>`<td class="${cls}">${v}</td>`;
  const table=(head,rows,blank='暂无匹配记录',cls='')=>`<div class="bb-table ${cls}"><table><thead><tr>${head.map(v=>`<th>${v}</th>`).join('')}</tr></thead><tbody>${rows.join('')||`<tr><td colspan="${head.length}" class="empty-row">${esc(blank)}</td></tr>`}</tbody></table></div>`;
  const tr=(r,key,body,cls='')=>`<tr ${r?`data-r="${r}" data-value="${esc(key)}"`:''} class="${cls}">${body}</tr>`;
  const opt=(pairs,value)=>pairs.map(([v,title])=>`<option value="${esc(v)}" ${v===value?'selected':''}>${esc(title)}</option>`).join('');
  const select=(key,label,pairs,value,filter=false)=>`<select aria-label="${label}" title="${label}" ${filter?'data-filter':'data-select'}="${key}">${opt(pairs,value)}</select>`;
  const head=(title,action='')=>`<div class="bb-line"><h3>${title}</h3>${action}</div>`;
  const pairs=xs=>`<dl>${xs.filter(pair=>pair&&pair[1]!=null&&pair[1]!=='').map(([label,value])=>`<div><dt>${esc(label)}</dt><dd>${esc(value)}</dd></div>`).join('')}</dl>`;
  const tagText=q=>q.intents.join('、')||'未标注意图';
  const statusOf=e=>e.api?e.business:e.state;
  const bad=e=>e.business==='failed'||e.state==='failed';
  const actionKey=(q,e)=>q.n+':'+(e?.x??-1);
  const detailButton=(q,e,label,view='timeline')=>btn(view,esc(label),actionKey(q,e));
  const timeOf=(q,e)=>ui.clock?time(e.at??(numeric(e.offsetMs)&&numeric(q.r.startedAt)?q.r.startedAt+e.offsetMs:null),true):numeric(e.offsetMs)?'+'+duration(e.offsetMs):'未取得';
  const allSummary=m.summary(all);
  ui.filters??={};ui.tab??='tasks';ui.sort??='total';ui.rank??='count';
  const f=ui.filters;
  const facets={
    merchant:['来源商家',take(all,q=>q.t.merchant)],store:['来源店铺',take(all,q=>q.t.store)],
    account:['运行账号',take(all,q=>q.r.account)],shop:['业务店铺',take(all,q=>q.shops)],
    intent:['意图标签',take(all,q=>q.intents)],skill:['Skill',take(all,q=>q.skills)],
    tool:['工具',take(all,q=>q.tools.map(e=>e.toolName||e.name))],
    api:['电商 API',take(all,q=>q.calls.map(e=>m.keyOf(e.api)))]
  };
  const labels={failed:'执行失败',done:'已完成',incident:'有回答但接口失败过',unknown:'业务结果未知',gap:'发起记录不全',review:'待核对',running:'运行中',pending:'排队中',skipped:'未运行',none:'无业务调用',called:'发生业务调用'};
  function top(){
    const s=allSummary, api=s.api;
    const entry=(key,title,n,unit,style='')=>btn('summary',`<span>${title}</span><b class="${style}">${n} <em>${unit}</em><i>›</i></b>`,key,'bb-score'+(f.state===key?' chosen':''));
    const lifecycle=run.stoppedAt?'已停止':host.live?'评测中':all.some(q=>q.t.state==='running'||q.t.state==='sending')?'进行中快照':all.some(q=>q.status==='待核对')?'待核对':all.some(q=>q.t.state==='pending')?'尚未结束':'已结束';
    const covered=s.coverage.api;
    const count=api.count||covered?api.count:'—';
    return `<div class="bb-line bb-title"><h2>${all.length} 道题 <small>${esc(lifecycle)}</small></h2>
      ${host.queueInfo?.()||''}
      ${btn('coverage',`API 发起记录完整 ${covered} / ${s.confirmed} 题 ${ui.cover?'▴':'▾'}`,'',covered===s.confirmed&&s.confirmed?'txt good':'txt amber')}</div>
      <div class="bb-scores">${entry('done','已完成',s.done,'题')+entry('failed','执行失败',s.failed,'题','bad')
        +entry('incident','有回答但接口失败过',s.incident,'题','amber')+entry('called','业务接口调用',count,'次')
        +entry('unknown','业务结果未知',numeric(count)?api.unknown:'—','次','amber')}</div>
      ${covered<s.confirmed?`<div class="bb-alert">还有 ${s.confirmed-covered} 题未核实完整发起记录，用量与比例仅代表已观察调用。 ${btn('coverage','查看覆盖')}</div>`:''}
      ${ui.cover?coverage():''}<div class="bb-tabs" role="tablist">${[['tasks','任务明细'],['usage','Skill 与 API 用量'],['intent','意图与调用']].map(([k,v])=>btn('tab',v,k,ui.tab===k?'current':'')).join('')}
      <div class="spacer"></div>${ui.tab==='usage'?btn('users',ui.users?'查看用量 ›':'查看使用者 ›'):''}
      ${ui.tab==='tasks'?select('sort','排序方式',[['total','按整题用时 ↓'],['first','按首答用时 ↓'],['longest','按最长单次调用 ↓'],['index','按题号 ↑']],ui.sort):''}</div>`;
  }
  function coverage(){
    const s=allSummary;
    const layers=[['api','电商 API'],['model','模型请求'],['tool','工具'],['skillLoad','Skill 加载'],['skill','Skill 执行']];
    const info=layers.map(([key,name])=>{
      const missing=all.filter(q=>q.confirmed&&!q.coverage[key]);
      return `<div><b>${name}</b>　${s.coverage[key]}/${s.confirmed} 题 · ${rate(s.coverage[key],s.confirmed)}
        ${missing.length?`<details><summary>${missing.length} 题不完整</summary><div class="bb-wrap">${missing.map(q=>detailButton(q,null,'第 '+q.n+' 题')).join('')}</div></details>`:''}</div>`;
    }).join('');
    return `<div class="bb-box">${head('发起明细覆盖','已确认发出 '+s.confirmed+' 题')}<div class="bb-coverage">${info}</div>
      ${pairs([['计划',s.planned+' 题'],['执行进度',s.progress],['完成率',s.doneRate],['执行失败率',s.failureRate],['已完成题中接口失败过',s.incidentRate],
        ['业务可判定',`${s.api.success+s.api.failed} / ${s.api.count} 次 · ${s.api.knownRate}`],['截止',time(run.exportedAt||run.stoppedAt||run.endedAt||Date.now())]])}</div>`;
  }
  function filters(rows){
    const primary=ui.tab==='usage'?['merchant','store','account']:ui.tab==='intent'?['intent','api']:['intent'];
    const facet=k=>{
      const [label,items]=facets[k];
      const pairs=items.map(x=>[x,x]);
      if(!['api','tool'].includes(k))pairs.push(['?',k==='intent'?'未标注':'未提供']);
      return select(k,label,[['','全部'+label],...pairs],f[k],true)
    };
    const more=Object.keys(facets).filter(k=>!primary.includes(k)),used=more.filter(k=>f[k]).length;
    const active=Object.values(f).some(Boolean);
    return `<div class="bb-filter"><input data-q="keyword" type="search" aria-label="搜索原题、意图或题号" placeholder="原题、意图或 #题号" value="${esc(f.text)}">
      ${select('state','题目状态',[['','全部状态'],...Object.entries(labels)],f.state,true)}${primary.map(facet).join('')}
      ${btn('more','筛选'+(used?' · '+used:'')+(ui.more?' ▴':' ▾'),'','minor')}
      ${active?btn('reset','清空'):''}<span class="spacer"></span><small>${rows.length} 题</small></div>
      ${ui.more||used?`<div class="bb-filter extra">${more.map(facet).join('')}</div>`:''}`;
  }
  function elapsed(q){
    if(q.t.state==='running')return `<span data-elapsed="${Number(q.n)}">${numeric(q.times.ongoing)?'已用 '+duration(q.times.ongoing):'进行中'}</span>`;
    return duration(q.times.total)
  }
  function taskList(rows){
    const ratio=q=>q.calls.length?`${q.apiFail} / ${q.calls.length}`:q.coverage.api?'无调用':'未取得';
    const sorted=[...rows].sort((a,b)=>ui.sort==='index'?a.n-b.n:(b.times[ui.sort]??-1)-(a.times[ui.sort]??-1)||a.n-b.n);
    const content=sorted.map(q=>tr('timeline',actionKey(q),
      cell(`<b>${q.n}</b>`)+cell(`<div class="crop" title="${esc(q.t.question)}">${esc(q.t.question||q.t.title||q.t.row)}</div>${q.reason?`<small class="crop">${esc(q.reason)}</small>`:''}`,'wide')
      +cell(status(q))+cell(elapsed(q))+cell(duration(q.times.first))
      +(ui.sort==='longest'?cell(q.slow?detailButton(q,q.slow,duration(q.slow.ms)):place()):'')
      +cell(ratio(q)+(q.unknown?`<small>未知 ${q.unknown}</small>`:!q.coverage.api&&q.calls.length?'<small>部分记录</small>':''),q.apiFail?'bad':'')
      +cell(btn('timeline','时间线 ›',actionKey(q)))));
    const stats=['done','failed'].map(key=>{
      const subset=rows.filter(q=>q.t.state===key);
      const values=subset.map(q=>q.times.total).filter(numeric);
      return values.length?`${key==='done'?'完成':'执行失败'}均值 ${duration(avg(values))} · ${values.length} 题`:'';
    }).filter(Boolean);
    return table(['题号','商家原话','执行结果','整题用时','首答',...(ui.sort==='longest'?['最长调用']:[]),'API 失败 / 调用','查看'],content,'没有匹配的题目','tasks-grid')
      +`<div class="bb-foot">${esc(stats.join('　 /　 '))}</div>`;
  }
  function groupTable(rows,kind){
    const skills=kind==='skill',api=kind==='api',models=kind==='model';
    const groups=m.groups(rows,kind,{shop:f.shop,sourceSkill:ui.attributed?f.skill:''});
    const rank=g=>!g.measurable?-1:ui.rank==='ratio'?(g.count?g.failed/g.count:-1):g[ui.rank];
    groups.sort((a,b)=>rank(b)-rank(a));
    const label=types[kind],hasComplete=rows.some(q=>q.coverage[kind]);
    const coverage=rows.filter(q=>q.confirmed),missing=coverage.filter(q=>!q.coverage[kind]).length;
    const total=m.totals(groups.flatMap(g=>g.records));
    const headCols=skills?['加载题数','执行题数']:['涉及题数'];
    const summary=api?`<small>${total.count||hasComplete?total.count+' 次调用　成功 '+total.success+'　失败 '+total.failed+'　未知 '+total.unknown+'　可判定 '+total.knownRate:'未取得调用记录'}</small>`:'';
    const line=groups.map(g=>{
      const key=JSON.stringify([kind,g.key]),chosen=ui.group===key;
      const value=v=>g.measurable?v:'—';
      const meta=api?`<small class="crop" title="${esc(g.key)}">${esc(g.key.split(' · ')[0])}</small>`:'';
      const primary=cell(`${btn('group',esc(g.name),key,'name-btn',g.key)}${meta}`,'metric-name');
      const cols=skills?cell(g.loaded)+cell(value(g.questionCount)):cell(g.questionCount);
      const people=g.merchants?g.merchants+' 家':place('—');
      const usage=models?m.modelUsage(g.records):null;
      const tokens=k=>usage[k].known?`${usage[k].value.toLocaleString('zh-CN')}<small>${usage[k].known}/${g.count} 次</small>`:place('—');
      return tr('group',key,primary+cols+cell(people)+cell(g.measurable?g.count:place())+
        cell(value(g.success))+cell(value(g.failed),g.failed?'bad':'')+cell(value(g.unknown),g.unknown?'amber':'')+
        cell(g.successRate)+cell(g.failRate,g.failed?'bad':'')+
        (models?cell(tokens('inputTokens'))+cell(tokens('outputTokens'))+cell(duration(usage.ttftMs.value)+`<small>${usage.ttftMs.known}/${g.count} 次</small>`):''),
        chosen?'chosen':'');
    });
    const focus=groups.find(g=>JSON.stringify([kind,g.key])===ui.group);
    return `<div class="bb-section" data-metric="${kind}">${head(label+'　'+summary,missing?`<small class="amber">${missing} / ${coverage.length} 题记录未核实完整</small>`:'')}
      ${table([label+' 名称',...headCols,'来源商家',skills?'执行次数':'调用次数','成功','失败','未知','成功率','失败率',...(models?['输入 Token','输出 Token','平均首 Token']:[])],line,
      hasComplete?'所选范围无记录':'未取得可核实的'+label+'记录','metric-grid')}
      ${focus?breakdown(focus):''}</div>`;
  }

  const dataNote=a=>a?.dataCode!=null&&a.dataCode!=='0'?'数据状态 '+a.dataCode+(a.yesterdayReady===false?' · 昨日数据未就绪':''):'';
  function breakdown(g){
    const buckets=new Map();
    for(const c of g.records.filter(c=>c.status==='failed')){
      const k=c.code||'未返回错误码';
      buckets.set(k,(buckets.get(k)||0)+1);
    }
    const source=ui.code==='loaded'?g.loads:g.records.filter(c=>!ui.code||(ui.code.startsWith('err:')?
      c.status==='failed'&&(c.code||'未返回错误码')===ui.code.slice(4):c.status===ui.code));
    const byQuestion=new Map();
    for(const c of source){
      if(!byQuestion.has(c.q.n))byQuestion.set(c.q.n,[]);
      byQuestion.get(c.q.n).push(c)
    }
    const chip=(v,name,n)=>btn('code',esc(name)+'　'+n,v,ui.code===v||(!ui.code&&!v)?'chip selected':'chip');
    const states=g.measurable?[chip('','全部',g.count),chip('success','成功',g.success),chip('failed','失败',g.failed),chip('unknown','未知',g.unknown)]:[];
    const lines=source.map(({q,e,status,code})=>{
      const isLoad=ui.code==='loaded';
      return tr('timeline',actionKey(q,e),cell(detailButton(q,e,'第 '+q.n+' 题'))+
        cell(esc(isLoad?'加载':e?.api&&g.kind==='api'?'API '+e.apiNo:types[g.kind]+' '+(e?.order??'—')))+
        cell(val(q.t.merchant))+cell(duration(e?.ms))+cell(isLoad?'已加载':tone(status))+
        cell(esc(g.kind==='api'?(code||e?.api.code||'—'):(code||'—')))+
        cell(esc((g.kind==='api'?[e?.api.message||e?.api.reason,dataNote(e?.api)].filter(Boolean).join(' · '):e?.error)||e?.name||'—'),'wrap-cell')
        +cell(detailButton(q,e,'核对 ›','compare')));
    });
    const value=x=>g.measurable?x:'未取得';
    return `<div class="bb-box group-info">${head(`<span>${esc(g.name)}</span>`,btn('closeGroup','收起 ↑'))}
      ${g.kind==='api'?`<small>${esc(g.key)}</small>`:''}
      ${pairs([['成功率',g.successRate],['失败率',g.failRate],['加载次数',g.kind==='skill'?g.loadCount||'未取得':null],['题均调用',g.avgCalls?.toFixed(2)],['失败题数',value(g.failedQuestions)],
        ['失败商家',value(g.failedMerchants+' 家')],['来源缺失',value(g.noSource+' 题')],
        ['平均耗时',g.samples?duration(g.avg)+' · '+g.samples+' 次':'未取得'],['未知占比',g.unknownRate],['可判定',g.knownRate]])}
      ${g.longest?detailButton(g.longest.q,g.longest.e,'最长 '+duration(g.longest.ms)+' · 第 '+g.longest.q.n+' 题 ›'):''}
      <div class="bb-wrap">${states.join('')}${g.loaded?chip('loaded','加载题数',g.loaded):''}
      ${[...buckets].map(([code,n])=>chip('err:'+code,code,n)).join('')}</div>
      <div class="bb-wrap"><b>涉及 ${byQuestion.size} 题</b>${[...byQuestion].map(([n,rs])=>detailButton(rs[0].q,rs[0].e,'第 '+n+' 题 × '+rs.length)).join('')}</div>
      ${table(['原题','次序','来源商家','耗时','结果','错误码','判定依据或说明','对照'],lines,'无对应调用','detail-grid')}</div>`;
  }

  function usersTable(rows){
    const by=ui.userBy||'merchant',byShop=by==='shop';
    const keys=distinct(rows.flatMap(q=>byShop?(q.shops.length?[...q.shops,...(q.unassigned?['?']:[])]:['?']):[q.t[by]||q.r[by]||'?']));
    const groups=keys.map(key=>{
      const related=m.filter(rows,{[by]:key}),apis=m.groups(related,'api',{shop:byShop?key:f.shop});
      const s=m.totals(apis.flatMap(g=>g.records)),skills=m.groups(related,'skill');
      const count=skills.reduce((n,g)=>n+g.count,0);
      const common=gs=>gs.filter(g=>g.count).sort((a,b)=>b.count-a.count).slice(0,3).map(g=>`${g.name} × ${g.count}`).join('、');
      return {key,s,related,count,commonAPI:common(apis),commonSkills:common(skills),known:related.some(q=>q.coverage.api)}
    }).sort((a,b)=>b.s.count-a.s.count);
    const body=groups.map(g=>tr('user',g.key,cell(btn('user',esc(g.key==='?'?'未提供':g.key),g.key))+cell(g.related.length)+cell(g.count||place('—'))+cell(val(g.commonSkills),'wrap-cell')+
      cell(g.s.count||g.known?g.s.count:'—')+cell(g.s.count||g.known?g.s.failed:'—',g.s.failed?'bad':'')+cell(val(g.commonAPI),'wrap-cell')));
    return `<div class="bb-section">${head('使用者',select('userBy','使用者维度',['merchant','store','account','shop'].map(k=>[k,facets[k][0]]),by))}
      ${table([facets[by][0],'题数','Skill 执行','常用 Skill','API 调用','API 失败','常用接口'],body)}
      ${byShop?'<div class="bb-foot">业务店铺来自实际请求。Skill 按涉及题列出。</div>':''}</div>`;
  }
  function usage(rows){
    const s=m.summary(rows);
    return `<div class="bb-line bb-meta"><small>来源商家 ${s.merchants} 家　·　有标识 ${s.withMerchant}/${s.confirmed} 题　·　未提供 ${s.confirmed-s.withMerchant} 题　·　来源覆盖 ${s.confirmed?rate(s.withMerchant,s.confirmed):'—'}</small>
      ${ui.users?'':select('rank','用量排序',[['count','按调用次数 ↓'],['failed','按失败次数 ↓'],['ratio','按失败率 ↓'],['merchants','按商家数 ↓']],ui.rank)}</div>
      ${f.skill?`<div class="bb-line tiny">${ui.attributed?'仅看有明确 Skill 来源的 API':'按同题出现统计，API 调用来源可能未确认'}${btn('attribute',ui.attributed?'查看全部同题调用':'仅看明确归属的 API')}</div>`:''}
      ${ui.users?usersTable(rows):['skill','api','tool','model'].map(k=>groupTable(rows,k)).join('')}`;
  }

  function timing(q){
    const entries=q.events, known=entries.filter(e=>numeric(e.offsetMs));
    const end=Math.max(1,q.times.total||0,q.times.first||0,...known.map(e=>e.offsetMs+(e.ms||0)));
    const pct=n=>(100*n/end).toFixed(4)+'%';
    const ticks=Array.from({length:7},(_,i)=>Math.round(end*i/6));
    const tick=(n,i)=>ui.clock&&numeric(q.r.startedAt)?time(q.r.startedAt+n,true).split('.')[0]:(i===0?'0':m.seconds(n))+' s';
    const stamps=ticks.map((n,i)=>`<span style="left:${pct(n)}">${tick(n,i)}</span>`).join('');
    const tickLine=`<div class="bb-time scale"><span>首轮开始</span><div class="axis">${stamps}</div><span>持续时间</span></div>`;
    let edge=0;
    const gaps=[];
    const lines=entries.map(e=>{
      const valid=numeric(e.offsetMs),w=numeric(e.ms),critical=bad(e),selected=e.x===ui.step;
      if(valid&&w){
        if(e.offsetMs>edge)gaps.push([edge,e.offsetMs-edge]);
        edge=Math.max(edge,e.offsetMs+e.ms)
      }
      const style=critical?'failure':e.kind==='model'?'model':e.kind==='tool'?'tool-call':'waiting';
      const label=types[e.kind]+(e.kind==='model'?'请求':'')+' '+e.order+(e.kind==='model'?'':' · '+e.title);
      const note=critical?(e.api?.code||e.errorCode||'失败'):e.api?.status==='unknown'?'业务未知':e.api?.status==='success'?'成功':'';
      const bar=valid?`<i class="bar-block ${style}" style="left:${pct(e.offsetMs)};width:${w?pct(e.ms):'2px'}"></i>`:'';
      const first=valid&&w&&numeric(q.times.first)&&e.offsetMs<=q.times.first&&q.times.first<e.offsetMs+e.ms;
      const token=e.kind==='model'&&valid&&numeric(e.ttftMs)&&e.ttftMs<=e.ms?
        `<i class="token-dot" style="left:${pct(e.offsetMs+e.ttftMs)}"></i>`:'';
      const taskTip=[label,timeOf(q,e),duration(e.ms),e.api?.message||e.error||''].join(' · ');
      return `<button class="bb-time lane ${selected?'chosen':''}" data-r="step" data-value="${e.x}" title="${esc(taskTip)}">
        <span><b class="crop">${esc(label)}</b><small>${timeOf(q,e)}</small></span>
        <span class="axis">${bar}${token}${first?`<i class="mark-first" style="left:${pct(q.times.first)}"></i>`:''}${!valid?'<small>时间未取得</small>':''}</span>
        <span>${w?duration(e.ms):e.status==='running'&&q.t.state==='running'?'进行中':'未取得'}${note?`<small class="${critical?'bad':e.business==='success'?'good':'amber'}">${esc(note)}</small>`:''}</span>
      </button>${selected?eventCard(q,e):''}`;
    }).join('');
    if(numeric(q.times.total)&&edge<q.times.total)gaps.push([edge,q.times.total-edge]);
    const firstToken=q.models.find(e=>numeric(e.ttftMs)&&numeric(e.offsetMs));
    const firstVisible=numeric(q.times.first)?`首答 ${duration(q.times.first)}`:'首答未取得';
    const markers=[
      ['首轮开始',time(q.r.startedAt,true)],['首个 Token',firstToken&&q.models[0]===firstToken?'+'+duration(firstToken.offsetMs+firstToken.ttftMs):'未取得'],
      ...q.tools.filter(e=>e.skill&&e.state==='success').map(e=>['加载 '+e.skill,timeOf(q,e)]),['首次可见回复',duration(q.times.first)],['结束',time(q.r.endedAt,true)]
    ];
    const waits=(q.t.schedule||[]).map(e=>tr('',null,cell(time(e.at,true))+cell(esc(e.label))+cell(numeric(e.end)?duration(m.diff(e.at,e.end)):'—')+cell(esc(e.reason||''),'wrap-cell')));
    const schedule=`<details class="bb-fold" ${!entries.length?'open':''}><summary>发题前与启动等待${q.t.schedule?.length?' · '+q.t.schedule.length+' 条记录':''}</summary>
      ${pairs([['排队',duration(q.times.queue)],['发题操作',duration(q.times.send)],['准备至首轮',!q.t.sentAt?duration(q.times.combined):null],['启动等待',duration(q.times.startup)],['发出至结束',duration(q.times.elapsed)],
        ['暂停发题',duration(q.times.pause)],['限流等待',duration(q.times.throttle)],['原话入会话',time(q.r.questionAt)],['核实送达',time(q.t.confirmedAt)],['并行上限',q.t.parallelLimit],['实际发出',time(q.t.sentAt)]])}
      ${waits.length?table(['时刻','阶段','持续时间','原因或变化'],waits):''}</details>`;
    const longest=q.slow?detailButton(q,q.slow,'最长 · '+types[q.slow.kind]+' '+q.slow.order+' · '+duration(q.slow.ms)+' ›'):'';
    const full=known.length===entries.length&&entries.every(e=>numeric(e.ms));
    return `<div class="bb-line bb-legend"><span><i></i>模型请求</span><span><i></i>工具调用</span><span><i></i>失败</span>
      <span class="spacer"></span>${longest}${btn('clock',ui.clock?'相对时间':'本地时刻','','minor')}</div>
      <div class="bb-markers">${pairs(markers)}</div>
      ${entries.length?`<div class="timeline">${tickLine+lines}</div>`:`<div class="empty-row">${q.coverage.tool&&q.coverage.model?'无调用':q.confirmed?'未取得调用明细':'尚无执行区间'}</div>`}
      ${head('活动占用',`<small>整题 ${elapsed(q)} · ${firstVisible}</small>`)}
      ${pairs([['模型',duration(q.times.model)],['工具',duration(q.times.tool)],['等待本人',duration(q.times.wait)],['模型请求',q.models.length||q.coverage.model?q.models.length:'未取得'],
        ['工具调用',q.tools.length||q.coverage.tool?q.tools.length:'未取得']])}
      ${gaps.length&&full&&entries.length?`<details class="bb-fold"><summary>无活动记录的区间 · ${gaps.length} 段</summary>${pairs(gaps.map(([a,b])=>['+'+duration(a)+' 至 +'+duration(a+b),duration(b)+' · 原因未记录']))}</details>`:''}
      ${schedule}`;
  }

  function eventCard(q,e){
    const a=e.api,p=e.kind==='model',args=a?.parameters||e.parameters;
    const code=a?.code??(e.business==='failed'?'未返回错误码':null);
    const related=e.retryOf&&q.events.find(x=>x.id===e.retryOf);
    const summary=host.canEdit?`<textarea data-edit="step" maxlength="1200" aria-label="本步观察" placeholder="记录本步观察">${esc(q.t.observations?.[e.id||'step'+e.x]||'')}</textarea>`:esc(q.t.observations?.[e.id||'step'+e.x]||'');
    return `<div class="bb-box call-focus" data-current-step="${e.x}">
      ${head(`${esc(types[e.kind]+' '+e.order+' · '+e.title)}`,
        btn('switchDetail',ui.section==='compare'?'查看时间线 ›':'对照原话 ›'))}
      ${a?`<div class="api-path">${esc(m.keyOf(a))}</div>`:''}
      ${pairs([['开始',timeOf(q,e)],['耗时',duration(e.ms)],['证据来源',e.source],['调用覆盖',e.indirectAPI?'脚本内的接口调用无法逐次核对，不计入已观察调用数':null],['计时范围',e.api?'客户端观测的工具区间':null],['时间依据',e.clockNote],
        [types[e.kind]+'状态',stateNames[e.status]||stateNames[e.state]],['传输状态',a?e.httpStatus||'未取得':e.httpStatus],['执行错误码',e.errorCode],['连接器错误码',e.connectorCode],['错误说明',e.error],
        ['调用标识',e.id],['关联模型请求',e.requestID],['重试来源',related?types[related.kind]+' '+related.order:e.retryOf],
        ['Skill 来源',e.sourceSkill||(a&&q.skills.length?'同题出现，来源未确认':a?'未确认':null)],['版本',e.version||(e.skill&&e.status==='done'?'未核实':null)],['版本依据',e.versionSource],['请求版本',e.requestedVersion],
        ...(p?[['首 Token',duration(e.ttftMs)],['输入 Token',e.inputTokens??'未取得'],['输出 Token',e.outputTokens??'未取得']]:[]),
        ...(a?[['业务结果',stateNames[e.business]],['回执码',code],['回执来源',a.receiptSource],['业务说明',a.message],
          ['数据状态码',a.dataCode],['数据状态说明',a.dataMessage],['已检查数据',a.dataChecked==null?null:a.dataChecked?'是':'否'],['昨日数据',a.yesterdayReady==null?null:a.yesterdayReady?'已就绪':'未就绪'],['判定依据',a.reason],['业务店铺',a.shop],
          ['回执时刻',time(e.receiptAt,true)],['返回条数',a.count],['返回字段',a.fields?.join('、')]]:[])])}
      ${a||args||e.response||e.error?`<div class="bb-compare"><div><h4>关键参数</h4><div>${val(args)}</div></div><div><h4>实际返回${a?.truncated?' · 已截断':''}${a?.masked?' · 已遮蔽':''}</h4><div>${val(a?.response||a?.message||e.response||e.error||a?.reason)}</div></div></div>`:''}
      ${summary}</div>`;
  }

  const parameter=q=>m.parameter(q,{api:ui.compareAPI||f.api,tool:f.tool,param:ui.param,rule:ui.rule});
  function intents(rows){
    const tags=new Map(),sorts=new Map();
    for(const q of rows){
      for(const label of q.intents.length?q.intents:['?'])tags.set(label,1+(tags.get(label)||0));
      const {value}=parameter(q);
      if(!sorts.has(value))sorts.set(value,[]);
      sorts.get(value).push(q);
    }
    const chips=[...tags].sort((a,b)=>b[1]-a[1]).map(([tag,n])=>btn('intent',`${esc(tag==='?'?'未标注':tag)} · ${n}`,tag,f.intent===tag?'chip selected':'chip'));
    const cells=[...sorts].sort((a,b)=>b[1].length-a[1].length).map(([sort,part])=>btn('sortFilter',`${esc(sort)} · ${part.length}`,sort,ui.sortFilter===sort?'chip selected':'chip',sort));
    const params=distinct(rows.flatMap(q=>q.calls.flatMap(c=>Object.keys(c.api.values||{})))).filter(k=>k!=='sort');
    const endpoints=m.groups(rows,'api').map(g=>[g.key,g.name]);
    const choices=select('param','比较参数',[['sort','排序字段'],...params.map(k=>[k,k])],ui.param||'sort');
    const rule=select('rule','取值规则',[['last','每题末次'],['first','每题首次']],ui.rule||'last');
    const by=f.api||f.tool?'':select('compareAPI','比对范围',[['','任一接口'],...endpoints],ui.compareAPI||'');
    const chosen=ui.sortFilter&&sorts.has(ui.sortFilter)?sorts.get(ui.sortFilter):rows;
    return `<div class="bb-wrap scrollable">${chips.join('')}</div>
      ${f.intent||f.api||f.tool||ui.compareAPI?`<div class="bb-filter parameter">${rule}${by}${choices}</div>
        <div class="bb-wrap scrollable">${cells.join('')}</div>`:''}
      ${table(['题号','商家原话 / 意图','加载或执行的 Skill','实际调用','业务回执','查看'],chosen.map(q=>{
        const label=q.calls.map(e=>e.title).join(' → ')||q.tools.map(e=>e.name).join(' → ');
        const {e:last,value}=parameter(q);
        const sub=last||f.intent?`<small class="crop">${esc((ui.param&&ui.param!=='sort'?ui.param:'排序')+' · '+value)}</small>`:'';
        return tr('compare',actionKey(q,last),cell(q.n)+cell(`<b class="crop">${esc(q.t.question||q.t.title)}</b><small class="crop">${esc(tagText(q))}</small>`,'wide')
          +cell(`<span class="crop">${val(q.skills.join('、'))}</span>`,'intent-skill')
          +cell(`<span class="crop" title="${esc(label)}">${esc(label||(q.coverage.tool?'无调用':'未取得'))}</span>${sub}`,'intent-route')
          +cell(q.calls.length?`${q.calls.length} 次${q.apiFail?` · <span class="bad">${q.apiFail} 失败</span>`:''}${q.unknown?` · ${q.unknown} 未知`:q.apiFail?'':' · 均成功'}`:place(q.coverage.api?'无调用':'未取得'))
          +cell(detailButton(q,last,'核对 ›','compare')));
      }),'没有匹配的题目','intent-grid')}`;
  }
  function compare(q){
    const keys={period:'时间',subject:'对象',metric:'指标',unit:'单位',filters:'筛选',context:'上下文',askedAt:'提问时间',timezone:'时区'};
    const attributes=Object.entries(q.t.context||{}).filter(([k])=>keys[k]).map(([k,v])=>[keys[k],v]);
    const events=ui.allEvents?q.events:q.tools;
    const chosen=q.events[ui.step];
    const rows=events.map(e=>{
      const key=e.api?'API '+e.apiNo:types[e.kind]+' '+e.order;
      const resp=e.api?[m.codeOf(e),e.api.message||stateNames[e.business],dataNote(e.api),e.api.count!=null?e.api.count+' 条':''].filter(Boolean).join(' · '):
        [e.errorCode,e.error||stateNames[e.state]].filter(Boolean).join(' ');
      const args=e.api?.parameters||e.parameters;
      const sort=e.api?.sort;
      const detail=sort?String(args||'').split(' · ').filter(v=>!(/^(排序|sort|sort_by|sort_field|order_by)=/.test(v))).join(' · '):args;
      const summary=sort?`<b class="key-metric">排序 · ${esc(sort)}</b>`:'';
      return tr('step',e.x,cell(btn('step',esc(key),e.x))+cell(timeOf(q,e))+cell(esc(e.title),'wrap-cell')
        +cell(`${summary}<span class="crop" title="${esc(args)}">${detail?esc(detail):sort?'':place()}</span>`,'wide')
        +cell(tone(statusOf(e),resp),'wrap-cell'),e.x===ui.step?'chosen':'');
    });
    const name=q.t.merchant||'来源商家未提供';
    return `<div class="bb-box original">${pairs([['来源',name],['题集标注',q.t.intents?.join('、')||'未标注'],['人工标注',q.t.manualIntents?.join('、')],...attributes])}</div>
      ${head('实际调用　<small>'+ (q.calls.length||q.coverage.api?q.calls.length+' 次电商 API 调用':'业务明细未取得')+'</small>',btn('allEvents',ui.allEvents?'仅看工具':'查看本题全部事件'))}
      ${table(['次序','开始','工具 / 接口','关键参数','结果'],rows,q.coverage.tool?'无工具调用':'未取得调用明细','intent-steps')}
      ${chosen?eventCard(q,chosen):''}`;
  }

  function detail(q,rows) {
    const same=rows.filter(v=>v.intents.some(tag=>q.intents.includes(tag)));
    const list=ui.section==='compare'&&same.length>1?same:rows;
    const current=list.indexOf(q),r=q.r,t=q.t;
    const account=r.account||'未取得';
    const api=m.groups([q],'api');
    const markers=api.map(g=>tr('',null,cell(esc(g.name),'wrap-cell')+cell(g.count)+cell(g.successRate)+cell(g.failRate)+cell(g.unknownRate)+cell(g.failed)));
    const stats=api.length?`<details class="bb-fold"><summary>本题 API · ${q.calls.length} 次，失败 ${q.apiFail} 次，未知 ${q.unknown} 次</summary>
      ${table(['接口','调用','成功率','失败率','未知占比','失败次数'],markers)}</details>`:'';
    const usage=m.modelUsage(q.models.map(e=>({e})));
    const metric=k=>usage[k].known?`${usage[k].value} · 覆盖 ${usage[k].known}/${q.models.length} 次`:'未取得';
    // Retain starts that appear in the transcript after the client stops
    // listing tool details in its terminal summary. Count each id only once.
    const directOnly=q.tools.filter(e=>e.source==='调用记录').length;
    const both=q.tools.filter(e=>e.source==='调用记录与首轮统计').length;
    const extra=directOnly&&both&&['done','failed'].includes(t.state)?
      ' · '+both+' 次工具发起与首轮统计相符，另有 '+directOnly+' 次只见于逐次记录，均已计入':'';
    const flags=!q.coverage.api&&q.confirmed?`<div class="bb-alert">${esc(r.gap||'发起记录尚未核实完整')}${esc(extra)}${r.unpaired?' · '+Number(r.unpaired)+' 次回执无法配对':''}${r.unkeyed?' · '+Number(r.unkeyed)+' 次发起缺少标识':''}${r.unverifiedStarts?' · '+Number(r.unverifiedStarts)+' 条汇总无法归并':''}</div>`:'';
    const history=(t.checks||[]).map(rec=>[time(rec.at),rec.note]);
    return `<div class="bb-line bb-back">${btn('back','‹ 返回'+({tasks:'任务明细',usage:'用量分析',intent:'意图与调用'})[ui.tab])}
      ${current>0?btn('previous','上一题'):''}${list.length>1&&current>=0?btn('next',list===same?'下一道同类题 ›':'下一题 ›'):''}
      <span class="spacer"></span>${host.questionActions?.(q)||''}${btn('switchDetail',ui.section==='timeline'?'意图与调用 ›':'查看本题时间线 ›','','minor')}</div>
      <div class="bb-line"><h2>第 ${q.n} 题 · ${ui.section==='timeline'?'时间线':'意图与调用'}</h2>${status(q)}
        <small class="spacer crop">${esc([t.row,r.mode||t.mode,r.model].filter(Boolean).join(' · '))}</small>
        <strong>整题 ${elapsed(q)}　<span class="dim">首答 ${duration(q.times.first)}</span></strong></div>
      <div class="bb-question">${esc(t.question||t.title||t.row)}</div>
      ${host.helper?.(q)||(!host.helper&&q.reason?`<div class="bb-alert">${esc(q.reason)}</div>`:'')}${flags}
      ${ui.section==='timeline'?timing(q):compare(q)}
      ${stats}
      <div class="bb-answer">${head('最终可见回答',r.answer?host.copy?.()||'':'')}${r.answer?(host.answerHTML?.(r.answer)||`<div class="prose">${esc(r.answer)}</div>`):place('未取得可见回答')}</div>
      <details class="bb-fold"><summary>环境、用量与采集记录</summary>${pairs([
        ['运行账号',account],['来源商家',t.merchant||'未提供'],['来源店铺',t.store||'未提供'],['业务店铺',q.shops.join('、')||'未取得'],
        ['应用',t.environment?.application],['工作模式',r.mode||t.mode],['WorkBuddy',t.clientVersion||run.clientVersion],['会话权限',r.permissionMode],
        ['所选模型',r.configuredModel||t.environment?.model],['实际模型',r.model],['输入 Token',metric('inputTokens')],['输出 Token',metric('outputTokens')],
        ['可用 Skill',r.availableSkills?.join('、')||(Array.isArray(r.availableSkills)?'无':'未取得')],['已加载 Skill',q.skillLoads.join('、')||(q.coverage.skillLoad?'无加载':'未取得')],['已执行 Skill',distinct(q.events.filter(e=>e.kind==='skill').map(e=>e.name)).join('、')||'未取得'],
        ['结束原因',r.finishReason],['错误码',r.errorCode],['错误说明',r.errorDetail||r.error],['附件',t.attachments],
        ['最近核对',t.checkedAt?time(t.checkedAt):null],['原会话',t.session?.slice(0,8)],...history])}</details>
      ${t.expected?`<details class="bb-fold"><summary>参考答案</summary><div class="prose">${esc(t.expected)}</div></details>`:''}
      ${host.canEdit?`<div class="bb-box editor"><label>人工意图标签<input data-edit="intents" maxlength="240" placeholder="用顿号分隔" value="${esc((t.manualIntents||[]).join('、'))}"></label>
      <label>本题观察<textarea data-edit="note" id="note" maxlength="2000" placeholder="记录参数、回执或体验问题">${esc(t.note)}</textarea></label></div>`:
      t.note?`<div class="bb-box prose">${esc(t.note)}</div>`:''}`;
  }

  const current=()=>all.find(q=>q.n===ui.question);
  const subset=()=>m.filter(all,f);
  const visible=()=>{
    const rows=subset();
    return ui.tab==='intent'&&ui.sortFilter?rows.filter(q=>parameter(q).value===ui.sortFilter):rows;
  };
  function show(q,step,section) {
    if(!q)return;
    if(!ui.section)ui.returnY=el.scrollTop;
    ui.section=section;ui.question=q.n;
    ui.step=step??-1;
    if(section==='compare'&&!q.events[ui.step])ui.step=(q.calls.at(-1)||q.tools.at(-1))?.x??-1;
    ui.allEvents=q.events[ui.step]?.kind!=='tool'&&ui.step>=0;
    host.select?.(q);
  }
  function render(y=0,target=''){
    const rows=ui.section?visible():subset(),q=current();
    el.innerHTML=`<div class="bb-content">${ui.section&&q?detail(q,rows):top()+filters(rows)+(ui.tab==='usage'?usage(rows):ui.tab==='intent'?intents(rows):taskList(rows))}</div>`;
    el.scrollTop=y;
    if(target){
      const go=el.querySelector(target);
      if(go)el.scrollTop+=go.getBoundingClientRect().top-el.getBoundingClientRect().top-(target==='.lane.chosen'?68:16);
    }
  }
  function resetGroup(){ui.group='';ui.code='';ui.sortFilter='';ui.attributed=false;ui.param='sort';ui.compareAPI=''}
  el.onclick=ev=>{
    const b=ev.target.closest('[data-r]');
    if(!b||b.disabled||!el.contains(b))return;
    const cmd=b.dataset.r,v=b.dataset.value;
    let y=el.scrollTop,target='';
    switch(cmd){
      case 'summary': {
        const clear=f.state===v;
        for(const k of Object.keys(f))delete f[k];
        if(!clear)f.state=v;
        ui.tab=v==='called'?'usage':'tasks';ui.users=false;resetGroup();y=0;break;
      }
      case 'coverage':ui.cover=!ui.cover;break;
      case 'tab':ui.tab=v;ui.users=false;ui.cover=false;ui.sortFilter='';y=0;break;
      case 'reset':for(const k of Object.keys(f))delete f[k];resetGroup();ui.more=false;y=0;break;
      case 'more':ui.more=!ui.more;break;
      case 'users':ui.users=!ui.users;break;
      case 'attribute':ui.attributed=!ui.attributed;ui.group='';ui.code='';break;
      case 'user':f[ui.userBy||'merchant']=v;ui.users=false;resetGroup();break;
      case 'group':{
        ui.group=ui.group===v?'':v;ui.code='';
        if(ui.group){
          const [kind,key]=JSON.parse(v);
          if(kind==='skill'&&!m.groups(subset(),'skill').find(g=>g.key===key)?.count)ui.code='loaded';
          target='.group-info'
        }
        break;
      }
      case 'code':ui.code=v;target='.group-info';break;
      case 'closeGroup':ui.group='';ui.code='';target='.bb-meta';break;
      case 'sortFilter':ui.sortFilter=ui.sortFilter===v?'':v;break;
      case 'intent':f.intent=f.intent===v?'':v;resetGroup();break;
      case 'timeline':case 'compare': {
        const [n,step]=v.split(':').map(Number);
        show(all.find(q=>q.n===n),step,cmd);y=0;
        if(step>=0&&cmd==='timeline')target='.lane.chosen';
        break;
      }
      case 'switchDetail':show(current(),ui.step,ui.section==='timeline'?'compare':'timeline');y=0;if(ui.section==='timeline')target='.lane.chosen';break;
      case 'previous':case 'next':{
        const q=current(),rows=visible(),same=rows.filter(a=>a.intents.some(k=>q.intents.includes(k)));
        const choices=ui.section==='compare'&&same.length>1?same:rows;
        const next=choices[(choices.indexOf(q)+(cmd==='previous'?-1:1)+choices.length)%choices.length];
        if(next)show(next,ui.section==='compare'?parameter(next).e?.x:-1,ui.section);
        y=0;break;
      }
      case 'back':ui.section='';y=ui.returnY||0;break;
      case 'clock':ui.clock=!ui.clock;break;
      case 'allEvents':ui.allEvents=!ui.allEvents;break;
      case 'step':ui.step=Number(v)===ui.step?-1:Number(v);target=ui.section==='compare'?'.call-focus':'.lane.chosen';break;
      default:return;
    }
    render(y,target);
  };
  el.onchange=ev=>{
    const {dataset:d,value}=ev.target;
    if(d.filter){f[d.filter]=value;resetGroup()}
    else if(d.select){
      ui[d.select]=value;
      if(['param','rule','compareAPI'].includes(d.select))ui.sortFilter='';
    }
    else if(d.edit==='intents'){host.relabel?.();return}
    else return;
    render(el.scrollTop)
  };
  el.oninput=ev=>{
    const {dataset:d,value}=ev.target;
    if(d.q&&!ev.isComposing){
      f.text=value;resetGroup();
      const pos=ev.target.selectionStart;
      render(el.scrollTop);
      const input=el.querySelector('[data-q]');
      input.focus({preventScroll:true});input.setSelectionRange(pos,pos);
    }else if(d.edit&&host.canEdit){
      const q=current();if(!q)return;
      const t=q.t;
      if(d.edit==='intents')t.manualIntents=distinct(value.split(/[、，,|;；]/).map(s=>s.trim().slice(0,60))).slice(0,16);
      if(d.edit==='note')t.note=value;
      if(d.edit==='step'&&q.events[ui.step]){t.observations??={};t.observations[q.events[ui.step].id||'step'+ui.step]=value}
      host.changed?.(t);
    }
  };
  render(host.scroll||0);
  return {subset:visible,render};
}

const reportStyle=`/* Shared by the Mac workbench and the self-contained exported report. */
.bb{--rule:#e2e6f1;--ink:#19233d;--label:#596785;--accent:#4547ce;--tint:#f1f2ff;--muted:#6d7993;
  color:var(--ink);font:14px/1.55 -apple-system,BlinkMacSystemFont,"PingFang SC","Microsoft Yahei",sans-serif;
  font-variant-numeric:tabular-nums;overflow:auto;height:calc(100vh - 60px);background:white;scrollbar-gutter:stable}
.bb *{box-sizing:border-box}
.bb .bb-content{max-width:1420px;padding:23px clamp(20px,2.8vw,48px) 60px;margin:auto}
.bb h2,.bb h3,.bb h4{margin:0;line-height:1.4;color:var(--ink);font-weight:650;overflow-wrap:anywhere}
.bb h2{font-size:21px;letter-spacing:-.45px}.bb h3{font-size:16px}.bb h4{color:var(--label);font-size:13px;margin-bottom:5px}
.bb small,.bb .dim{font-weight:400;color:var(--label);font-size:13px;letter-spacing:0}.bb h2 small{margin-left:6px}
.bb .good{color:#087860}.bb .bad{color:#bb2c43}.bb .amber{color:#a35608}.bb .blue{color:var(--accent)}
.bb button,.bb input,.bb select,.bb textarea{border:0;background:transparent;padding:0;font:inherit;color:inherit;min-width:0}
.bb button,.bb select,.bb summary{cursor:pointer}
.bb button{display:inline-flex;gap:5px;align-items:center;white-space:nowrap}
.bb button:focus-visible,.bb input:focus-visible,.bb select:focus-visible,.bb textarea:focus-visible,.bb summary:focus-visible{outline:2px solid #717af4;outline-offset:1px}
.bb .txt{color:var(--accent);font-weight:550;font-size:13px}.bb .txt.good{color:#07755a}.bb .txt.amber{color:#a15009}
.bb .txt:hover{text-decoration:underline;text-underline-offset:3px}.bb button:disabled{opacity:.4;cursor:default}
.bb .bb-line,.bb .bb-filter,.bb .bb-tabs,.bb .bb-wrap{display:flex;align-items:center;gap:12px;min-width:0;flex-wrap:wrap}
.bb .bb-line{justify-content:space-between;gap:8px 16px}.bb .spacer{flex:1;min-width:0}
.bb .bb-title{margin-bottom:15px}.bb .bb-back{padding-bottom:12px;border-bottom:1px solid var(--rule);margin-bottom:16px}
.bb .bb-scores{display:grid;grid-template-columns:1fr 1fr 1.35fr 1.13fr 1.13fr;border-block:1px solid var(--rule);padding:15px 0}
.bb .bb-score{display:flex;flex-direction:column;gap:4px;align-items:flex-start;text-align:left;padding-left:clamp(12px,2.3vw,43px);border-left:1px solid var(--rule)}
.bb .bb-score:first-child{border-left:0;padding-left:0}
.bb .bb-score span{color:var(--label);font-size:13px}.bb .bb-score b{font-size:24px;line-height:1.25;font-weight:640;letter-spacing:-.55px}
.bb .bb-score em,.bb .bb-score i{font-size:13px;font-style:normal;margin-left:2px;font-weight:500}
.bb .bb-score i{color:var(--accent);margin-left:9px;font-size:17px}
.bb .bb-score.chosen span,.bb .bb-score:hover span{color:var(--accent);text-decoration:underline;text-underline-offset:3px}
.bb .bb-tabs{gap:24px;min-height:53px;border-bottom:1px solid var(--rule);margin-bottom:14px}
.bb .bb-tabs>button:not(.txt){font-size:15px;font-weight:500;align-self:stretch;color:var(--label);border-bottom:3px solid transparent;padding-top:3px}
.bb .bb-tabs>button.current{border-color:var(--accent);color:var(--accent);font-weight:650}
.bb .bb-tabs>button:hover{color:var(--accent)}
.bb select,.bb .minor,.bb .bb-filter input,.bb textarea,.bb .editor input{background:#fff;border:1px solid #d7ddee;border-radius:7px;padding:6px 10px;font-size:13px;height:33px}
.bb select{max-width:180px;padding:4px 8px;text-overflow:ellipsis}
.bb select:hover,.bb .minor:hover{border-color:#aeb4e0;background:#fafaff}
.bb .bb-filter{gap:8px;margin-bottom:13px}
.bb .bb-filter input{width:clamp(155px,18vw,260px)}
.bb .parameter{margin:14px 0 8px}.bb .scrollable .chip{max-width:240px;overflow:hidden;text-overflow:ellipsis}
.bb .bb-filter.extra{padding:9px;background:#f6f7fc;border-radius:10px}
.bb .bb-filter select{max-width:clamp(115px,14vw,210px)}
.bb .bb-table{overflow:auto;border:1px solid var(--rule);border-radius:10px;max-width:100%;background:#fff}
.bb table{border-collapse:separate;border-spacing:0;width:100%;text-align:left;font-variant-numeric:tabular-nums;font-size:13.5px}
.bb th,.bb td{padding:11px 13px;white-space:nowrap;vertical-align:middle}
.bb td{border-top:1px solid var(--rule)}.bb th{color:var(--label);font-weight:600;background:#f6f7fc;font-size:13px}
.bb td small{display:block;font-size:12px;line-height:1.45}
.bb tr[data-r]{cursor:pointer}.bb tr[data-r]:hover,.bb .lane:hover{background:#f7f8ff}
.bb tbody tr.chosen,.bb .lane.chosen{background:#eef0ff}
.bb tr.chosen td:first-child,.bb .lane.chosen{box-shadow:inset 3px 0 var(--accent)}
.bb .wide{width:100%;max-width:0;min-width:158px}
.bb .crop{overflow:hidden;white-space:nowrap;text-overflow:ellipsis;display:block;line-height:1.5;min-width:0}
.bb .wrap-cell{white-space:normal;min-width:106px;overflow-wrap:anywhere}
.bb .empty-row{text-align:center;font-size:14px;color:var(--label);padding:34px}
.bb .bb-foot,.bb .bb-meta{color:var(--label);font-size:13px;margin:12px 0}
.bb .bb-section{margin:19px auto 24px}.bb .bb-section>.bb-line{margin-bottom:9px}
.bb .metric-grid td,.bb .metric-grid th{padding:9px 12px;text-align:right}
.bb .metric-grid td:first-child,.bb .metric-grid th:first-child{text-align:left}
.bb .metric-name{min-width:140px;max-width:220px}
.bb .name-btn{font-weight:600;max-width:100%;display:block;overflow:hidden;text-overflow:ellipsis}
.bb .group-info{margin-top:10px}.bb .group-info .bb-line h3{flex:1;min-width:0}
.bb .group-info .bb-table{max-height:380px}
.bb .bb-box{border:1px solid var(--rule);border-radius:11px;background:#f8f9fd;margin:12px 0;padding:15px 17px;overflow-wrap:anywhere}
.bb .bb-coverage{display:flex;flex-wrap:wrap;gap:8px 22px;font-size:13px;margin:14px 0}
.bb dl{margin:10px 0;display:flex;flex-wrap:wrap;gap:8px 24px;line-height:1.6;font-size:13px}
.bb dl div{display:flex;gap:9px;max-width:100%;min-width:0}.bb dt{white-space:nowrap;color:var(--label)}.bb dd{margin:0;overflow-wrap:anywhere}
.bb .bb-wrap{margin:10px 0 13px;gap:7px 11px;font-size:13px}
.bb .chip{padding:5px 10px;background:#fff;border:1px solid #dbe0f0;border-radius:7px;max-width:300px;text-overflow:ellipsis;overflow:hidden;display:block}
.bb .chip:hover,.bb .chip.selected{background:#eceeff;border-color:#a9aff3;color:var(--accent);font-weight:600}
.bb .scrollable{max-height:132px;overflow:auto}
.bb .bb-question{font-size:17px;font-weight:580;line-height:1.6;margin:14px 0;white-space:pre-wrap;overflow-wrap:anywhere}
.bb .original{background:#f4f6fe;border:0;margin:0 0 18px;padding:2px 15px}
.bb .bb-alert{font-size:13px;background:#fff5e2;color:#945109;border-radius:8px;padding:9px 12px;margin:8px 0}
.bb .bb-legend{font-size:13px}.bb .bb-legend>span{display:inline-flex;gap:7px;align-items:center}
.bb .bb-legend i{height:9px;width:9px;border-radius:50%;background:#5157dd}.bb .bb-legend span:nth-child(2) i{background:#149888}
.bb .bb-legend span:nth-child(3) i{background:#d34152}
.bb .bb-markers dl{font-size:12px;gap:4px 15px;color:#343e5e;margin:10px 0 13px}
.bb .timeline{margin:6px 0 19px}
.bb .bb-time{display:grid;grid-template-columns:clamp(145px,20%,270px) minmax(0,1fr) 106px;gap:16px;align-items:stretch;
  width:100%;border-top:1px solid var(--rule);min-height:48px;text-align:left;position:relative;font-size:13.5px}
.bb .bb-time>span:not(.axis){align-self:center;min-width:0;padding:6px 8px}
.bb .bb-time>span:last-child{text-align:right}
.bb .bb-time small{font-size:11.5px;display:block;text-overflow:ellipsis;overflow:hidden;line-height:1.35}
.bb .bb-time.scale{font-size:12px;border:0;color:var(--label);min-height:30px;position:sticky;top:0;z-index:1;background:white;padding-top:4px}
.bb .scale .axis>span{position:absolute;top:50%;transform:translate(-50%,-50%);white-space:nowrap}
.bb .axis{position:relative;display:block}
.bb .lane .axis{background:linear-gradient(to right,#e4e8f5 1px,transparent 1px) 0 0/16.66667% 100%;border-right:1px solid #e4e8f5}
.bb .lane .axis small{position:absolute;top:50%;transform:translateY(-50%);padding-left:8px}
.bb .bar-block,.bb .mark-first,.bb .token-dot{position:absolute;top:50%;transform:translateY(-50%);height:16px;min-width:2px;border-radius:4px}
.bb .bar-block.model{background:#595fe1}.bb .bar-block.tool-call{background:#139989}.bb .bar-block.waiting{background:#e1a044}.bb .bar-block.failure{background:#d94c59}
.bb .mark-first{height:30px;border-left:2px dashed #2839ae}
.bb .token-dot{height:8px;width:8px;background:white;border-radius:50%;border:2px solid #3c3db5;margin-left:-4px}
.bb .call-focus{background:#f5f6ff;margin:10px 0 16px;border-color:#d9ddff}
.bb .call-focus .bb-line h3{flex:1;min-width:0;font-size:15px}
.bb .api-path{font:12.5px/1.7 ui-monospace,monospace;color:var(--label);margin:6px 0;overflow-wrap:anywhere}
.bb .bb-compare{display:grid;grid-template-columns:1fr 1fr;gap:18px;padding:13px 0 6px;border-top:1px solid #dce0f5}
.bb .bb-compare>div{white-space:pre-wrap;overflow-wrap:anywhere;min-width:0}
.bb .bb-compare>div+div{border-left:1px solid #d7dcf2;padding-left:18px}
.bb .bb-fold{border-top:1px solid var(--rule);padding:12px 0;font-size:13px}
.bb .bb-fold summary,.bb .bb-coverage summary{color:var(--accent);font-weight:550;cursor:pointer}
.bb .bb-fold[open]>summary{margin-bottom:10px}
.bb .bb-answer{margin:12px 0 22px}
.bb .bb-answer>.bb-line{margin-bottom:9px}
.bb .bb-answer,.bb .prose{overflow-wrap:anywhere;line-height:1.75}.bb .prose{white-space:pre-wrap}
.bb .intent-skill{max-width:150px}.bb .intent-route{max-width:210px}
.bb .intent-steps{margin:10px 0;max-height:335px}
.bb .intent-steps td:nth-child(3){min-width:126px}
.bb .key-metric{display:block;overflow-wrap:anywhere;white-space:normal;font-weight:600}
.bb .key-metric+.crop{color:var(--label);font-size:12px}
.bb .intent-steps td:last-child{min-width:164px}
.bb .intent-steps td.wide .crop{max-width:clamp(190px,35vw,590px)}
.bb .intent-steps thead th,.bb .detail-grid thead th{position:sticky;top:0;z-index:1}
.bb .editor label{display:block;font-weight:550;font-size:13px;color:var(--label)}
.bb .editor label+label{margin-top:12px}
.bb textarea,.bb .editor input{display:block;width:100%;margin-top:7px;color:var(--ink);font-weight:400}
.bb textarea{height:62px;resize:vertical}
@media(max-width:980px){.bb .bb-content{padding-inline:18px}.bb th,.bb td,.bb .metric-grid td,.bb .metric-grid th{padding:9px 8px}.bb .bb-score{padding-left:14px}.bb .bb-filter{gap:6px}.bb .intent-route{max-width:135px}.bb .intent-skill{max-width:96px}}
@media(max-width:730px){.bb .bb-scores{grid-template-columns:repeat(3,1fr);row-gap:12px}.bb .bb-score{padding-left:8px}.bb .bb-score span{font-size:11px}.bb .bb-time{grid-template-columns:100px minmax(0,1fr) 72px;gap:8px}.bb .bb-tabs{gap:12px}.bb .bb-tabs>button:not(.txt){height:46px}.bb .bb-compare{display:block}.bb .bb-compare>div+div{border:0;padding:10px 0 0}.bb .axis>span:nth-child(even){display:none}}
@media print{.bb{height:auto;overflow:visible}.bb .bb-table{max-height:none;overflow:visible}.bb .bb-time,.bb tr{break-inside:avoid}.bb *{-webkit-print-color-adjust:exact;print-color-adjust:exact}}
`;
